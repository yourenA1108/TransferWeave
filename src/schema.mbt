///|
#derive(Eq, ToJson, FromJson, @debug.Debug)
pub(all) enum Kind {
  Numeric
  Character
}

///|
#derive(Eq, ToJson, FromJson, @debug.Debug)
pub(all) struct Format {
  name : String
  width : Int32
  decimals : Int32
}

///|
pub fn Format::new(
  name : String,
  width~ : Int32 = 0,
  decimals~ : Int32 = 0,
) -> Format {
  { name, width, decimals, }
}

///|
pub fn Format::statement(self : Format) -> String {
  let w = if self.width == 0 { "" } else { self.width.to_string() }
  let d = if self.decimals == 0 { "" } else { self.decimals.to_string() }
  if self.name == "" && w == "" && d == "" {
    ""
  } else {
    "\{self.name}\{w}.\{d}"
  }
}

///|
fn decimal(s : String, limit : Int32, field : String) -> Int32 raise Fault {
  require(s.length() > 0, "decimal", "empty \{field}")
  let mut n = 0
  for c in s {
    let d = c.to_int() - 48
    require(
      d >= 0 && d < 10 && d <= limit && n <= (limit - d) / 10,
      "decimal",
      "invalid \{field} '\{s}'",
    )
    n = n * 10 + d
  }
  n
}

///|
pub fn Format::parse(s : String) -> Format raise Fault {
  if s == "" {
    return Format::new("")
  }
  guard s.split_once(".") is Some((base, trail)) else {
    reject("format", "missing period in \{s}")
  }
  let mut pivot = base.length()
  while pivot > 0 && base[pivot - 1] >= 48 && base[pivot - 1] <= 57 {
    pivot -= 1
  }
  let name = base[:pivot].to_owned()
  let width = if pivot == base.length() {
    0
  } else {
    decimal(base[pivot:].to_owned(), 32767, "format width")
  }
  let decimals = if trail.length() == 0 {
    0
  } else {
    decimal(trail.to_owned(), 32767, "decimals")
  }
  let fmt : Format = { name, width, decimals, }
  fmt.validate(V8)
  fmt
}

///|
fn ascii_id(name : String) -> Bool {
  if name == "" {
    return false
  }
  for i in 0..<name.length() {
    let u = name[i].to_int()
    if !(u == 95 ||
      (u >= 65 && u <= 90) ||
      (u >= 97 && u <= 122) ||
      (i > 0 && u >= 48 && u <= 57)) {
      return false
    }
  }
  true
}

///|
fn Version::name_size(self : Version) -> Int32 {
  if self == V5 {
    8
  } else {
    32
  }
}

///|
fn Format::validate(self : Format, v : Version) -> Unit raise Fault {
  let n = self.name
  require(n.length() <= v.name_size(), "format", "too long: \{n}")
  if n != "" && n != "$" {
    let core = if n.has_prefix("$") { n[1:].to_owned() } else { n }
    require(ascii_id(core), "format", "invalid name \{n}")
    let last = n[n.length() - 1]
    require(
      last < 48 || last > 57,
      "format",
      "ambiguous trailing digit in \{n}",
    )
  }
  require(
    self.width >= 0 &&
    self.width <= 32767 &&
    self.decimals >= 0 &&
    self.decimals <= 32767,
    "format",
    "invalid width or decimal count",
  )
}

///|
#derive(Eq, ToJson, FromJson, @debug.Debug)
pub(all) struct Field {
  name : String
  kind : Kind
  width : Int32
  label : String
  format : Format
  informat : Format
  right : Bool
}

///|
pub fn numeric(
  name : String,
  width~ : Int32 = 8,
  label~ : String = "",
  format~ : Format = Format::new(""),
) -> Field {
  {
    name,
    kind: Numeric,
    width,
    label,
    format,
    informat: Format::new(""),
    right: true,
  }
}

///|
pub fn character(name : String, width : Int32, label~ : String = "") -> Field {
  {
    name,
    kind: Character,
    width,
    label,
    format: Format::new(""),
    informat: Format::new(""),
    right: false,
  }
}

