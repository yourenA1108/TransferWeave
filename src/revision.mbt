///|
/// A revision creates a separate file. Original observations and key
/// columns are immutable. Every edit includes a precondition.
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct Replacement {
  column : String
  expected : Value
  replacement : Value
}

///|
#derive(Eq, ToJson, @debug.Debug)
pub(all) enum Revision {
  Update(Array[Value], Array[Replacement])
  Remove(Array[Value], Array[Value])
  Insert(Array[Value])
}

///|
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct RevisionInfo {
  source_rows : Int32
  output_rows : Int32
  updated_rows : Int32
  changed_cells : Int32
  deleted_rows : Int32
  inserted_rows : Int32
}

///|
priv struct CellEdit {
  id : Int32
  old : Bytes
  next : Bytes
}

///|
priv enum Operation {
  Modify(Array[CellEdit])
  Delete(Bytes)
}

///|
pub struct RevisionPlan {
  priv table : Table
  priv operations : Map[Int32, Operation]
  priv new_rows : Array[Bytes]
  priv key_names : Array[String]
  info : RevisionInfo
}

///|
priv struct Planner {
  table : Table
  index : KeyIndex
  key_set : Map[Int32, Bool]
  operations : Map[Int32, Operation]
  new_rows : Array[Bytes]
  new_keys : Map[Bytes, Bool]
  mut changed_cells : Int32
  mut updates : Int32
  mut deletions : Int32
  mut available : Int32
}

///|
fn Planner::reserve(self : Planner, n : Int32) -> Unit raise Fault {
  require(
    n <= self.available,
    "revision-limit",
    "pending edits exceed byte limit",
  )
  self.available -= n
}

///|
fn Planner::target(self : Planner, keys : Array[Value]) -> Int32 raise Fault {
  guard self.index.lookup(keys) is Some(i) else {
    reject("not-found", "target key not present")
  }
  require(
    !self.operations.contains(i),
    "revision",
    "more than one edit for row \{i}",
  )
  i
}

///|
fn Planner::add_row(self : Planner, values : Array[Value]) -> Unit raise Fault {
  let l = self.table.plan()
  self.reserve(l.width)
  let raw = l.pack(values, false)
  let obs : Observation = { plan_: l, raw: raw[:], pos: 0, }
  for i, value in values {
    require(
      obs.get(i) == value,
      "revision",
      "inserted value would change in storage",
    )
  }
  let key = obs.key(self.index.ids)
  require(
    !self.index.positions.contains(key) && !self.new_keys.contains(key),
    "duplicate-key",
    "insert collides with an existing or pending key",
  )
  self.reserve(key.length())
  self.new_keys[key] = true
  self.new_rows.push(raw)
}

///|
/// Check the stored bytes when a rounded value would otherwise authorize
/// updating or deleting a different IBM fraction. Signed zero is equivalent.
fn Observation::expect(
  self : Observation,
  id : Int32,
  expected : Value,
  index : Int32,
) -> Unit raise Fault {
  let field = self.plan_.meta.fields[id]
  let at = self.pos + self.plan_.offsets[id]
  let value = self.get(id)
  require(
    value == expected,
    "precondition",
    "old value differs at row \{index}, column \{field.name}",
    at~,
  )
  if value is Number(x) && x != 0.0 {
    let encoded = encode_number(value, width=field.width)
    require(
      self.cell(id).equal_to_bytes(encoded),
      "precondition",
      "rounded old value at row \{index}, column \{field.name} cannot authorize a change",
      at~,
    )
  }
}

///|
fn Planner::remove_row(
  self : Planner,
  keys : Array[Value],
  expected : Array[Value],
) -> Unit raise Fault {
  let i = self.target(keys)
  let t = self.table
  self.reserve(t.width)
  let raw = t.raw(i)
  let l = t.plan()
  require(
    expected.length() == l.meta.fields.length(),
    "arity",
    "deletion requires the complete old row",
  )
  let row : Observation = { plan_: l, raw: raw[:], pos: t.position(i), }
  for j, value in expected {
    row.expect(j, value, i)
  }
  self.operations[i] = Delete(raw)
  self.deletions += 1
}

///|
fn Planner::update_row(
  self : Planner,
  keys : Array[Value],
  edits : Array[Replacement],
) -> Unit raise Fault {
  let i = self.target(keys)
  let row = self.table.observation(i)
  let l = row.plan_
  require(!edits.is_empty(), "revision", "empty update")
  let seen : Map[Int32, Bool] = Map([])
  let cells = []
  for item in edits {
    let j = l.column(item.column)
    let field = l.meta.fields[j]
    require(!self.key_set.contains(j), "key", "key edits are not allowed")
    require(!seen.contains(j), "revision", "repeated edit for \{item.column}")
    seen[j] = true
    row.expect(j, item.expected, i)
    require(
      item.replacement != item.expected,
      "revision",
      "replacement equals old value",
    )
    self.reserve(2 * field.width)
    let out = @buffer.Buffer()
    field.write(out, item.replacement, l.meta.encoding, false)
    let next = out.to_bytes()
    require(
      field.decode(next[:], l.meta.encoding, 0) == item.replacement,
      "revision",
      "replacement would not round-trip in \{field.name}",
    )
    cells.push({ id: j, old: row.cell(j).to_owned(), next, })
  }
  cells.sort_by_key(c => c.id)
  self.operations[i] = Modify(cells)
  self.changed_cells = plus(self.changed_cells, cells.length())
  self.updates += 1
}

