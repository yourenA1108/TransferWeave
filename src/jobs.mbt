///|
priv struct InputSpec {
  encoding : Encoding
  rows : Int32?
  single : Bool
}

///|
fn Params::input(
  self : Params,
  default_encoding : Encoding,
) -> InputSpec raise Fault {
  {
    encoding: self.charset("encoding").unwrap_or(default_encoding),
    rows: self.optional_int("rows"),
    single: self.flag("single_dataset"),
  }
}

///|
fn InputSpec::open(self : InputSpec, s : Source) -> Directory raise Fault {
  inspect_source(s, encoding=self.encoding, single_dataset=self.single)
}

///|
fn InputSpec::table(self : InputSpec, s : Source) -> Table raise Fault {
  let rows = self.rows
  self.open(s).bind(rows?)
}

///|
fn read_inputs(p : Params, sources : Array[Source]) -> Array[Table] raise Fault {
  let enc = p.charset("encoding").unwrap_or(Utf8)
  let specs = p.list("inputs")
  require(
    specs.is_empty() || specs.length() == sources.length(),
    "inputs",
    "one input option object per source required",
  )
  let tables = []
  for i, source in sources {
    let options = if specs.is_empty() { Json::empty_object() } else { specs[i] }
    let input = Params::read(options, "inputs[\{i}]")
    let spec = input.input(enc)
    input.done()
    tables.push(spec.table(source))
  }
  tables
}

///|
fn multiple_job(
  op : String,
  p : Params,
  sources : Array[Source],
  sink : (Bytes) -> Unit raise Fault,
) -> Json raise Fault {
  require(
    sources.length() == 2 ||
    (op == "append" && sources.length() > 0 && sources.length() <= 1024),
    "inputs",
    "wrong input count for \{op}",
  )
  let tables = read_inputs(p, sources)
  match op {
    "compare" => {
      let options = p.comparison()
      let detail = p.flag("wire_detail")
      p.done()
      if detail {
        let (d, locations) = compare_with_offsets(
          tables[0],
          tables[1],
          options~,
        )
        return {
          "identical": Json(d.identical()),
          "report": Json(d),
          "locations": Json::array(
            locations.map(point => {
              match point {
                Some(hit) => Json(hit)
                None => Json::null()
              }
            }),
          ),
        }
      }
      let d = compare(tables[0], tables[1], options~)
      { "identical": Json(d.identical()), "report": Json(d) }
    }
    "join" => {
      let options = p.join_options()
      p.done()
      let plan = plan_join(tables[0], tables[1], options)
      plan.write_to(sink)
      { "counts": Json(plan.counts), "schema": Json(plan.schema()) }
    }
    "append" => {
      let options = p.append_options()
      p.done()
      let plan = plan_append(tables, options~)
      plan.write_to(sink)
      {
        "rows": Json(plan.rows),
        "schema": Json(plan.schema()),
        "adjustments": Json(plan.changes()),
      }
    }
    _ => reject("operation", "invalid multi-file operation")
  }
}

///|
fn query_job(
  op : String,
  p : Params,
  t : Table,
  sink : (Bytes) -> Unit raise Fault,
) -> Json raise Fault {
  let q = p.query()
  let selected = t.schema().select(q.columns)
  match op {
    "count" => {
      p.done()
      { "rows": Json(t.count(q)) }
    }
    "csv" => {
      let labels = p.flag("labels")
      let exact = p.flag("exact")
      let sep = match p.text("delimiter", ",") {
        "," => ','
        ";" => ';'
        "\t" => '\t'
        _ => reject("delimiter", "unsupported CSV delimiter")
      }
      p.done()
      if exact {
        require(!labels, "csv", "exact mode requires variable names")
        let schema = t.exact_csv_to(
          q,
          s => sink(@utf8.encode(s)),
          delimiter=sep,
        )
        return { "schema": Json(schema), "lossless": true }
      }
      let result = t.csv_to(
        q,
        s => sink(@utf8.encode(s)),
        delimiter=sep,
        labels~,
      )
      { "scan": Json(result) }
    }
    "select" => {
      p.done()
      let stats = t.project_to(q, sink)
      { "scan": Json(stats), "schema": Json(selected) }
    }
    "view" => {
      let cap = p.size("maximum", 1000)
      let detail = p.flag("wire_detail")
      require(cap <= 10000, "limit", "at most 10000 view rows")
      p.done()
      let data = []
      let mut remaining = 16777216
      let plan = t.prepare(q)
      let stats = plan.walk((i, row) => {
        require(
          data.length() < cap,
          "limit",
          "set limit or use csv for large outputs",
        )
        let values = plan.ids.map(id => row.get(id))
        let item : Json = if detail {
          let rounded : Map[String, String] = Map([])
          for j, id in plan.ids {
            if rounded_hex(values[j], row.cell(id)) is Some(hex) {
              rounded[selected.fields[j].name] = hex
            }
          }
          {
            "index": Json(i),
            "values": Json(values),
            "rounded_hex": Json(rounded),
          }
        } else {
          { "index": Json(i), "values": Json(values) }
        }
        let size = item.stringify().length()
        require(size <= remaining, "limit", "view exceeds 16 Mi UTF-16 units")
        remaining -= size
        data.push(item)
        true
      })
      {
        "scan": Json(stats),
        "schema": Json(selected),
        "data": Json::array(data),
      }
    }
    _ => reject("operation", "unknown query operation")
  }
}

