///|
/// Match requires the same set of variable names, in any order.
/// Union fills absent columns, Intersection keeps only common columns.
#derive(Eq, ToJson, @debug.Debug)
pub(all) enum Alignment {
  MatchNames
  Union
  Intersection
}

///|
#derive(Eq, ToJson, @debug.Debug)
pub(all) enum MetadataPolicy {
  Strict
  FillEmpty
  PreferFirst
}

///|
#derive(@debug.Debug)
pub(all) struct AppendOptions {
  alignment : Alignment
  metadata : MetadataPolicy
  dataset : String?
  source_column : String?
}

///|
pub fn append_options(
  alignment~ : Alignment = MatchNames,
  metadata~ : MetadataPolicy = Strict,
  dataset? : String,
  source_column? : String,
) -> AppendOptions {
  { alignment, metadata, dataset, source_column, }
}

///|
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct Adjustment {
  input : Int32
  field : String
  attribute : String
  observed : String
  selected : String
}

///|
pub struct AppendPlan {
  priv inputs : Array[Table]
  priv target : Layout
  priv indices : Array[Array[Int32]]
  priv edits : Array[Adjustment]
  priv source_column : String?
  rows : Int32
}

///|
pub fn AppendPlan::schema(self : AppendPlan) -> Schema {
  self.target.snapshot()
}

///|
pub fn AppendPlan::changes(self : AppendPlan) -> Array[Adjustment] {
  self.edits.copy()
}

///|
fn select_attribute(
  policy : MetadataPolicy,
  first : String,
  next : String,
  field : String,
  key : String,
  index : Int32,
) -> String raise Fault {
  if first == next {
    return first
  }
  match policy {
    PreferFirst => return first
    FillEmpty => {
      if first == "" {
        return next
      }
      if next == "" {
        return first
      }
    }
    Strict => ()
  }
  reject(
    "metadata",
    "input \{index}, \{field} \{key} differs: '\{first}' vs '\{next}'",
  )
}

///|
fn merge_field(
  a : Field,
  b : Field,
  policy : MetadataPolicy,
  index : Int32,
) -> Field raise Fault {
  let name = a.name
  require(
    a.kind == b.kind,
    "type",
    "input \{index}, conflicting kind for \{name}",
  )
  let label = select_attribute(policy, a.label, b.label, name, "label", index)
  let f = select_attribute(
    policy,
    a.format.statement(),
    b.format.statement(),
    name,
    "format",
    index,
  )
  let g = select_attribute(
    policy,
    a.informat.statement(),
    b.informat.statement(),
    name,
    "informat",
    index,
  )
  require(
    policy == PreferFirst || a.right == b.right,
    "metadata",
    "input \{index}, alignment differs for \{name}",
  )
  let width = if a.width >= b.width { a.width } else { b.width }
  { ..a, label, width, format: Format::parse(f), informat: Format::parse(g), }
}

///|
fn field_order(
  inputs : Array[Table],
  options : AppendOptions,
) -> Array[String] raise Fault {
  let names : Array[String] = []
  let occurrences : Map[String, Int32] = Map([])
  let first = inputs[0].plan()
  for i, t in inputs {
    let l = t.plan()
    require(
      l.meta.encoding == first.meta.encoding,
      "encoding",
      "input \{i} needs explicit transcoding",
    )
    for f in l.meta.fields {
      let key = f.name.to_upper()
      let seen = occurrences.get_or_default(key, 0)
      if seen == 0 {
        require(names.length() < 32767, "columns", "too many unique columns")
        names.push(key)
      }
      occurrences[key] = seen + 1
    }
  }
  let output = []
  for name in names {
    let common = occurrences[name] == inputs.length()
    match options.alignment {
      MatchNames if !common =>
        reject("alignment", "not every input defines \{name}")
      Intersection if !common => continue
      _ => output.push(name)
    }
  }
  require(!output.is_empty(), "alignment", "no common fields")
  output
}

///|
fn adjustments_for(
  index : Int32,
  input : Layout,
  output : Layout,
  edits : Array[Adjustment],
  source_column : String?,
) -> Array[Int32] {
  let ids = []
  for field in output.meta.fields {
    if source_column == Some(field.name) {
      continue
    }
    let key = field.name.to_upper()
    match input.by_name.get(key) {
      None => {
        ids.push(-1)
        let selected = if field.kind == Numeric { "." } else { "" }
        edits.push({
          input: index,
          field: field.name,
          attribute: "missing column",
          observed: "absent",
          selected,
        })
      }
      Some(i) => {
        let src = input.meta.fields[i]
        let pairs = [
          ("name", src.name, field.name),
          ("position", i.to_string(), ids.length().to_string()),
          ("label", src.label, field.label),
          ("format", src.format.statement(), field.format.statement()),
          ("informat", src.informat.statement(), field.informat.statement()),
          ("width", src.width.to_string(), field.width.to_string()),
          ("right", src.right.to_string(), field.right.to_string()),
        ]
        for pair in pairs {
          let (attribute, observed, selected) = pair
          if observed != selected {
            edits.push({
              input: index,
              field: field.name,
              attribute,
              observed,
              selected,
            })
          }
        }
        ids.push(i)
      }
    }
  }
  for f in input.meta.fields {
    if !output.by_name.contains(f.name.to_upper()) {
      edits.push({
        input: index,
        field: f.name,
        attribute: "excluded",
        observed: "present",
        selected: "absent",
      })
    }
  }
  ids
}

