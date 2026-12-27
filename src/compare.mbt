///|
#derive(@debug.Debug)
pub(all) struct Comparison {
  keys : Array[String]
  absolute : Double
  relative : Double
  samples : Int32
  max_rows : Int32
  max_key_bytes : Int32
}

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
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct CellDifference {
  left_row : Int32
  right_row : Int32
  column : String
  category : String
  left : Value?
  right : Value?
  left_hex : String
  right_hex : String
}

///|
#derive(Eq, ToJson, @debug.Debug)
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
}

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
/// Compare nonnegative integers multiplied by powers of two without
/// rounding either side. Align exponents only for tolerance requests.
fn scaled_le(
  a : @bigint.BigInt,
  power_a : Int32,
  b : @bigint.BigInt,
  power_b : Int32,
) -> Bool {
  if power_a >= power_b {
    a << (power_a - power_b) <= b
  } else {
    a <= b << (power_b - power_a)
  }
}

///|
/// Use the actual finite, nonnegative binary64 limit supplied to the API.
/// For subnormal limits there is no implicit leading bit.
fn binary_limit(value : Double) -> (@bigint.BigInt, Int32) {
  let bits = value.reinterpret_as_int64()
  let exponent = (bits >> 52).to_int() & 2047
  let fraction = bits & 0x000fffffffffffffL
  if exponent == 0 {
    (@bigint.BigInt::from_int64(fraction), -1074)
  } else {
    (
      @bigint.BigInt::from_int64(fraction | 0x0010000000000000L),
      exponent - 1075,
    )
  }
}

///|
/// Precondition: both cells have been decoded and checked as numbers.
/// Their magnitudes are M * 2^(4*(e-64) - 8*(width-1)). Retain all 56
/// mantissa bits and align the two values before subtraction, including
/// opposite signs and the case where one magnitude is extremely small.
fn Comparison::near(
  self : Comparison,
  x : Value,
  y : Value,
  left : BytesView,
  right : BytesView,
) -> Bool {
  if (self.absolute == 0.0 && self.relative == 0.0) ||
    !(x is Number(_) && y is Number(_)) {
    return false
  }
  let a_pow = 4 * ((left[0].to_int() & 127) - 64) - 8 * (left.length() - 1)
  let b_pow = 4 * ((right[0].to_int() & 127) - 64) - 8 * (right.length() - 1)
  let common = if a_pow < b_pow { a_pow } else { b_pow }
  let a = @bigint.BigInt::from_octets(left[1:]) << (a_pow - common)
  let b = @bigint.BigInt::from_octets(right[1:]) << (b_pow - common)
  let (large, small) = if a >= b { (a, b) } else { (b, a) }
  let distance = if ((left[0].to_int() ^ right[0].to_int()) & 128) == 0 {
    large - small
  } else {
    large + small
  }
  if self.absolute > 0.0 {
    let (m, p) = binary_limit(self.absolute)
    if scaled_le(distance, common, m, p) {
      return true
    }
  }
  if self.relative > 0.0 {
    let (m, p) = binary_limit(self.relative)
    // Cancel the shared power of two on both sides.
    return scaled_le(distance, 0, large * m, p)
  }
  false
}

///|
/// First differing byte of a sampled cell. Indices are zero based.
/// A null side means that the shorter field ends before this byte.
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct WireChange {
  within_cell : Int32
  left_offset : Int32?
  right_offset : Int32?
  left_byte : Int32?
  right_byte : Int32?
}

///|
fn wire_change(
  a : Observation,
  u : Int32,
  b : Observation,
  v : Int32,
) -> WireChange? {
  let left = a.cell(u)
  let right = b.cell(v)
  let mut k = 0
  while k < left.length() && k < right.length() && left[k] == right[k] {
    k += 1
  }
  if k == left.length() && k == right.length() {
    return None
  }
  let (left_offset, left_byte) = if k < left.length() {
    (Some(a.pos + a.plan_.physical[u] + k), Some(left[k].to_int()))
  } else {
    (None, None)
  }
  let (right_offset, right_byte) = if k < right.length() {
    (Some(b.pos + b.plan_.physical[v] + k), Some(right[k].to_int()))
  } else {
    (None, None)
  }
  Some({ within_cell: k, left_offset, right_offset, left_byte, right_byte, })
}