///|
/// All keys refer to the same original snapshot. An insert cannot reuse
/// a key removed by the same batch. Input order determines insert order.
pub fn plan_revision(
  t : Table,
  keys : Array[String],
  edits : Array[Revision],
  max_rows~ : Int32 = 1000000,
  max_key_bytes~ : Int32 = 67108864,
  max_edit_bytes~ : Int32 = 33554432,
) -> RevisionPlan raise Fault {
  require(
    edits.length() > 0 && edits.length() <= 100000,
    "revision",
    "expected between 1 and 100000 edits",
  )
  require(max_edit_bytes >= 0, "revision-limit", "negative byte budget")
  let index = t.index_by(keys, max_rows~, max_bytes=max_key_bytes)
  let key_set : Map[Int32, Bool] = Map([])
  for i in index.ids {
    key_set[i] = true
  }
  let p : Planner = {
    table: t,
    index,
    key_set,
    operations: Map([]),
    new_rows: [],
    new_keys: Map([]),
    changed_cells: 0,
    updates: 0,
    deletions: 0,
    available: max_edit_bytes,
  }
  for edit in edits {
    match edit {
      Update(values, changes) => p.update_row(values, changes)
      Remove(values, expected) => p.remove_row(values, expected)
      Insert(values) => p.add_row(values)
    }
  }
  let output_rows = plus(t.rows - p.deletions, p.new_rows.length())
  ignore(times(t.width, output_rows))
  let info : RevisionInfo = {
    source_rows: t.rows,
    output_rows,
    updated_rows: p.updates,
    changed_cells: p.changed_cells,
    deleted_rows: p.deletions,
    inserted_rows: p.new_rows.length(),
  }
  {
    table: t,
    operations: p.operations,
    new_rows: p.new_rows,
    key_names: keys.copy(),
    info,
  }
}

///|
pub fn RevisionPlan::keys(self : RevisionPlan) -> Array[String] {
  self.key_names.copy()
}

///|
pub fn RevisionPlan::changed_rows(self : RevisionPlan) -> Array[Int32] {
  let ids = self.operations.keys().to_array()
  ids.sort()
  ids
}

///|
fn revise_bytes(
  row : Observation,
  cells : Array[CellEdit],
) -> Bytes raise Fault {
  let b = @buffer.Buffer(capacity=row.raw.length())
  let mut cursor = 0
  for cell in cells {
    let pos = row.plan_.offsets[cell.id]
    require(
      row.cell(cell.id).equal_to_bytes(cell.old),
      "source-changed",
      "prior value changed",
      at=row.pos + pos,
    )
    b.write_bytesview(row.raw[cursor:pos])
    b.write_bytesview(cell.next[:])
    cursor = pos + cell.next.length()
  }
  b.write_bytesview(row.raw[cursor:])
  b.to_bytes()
}

///|
pub fn RevisionPlan::write_to(
  self : RevisionPlan,
  sink : (Bytes) -> Unit raise Fault,
) -> Unit raise Fault {
  let t = self.table
  let w = Writer::new(t.schema(), self.info.output_rows, sink)
  let l = t.plan()
  t.blocks(0, t.rows, 65536, (index, b) => {
    let start = t.position(index)
    for off = 0; off < b.length(); off = off + t.width {
      let raw = b[off:off + t.width]
      let pos = start + off
      l.validate_raw(raw, pos)
      match self.operations.get(index + off / t.width) {
        None => w.copy_rows(raw.to_owned())
        Some(Delete(expected)) =>
          require(
            raw.equal_to_bytes(expected),
            "source-changed",
            "row marked for deletion changed",
            at=pos,
          )
        Some(Modify(cells)) =>
          w.copy_rows(revise_bytes({ plan_: l, raw, pos, }, cells))
      }
    }
    true
  })
  for b in self.new_rows {
    w.copy_rows(b)
  }
  w.finish()
}

///|
pub fn RevisionPlan::encode(self : RevisionPlan) -> Bytes raise Fault {
  let out = @buffer.Buffer()
  self.write_to(b => out.write_bytesview(b[:]))
  out.to_bytes()
}

///|
fn replacement_json(j : Json) -> Replacement raise Fault {
  let p = Params::read(j, "replacement")
  let column = as_string(p.required("column"), "column")
  let expected = read_literal(p.required("expected"))
  let replacement = read_literal(p.required("replacement"))
  p.done()
  { column, expected, replacement, }
}

///|
fn revision_json(j : Json) -> Revision raise Fault {
  let p = Params::read(j, "revision")
  let op = as_string(p.required("action"), "action")
  let edit : Revision = match op {
    "update" => {
      let keys = p.list("key").map(v => read_literal(v))
      let changes = p.list("changes").map(v => replacement_json(v))
      Update(keys, changes)
    }
    "insert" => Insert(p.list("values").map(v => read_literal(v)))
    "delete" => {
      let keys = p.list("key").map(v => read_literal(v))
      let row = p.list("expected").map(v => read_literal(v))
      Remove(keys, row)
    }
    _ => reject("revision", "unknown action \{op}")
  }
  p.done()
  edit
}

///|
fn revision_job(
  p : Params,
  t : Table,
  preview : Bool,
  sink : (Bytes) -> Unit raise Fault,
) -> Json raise Fault {
  let keys = p.names("keys")
  let changes = p.list("edits").map(v => revision_json(v))
  let max_rows = p.size("max_rows", 1000000)
  let max_key_bytes = p.size("max_key_bytes", 67108864)
  let max_edit_bytes = p.size("max_edit_bytes", 33554432)
  p.done()
  let plan = plan_revision(
    t,
    keys,
    changes,
    max_rows~,
    max_key_bytes~,
    max_edit_bytes~,
  )
  if !preview {
    plan.write_to(sink)
  }
  {
    "info": Json(plan.info),
    "changed_rows": Json(plan.changed_rows()),
    "keys": Json(plan.keys()),
  }
}
