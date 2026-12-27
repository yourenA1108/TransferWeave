///|
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct Origin {
  system : String
  release : String
  created : String
  modified : String
  ordinal_base : Int32
  numeric_first_positions : Bool
  descriptor_size : Int32
  extended : String
}

///|
pub struct Directory {
  priv layout_ : Layout
  priv source : Source
  start : Int32
  bounds : RowBounds
  origin : Origin
}

///|
pub struct Table {
  priv directory : Directory
  rows : Int32
  width : Int32
}

///|
fn Layout::snapshot(self : Layout) -> Schema {
  { ..self.meta, fields: self.meta.fields.copy(), }
}

///|
pub fn Directory::schema(self : Directory) -> Schema {
  self.layout_.snapshot()
}

///|
pub fn Directory::bind(self : Directory, rows? : Int32) -> Table raise Fault {
  {
    directory: self,
    rows: self.bounds.resolve(rows),
    width: self.layout_.width,
  }
}

///|
pub fn Table::schema(self : Table) -> Schema {
  self.directory.schema()
}

///|
pub fn Table::origin(self : Table) -> Origin {
  self.directory.origin
}

///|
fn Table::plan(self : Table) -> Layout {
  self.directory.layout_
}

///|
fn Table::position(self : Table, index : Int32) -> Int32 raise Fault {
  span(index, 1, self.rows)
  self.directory.start + index * self.width
}

///|
pub fn Table::raw(self : Table, index : Int32) -> Bytes raise Fault {
  self.directory.source.read(self.position(index), self.width)
}

///|
pub fn Table::value(
  self : Table,
  index : Int32,
  name : String,
) -> Value raise Fault {
  let l = self.plan()
  let i = l.column(name)
  let f = l.meta.fields[i]
  let p = self.position(index) + l.offsets[i]
  f.decode(self.directory.source.read(p, f.width)[:], l.meta.encoding, p)
}

///|
pub fn Table::row(
  self : Table,
  index : Int32,
  columns~ : Array[String] = [],
) -> Array[Value] raise Fault {
  let l = self.plan()
  let p = self.position(index)
  let ids = l.selection(columns)
  let data = self.raw(index)
  ids.map(i => {
    let f = l.meta.fields[i]
    let off = l.offsets[i]
    f.decode(data[off:off + f.width], l.meta.encoding, p + off)
  })
}

///|
fn read_descriptor(
  b : Bytes,
  v : Version,
  enc : Encoding,
  index : Int32,
  ordinal_base : Int32,
  at : Int32,
) -> (Field, Int32) raise Fault {
  let kind = match word(b, 0) {
    1 => Numeric
    2 => Character
    n => reject("kind", "unknown storage type \{n}", at~)
  }
  require(
    word(b, 6) == index + ordinal_base,
    "ordinal",
    "unexpected variable number",
    at=at + 6,
  )
  let width = word(b, 4)
  // Only decode the short slot as a fallback. Some V8 producers split
  // a multibyte character at byte eight of this redundant prefix.
  let long_name = if v == V8 { fixed(b, 88, 32, enc~) } else { "" }
  let name = if long_name != "" {
    long_name
  } else {
    fixed(b, 8, 8, enc=if v == V8 { enc } else { Ascii })
  }
  let size = if v == V8 { word(b, 120) } else { 0 }
  let label = if size > 40 { "" } else { fixed(b, 16, 40, enc~) }
  let format : Format = {
    name: fixed(b, 56, 8),
    width: word(b, 64),
    decimals: word(b, 66),
  }
  let informat : Format = {
    name: fixed(b, 72, 8),
    width: word(b, 80),
    decimals: word(b, 82),
  }
  require(word(b, 68) <= 1, "alignment", "invalid alignment", at=at + 68)
  let right = word(b, 68) == 1
  ({ kind, name, width, label, format, informat, right, }, size)
}

///|
/// A short name may be repeated without width or period by LOC2XPT.
/// A single blank is also used for the unnamed numeric format (e.g. 12.).
/// Retain the full inline descriptor in both situations.
fn extension_format(plain : Format, text : String) -> Format raise Fault {
  if text == "" || text == plain.name {
    plain
  } else {
    Format::parse(text)
  }
}

