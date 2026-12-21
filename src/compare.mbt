///|
pub(all) struct Comparison {
  keys : Array[String]
  absolute : Double
  relative : Double
  samples : Int32
  max_rows : Int32
  max_key_bytes : Int32
} derive(@debug.Debug)

///|
pub fn comparison(
  keys~ : Array[String] = [],
  absolute~ : Double = 0.0,
  relative~ : Double = 0.0,
  samples~ : Int32 = 20,
  max_rows~ : Int32 = 1000000,
  max_key_bytes~ : Int32 = 67108864,
) -> Comparison {
  { keys: keys.copy(), absolute, relative, samples, max_rows, max_key_bytes, }
}

///|
pub(all) struct CellDifference {
  left_row : Int32
  right_row : Int32
  column : String
  category : String
  left : Value?
  right : Value?
  left_hex : String
  right_hex : String
} derive(Eq, ToJson, @debug.Debug)

///|
pub(all) struct Difference {
  schema_changes : Array[Change]
  compared_rows : Int32
  left_only : Int32
  right_only : Int32
  moved_rows : Int32
  different_values : Int32
  rounded_differences : Int32
  different_bytes : Int32
  within_tolerance : Int32
  samples : Array[CellDifference]
} derive(Eq, ToJson, @debug.Debug)

///|
/// Exact here means same logical dictionary, order and observation bytes.
/// Header timestamps, platform identifier and unused padding are excluded.
pub fn Difference::identical(self : Difference) -> Bool {
  self.schema_changes.is_empty() &&
  self.left_only == 0 &&
  self.right_only == 0 &&
  self.moved_rows == 0 &&
  self.different_bytes == 0 &&
  self.different_values == 0 &&
  self.rounded_differences == 0 &&
  self.within_tolerance == 0
}

///|
fn describe_kind(kind : Kind) -> String {
  match kind {
    Numeric => "numeric"
    Character => "character"
  }
}

///|
fn describe_field(f : Field) -> String {
  "\{f.name} \{describe_kind(f.kind)}[\{f.width}]"
}

///|
priv struct Pairs {
  changes : Array[Change]
  columns : Array[(Int32, Int32)]
}

///|
fn compare_layouts(a : Layout, b : Layout) -> Pairs {
  let changes = []
  let columns = []
  let left = a.meta
  let right = b.meta
  record_change(
    changes,
    "",
    "version",
    Json(left.version).stringify(),
    Json(right.version).stringify(),
  )
  record_change(
    changes,
    "",
    "encoding",
    Json(left.encoding).stringify(),
    Json(right.encoding).stringify(),
  )
  record_change(changes, "", "dataset", left.dataset, right.dataset)
  record_change(changes, "", "label", left.label, right.label)
  record_change(
    changes,
    "",
    "dataset_type",
    left.dataset_type,
    right.dataset_type,
  )
  for i, f in left.fields {
    let name = f.name
    match b.by_name.get(name.to_upper()) {
      None => record_change(changes, name, "removed", describe_field(f), "")
      Some(j) => {
        let g = right.fields[j]
        record_change(changes, name, "name", name, g.name)
        record_change(changes, name, "position", i.to_string(), j.to_string())
        record_change(
          changes,
          name,
          "kind",
          describe_kind(f.kind),
          describe_kind(g.kind),
        )
        record_change(
          changes,
          name,
          "width",
          f.width.to_string(),
          g.width.to_string(),
        )
        record_change(changes, name, "label", f.label, g.label)
        record_change(
          changes,
          name,
          "format",
          f.format.statement(),
          g.format.statement(),
        )
        record_change(
          changes,
          name,
          "informat",
          f.informat.statement(),
          g.informat.statement(),
        )
        record_change(
          changes,
          name,
          "right",
          f.right.to_string(),
          g.right.to_string(),
        )
        if f.kind == g.kind {
          columns.push((i, j))
        }
      }
    }
  }
  for field in right.fields {
    if !a.by_name.contains(field.name.to_upper()) {
      record_change(changes, field.name, "added", "", describe_field(field))
    }
  }
  { changes, columns, }
}

///|
pub fn Schema::differences(
  self : Schema,
  other : Schema,
) -> Array[Change] raise Fault {
  compare_layouts(layout(self), layout(other)).changes
}

///|
fn cell_hex(cell : BytesView) -> String {
  let digits = "0123456789abcdef"
  let b = StringBuilder()
  for i, x in cell {
    if i >= 64 {
      b.write_string("...")
      break
    }
    let n = x.to_int()
    b.write_char(digits.get_char(n >> 4).unwrap())
    b.write_char(digits.get_char(n & 15).unwrap())
  }
  b.to_string()
}