///|
#derive(Eq, ToJson, FromJson, @debug.Debug)
pub(all) struct Schema {
  version : Version
  encoding : Encoding
  dataset : String
  label : String
  dataset_type : String
  fields : Array[Field]
}

///|
pub fn schema(
  dataset : String,
  fields : Array[Field],
  version~ : Version = V8,
  encoding~ : Encoding = Utf8,
  label~ : String = "",
) -> Schema {
  {
    version,
    encoding,
    dataset,
    label,
    dataset_type: "",
    fields: fields.copy(),
  }
}

///|
fn check_label(
  s : String,
  n : Int32,
  enc : Encoding,
  where_ : String,
) -> Unit raise Fault {
  require(
    !s.contains_char('\u0000') && !s.has_suffix(" "),
    "label",
    "NUL or trailing blank at \{where_}",
  )
  require(enc.encode(s).length() <= n, "label", "\{where_} exceeds \{n} bytes")
}

///|
fn v5_name(name : String) -> Bool {
  name.length() <= 8 && ascii_id(name)
}

///|
/// VALIDVARNAME=ANY is byte-limited in the file's encoding. Only ASCII
/// spaces at the right are padding. In particular, " a" and "a" differ.
fn Version::variable(self : Version, name : String) -> String {
  if self == V8 && name.has_suffix(" ") {
    name.trim_end(chars=" ").to_owned()
  } else {
    name
  }
}

///|
fn Field::validate(
  self : Field,
  v : Version,
  enc : Encoding,
) -> Unit raise Fault {
  require(
    match v {
      V5 => v5_name(self.name)
      V8 =>
        self.name != "" &&
        !self.name.contains_char('\u0000') &&
        enc.encode(self.name).length() <= 32
    },
    "name",
    "invalid variable '\{self.name}'",
  )
  match self.kind {
    Numeric => checked_width(self.width)
    Character => {
      let limit = if v == V5 { 200 } else { 32767 }
      require(
        self.width >= 1 && self.width <= limit,
        "width",
        "\{self.name} must have width 1..\{limit}",
      )
    }
  }
  check_label(self.label, if v == V5 { 40 } else { 256 }, enc, self.name)
  self.format.validate(v)
  self.informat.validate(v)
}

///|
priv struct Layout {
  meta : Schema
  offsets : Array[Int32]
  physical : Array[Int32]
  by_name : Map[String, Int32]
  width : Int32
}

///|
/// Member names and ANY column names have different alphabets. A terminal
/// #ddd designates a generation, not an independent member in SAS 9.4.
fn member_name(s : Schema) -> String raise Fault {
  let raw = s.dataset
  if s.version == V5 {
    require(v5_name(raw), "dataset", "invalid V5 dataset '\{raw}'")
    return raw
  }
  let name = raw.trim_end(chars=" ").to_owned()
  let n = name.length()
  require(
    n > 0 &&
    !name.has_prefix(" ") &&
    !name.has_prefix(".") &&
    s.encoding.encode(name).length() <= 32,
    "dataset",
    "invalid V8 dataset '\{raw}'",
  )
  for c in name {
    require(
      !"\u0000/\\*?\"<>|:-".contains_char(c),
      "dataset",
      "forbidden member name character in '\{name}'",
    )
  }
  if n >= 4 && name[n - 4] == 35 {
    let mut generation = true
    for i in (n - 3)..<n {
      if name[i] < 48 || name[i] > 57 {
        generation = false
      }
    }
    require(!generation, "dataset", "reserved generation suffix in '\{name}'")
  }
  name
}