///|
fn Cursor::extension(
  self : Cursor,
  header : Bytes,
  tag : String,
  fields : Array[Field],
  lengths : Array[Int32],
  ordinal_base : Int32,
  enc : Encoding,
) -> Unit raise Fault {
  let v9 = tag == "LABELV9"
  let count = decimal(
    fixed(header, 48, 32).trim().to_owned(),
    fields.length(),
    "extension count",
  )
  require(count > 0, "extension", "empty extension")
  let seen : Map[Int32, Bool] = Map([])
  for _ in 0..<count {
    let at = self.pos
    let info = self.take(if v9 { 10 } else { 6 })
    let k = word(info, 0) - ordinal_base
    let n = word(info, 2)
    let l = word(info, 4)
    let f = if v9 { word(info, 6) } else { 0 }
    let g = if v9 { word(info, 8) } else { 0 }
    require(
      k >= 0 && k < fields.length() && !seen.contains(k),
      "extension",
      "invalid or duplicate ordinal \{k+1}",
      at~,
    )
    require(
      n >= 1 && n <= 32 && l <= 256 && f <= 64 && g <= 64,
      "extension",
      "invalid extension lengths",
      at~,
    )
    let b = self.take(n + l + f + g)
    let old = fields[k]
    let name = enc.decode(strip_right(b[:n]), offset=at + info.length())
    require(name == old.name, "extension", "name mismatch at \{k+1}", at~)
    require(
      lengths[k] == 0 || lengths[k] == l,
      "extension",
      "inconsistent label length",
      at~,
    )
    let label = enc.decode(b[n:n + l]).trim_end(chars=" ").to_owned()
    let format = if f == 0 {
      old.format
    } else {
      extension_format(old.format, fixed(b, n + l, f))
    }
    let informat = if g == 0 {
      old.informat
    } else {
      extension_format(old.informat, fixed(b, n + l + f, g))
    }
    fields[k] = { ..old, label, format, informat, }
    lengths[k] = 0
    seen[k] = true
  }
  self.align()
}

///|
fn obs_count(b : Bytes, v : Version) -> Int32? raise Fault {
  let s = fixed(b, 48, 32).trim().to_owned()
  if s == "" || s == "000000000000000000000000000000" {
    return None
  }
  require(v == V8, "observation", "unexpected V5 OBS payload")
  Some(decimal(s, 2147483647, "observation count"))
}