///|
fn single_job(
  op : String,
  p : Params,
  t : Table,
  sink : (Bytes) -> Unit raise Fault,
) -> Json raise Fault {
  match op {
    "sparse" => sparse_job(p, t)
    "csv-audit" => audit_job(p, t)
    "profile" => profile_job(p, t)
    "revise" | "preview" => revision_job(p, t, op == "preview", sink)
    "verify" => {
      let budget = p.size("budget", 65536)
      p.done()
      t.verify(budget~)
      { "rows": Json(t.rows), "row_width": Json(t.width), "verified": true }
    }
    "upgrade" => {
      p.done()
      t.upgrade_to(sink)
      { "rows": Json(t.rows), "version": "V8" }
    }
    "plan" => {
      p.done()
      Json(migration_plan(t.schema(), t.rows))
    }
    "pack" | "migrate" => {
      p.done()
      t.deliver(sink, segmented=op == "pack").manifest()
    }
    "recode" | "widths" => {
      let options = p.recode_options()
      p.done()
      let plan = plan_recode(t, options)
      if op == "recode" {
        plan.write_to(sink)
      }
      {
        "rows": Json(t.rows),
        "widths": Json(plan.widths()),
        "schema": Json(plan.schema()),
      }
    }
    "lookup" => {
      let keys = p.names("keys")
      let cols = p.names("columns")
      let values = p.list("values").map(v => read_literal(v))
      let max_rows = p.size("max_rows", 1000000)
      let max_bytes = p.size("max_key_bytes", 67108864)
      p.done()
      let idx = t.index_by(keys, max_rows~, max_bytes~)
      let selected = t.schema().select(cols)
      let index = idx.lookup(values)
      let result = match index {
        None => Json::null()
        Some(i) => Json(t.row(i, columns=cols))
      }
      { "schema": Json(selected), "index": Json(index), "values": result }
    }
    "count" | "select" | "csv" | "view" => query_job(op, p, t, sink)
    _ => reject("operation", "unknown operation '\{op}'")
  }
}

///|
/// Host-neutral execution. The host owns input lifetimes and atomic file
/// publication. A migration returns the dictionary as its JSON result.
pub fn execute(
  request : String,
  sources : Array[Source],
  sink : (Bytes) -> Unit raise Fault,
  dictionary? : String,
) -> Json raise Fault {
  let p = Params::read(parse_json(request), "request")
  let op = as_string(p.required("op"), "op")
  if op == "import" || op == "preflight" {
    require(
      sources.length() == 1 && dictionary == None,
      "inputs",
      "CSV import takes one source",
    )
    return import_job(p, sources[0], op == "preflight", sink)
  }
  if op == "restore" || op == "unpack" || op == "verify-delivery" {
    let verify = op == "verify-delivery"
    require(
      sources.length() == 2 || (!verify && sources.length() == 1),
      "inputs",
      "expected a V5 delivery and optionally its V8 reference, required for verification",
    )
    guard dictionary is Some(s) else {
      reject("dictionary", "supply a migration dictionary")
    }
    let delivery = Delivery::parse(s)
    require(
      verify || delivery.segmented() == (op == "unpack"),
      "manifest",
      "wrong restore mode",
    )
    if sources.length() == 2 {
      let spec = p.input(delivery.original_schema().encoding)
      p.done()
      let directory = spec.open(sources[1])
      require(
        directory.layout_.meta.version == V8,
        "reference",
        "expected an original V8 table",
      )
      let rows = spec.rows
      let reference = directory.bind(rows?)
      if verify {
        delivery.verify_against(sources[0], reference)
        return {
          "rows": Json(delivery.rows()),
          "segmented": Json(delivery.segmented()),
          "reference_verified": true,
        }
      }
      let meta = delivery.restore_checked_to(sources[0], reference, sink)
      return {
        "rows": Json(delivery.rows()),
        "schema": Json(meta),
        "reference_verified": true,
      }
    }
    p.done()
    let meta = delivery.restore_to(sources[0], sink)
    return { "rows": Json(delivery.rows()), "schema": Json(meta) }
  }
  require(
    dictionary == None,
    "dictionary",
    "only restore consumes a dictionary",
  )
  if op == "append" || op == "join" || op == "compare" {
    return multiple_job(op, p, sources, sink)
  }
  require(sources.length() == 1, "inputs", "expected one input")
  let input = p.input(Utf8)
  let directory = input.open(sources[0])
  if op == "inspect" {
    p.done()
    let rows = input.rows
    if rows != None {
      ignore(directory.bind(rows?))
    }
    return {
      "schema": Json(directory.schema()),
      "origin": Json(directory.origin),
      "start": Json(directory.start),
      "bounds": Json(directory.bounds),
      "hint": Json(rows),
    }
  }
  let rows = input.rows
  single_job(op, p, directory.bind(rows?), sink)
}

///|
pub fn Fault::description(self : Fault) -> String {
  match self {
    Invalid(code, offset, detail) =>
      if offset < 0 {
        "\{code}: \{detail}"
      } else {
        "\{code} at byte \{offset}: \{detail}"
      }
  }
}