///|
fn Comparison::near(self : Comparison, x : Value, y : Value) -> Bool {
  match (x, y) {
    (Number(a), Number(b)) => {
      let scale = if a.abs() > b.abs() { a.abs() } else { b.abs() }
      let distance = (a - b).abs()
      distance <= self.absolute || distance <= scale * self.relative
    }
    _ => false
  }
}

///|
priv struct Counter {
  options : Comparison
  pairs : Pairs
  samples : Array[CellDifference]
  mut compared : Int32
  mut removed : Int32
  mut added : Int32
  mut moved : Int32
  mut different : Int32
  mut raw : Int32
  mut rounded : Int32
  mut tolerated : Int32
}

///|
fn Counter::absent(self : Counter, i : Int32, j : Int32) -> Unit {
  if i < 0 {
    self.added += 1
  } else {
    self.removed += 1
  }
  if self.samples.length() < self.options.samples {
    self.samples.push({
      left_row: i,
      right_row: j,
      column: "",
      category: if i < 0 {
        "added"
      } else {
        "removed"
      },
      left: None,
      right: None,
      left_hex: "",
      right_hex: "",
    })
  }
}

///|
fn Counter::pair(
  self : Counter,
  a : Observation,
  b : Observation,
  i : Int32,
  j : Int32,
) -> Unit raise Fault {
  self.compared += 1
  if i != j {
    self.moved += 1
  }
  for pair in self.pairs.columns {
    let (u, v) = pair
    let x = a.get(u)
    let y = b.get(v)
    let same = a.cell(u) == b.cell(v)
    if !same {
      self.raw += 1
    }
    let category = if x == y {
      if same {
        continue
      }
      if compare_tied_cells(x, a.cell(u), b.cell(v)) != 0 {
        self.rounded += 1
      }
      "representation"
    } else if self.options.near(x, y) {
      self.tolerated += 1
      "tolerance"
    } else {
      self.different += 1
      "value"
    }
    if self.samples.length() < self.options.samples {
      self.samples.push({
        left_row: i,
        right_row: j,
        column: a.plan_.meta.fields[u].name,
        category,
        left: Some(x),
        right: Some(y),
        left_hex: cell_hex(a.cell(u)),
        right_hex: cell_hex(b.cell(v)),
      })
    }
  }
}

///|
fn Counter::finish(self : Counter) -> Difference {
  {
    schema_changes: self.pairs.changes,
    compared_rows: self.compared,
    left_only: self.removed,
    right_only: self.added,
    moved_rows: self.moved,
    different_values: self.different,
    different_bytes: self.raw,
    rounded_differences: self.rounded,
    within_tolerance: self.tolerated,
    samples: self.samples,
  }
}

///|
fn Comparison::validate(self : Comparison) -> Unit raise Fault {
  require(
    self.absolute >= 0.0 && !self.absolute.is_inf(),
    "tolerance",
    "invalid absolute tolerance",
  )
  require(
    self.relative >= 0.0 && self.relative <= 1.0,
    "tolerance",
    "relative tolerance outside 0..1",
  )
  require(
    self.samples >= 0 && self.samples <= 10000,
    "samples",
    "expected 0..10000 samples",
  )
}

///|
pub fn compare(
  left : Table,
  right : Table,
  options~ : Comparison = comparison(),
) -> Difference raise Fault {
  options.validate()
  let pairs = compare_layouts(left.plan(), right.plan())
  let counter : Counter = {
    options,
    pairs,
    samples: [],
    compared: 0,
    removed: 0,
    added: 0,
    moved: 0,
    different: 0,
    raw: 0,
    rounded: 0,
    tolerated: 0,
  }
  if options.keys.is_empty() {
    let n = if left.rows < right.rows { left.rows } else { right.rows }
    for i in 0..<n {
      counter.pair(left.observation(i), right.observation(i), i, i)
    }
    for i in n..<left.rows {
      counter.absent(i, -1)
    }
    for j in n..<right.rows {
      counter.absent(-1, j)
    }
  } else {
    let matched = match_rows(
      left,
      right,
      options.keys,
      options.max_rows,
      options.max_key_bytes,
    )
    for i, j in matched.left {
      if j < 0 {
        counter.absent(i, -1)
      } else {
        counter.pair(left.observation(i), right.observation(j), i, j)
      }
    }
    for j, i in matched.right {
      if i < 0 {
        counter.absent(-1, j)
      }
    }
  }
  counter.finish()
}
