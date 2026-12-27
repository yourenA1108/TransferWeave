///|
/// Columns are resolved by the header, never guessed from sampled rows.
#derive(Eq, @debug.Debug)
pub(all) struct ImportOptions {
  csv : CsvOptions
  blank_missing : Bool
  trim_end : Bool
}

///|
pub fn import_options(
  csv~ : CsvOptions = csv_options(),
  blank_missing~ : Bool = false,
  trim_end~ : Bool = false,
) -> ImportOptions {
  { csv, blank_missing, trim_end, }
}

///|
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct ImportReport {
  rows : Int32
  bytes : Int32
  width : Int32
  input_columns : Array[String]
  blank_numbers : Int32
  trimmed_strings : Int32
}

///|
priv struct Importer {
  layout_ : Layout
  options : ImportOptions
  mut names : Array[String]
  mut mapping : Array[Int32]
  mut blanks : Int32
  mut trimmed : Int32
}

///|
fn Importer::new(l : Layout, options : ImportOptions) -> Importer {
  { layout_: l, options, names: [], mapping: [], blanks: 0, trimmed: 0, }
}

///|
fn Importer::header(self : Importer, r : CsvRecord) -> Unit raise Fault {
  let l = self.layout_
  require(
    r.fields.length() == l.offsets.length(),
    "csv-header",
    "column count differs from dictionary",
    at=r.offset,
  )
  let indices = l.selection(r.fields)
  let map = Array::make(indices.length(), 0)
  for column, target in indices {
    map[target] = column
  }
  self.names = r.fields.copy()
  self.mapping = map
}

///|
fn Importer::value(self : Importer, f : Field, s : String) -> Value raise Fault {
  match f.kind {
    Numeric => {
      if s.trim().is_empty() {
        self.blanks += 1
      }
      parse_numeric(s, blank_missing=self.options.blank_missing)
    }
    Character =>
      if s.has_suffix(" ") {
        require(
          self.options.trim_end,
          "trailing",
          "trailing spaces require explicit normalization",
        )
        self.trimmed += 1
        Text(s.trim_end(chars=" ").to_owned())
      } else {
        Text(s)
      }
  }
}

///|
fn Importer::row(self : Importer, r : CsvRecord) -> Bytes raise Fault {
  let l = self.layout_
  require(
    r.fields.length() == self.mapping.length(),
    "csv-row",
    "record \{r.index} has \{r.fields.length()} columns, expected \{self.mapping.length()}",
    at=r.offset,
  )
  let b = @buffer.Buffer(capacity=l.width)
  for j, i in self.mapping {
    let field = l.meta.fields[j]
    try {
      let v = self.value(field, r.fields[i])
      field.write(b, v, l.meta.encoding, false)
    } catch {
      Invalid(code, _, detail) =>
        reject(
          code,
          "CSV record \{r.index}, field \{field.name}: \{detail}",
          at=r.offset,
        )
    }
  }
  b.to_bytes()
}

///|
fn Importer::pass(
  self : Importer,
  source : Source,
  visit : (Bytes) -> Unit raise Fault,
) -> ImportReport raise Fault {
  let n = read_csv(
    source,
    r => if r.index == 0 { self.header(r) } else { visit(self.row(r)) },
    options=self.options.csv,
  )
  require(n > 0, "csv-header", "missing header")
  let rows = n - 1
  let width = self.layout_.width
  ignore(times(rows, width))
  {
    rows,
    width,
    bytes: source.size,
    input_columns: self.names,
    blank_numbers: self.blanks,
    trimmed_strings: self.trimmed,
  }
}

///|
pub struct ImportPlan {
  priv source : Source
  priv target : Layout
  priv options : ImportOptions
  priv report_ : ImportReport
  priv observations : Fingerprint
}

///|
pub fn ImportPlan::report(self : ImportPlan) -> ImportReport {
  { ..self.report_, input_columns: self.report_.input_columns.copy(), }
}

///|
pub fn ImportPlan::schema(self : ImportPlan) -> Schema {
  self.target.snapshot()
}