///|
priv struct Counter {
  locations : Array[WireChange?]?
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
    if self.locations is Some(xs) {
      xs.push(None)
    }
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
    } else if self.options.near(x, y, a.cell(u), b.cell(v)) {
      self.tolerated += 1
      "tolerance"
    } else {
      self.different += 1
      "value"
    }
    if self.samples.length() < self.options.samples {
      if self.locations is Some(xs) {
        xs.push(wire_change(a, u, b, v))
      }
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
/// Read contiguous whole rows in pairs. Each side has its own stride and
/// absolute offset. Rows wider than 64 KiB are handled one at a time.
fn Counter::paired_run(
  self : Counter,
  left : Table,
  right : Table,
  first : Int32,
  other : Int32,
  count : Int32,
) -> Unit raise Fault {
  let width = if left.width > right.width { left.width } else { right.width }
  let capacity = if width > 65536 { 1 } else { 65536 / width }
  let mut done = 0
  while done < count {
    let remaining = count - done
    let take = if remaining < capacity { remaining } else { capacity }
    let lp = left.position(first + done)
    let rp = right.position(other + done)
    let a = left.directory.source.read(lp, take * left.width)
    let b = right.directory.source.read(rp, take * right.width)
    for k in 0..<take {
      let u = k * left.width
      let v = k * right.width
      self.pair(
        { plan_: left.plan(), pos: lp + u, raw: a[u:u + left.width], },
        { plan_: right.plan(), pos: rp + v, raw: b[v:v + right.width], },
        first + done + k,
        other + done + k,
      )
    }
    done += take
  }
}

///|
/// The unmatched tail is known from the row bounds. Only materialize
/// as many individual samples as the caller requested.
fn Counter::tail(
  self : Counter,
  first : Int32,
  stop : Int32,
  on_left : Bool,
) -> Unit {
  let mut i = first
  while i < stop && self.samples.length() < self.options.samples {
    if on_left {
      self.absent(i, -1)
    } else {
      self.absent(-1, i)
    }
    i += 1
  }
  if on_left {
    self.removed += stop - i
  } else {
    self.added += stop - i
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
  compare_tables(left, right, options, None)
}

///|
/// Return one location per sample without another file read. No location
/// exists for an absent row or for equal bytes decoded in different encodings.
pub fn compare_with_offsets(
  left : Table,
  right : Table,
  options~ : Comparison = comparison(),
) -> (Difference, Array[WireChange?]) raise Fault {
  let locations = []
  let result = compare_tables(left, right, options, Some(locations))
  (result, locations)
}

///|
fn compare_tables(
  left : Table,
  right : Table,
  options : Comparison,
  locations : Array[WireChange?]?,
) -> Difference raise Fault {
  options.validate()
  let pairs = compare_layouts(left.plan(), right.plan())
  let counter : Counter = {
    locations,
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
    counter.paired_run(left, right, 0, 0, n)
    counter.tail(n, left.rows, true)
    counter.tail(n, right.rows, false)
  } else {
    let matched = match_rows(
      left,
      right,
      options.keys,
      options.max_rows,
      options.max_key_bytes,
    )
    let mut i = 0
    while i < matched.left.length() {
      let j = matched.left[i]
      if j < 0 {
        counter.absent(i, -1)
        i += 1
      } else {
        // Only coalesce increasing adjacent pairs. Preserve left-hand
        // order and exact right-row IDs through reorderings and gaps.
        let mut length = 1
        while i + length < matched.left.length() &&
              matched.left[i + length] == j + length {
          length += 1
        }
        counter.paired_run(left, right, i, j, length)
        i += length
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
