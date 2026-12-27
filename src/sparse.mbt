///|
/// A half-open region relative to the start of a row. Adjacent requested
/// cells may share a fetch even when separated by up to gap bytes.
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct Region {
  start : Int32
  length : Int32
  fields : Array[String]
}

///|
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct ReadCost {
  filter_regions : Array[Region]
  result_regions : Array[Region]
  filter_bytes : Int32
  result_bytes : Int32
  full_width : Int32
}

///|
priv struct Gather {
  regions : Array[Region]
  bytes : Int32
  selected : Layout?
}

///|
pub struct SparsePlan {
  priv execution : Execution
  priv predicate : Condition
  priv filters : Gather
  priv results : Gather
  priv mapping : Array[Int32]
}

///|
fn Condition::dependencies(self : Condition, ids : Map[Int32, Bool]) -> Unit {
  match self {
    Pass => ()
    Literal(i, _, _)
    | InRange(i, _, _)
    | Choices(i, _)
    | Empty(i)
    | Prefix(i, _)
    | Substring(i, _) => ids[i] = true
    Pair(i, _, j) => {
      ids[i] = true
      ids[j] = true
    }
    Every(xs) | Either(xs) =>
      for x in xs {
        x.dependencies(ids)
      }
    Invert(x) => x.dependencies(ids)
  }
}

///|
fn layout_regions(l : Layout, chosen : Map[Int32, Bool], gap : Int32) -> Gather {
  let regions : Array[Region] = []
  let offsets : Array[Int32] = []
  let physical = []
  let fields = []
  let by_name : Map[String, Int32] = Map([])
  let mut bytes = 0
  for i, f in l.meta.fields {
    if !chosen.contains(i) {
      continue
    }
    let start = l.offsets[i]
    let last = regions.length() - 1
    if last >= 0 && start - regions[last].start - regions[last].length <= gap {
      let prev = regions[last]
      let length = start + f.width - prev.start
      bytes += length - prev.length
      prev.fields.push(f.name)
      regions[last] = { ..prev, length, }
    } else {
      bytes += f.width
      regions.push({ start, length: f.width, fields: [f.name], })
    }
    offsets.push(bytes - f.width)
    physical.push(start)
    by_name[f.name.to_upper()] = fields.length()
    fields.push(f)
  }
  let selected = if fields.is_empty() {
    None
  } else {
    let meta = { ..l.meta, fields, }
    Some(Layout::{ meta, offsets, physical, by_name, width: bytes, })
  }
  { regions, bytes, selected, }
}

///|
fn Gather::copy_regions(self : Gather) -> Array[Region] {
  self.regions.map(r => { ..r, fields: r.fields.copy(), })
}

///|
pub fn SparsePlan::cost(self : SparsePlan) -> ReadCost {
  {
    filter_regions: self.filters.copy_regions(),
    result_regions: self.results.copy_regions(),
    filter_bytes: self.filters.bytes,
    result_bytes: self.results.bytes,
    full_width: self.execution.input.width,
  }
}

///|
/// Only filter dependencies are fetched for rejected rows. A column used
/// for both filtering and display is decoded from the same gathered block.
pub fn Table::sparse_plan(
  self : Table,
  q : Query,
  gap~ : Int32 = 0,
) -> SparsePlan raise Fault {
  require(gap >= 0 && gap <= self.width, "gap", "invalid merge threshold")
  let execution = self.prepare(q)
  let l = self.plan()
  let dependencies : Map[Int32, Bool] = Map([])
  let projected : Map[Int32, Bool] = Map([])
  execution.condition.dependencies(dependencies)
  for id in execution.ids {
    if !dependencies.contains(id) {
      projected[id] = true
    }
  }
  let filters = layout_regions(l, dependencies, gap)
  let results = layout_regions(l, projected, gap)
  let predicate = match filters.selected {
    None => execution.condition
    Some(layout_) => {
      let compiler : Compiler = { plan_: layout_, nodes: 0, }
      compiler.compile(q.filter, 0)
    }
  }
  // Negative indices refer to the first (filter) block.
  let mapping = execution.ids.map(id => {
    let name = l.meta.fields[id].name
    if dependencies.contains(id) {
      -1 - filters.selected.unwrap().column(name)
    } else {
      results.selected.unwrap().column(name)
    }
  })
  { execution, predicate, filters, results, mapping, }
}

///|
fn Gather::fetch(
  self : Gather,
  t : Table,
  pos : Int32,
) -> Observation raise Fault {
  let source = t.directory.source
  if self.regions.is_empty() {
    return { plan_: t.plan(), pos, raw: b""[:], }
  }
  let out = @buffer.Buffer(capacity=self.bytes)
  for r in self.regions {
    out.write_bytesview(source.read(pos + r.start, r.length)[:])
  }
  { plan_: self.selected.unwrap(), pos, raw: out.to_bytes()[:], }
}

///|
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct SparseResult {
  scan : ScanResult
  payload_bytes : Int32
  regions : Int32
}

///|
pub fn SparsePlan::scan(
  self : SparsePlan,
  visit : (Int32, Array[Value]) -> Bool raise Fault,
) -> SparseResult raise Fault {
  let e = self.execution
  let t = e.input
  let mut examined = 0
  let mut matched = 0
  let mut emitted = 0
  let mut stopped = false
  let mut payload_bytes = 0
  let mut regions = 0
  for n in 0..<e.length {
    if emitted == e.limit {
      stopped = true
      break
    }
    let i = e.first + n
    let pos = t.position(i)
    let filter_row = self.filters.fetch(t, pos)
    payload_bytes = plus(payload_bytes, self.filters.bytes)
    regions = plus(regions, self.filters.regions.length())
    examined += 1
    if !filter_row.matches(self.predicate) {
      continue
    }
    matched += 1
    if matched <= e.skip {
      continue
    }
    let result_row = self.results.fetch(t, pos)
    payload_bytes = plus(payload_bytes, self.results.bytes)
    regions = plus(regions, self.results.regions.length())
    let values = self.mapping.map(k => {
      if k < 0 {
        filter_row.get(-1 - k)
      } else {
        result_row.get(k)
      }
    })
    emitted += 1
    if !visit(i, values) {
      stopped = true
      break
    }
  }
  { scan: { examined, matched, emitted, stopped, }, payload_bytes, regions, }
}

///|
pub fn SparsePlan::collect(
  self : SparsePlan,
  maximum~ : Int32 = 10000,
) -> Array[Array[Value]] raise Fault {
  let rows = []
  ignore(
    self.scan((_, values) => {
      require(rows.length() < maximum, "limit", "sparse result too large")
      rows.push(values)
      true
    }),
  )
  rows
}

///|
fn sparse_job(p : Params, t : Table) -> Json raise Fault {
  let q = p.query()
  let gap = p.size("gap", 0)
  let cap = p.size("maximum", 1000)
  let explain = p.flag("explain")
  p.done()
  require(cap <= 10000, "limit", "sparse preview cap exceeds 10000")
  let plan = t.sparse_plan(q, gap~)
  let cost = plan.cost()
  if explain {
    return { "cost": Json(cost) }
  }
  let data = []
  let mut available = 16777216
  let stats = plan.scan((i, values) => {
    require(data.length() < cap, "limit", "set a smaller limit")
    let item : Json = { "index": Json(i), "values": Json(values) }
    let size = item.stringify().length()
    require(
      size <= available,
      "limit",
      "sparse preview exceeds character budget",
    )
    available -= size
    data.push(item)
    true
  })
  {
    "cost": Json(cost),
    "stats": Json(stats),
    "data": Json::array(data),
    "schema": Json(plan.execution.output),
  }
}
