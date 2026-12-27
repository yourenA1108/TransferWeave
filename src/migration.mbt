///|
/// Metadata adjustments stored outside a legacy file. No row values are embedded.
#derive(Eq, ToJson, FromJson, @debug.Debug)
pub(all) struct Change {
  field : String
  attribute : String
  before : String
  after : String
}

///|
#derive(Eq, ToJson, FromJson, @debug.Debug)
pub(all) struct Dictionary {
  revision : Int32
  original : Schema
  legacy : Schema
  rows : Int32
  changes : Array[Change]
}

///|
fn record_change(
  changes : Array[Change],
  field : String,
  attribute : String,
  before : String,
  after : String,
) -> Unit {
  if before != after {
    changes.push({ field, attribute, before, after, })
  }
}

///|
fn legacy_format(f : Format) -> Format {
  if f.name.length() <= 8 {
    f
  } else {
    Format::new("")
  }
}

///|
fn abbreviated(s : String, enc : Encoding, limit : Int32) -> String raise Fault {
  if enc.encode(s).length() <= limit {
    return s
  }
  let b = StringBuilder()
  let mut used = 0
  for c in s {
    let n = enc.encode(c.to_string()).length()
    if n > limit - used {
      break
    }
    b.write_char(c)
    used += n
  }
  b.to_string().trim_end(chars=" ").to_owned()
}

///|
/// Project characters outside the legacy alphabet onto '_'. Prefix
/// digit-leading names and keep suffix space when resolving collisions.
fn alias_stem(name : String, ordinal : Int32) -> String {
  // Keep 0.3.1 assignments for every previously accepted schema.
  if name.length() > 8 && ascii_id(name) {
    return name[:8].to_owned().to_upper()
  }
  let b = StringBuilder()
  let mut useful = false
  if name[0] >= 48 && name[0] <= 57 {
    b.write_char('V')
  }
  for c in name {
    if (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') {
      useful = true
      b.write_char(c)
    } else {
      b.write_char('_')
    }
  }
  if !useful {
    // Avoid an unreadable run of underscores for non-Latin names.
    return "V" + left_pad(ordinal, 7, '0')
  }
  let stem = b.to_string().to_upper()
  if stem.length() > 8 {
    stem[:8].to_owned()
  } else {
    stem
  }
}

///|
/// Reserve all original short names first. This makes a later, already
/// legal variable immune to collisions with an earlier long name.
fn aliases(s : Schema) -> Array[String] raise Fault {
  let used : Map[String, Bool] = Map([])
  let names : Array[String] = []
  for f in s.fields {
    if v5_name(f.name) {
      used[f.name.to_upper()] = true
    }
  }
  let mut seq = 0
  for f in s.fields {
    if v5_name(f.name) {
      names.push(f.name.to_upper())
      continue
    }
    let stem = alias_stem(f.name, names.length() + 1)
    let mut candidate = stem
    while used.contains(candidate) {
      seq += 1
      require(seq <= 9999999, "aliases", "exhausted legacy identifiers")
      let suffix = seq.to_string()
      let keep = if stem.length() + suffix.length() <= 8 {
        stem.length()
      } else {
        8 - suffix.length()
      }
      candidate = stem[:keep].to_owned() + suffix
    }
    used[candidate] = true
    names.push(candidate)
  }
  names
}

///|
pub fn migration_plan(s : Schema, rows : Int32) -> Dictionary raise Fault {
  let source = layout(s)
  ignore(times(rows, source.width))
  require(s.version == V8, "migration", "a V8 source is required")
  require(
    s.fields.length() <= 9999,
    "migration",
    "V5 cannot represent this many variables",
  )
  let changes = []
  let names = aliases(source.meta)
  let original_name = source.meta.dataset
  let dataset = if v5_name(original_name) {
    original_name.to_upper()
  } else {
    alias_stem(original_name, 1)
  }
  record_change(changes, "", "dataset", original_name, dataset)
  let fields = []
  for i, old in source.meta.fields {
    require(
      old.kind != Character || old.width <= 200,
      "migration",
      "\{old.name} exceeds the V5 character limit, project or explicitly recode first",
    )
    let name = names[i]
    let label = abbreviated(old.label, s.encoding, 40)
    let format = legacy_format(old.format)
    let informat = legacy_format(old.informat)
    record_change(changes, old.name, "name", old.name, name)
    record_change(changes, old.name, "label", old.label, label)
    record_change(
      changes,
      old.name,
      "format",
      old.format.statement(),
      format.statement(),
    )
    record_change(
      changes,
      old.name,
      "informat",
      old.informat.statement(),
      informat.statement(),
    )
    fields.push({ ..old, name, label, format, informat, })
  }
  let legacy : Schema = { ..s, version: V5, dataset, fields, }
  let output = layout(legacy)
  require(
    source.offsets == output.offsets && source.width == output.width,
    "layout",
    "downgrade unexpectedly changed field positions",
  )
  { revision: 1, original: source.meta, legacy, rows, changes, }
}

///|
pub fn Dictionary::validate(self : Dictionary) -> Unit raise Fault {
  require(self.revision == 1, "dictionary", "unknown revision")
  let expected = migration_plan(self.original, self.rows)
  require(
    self == expected,
    "dictionary",
    "noncanonical aliases, metadata or change list",
  )
}

///|
pub fn Dictionary::serialize(self : Dictionary) -> String raise Fault {
  self.validate()
  Json(self).stringify()
}

