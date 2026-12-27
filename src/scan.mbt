///|
/// first/length count input rows. skip/limit apply after filtering.
/// An absent length scans to the end. Empty columns selects all.
#derive(@debug.Debug)
pub(all) struct Query {
  columns : Array[String]
  filter : Predicate
  first : Int32
  length : Int32?
  skip : Int32
  limit : Int32?
  budget : Int32
}

///|
pub fn query(
  columns~ : Array[String] = [],
  filter~ : Predicate = Always,
  first~ : Int32 = 0,
  length? : Int32,
  skip~ : Int32 = 0,
  limit? : Int32,
  budget~ : Int32 = 65536,
) -> Query {
  { columns: columns.copy(), filter, first, length, skip, limit, budget, }
}

///|
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct ScanResult {
  examined : Int32
  matched : Int32
  emitted : Int32
  stopped : Bool
}

///|
priv struct Execution {
  input : Table
  output : Schema
  ids : Array[Int32]
  condition : Condition
  first : Int32
  length : Int32
  skip : Int32
  limit : Int32
  budget : Int32
}

///|
fn Table::prepare(self : Table, q : Query) -> Execution raise Fault {
  let l = self.plan()
  span(q.first, 0, self.rows)
  let length = q.length.unwrap_or(self.rows - q.first)
  span(q.first, length, self.rows)
  let limit = q.limit.unwrap_or(length)
  require(limit >= 0 && q.skip >= 0, "window", "negative skip or limit")
  require(
    q.budget > 0 && q.budget <= 16777216,
    "budget",
    "invalid scan block size",
  )
  let compiler : Compiler = { plan_: l, nodes: 0, }
  let condition = compiler.compile(q.filter, 0)
  {
    input: self,
    output: l.project(q.columns),
    ids: l.selection(q.columns),
    condition,
    first: q.first,
    length,
    skip: q.skip,
    limit,
    budget: q.budget,
  }
}

///|
fn Execution::walk(
  self : Execution,
  visit : (Int32, Observation) -> Bool raise Fault,
) -> ScanResult raise Fault {
  let mut examined = 0
  let mut matched = 0
  let mut emitted = 0
  let mut stopped = false
  let t = self.input
  let plan_ = t.plan()
  if self.limit > 0 {
    t.blocks(self.first, self.length, self.budget, (i, b) => {
      let p = t.position(i)
      for j = 0; j < b.length(); j = j + t.width {
        let row : Observation = { plan_, raw: b[j:j + t.width], pos: p + j, }
        examined += 1
        if !row.matches(self.condition) {
          continue
        }
        matched += 1
        if matched <= self.skip {
          continue
        }
        emitted += 1
        let more = visit(i + j / t.width, row)
        if !more || emitted == self.limit {
          stopped = !more || examined < self.length
          break false
        }
      } nobreak {
        true
      }
    })
  } else {
    stopped = self.length > 0
  }
  { examined, matched, emitted, stopped, }
}

///|
/// Call the visitor with the absolute zero-based row number. False stops
/// immediately. The visitor may retain or modify its private array.
pub fn Table::scan(
  self : Table,
  q : Query,
  visit : (Int32, Array[Value]) -> Bool raise Fault,
) -> ScanResult raise Fault {
  let plan = self.prepare(q)
  plan.walk((i, row) => visit(i, plan.ids.map(id => row.get(id))))
}

///|
pub fn Table::count(self : Table, q : Query) -> Int32 raise Fault {
  self.prepare(q).walk((_, _) => true).emitted
}

///|
pub fn Table::collect(
  self : Table,
  q : Query,
  maximum~ : Int32 = 10000,
) -> Array[Array[Value]] raise Fault {
  require(maximum >= 0, "limit", "negative collection limit")
  let rows = []
  ignore(
    self.scan(q, (_, values) => {
      require(
        rows.length() < maximum,
        "limit",
        "result exceeds \{maximum} rows; use scan",
      )
      rows.push(values)
      true
    }),
  )
  rows
}

///|
/// Two passes for filtered output, one for positional windows. The caller
/// must keep the source stable until writing is complete.
pub fn Table::project_to(
  self : Table,
  q : Query,
  sink : (Bytes) -> Unit raise Fault,
) -> ScanResult raise Fault {
  let plan = self.prepare(q)
  let n = if plan.condition is Pass {
    let available = if plan.skip > plan.length {
      0
    } else {
      plan.length - plan.skip
    }
    if available < plan.limit {
      available
    } else {
      plan.limit
    }
  } else {
    plan.walk((_, _) => true).emitted
  }
  let w = Writer::new(plan.output, n, sink)
  let stats = plan.walk((_, row) => {
    let out = @buffer.Buffer()
    for i in plan.ids {
      ignore(row.get(i))
      out.write_bytesview(row.cell(i))
    }
    w.copy_rows(out.to_bytes())
    true
  })
  w.finish()
  stats
}

///|
pub fn Table::project(self : Table, q : Query) -> Bytes raise Fault {
  let out = @buffer.Buffer()
  ignore(self.project_to(q, b => out.write_bytesview(b[:])))
  out.to_bytes()
}

///|
fn csv_quote(s : String, delimiter : Char) -> String {
  // An unquoted U+FEFF at the beginning of the first header is a CSV BOM.
  // Quote it so it survives reordering, with or without a real file BOM.
  if s.has_prefix("\ufeff") ||
    s.contains_char(delimiter) ||
    s.contains_char('"') ||
    s.contains_char('\r') ||
    s.contains_char('\n') {
    "\"" + s.replace_all(old="\"", new="\"\"") + "\""
  } else {
    s
  }
}

///|
/// Human-readable export. Use XPORT plus the dictionary for a reversible path.
pub fn Table::csv_to(
  self : Table,
  q : Query,
  sink : (String) -> Unit raise Fault,
  delimiter~ : Char = ',',
  labels~ : Bool = false,
) -> ScanResult raise Fault {
  require(
    delimiter == ',' || delimiter == '\t' || delimiter == ';',
    "delimiter",
    "use comma, tab or semicolon",
  )
  let plan = self.prepare(q)
  let sep = delimiter.to_string()
  let names = plan.output.fields.map(f => {
    csv_quote(if labels && f.label != "" { f.label } else { f.name }, delimiter)
  })
  sink(names.join(sep) + "\r\n")
  plan.walk((_, row) => {
    let values = plan.ids.map(i => csv_quote(row.get(i).render(), delimiter))
    sink(values.join(sep) + "\r\n")
    true
  })
}

///|
pub fn Table::csv(
  self : Table,
  q : Query,
  max_chars~ : Int32 = 16777216,
) -> String raise Fault {
  let b = StringBuilder()
  let mut available = max_chars
  ignore(
    self.csv_to(q, line => {
      require(
        line.length() <= available,
        "limit",
        "CSV exceeds character budget",
      )
      available -= line.length()
      b.write_string(line)
    }),
  )
  b.to_string()
}
