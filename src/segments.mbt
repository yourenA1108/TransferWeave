///|
/// Explicit long-string carrier for V5-only transport. Normal migration
/// stays strict. Each carrier cell is readable ASCII length + text + blanks.
#derive(Eq, ToJson, FromJson, @debug.Debug)
pub(all) struct SegmentGroup {
  source_index : Int32
  first : Int32
  count : Int32
}

///|
#derive(Eq, ToJson, FromJson, @debug.Debug)
pub(all) struct PackedDictionary {
  revision : Int32
  original : Schema
  legacy : Schema
  rows : Int32
  groups : Array[SegmentGroup]
  changes : Array[Change]
}

///|
fn segment_count(field : Field, enc : Encoding) -> Int32 {
  if field.width <= 200 {
    return 1
  }
  // UTF-8 can leave as many as three unused bytes at a boundary.
  let guarantee = if enc == Utf8 { 194 } else { 197 }
  1 + (field.width - 1) / guarantee
}

///|
fn carrier_name(
  used : Map[String, Bool],
  counter : Int32,
) -> (String, Int32) raise Fault {
  let mut n = counter
  while n <= 9999999 {
    let s = "P" + left_pad(n, 7, '0')
    n += 1
    if !used.contains(s) {
      used[s] = true
      return (s, n)
    }
  }
  reject("segments", "no available segment names")
}

///|
/// Plan the physical layout without reading any observations. In the
/// dictionary a group also exists for every unmodified ordinary field.
pub fn pack_plan(s : Schema, rows : Int32) -> PackedDictionary raise Fault {
  let original = layout(s).meta
  ignore(times(rows, original.row_width()))
  let mut n = 0
  let compact = []
  for f in original.fields {
    n = plus(n, segment_count(f, s.encoding))
    require(n <= 9999, "segments", "V5 would exceed 9999 fields")
    if f.width > 200 {
      compact.push({ ..f, width: 200, })
    } else {
      compact.push(f)
    }
  }
  let base = migration_plan({ ..original, fields: compact, }, rows)
  let used : Map[String, Bool] = Map([])
  for f in base.legacy.fields {
    used[f.name] = true
  }
  let mut counter = 1
  let groups = []
  let wide : Map[String, Bool] = Map([])
  for f in original.fields {
    if f.width > 200 {
      wide[f.name] = true
    }
  }
  let changes = base.changes.filter(c => !wide.contains(c.field))
  let fields = []
  for i, field in original.fields {
    let first = fields.length()
    let count = segment_count(field, s.encoding)
    groups.push({ source_index: i, first, count, })
    if count == 1 {
      fields.push(base.legacy.fields[i])
    } else {
      let names = []
      for j in 0..<count {
        let (name, next) = carrier_name(used, counter)
        counter = next
        let label = "XPT part \{j+1} of \{count} for field \{i+1}"
        names.push(name)
        fields.push(character(name, 200, label~))
      }
      changes.push({
        field: field.name,
        attribute: "segments",
        before: describe_field(field),
        after: names.join(","),
      })
    }
  }
  let legacy : Schema = { ..base.legacy, fields, }
  ignore(times(rows, legacy.row_width()))
  { revision: 2, original, legacy, rows, groups, changes, }
}

///|
pub fn PackedDictionary::validate(self : PackedDictionary) -> Unit raise Fault {
  require(
    self.revision == 2,
    "segments",
    "unsupported segmented dictionary revision",
  )
  let canonical = pack_plan(self.original, self.rows)
  require(
    self == canonical,
    "segments",
    "physical layout disagrees with segmented dictionary",
  )
}

///|
pub fn PackedDictionary::parse(s : String) -> PackedDictionary raise Fault {
  let j = parse_json(s)
  integer_fields(j)
  let d : PackedDictionary = @json.from_json(j) catch {
    _ => reject("segments", "invalid segmented dictionary")
  }
  require(Json(d) == j, "segments", "noncanonical fields")
  d.validate()
  d
}

///|
pub fn PackedDictionary::bind(
  self : PackedDictionary,
  source : Source,
  single_dataset~ : Bool = false,
) -> Table raise Fault {
  self.validate()
  let d = inspect_source(source, encoding=self.legacy.encoding, single_dataset~)
  require(
    d.schema() == self.legacy,
    "segments",
    "physical schema does not match dictionary",
  )
  d.bind(rows=self.rows)
}

///|
fn split_at_character(cell : BytesView, first : Int32, enc : Encoding) -> Int32 {
  if cell.length() - first <= 197 {
    return cell.length()
  }
  let mut end = first + 197
  if enc == Utf8 {
    while end > first && (cell[end].to_int() & 192) == 128 {
      end -= 1
    }
  }
  end
}

