///|
/// Strict JSON command reader shared by the Node host and library clients.
/// Every option is consumed exactly once; unknown names are errors.
priv struct Params {
  fields : Map[String, Json]
  path : String
}

///|
fn Params::read(data : Json, path : String) -> Params raise Fault {
  guard data is Object(values) else {
    reject("options", "expected JSON object at \{path}")
  }
  { fields: values.copy(), path, }
}

///|
fn Params::take(self : Params, k : String) -> Json? {
  let v = self.fields.get(k)
  self.fields.remove(k)
  v
}

///|
fn Params::required(self : Params, k : String) -> Json raise Fault {
  guard self.take(k) is Some(v) else {
    reject("options", "missing \{self.path}.\{k}")
  }
  v
}

///|
fn Params::done(self : Params) -> Unit raise Fault {
  for k, _ in self.fields {
    reject("options", "unknown option \{self.path}.\{k}")
  }
}

///|
fn as_string(v : Json, k : String) -> String raise Fault {
  guard v is String(s) else { reject("options", "expected string at \{k}") }
  s
}

///|
fn as_array(v : Json, k : String) -> Array[Json] raise Fault {
  guard v is Array(xs) else { reject("options", "expected array at \{k}") }
  xs
}

///|
fn as_double(v : Json, k : String) -> Double raise Fault {
  guard v is Number(n, ..) else { reject("options", "expected number at \{k}") }
  require(!n.is_nan() && !n.is_inf(), "options", "nonfinite number at \{k}")
  n
}

///|
fn as_size(v : Json, k : String) -> Int32 raise Fault {
  if v is Number(_, repr=Some(s)) {
    return decimal(s, 2147483647, k)
  }
  let n = as_double(v, k)
  require(
    n >= 0.0 && n <= 2147483647.0 && n.to_int().to_double() == n,
    "options",
    "expected nonnegative integer at \{k}",
  )
  n.to_int()
}

///|
fn Params::optional_text(self : Params, k : String) -> String? raise Fault {
  match self.take(k) {
    None => None
    Some(v) => Some(as_string(v, k))
  }
}

///|
fn Params::text(
  self : Params,
  k : String,
  default_ : String,
) -> String raise Fault {
  self.optional_text(k).unwrap_or(default_)
}

///|
fn Params::optional_int(self : Params, k : String) -> Int32? raise Fault {
  match self.take(k) {
    None => None
    Some(v) => Some(as_size(v, k))
  }
}

///|
fn Params::size(
  self : Params,
  k : String,
  default_ : Int32,
) -> Int32 raise Fault {
  self.optional_int(k).unwrap_or(default_)
}

///|
fn Params::number(
  self : Params,
  k : String,
  default_ : Double,
) -> Double raise Fault {
  match self.take(k) {
    None => default_
    Some(v) => as_double(v, k)
  }
}

///|
fn Params::flag(self : Params, k : String) -> Bool raise Fault {
  match self.take(k) {
    None => false
    Some(v) => {
      guard v is True || v is False else {
        reject("options", "expected boolean at \{k}")
      }
      v is True
    }
  }
}

///|
fn Params::list(self : Params, k : String) -> Array[Json] raise Fault {
  match self.take(k) {
    None => []
    Some(v) => as_array(v, k)
  }
}

///|
fn Params::names(self : Params, k : String) -> Array[String] raise Fault {
  self.list(k).map(v => as_string(v, k))
}

///|
fn parse_encoding(s : String) -> Encoding raise Fault {
  match s.to_lower() {
    "utf8" | "utf-8" => Utf8
    "ascii" => Ascii
    "latin1" | "latin-1" => Latin1
    "windows1252" | "windows-1252" | "cp1252" => Windows1252
    _ => reject("encoding", "unknown encoding '\{s}'")
  }
}

///|
fn Params::charset(self : Params, k : String) -> Encoding? raise Fault {
  match self.optional_text(k) {
    None => None
    Some(s) => Some(parse_encoding(s))
  }
}

///|
fn Params::format(self : Params, k : String) -> Format? raise Fault {
  match self.optional_text(k) {
    None => None
    Some(s) => Some(Format::parse(s))
  }
}

///|
fn read_literal(v : Json) -> Value raise Fault {
  if v is String(s) {
    return Text(s)
  }
  if v is Number(_) {
    return Number(literal_number(v))
  }
  if v == Json::null() {
    return Missing('.')
  }
  let p = Params::read(v, "missing literal")
  let code = as_string(p.required("missing"), "missing")
  p.done()
  require(
    code.length() == 1 && valid_code(code[0].to_int()),
    "missing",
    "use ., _ or an uppercase letter",
  )
  Missing(code.get_char(0).unwrap())
}

///|
fn read_relation(name : String) -> Relation raise Fault {
  match name {
    "eq" => Equal
    "ne" => NotEqual
    "gt" => Greater
    "ge" => AtLeast
    "lt" => Less
    "le" => AtMost
    _ => reject("filter", "unknown comparison '\{name}'")
  }
}