///|
/// Two passes keep memory proportional to a record, not the number of rows.
/// The first pass validates the last cell before any output is requested.
pub fn plan_import(
  source : Source,
  s : Schema,
  options~ : ImportOptions = import_options(),
) -> ImportPlan raise Fault {
  let target = layout(s)
  let importer = Importer::new(target, options)
  let check = StreamCheck::new()
  let report_ = importer.pass(source, b => check.update(b))
  let observations = check.finish()
  { source, target, options, report_, observations, }
}

///|
pub fn ImportPlan::write_to(
  self : ImportPlan,
  sink : (Bytes) -> Unit raise Fault,
) -> Unit raise Fault {
  let w = Writer::new(self.target.meta, self.report_.rows, sink)
  let check = StreamCheck::new()
  let report = Importer::new(self.target, self.options).pass(self.source, b => {
    check.update(b)
    w.copy_rows(b)
  })
  require(
    report == self.report_ && check.finish() == self.observations,
    "source-changed",
    "CSV changed between passes; discard staged bytes",
  )
  w.finish()
}

///|
pub fn import_csv(
  source : Source,
  s : Schema,
  options~ : ImportOptions = import_options(),
) -> Bytes raise Fault {
  let b = @buffer.Buffer()
  plan_import(source, s, options~).write_to(chunk => b.write_bytesview(chunk[:]))
  b.to_bytes()
}

///|
/// A compact dictionary is also accepted for handwritten CSV jobs.
/// Extra keys are rejected to prevent silently losing metadata.
fn field_from_request(v : Json) -> Field raise Fault {
  let p = Params::read(v, "field")
  let name = as_string(p.required("name"), "name")
  let kind = as_string(p.required("kind"), "kind")
  let label = p.text("label", "")
  let width = p.size("width", if kind == "numeric" { 8 } else { 0 })
  let base = match kind {
    "numeric" => numeric(name, width~, label~)
    "character" => character(name, width, label~)
    _ => reject("schema", "unknown kind for \{name}")
  }
  let format = p.format("format").unwrap_or(base.format)
  let informat = p.format("informat").unwrap_or(base.informat)
  let right = match p.take("right") {
    None => base.right
    Some(True) => true
    Some(False) => false
    _ => reject("schema", "invalid 'right' flag")
  }
  p.done()
  { ..base, format, informat, right, }
}

///|
fn schema_request(v : Json) -> Schema raise Fault {
  let p = Params::read(v, "schema")
  let dataset = as_string(p.required("dataset"), "dataset")
  let version : Version = match p.text("version", "V8") {
    "V5" => V5
    "V8" => V8
    _ => reject("schema", "expected V5 or V8")
  }
  let label = p.text("label", "")
  let dataset_type = p.text("dataset_type", "")
  let encoding = p.charset("encoding").unwrap_or(Utf8)
  let fields = p.list("columns").map(v => field_from_request(v))
  p.done()
  { dataset, version, label, dataset_type, encoding, fields, }
}

///|
pub fn parse_schema(s : String) -> Schema raise Fault {
  let data = parse_json(s)
  integer_fields(data)
  let meta : Schema = @json.from_json(data) catch {
    _ => return layout(schema_request(data)).snapshot()
  }
  require(Json(meta) == data, "schema", "invalid schema fields")
  layout(meta).snapshot()
}

///|
fn import_job(
  p : Params,
  source : Source,
  preview : Bool,
  sink : (Bytes) -> Unit raise Fault,
) -> Json raise Fault {
  let meta = parse_schema(p.required("schema").stringify())
  let sep = p.text("delimiter", ",")
  require(sep.length() == 1, "csv", "delimiter must be a single character")
  guard sep.get_char(0) is Some(delimiter) else {
    reject("csv", "invalid delimiter")
  }
  let csv = csv_options(
    encoding=p.charset("encoding").unwrap_or(Utf8),
    delimiter~,
    block=p.size("block", 65536),
    max_record=p.size("max_record", 16777216),
    max_fields=p.size("max_fields", 32767),
  )
  let options = import_options(
    csv~,
    blank_missing=p.flag("blank_missing"),
    trim_end=p.flag("trim_end"),
  )
  p.done()
  let plan = plan_import(source, meta, options~)
  if !preview {
    plan.write_to(sink)
  }
  { "report": Json(plan.report()), "schema": Json(plan.schema()) }
}