///|
// Core's default depth is compiler-dependent. Bound container nesting before
// parsing, including on the older recursive parser. Leave JSON grammar to core.
fn check_json_depth(s : String) -> Unit raise Fault {
  let mut depth = 0
  let mut quoted = false
  let mut escaped = false
  for c in s {
    if escaped {
      escaped = false
    } else if quoted && c == '\\' {
      escaped = true
    } else if c == '"' {
      quoted = !quoted
    } else if !quoted {
      if c == '[' || c == '{' {
        depth += 1
        require(depth <= 64, "json", "JSON exceeds 64 nested containers")
      } else if c == ']' || c == '}' {
        depth -= 1
        require(depth >= 0, "json", "unexpected closing delimiter")
      }
    }
  }
}

///|
fn parse_json(s : String) -> Json raise Fault {
  check_json_depth(s)
  @json.parse(s[:], reject_duplicate_keys=true, preserve_number_repr=true) catch {
    _ => reject("json", "invalid JSON or duplicate key")
  }
}

///|
pub fn Dictionary::parse(s : String) -> Dictionary raise Fault {
  let input = parse_json(s)
  integer_fields(input)
  let d : Dictionary = @json.from_json(input) catch {
    _ => reject("dictionary", "missing or invalid dictionary fields")
  }
  // Derived decoders may ignore unknown fields. Refuse them on a reversible path.
  require(Json(d) == input, "dictionary", "unexpected or noncanonical fields")
  d.validate()
  d
}

///|
fn Table::check_dictionary(self : Table, d : Dictionary) -> Unit raise Fault {
  d.validate()
  require(self.rows == d.rows, "dictionary", "legacy observation count differs")
  require(
    self.plan().meta == d.legacy,
    "dictionary",
    "legacy schema differs from recorded schema",
  )
}

///|
pub fn Dictionary::bind(
  self : Dictionary,
  source : Source,
  single_dataset~ : Bool = false,
) -> Table raise Fault {
  self.validate()
  let table = inspect_source(
    source,
    encoding=self.legacy.encoding,
    single_dataset~,
  ).bind(rows=self.rows)
  table.check_dictionary(self)
  table
}

///|
/// Read only contiguous blocks of whole rows. Validate every numeric and
/// character cell before transferring a block. Never pass through Double
/// for writing, including non-exact IBM fractions.
fn Table::blocks(
  self : Table,
  first : Int32,
  count : Int32,
  budget : Int32,
  visit : (Int32, Bytes) -> Bool raise Fault,
) -> Unit raise Fault {
  span(first, count, self.rows)
  require(
    budget >= 1 && budget <= 16777216,
    "budget",
    "expected 1..16777216 bytes",
  )
  let batch = if budget < self.width { 1 } else { budget / self.width }
  let mut i = first
  let end = first + count
  while i < end {
    let n = if end - i < batch { end - i } else { batch }
    let b = self.directory.source.read(self.position(i), n * self.width)
    if !visit(i, b) {
      break
    }
    i += n
  }
}

///|
fn Layout::validate_raw(
  self : Layout,
  b : BytesView,
  base : Int32,
) -> Unit raise Fault {
  for i, f in self.meta.fields {
    let p = self.offsets[i]
    ignore(f.decode(b[p:p + f.width], self.meta.encoding, base + p))
  }
}

///|
pub fn Table::verify(self : Table, budget~ : Int32 = 65536) -> Unit raise Fault {
  let l = self.plan()
  self.blocks(0, self.rows, budget, (i, block) => {
    let start = self.position(i)
    for p = 0; p < block.length(); p = p + self.width {
      l.validate_raw(block[p:p + self.width], start + p)
    }
    true
  })
}

///|
fn Table::copy_data(
  self : Table,
  output : Schema,
  sink : (Bytes) -> Unit raise Fault,
  budget : Int32,
) -> Unit raise Fault {
  let w = Writer::new(output, self.rows, sink)
  let l = self.plan()
  self.blocks(0, self.rows, budget, (i, block) => {
    let start = self.position(i)
    for p = 0; p < block.length(); p = p + self.width {
      l.validate_raw(block[p:p + self.width], start + p)
    }
    w.copy_rows(block)
    true
  })
  w.finish()
}

///|
pub fn Table::migrate_to(
  self : Table,
  sink : (Bytes) -> Unit raise Fault,
  budget~ : Int32 = 65536,
) -> Dictionary raise Fault {
  let d = migration_plan(self.schema(), self.rows)
  self.copy_data(d.legacy, sink, budget)
  d
}

///|
pub fn Table::migrate(self : Table) -> (Bytes, Dictionary) raise Fault {
  let b = @buffer.Buffer()
  let dict = self.migrate_to(chunk => b.write_bytesview(chunk[:]))
  (b.to_bytes(), dict)
}

///|
pub fn Table::restore_to(
  self : Table,
  d : Dictionary,
  sink : (Bytes) -> Unit raise Fault,
  budget~ : Int32 = 65536,
) -> Unit raise Fault {
  self.check_dictionary(d)
  self.copy_data(d.original, sink, budget)
}

///|
pub fn Table::restore(self : Table, d : Dictionary) -> Bytes raise Fault {
  let b = @buffer.Buffer()
  self.restore_to(d, chunk => b.write_bytesview(chunk[:]))
  b.to_bytes()
}

///|
/// Upgrade an ordinary V5 file without inventing long names.
pub fn Table::upgrade_to(
  self : Table,
  sink : (Bytes) -> Unit raise Fault,
  budget~ : Int32 = 65536,
) -> Unit raise Fault {
  require(self.plan().meta.version == V5, "upgrade", "expected V5 input")
  self.copy_data({ ..self.schema(), version: V8, }, sink, budget)
}

///|
pub fn Table::upgrade(self : Table) -> Bytes raise Fault {
  let b = @buffer.Buffer()
  self.upgrade_to(chunk => b.write_bytesview(chunk[:]))
  b.to_bytes()
}