///|
fn layout(s : Schema) -> Layout raise Fault {
  let v = s.version
  let meta = {
    ..s,
    dataset: member_name(s),
    fields: s.fields.map(f => {
      let name = v.variable(f.name)
      if name == f.name {
        f
      } else {
        { ..f, name, }
      }
    }),
  }
  check_label(s.label, 40, s.encoding, "dataset label")
  check_label(s.dataset_type, 8, Ascii, "dataset type")
  let count = s.fields.length()
  require(
    count > 0 && count <= (if v == V5 { 9999 } else { 32767 }),
    "columns",
    "invalid field count \{count}",
  )
  let offsets = []
  let by_name : Map[String, Int32] = Map([])
  let mut width = 0
  for i, f in meta.fields {
    f.validate(v, s.encoding)
    let key = f.name.to_upper()
    require(!by_name.contains(key), "duplicate", "repeated field \{f.name}")
    by_name[key] = i
    offsets.push(width)
    width = plus(width, f.width)
  }
  require(width <= 16777216, "limit", "row exceeds 16 MiB")
  { meta, offsets, by_name, width, physical: offsets, }
}

///|
pub fn Schema::row_width(self : Schema) -> Int32 raise Fault {
  layout(self).width
}

///|
fn Layout::column(self : Layout, name : String) -> Int32 raise Fault {
  let key = self.meta.version.variable(name).to_upper()
  guard self.by_name.get(key) is Some(i) else {
    reject("column", "unknown variable '\{name}'")
  }
  i
}

///|
fn Layout::selection(
  self : Layout,
  names : Array[String],
) -> Array[Int32] raise Fault {
  if names.is_empty() {
    return Array::makei(self.offsets.length(), i => i)
  }
  let seen : Map[Int32, Bool] = Map([])
  names.map(n => {
    let i = self.column(n)
    require(!seen.contains(i), "duplicate", "repeated projection '\{n}'")
    seen[i] = true
    i
  })
}

///|
fn Layout::project(self : Layout, names : Array[String]) -> Schema raise Fault {
  { ..self.meta, fields: self.selection(names).map(i => self.meta.fields[i]), }
}

///|
pub fn Schema::select(
  self : Schema,
  names : Array[String],
) -> Schema raise Fault {
  layout(self).project(names)
}

///|
fn strip_right(b : BytesView) -> BytesView {
  let mut n = b.length()
  while n > 0 && b[n - 1] == b' ' {
    n -= 1
  }
  b[:n]
}

///|
fn Field::decode(
  self : Field,
  b : BytesView,
  enc : Encoding,
  pos : Int32,
) -> Value raise Fault {
  match self.kind {
    Numeric => decode_number(b, offset=pos)
    Character => Text(enc.decode(strip_right(b), offset=pos))
  }
}

///|
fn Field::write(
  self : Field,
  out : @buffer.Buffer,
  v : Value,
  enc : Encoding,
  truncate : Bool,
) -> Unit raise Fault {
  match (self.kind, v) {
    (Character, Text(s)) => {
      let raw = enc.encode(s)
      require(
        raw.length() <= self.width,
        "width",
        "value does not fit \{self.name}",
      )
      out.write_bytesview(raw[:])
      blanks(out, self.width - raw.length())
    }
    (Numeric, _) =>
      out.write_bytesview(encode_number(v, width=self.width, truncate~)[:])
    _ => reject("type", "string required for \{self.name}")
  }
}

///|
fn blanks(out : @buffer.Buffer, n : Int32) -> Unit {
  for _ in 0..<n {
    out.write_byte(b' ')
  }
}

///|
fn Layout::pack(
  self : Layout,
  values : Array[Value],
  truncate : Bool,
) -> Bytes raise Fault {
  require(
    values.length() == self.offsets.length(),
    "arity",
    "expected \{self.offsets.length()} values",
  )
  let out = @buffer.Buffer(capacity=self.width)
  for i, f in self.meta.fields {
    f.write(out, values[i], self.meta.encoding, truncate)
  }
  out.to_bytes()
}

///|
pub fn Schema::pack(
  self : Schema,
  values : Array[Value],
  truncate~ : Bool = false,
) -> Bytes raise Fault {
  layout(self).pack(values, truncate)
}

///|
pub fn Schema::unpack(self : Schema, raw : Bytes) -> Array[Value] raise Fault {
  let l = layout(self)
  require(raw.length() == l.width, "row", "incorrect row length")
  Array::makei(l.offsets.length(), i => {
    let f = self.fields[i]
    let start = l.offsets[i]
    f.decode(raw[start:start + f.width], self.encoding, start)
  })
}