///|
fn read_predicate(v : Json, level : Int32) -> Predicate raise Fault {
  require(level <= 48, "filter", "too deeply nested")
  let items = as_array(v, "filter")
  require(items.length() > 0, "filter", "empty expression")
  let name = as_string(items[0], "operator")
  match name {
    "and" | "or" => {
      let children = []
      for i in 1..<items.length() {
        children.push(read_predicate(items[i], level + 1))
      }
      if name == "and" {
        All(children)
      } else {
        Any(children)
      }
    }
    "not" => {
      require(items.length() == 2, "filter", "not expects a condition")
      Negate(read_predicate(items[1], level + 1))
    }
    "missing" => {
      require(items.length() == 2, "filter", "missing expects one field")
      IsMissing(as_string(items[1], "column"))
    }
    "between" => {
      require(
        items.length() == 4,
        "filter",
        "between expects a column and two bounds",
      )
      Between(
        as_string(items[1], "column"),
        read_literal(items[2]),
        read_literal(items[3]),
      )
    }
    "fields" => {
      require(
        items.length() == 4,
        "filter",
        "fields expects column, comparison and column",
      )
      CompareFields(
        as_string(items[1], "column"),
        read_relation(as_string(items[2], "relation")),
        as_string(items[3], "column"),
      )
    }
    _ => {
      require(
        items.length() == 3,
        "filter",
        "\{name} expects a column and an operand",
      )
      let column = as_string(items[1], "column")
      let operand = items[2]
      match name {
        "in" =>
          OneOf(column, as_array(operand, "values").map(v => read_literal(v)))
        "prefix" => StartsWith(column, as_string(operand, "prefix"))
        "contains" => Contains(column, as_string(operand, "contains"))
        _ => Check(column, read_relation(name), read_literal(operand))
      }
    }
  }
}

///|
fn Params::query(self : Params) -> Query raise Fault {
  let filter = match self.take("where") {
    None => Always
    Some(v) => read_predicate(v, 0)
  }
  {
    columns: self.names("columns"),
    filter,
    first: self.size("first", 0),
    length: self.optional_int("length"),
    skip: self.size("skip", 0),
    limit: self.optional_int("limit"),
    budget: self.size("budget", 65536),
  }
}

///|
pub fn parse_query(s : String) -> Query raise Fault {
  let p = Params::read(parse_json(s), "query")
  let q = p.query()
  p.done()
  q
}

///|
fn Params::comparison(self : Params) -> Comparison raise Fault {
  {
    keys: self.names("keys"),
    absolute: self.number("absolute", 0.0),
    relative: self.number("relative", 0.0),
    samples: self.size("samples", 20),
    max_rows: self.size("max_rows", 1000000),
    max_key_bytes: self.size("max_key_bytes", 67108864),
  }
}

///|
fn Params::append_options(self : Params) -> AppendOptions raise Fault {
  let alignment = match self.text("alignment", "match") {
    "match" => MatchNames
    "union" => Union
    "intersection" => Intersection
    s => reject("alignment", "invalid mode \{s}")
  }
  let metadata = match self.text("metadata", "strict") {
    "strict" => Strict
    "fill" => FillEmpty
    "first" => PreferFirst
    s => reject("metadata", "invalid policy \{s}")
  }
  {
    alignment,
    metadata,
    dataset: self.optional_text("dataset"),
    source_column: self.optional_text("source_column"),
  }
}

///|
fn Params::join_options(self : Params) -> JoinOptions raise Fault {
  let mode = match self.text("mode", "both") {
    "both" => RequireBoth
    "inner" => Inner
    "left" => Left
    "full" => Full
    s => reject("join", "invalid mode \{s}")
  }
  {
    mode,
    keys: self.names("keys"),
    right_prefix: self.text("right_prefix", ""),
    dataset: self.optional_text("dataset"),
    indicator: self.optional_text("indicator"),
    max_rows: self.size("max_rows", 1000000),
    max_key_bytes: self.size("max_key_bytes", 67108864),
  }
}

///|
fn read_edit(v : Json) -> ColumnEdit raise Fault {
  if v is String(s) {
    return column_edit(s)
  }
  let p = Params::read(v, "edits")
  let source = as_string(p.required("source"), "source")
  let spec : ColumnEdit = {
    source,
    name: p.optional_text("name"),
    label: p.optional_text("label"),
    width: p.optional_int("width"),
    format: p.format("format"),
    informat: p.format("informat"),
  }
  p.done()
  spec
}

///|
fn Params::recode_options(self : Params) -> RecodeOptions raise Fault {
  let sizing = match self.text("sizing", "grow") {
    "grow" => Grow
    "preserve" => Preserve
    "compact" => Compact
    s => reject("recode", "invalid sizing \{s}")
  }
  {
    sizing,
    encoding: self.charset("target_encoding"),
    columns: self.list("edits").map(v => read_edit(v)),
    dataset: self.optional_text("dataset"),
    label: self.optional_text("label"),
  }
}