///|
/// Freeze the entire layout before the first byte reaches the sink.
/// The output follows the first appearance of each column, always V8.
pub fn plan_append(
  tables : Array[Table],
  options~ : AppendOptions = append_options(),
) -> AppendPlan raise Fault {
  require(
    !tables.is_empty() && tables.length() <= 1024,
    "inputs",
    "append takes 1..1024 inputs",
  )
  let inputs = tables.copy()
  let names = field_order(inputs, options)
  require(
    names.length() <= 1000000 / inputs.length(),
    "limit",
    "append map exceeds one million entries",
  )
  let fields : Array[Field] = []
  let mut rows = 0
  for t in inputs {
    rows = plus(rows, t.rows)
  }
  for key in names {
    let mut merged : Field? = None
    for k, t in inputs {
      let l = t.plan()
      if l.by_name.get(key) is Some(i) {
        let next = l.meta.fields[i]
        merged = Some(
          match merged {
            None => next
            Some(prev) => merge_field(prev, next, options.metadata, k)
          },
        )
      }
    }
    fields.push(merged.unwrap())
  }
  // Use the same name for schema insertion, collision checks and row
  // mapping. A trailing blank must not turn the index into two fields.
  let source_column = options.source_column.map(n => Version::V8.variable(n))
  if source_column is Some(name) {
    for t in inputs {
      require(
        !t.plan().by_name.contains(name.to_upper()),
        "duplicate",
        "source column \{name} collides with input",
      )
    }
    fields.push(numeric(name, label="One-based input index"))
  }
  let meta = inputs[0].schema()
  let dataset = options.dataset.unwrap_or(meta.dataset)
  let target = layout({ ..meta, version: V8, dataset, fields, })
  ignore(times(rows, target.width))
  let indices = []
  let edits = []
  for i, t in inputs {
    indices.push(adjustments_for(i, t.plan(), target, edits, source_column))
  }
  { inputs, target, indices, edits, rows, source_column, }
}

///|
/// Widen an IBM fraction with low zero bytes, never by decoding to IEEE.
/// Character fields use spaces. Both preserve the source value.
fn copy_widened(out : @buffer.Buffer, field : Field, cell : BytesView) -> Unit {
  out.write_bytesview(cell)
  let extra = field.width - cell.length()
  if extra > 0 {
    match field.kind {
      Numeric => out.write_bytesview(Bytes::make(extra, b'\x00')[:])
      Character => blanks(out, extra)
    }
  }
}

///|
fn put_missing(out : @buffer.Buffer, field : Field) -> Unit {
  match field.kind {
    Numeric => {
      out.write_byte(b'.')
      out.write_bytesview(Bytes::make(field.width - 1, b'\x00')[:])
    }
    Character => blanks(out, field.width)
  }
}

///|
fn AppendPlan::map_row(
  self : AppendPlan,
  k : Int32,
  row : Observation,
) -> Bytes raise Fault {
  let out = @buffer.Buffer(capacity=self.target.width)
  for j, i in self.indices[k] {
    let field = self.target.meta.fields[j]
    if i < 0 {
      put_missing(out, field)
    } else {
      ignore(row.get(i))
      copy_widened(out, field, row.cell(i))
    }
  }
  if self.source_column is Some(_) {
    out.write_bytesview(encode_number(Number((k + 1).to_double()))[:])
  }
  out.to_bytes()
}

///|
pub fn AppendPlan::write_to(
  self : AppendPlan,
  sink : (Bytes) -> Unit raise Fault,
  budget~ : Int32 = 65536,
) -> Unit raise Fault {
  let w = Writer::new(self.target.meta, self.rows, sink)
  for k, t in self.inputs {
    let plan_ = t.plan()
    t.blocks(0, t.rows, budget, (i, b) => {
      let p = t.position(i)
      for j = 0; j < b.length(); j = j + t.width {
        w.copy_rows(
          self.map_row(k, { plan_, raw: b[j:j + t.width], pos: p + j, }),
        )
      }
      true
    })
  }
  w.finish()
}

///|
pub fn append(
  tables : Array[Table],
  options~ : AppendOptions = append_options(),
) -> Bytes raise Fault {
  let plan = plan_append(tables, options~)
  let out = @buffer.Buffer()
  plan.write_to(b => out.write_bytesview(b[:]))
  out.to_bytes()
}