///|
fn pack_long_text(
  out : @buffer.Buffer,
  cell : BytesView,
  count : Int32,
  enc : Encoding,
) -> Unit raise Fault {
  let mut first = 0
  for _ in 0..<count {
    let end = split_at_character(cell, first, enc)
    let n = end - first
    ascii_field(out, left_pad(n, 3, '0'), 3)
    out.write_bytesview(cell[first:end])
    blanks(out, 197 - n)
    first = end
  }
  require(first == cell.length(), "segments", "incomplete long value")
}

///|
fn PackedDictionary::split_row(
  self : PackedDictionary,
  row : Observation,
  width : Int32,
) -> Bytes raise Fault {
  let out = @buffer.Buffer(capacity=width)
  for group in self.groups {
    let i = group.source_index
    ignore(row.get(i))
    let raw = row.cell(i)
    if group.count == 1 {
      out.write_bytesview(raw)
    } else {
      pack_long_text(out, raw, group.count, self.original.encoding)
    }
  }
  out.to_bytes()
}

///|
pub fn Table::pack_to(
  self : Table,
  sink : (Bytes) -> Unit raise Fault,
) -> PackedDictionary raise Fault {
  let d = pack_plan(self.schema(), self.rows)
  let width = d.legacy.row_width()
  let w = Writer::new(d.legacy, self.rows, sink)
  let plan_ = self.plan()
  self.blocks(0, self.rows, 65536, (index, b) => {
    let pos = self.position(index)
    for start = 0; start < b.length(); start = start + self.width {
      let row : Observation = {
        plan_,
        pos: pos + start,
        raw: b[start:start + self.width],
      }
      w.copy_rows(d.split_row(row, width))
    }
    true
  })
  w.finish()
  d
}

///|
pub fn Table::pack_legacy(
  self : Table,
) -> (Bytes, PackedDictionary) raise Fault {
  let b = @buffer.Buffer()
  let d = self.pack_to(chunk => b.write_bytesview(chunk[:]))
  (b.to_bytes(), d)
}

///|
fn join_long_text(
  out : @buffer.Buffer,
  row : Observation,
  g : SegmentGroup,
  width : Int32,
  enc : Encoding,
) -> Unit raise Fault {
  let field = @buffer.Buffer(capacity=width)
  let lengths = []
  for j in 0..<g.count {
    let index = g.first + j
    let cell = row.cell(index)
    let at = row.pos + row.plan_.offsets[index]
    let n = decimal(
      Encoding::Ascii.decode(cell[:3], offset=at),
      197,
      "segment length",
    )
    require(
      strip_right(cell[3 + n:]).is_empty(),
      "segments",
      "nonblank segment padding",
      at=at + 3 + n,
    )
    require(
      n <= width - field.length(),
      "segments",
      "too many payload bytes",
      at~,
    )
    ignore(enc.decode(cell[3:3 + n], offset=at + 3))
    lengths.push(n)
    field.write_bytesview(cell[3:3 + n])
  }
  require(
    field.length() == width,
    "segments",
    "missing bytes in long field",
    at=row.pos,
  )
  let bytes = field.to_bytes()
  let mut first = 0
  for n in lengths {
    let end = split_at_character(bytes[:], first, enc)
    require(
      n == end - first,
      "segments",
      "noncanonical split point",
      at=row.pos,
    )
    first = end
  }
  out.write_bytesview(bytes[:])
}

///|
fn PackedDictionary::join_row(
  self : PackedDictionary,
  row : Observation,
  width : Int32,
) -> Bytes raise Fault {
  let out = @buffer.Buffer(capacity=width)
  for g in self.groups {
    let f = self.original.fields[g.source_index]
    if g.count == 1 {
      ignore(row.get(g.first))
      out.write_bytesview(row.cell(g.first))
    } else {
      join_long_text(out, row, g, f.width, self.original.encoding)
    }
  }
  return out.to_bytes()
}

///|
pub fn Table::unpack_to(
  self : Table,
  d : PackedDictionary,
  sink : (Bytes) -> Unit raise Fault,
) -> Unit raise Fault {
  d.validate()
  require(
    self.rows == d.rows && self.schema() == d.legacy,
    "segments",
    "table differs from segmented dictionary",
  )
  // Snapshot all caller-owned metadata before invoking the sink.
  let snapshot = pack_plan(d.original, d.rows)
  let width = snapshot.original.row_width()
  let w = Writer::new(snapshot.original, self.rows, sink)
  let plan_ = self.plan()
  self.blocks(0, self.rows, 65536, (index, b) => {
    let pos = self.position(index)
    for start = 0; start < b.length(); start = start + self.width {
      let row : Observation = {
        plan_,
        pos: pos + start,
        raw: b[start:start + self.width],
      }
      w.copy_rows(snapshot.join_row(row, width))
    }
    true
  })
  w.finish()
}

///|
pub fn Table::unpack_legacy(
  self : Table,
  d : PackedDictionary,
) -> Bytes raise Fault {
  let b = @buffer.Buffer()
  self.unpack_to(d, chunk => b.write_bytesview(chunk[:]))
  b.to_bytes()
}