///|
pub fn inspect_source(
  source : Source,
  encoding~ : Encoding = Utf8,
  single_dataset~ : Bool = false,
) -> Directory raise Fault {
  require(
    source.size % 80 == 0,
    "record-size",
    "expected a multiple of 80 bytes",
  )
  let c : Cursor = { source, pos: 0, }
  let v = match record_id(c.take(80), 0) {
    "LIBRARY" => V5
    "LIBV8" => V8
    other => reject("version", "unsupported library header \{other}", at=0)
  }
  let v8 = v == V8
  let lib = c.take(80)
  require(
    lib[:24].equal_to_bytes(b"SAS     SAS     SASLIB  "),
    "library",
    "invalid SASLIB identifier",
    at=80,
  )
  ignore(c.take(80))
  let m = c.record(if v8 { "MEMBV8" } else { "MEMBER" })
  let size = decimal(fixed(m, 74, 4), 140, "descriptor width")
  require(
    size == 140 || (!v8 && size == 136),
    "descriptor",
    "unsupported width \{size}",
    at=314,
  )
  ignore(c.record(if v8 { "DSCPTV8" } else { "DSCRPTR" }))
  let ds = c.take(80)
  let info = c.take(80)
  let w = v.name_size()
  require(
    fixed(ds, 0, 8) == "SAS" && fixed(ds, 8 + w, 8) == "SASDATA",
    "dataset",
    "invalid SASDATA identifier",
    at=400,
  )
  let dataset = fixed(ds, 8, w, enc=if v8 { encoding } else { Ascii })
  let label = fixed(info, 32, 40, enc=encoding)
  let dataset_type = fixed(info, 72, 8)
  let h = c.record(if v8 { "NAMSTV8" } else { "NAMESTR" })
  // Some V8 producers right-align the count in the V5 ten-digit slot.
  let count = decimal(fixed(h, 48, 10), 32767, "variable count")
  require(count > 0, "columns", "no variables")
  let raw = c.take(times(count, size))
  let ordinal_base = word(raw, 6)
  require(
    ordinal_base == 1 || (v8 && ordinal_base == 0),
    "ordinal",
    "expected one-based or V8 zero-based numbering",
    at=646,
  )
  let fields = []
  let lengths = []
  let mut width = 0
  for i in 0..<count {
    let p = i * size
    let (field, n) = read_descriptor(
      raw[p:p + size].to_owned(),
      v,
      encoding,
      i,
      ordinal_base,
      640 + p,
    )
    fields.push(field)
    lengths.push(n)
    width = plus(width, field.width)
  }
  let numeric_first_positions = check_positions(raw, size, fields, v8)
  c.align()
  let at = c.pos
  let next = c.take(80)
  let tag = record_id(next, at)
  let extended = if v8 && (tag == "LABELV8" || tag == "LABELV9") {
    tag
  } else {
    ""
  }
  let obs = if extended != "" {
    c.extension(next, tag, fields, lengths, ordinal_base, encoding)
    c.record("OBSV8")
  } else {
    require(
      tag == (if v8 { "OBSV8" } else { "OBS" }),
      "record",
      "unexpected \{tag}",
      at~,
    )
    next
  }
  for i, l in lengths {
    require(l <= 40, "extension", "missing long label \{i+1}")
    if v8 {
      // In the SAS macro layout lengths over 8 promise a full name in
      // LABELV9. Other producers use zero or blank reserved words.
      for j in 0..<2 {
        let p = i * size + 122 + j * 2
        let n = word(raw, p)
        if n > 8 && n <= 32 {
          let field = fields[i]
          let full = if j == 0 {
            field.format.name
          } else {
            field.informat.name
          }
          let off = i * size + (if j == 0 { 56 } else { 72 })
          require(
            extended == "LABELV9" &&
            full.length() == n &&
            full.has_prefix(fixed(raw, off, 8)[:]),
            "extension",
            "inconsistent or missing long format name",
            at=640 + p,
          )
        }
      }
    }
  }
  let layout_ = layout({
    version: v,
    encoding,
    dataset,
    label,
    dataset_type,
    fields,
  })
  let declared = obs_count(obs, v)
  let start = c.pos
  let bounds = row_bounds(source, start, width, declared)
  if declared == None && !single_dataset {
    check_single(source, start)
  }
  let origin : Origin = {
    system: fixed(ds, 24 + w, 8),
    release: fixed(ds, 16 + w, 8),
    created: fixed(ds, 64, 16),
    modified: fixed(info, 0, 16),
    ordinal_base,
    numeric_first_positions,
    descriptor_size: size,
    extended,
  }
  { source, start, layout_, bounds, origin, }
}

///|
pub fn open_table(
  b : Bytes,
  encoding~ : Encoding = Utf8,
  rows? : Int32,
) -> Table raise Fault {
  inspect_source(Source::bytes(b), encoding~).bind(rows?)
}

///|
/// Some V8 files use numeric-first in-memory offsets in NAMESTR but
/// serialize observations in variable order. Accept only a *complete*
/// second layout. Never guess or sort individual fields by position.
fn check_positions(
  raw : Bytes,
  size : Int32,
  fields : Array[Field],
  v8 : Bool,
) -> Bool raise Fault {
  let mut numeric_end = 0
  for field in fields {
    if field.kind == Numeric {
      numeric_end = plus(numeric_end, field.width)
    }
  }
  let mut sequential = true
  let mut grouped = v8
  let mut ordinary = 0
  let mut numeric = 0
  let mut text = numeric_end
  for i, field in fields {
    let offset = i * size + 84
    let actual = dword(raw, offset)
    let group_offset = if field.kind == Numeric { numeric } else { text }
    sequential = sequential && actual == ordinary
    grouped = grouped && actual == group_offset
    require(
      sequential || grouped,
      "position",
      "inconsistent NAMESTR layout at variable \{i+1}",
      at=640 + offset,
    )
    ordinary = plus(ordinary, field.width)
    if field.kind == Numeric {
      numeric = plus(numeric, field.width)
    } else {
      text = plus(text, field.width)
    }
  }
  !sequential
}
