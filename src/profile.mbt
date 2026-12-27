///|
/// Numeric summaries exclude all SAS missing codes. The exact missing
/// histogram and wire precision report remain available separately.
#derive(ToJson, Eq, @debug.Debug)
pub(all) struct NumericSummary {
  minimum : Double
  maximum : Double
  mean : Double
  sample_deviation : Double?
  zero_count : Int32
  negative_count : Int32
  integral_count : Int32
  exact_integral_count : Int32
  inexact_binary64 : Int32
}

///|
#derive(ToJson, Eq, @debug.Debug)
pub(all) struct TextSummary {
  shortest_bytes : Int32
  longest_bytes : Int32
  longest_chars : Int32
  non_ascii : Int32
  control_chars : Int32
  at_capacity : Int32
}

///|
#derive(ToJson, Eq, @debug.Debug)
pub(all) struct Frequency {
  value : Value
  rounded_hex : String?
  count : Int32
}

///|
#derive(ToJson, Eq, @debug.Debug)
pub(all) struct FieldProfile {
  name : String
  present : Int32
  missing : Int32
  missing_codes : Map[String, Int32]
  numbers : NumericSummary?
  text : TextSummary?
  categories : Array[Frequency]?
  categories_overflow : Bool
  minimum_width : Int32
}

///|
#derive(ToJson, Eq, @debug.Debug)
pub(all) struct GroupProfile {
  keys : Array[Value]
  rounded_key_hex : Map[String, String]
  rows : Int32
  fields : Array[FieldProfile]
}

///|
#derive(ToJson, Eq, @debug.Debug)
pub(all) struct Profile {
  scan : ScanResult
  group_by : Array[String]
  groups : Array[GroupProfile]
}

///|
#derive(@debug.Debug)
pub(all) struct ProfileOptions {
  group_by : Array[String]
  max_groups : Int32
  max_categories : Int32
  max_entries : Int32
  max_bytes : Int32
}

///|
pub fn profile_options(
  group_by~ : Array[String] = [],
  max_groups~ : Int32 = 1000,
  max_categories~ : Int32 = 0,
  max_entries~ : Int32 = 100000,
  max_bytes~ : Int32 = 33554432,
) -> ProfileOptions {
  {
    group_by: group_by.copy(),
    max_groups,
    max_categories,
    max_entries,
    max_bytes,
  }
}

///|
priv struct Moments {
  mut low : Double
  mut high : Double
  mut mean : Double
  mut m2 : Double
  mut zeros : Int32
  mut negatives : Int32
  mut integers : Int32
  mut exact_integers : Int32
  mut rounded : Int32
}

///|
fn Moments::new() -> Moments {
  {
    low: 0.0,
    high: 0.0,
    mean: 0.0,
    m2: 0.0,
    zeros: 0,
    negatives: 0,
    integers: 0,
    exact_integers: 0,
    rounded: 0,
  }
}

///|
fn Moments::add(self : Moments, n : Int32, x : Double, raw : BytesView) -> Unit {
  if n == 1 || x < self.low {
    self.low = x
  }
  if n == 1 || x > self.high {
    self.high = x
  }
  if x == 0.0 {
    self.zeros += 1
  }
  if x < 0.0 {
    self.negatives += 1
  }
  let bits = x.abs().reinterpret_as_int64()
  let power = (bits >> 52).to_int() - 1023
  let integral = x == 0.0 ||
    power >= 52 ||
    (power >= 0 && bits << (12 + power) == 0L)
  if integral {
    self.integers += 1
  }
  let delta = x - self.mean
  self.mean += delta / n.to_double()
  self.m2 += delta * (x - self.mean)
  // An inexact 8-byte value has nonzero bits in its last nibble.
  // Its exact fractional part vanishes only for a nonnegative scale.
  if rounding_direction(raw) != 0 {
    self.rounded += 1
    if (raw[0].to_int() & 127) >= 64 + 14 {
      self.exact_integers += 1
    }
  } else if integral {
    self.exact_integers += 1
  }
}

///|
fn Moments::summary(self : Moments, n : Int32) -> NumericSummary {
  let sample_deviation = if n < 2 {
    None
  } else {
    Some((self.m2 / (n - 1).to_double()).sqrt())
  }
  {
    minimum: self.low,
    maximum: self.high,
    mean: self.mean,
    sample_deviation,
    zero_count: self.zeros,
    negative_count: self.negatives,
    integral_count: self.integers,
    exact_integral_count: self.exact_integers,
    inexact_binary64: self.rounded,
  }
}

///|
priv struct TextStats {
  mut shortest : Int32
  mut longest : Int32
  mut chars : Int32
  mut non_ascii : Int32
  mut controls : Int32
  mut full : Int32
}

///|
fn TextStats::new() -> TextStats {
  { shortest: 32767, longest: 0, chars: 0, non_ascii: 0, controls: 0, full: 0, }
}

///|
fn TextStats::add(self : TextStats, s : String, raw : BytesView) -> Unit {
  let n = strip_right(raw).length()
  if n < self.shortest {
    self.shortest = n
  }
  if n > self.longest {
    self.longest = n
  }
  if n == raw.length() {
    self.full += 1
  }
  let mut non_ascii = false
  let mut control = false
  let mut chars = 0
  for c in s {
    chars += 1
    if c.to_int() > 127 {
      non_ascii = true
    }
    if c.to_int() < 32 || c.to_int() == 127 {
      control = true
    }
  }
  if chars > self.chars {
    self.chars = chars
  }
  if non_ascii {
    self.non_ascii += 1
  }
  if control {
    self.controls += 1
  }
}

///|
fn TextStats::summary(self : TextStats) -> TextSummary {
  {
    shortest_bytes: self.shortest,
    longest_bytes: self.longest,
    longest_chars: self.chars,
    non_ascii: self.non_ascii,
    control_chars: self.controls,
    at_capacity: self.full,
  }
}

///|
priv struct StorageBudget {
  mut entries : Int32
  mut bytes : Int32
}

///|
fn StorageBudget::charge(
  self : StorageBudget,
  n : Int32,
  bytes : Int32,
) -> Unit raise Fault {
  require(
    self.entries >= n && self.bytes >= bytes,
    "profile-limit",
    "profile group or frequency budget exhausted",
  )
  self.entries -= n
  self.bytes -= bytes
}

///|
priv struct Tally {
  field : Field
  counts : Map[String, Int32]
  frequencies : Map[String, Frequency]
  moments : Moments
  strings : TextStats
  mut present : Int32
  mut missing : Int32
  mut minimum_width : Int32
  mut overflow : Bool
  mut retained : Int32
}

///|
fn Tally::new(f : Field) -> Tally {
  {
    field: f,
    counts: Map([]),
    frequencies: Map([]),
    moments: Moments::new(),
    strings: TextStats::new(),
    present: 0,
    missing: 0,
    minimum_width: if f.kind == Numeric {
      2
    } else {
      1
    },
    overflow: false,
    retained: 0,
  }
}

///|
fn Tally::categorize(
  self : Tally,
  value : Value,
  raw : BytesView,
  cap : Int32,
  budget : StorageBudget,
) -> Unit raise Fault {
  if cap == 0 || self.overflow {
    return
  }
  let wire = rounded_hex(value, raw)
  let key = match wire {
    None => Json(value).stringify()
    Some(hex) => "IBM:" + hex
  }
  match self.frequencies.get(key) {
    Some(old) => self.frequencies[key] = { ..old, count: old.count + 1, }
    None => {
      if self.frequencies.length() >= cap {
        self.overflow = true
        budget.entries += self.frequencies.length()
        budget.bytes += self.retained
        self.frequencies.clear()
        return
      }
      let size = key.length() * 2 + (if wire == None { 0 } else { 32 })
      budget.charge(1, size)
      self.retained += size
      self.frequencies[key] = { value, count: 1, rounded_hex: wire, }
    }
  }
}

///|
fn Tally::add(
  self : Tally,
  value : Value,
  raw : BytesView,
  cap : Int32,
  budget : StorageBudget,
) -> Unit raise Fault {
  if value.is_missing() {
    self.missing += 1
    let code = if self.field.kind == Character {
      "blank"
    } else {
      value.render()
    }
    self.counts[code] = self.counts.get_or_default(code, 0) + 1
    return
  }
  self.present += 1
  self.categorize(value, raw, cap, budget)
  let required = match value {
    Number(x) => {
      self.moments.add(self.present, x, raw)
      compact_numeric(raw)
    }
    Text(s) => {
      self.strings.add(s, raw)
      strip_right(raw).length()
    }
    Missing(_) => reject("profile", "unexpected missing after classification")
  }
  if required > self.minimum_width {
    self.minimum_width = required
  }
}

///|
fn Tally::finish(self : Tally, cap : Int32) -> FieldProfile {
  let numbers = if self.present > 0 && self.field.kind == Numeric {
    Some(self.moments.summary(self.present))
  } else {
    None
  }
  let text = if self.present > 0 && self.field.kind == Character {
    Some(self.strings.summary())
  } else {
    None
  }
  let categories = if self.overflow || cap == 0 {
    None
  } else {
    let keys = self.frequencies.keys().to_array()
    keys.sort()
    let list = keys.map(k => self.frequencies[k])
    list.sort_by((a, b) => b.count.compare(a.count))
    Some(list)
  }
  {
    name: self.field.name,
    present: self.present,
    missing: self.missing,
    missing_codes: self.counts,
    numbers,
    text,
    categories,
    categories_overflow: self.overflow,
    minimum_width: self.minimum_width,
  }
}

///|
priv struct Bucket {
  keys : Array[Value]
  rounded_key_hex : Map[String, String]
  fields : Array[Tally]
  mut rows : Int32
}

///|
fn Bucket::new(
  keys : Array[Value],
  rounded_key_hex : Map[String, String],
  selected : Schema,
  budget : StorageBudget,
  bytes : Int32,
) -> Bucket raise Fault {
  budget.charge(selected.fields.length() + keys.length(), bytes)
  {
    keys,
    rounded_key_hex,
    fields: selected.fields.map(f => Tally::new(f)),
    rows: 0,
  }
}

///|
fn Bucket::finish(self : Bucket, cap : Int32) -> GroupProfile {
  {
    keys: self.keys,
    rounded_key_hex: self.rounded_key_hex,
    rows: self.rows,
    fields: self.fields.map(t => t.finish(cap)),
  }
}

///|
pub fn Table::profile(
  self : Table,
  q : Query,
  options~ : ProfileOptions = profile_options(),
) -> Profile raise Fault {
  let plan = self.prepare(q)
  require(
    options.max_groups >= 1 && options.max_groups <= 100000,
    "profile-limit",
    "invalid group limit",
  )
  require(
    options.max_categories >= 0 && options.max_categories <= 100000,
    "profile-limit",
    "invalid category limit",
  )
  require(
    options.max_entries > 0 && options.max_bytes > 0,
    "profile-limit",
    "invalid entry or byte limit",
  )
  let budget : StorageBudget = {
    entries: options.max_entries,
    bytes: options.max_bytes,
  }
  let grouping = options.group_by.copy()
  let ids = if grouping.is_empty() {
    []
  } else {
    self.plan().selection(grouping)
  }
  let buckets : Array[Bucket] = []
  let index : Map[String, Int32] = Map([])
  if ids.is_empty() {
    buckets.push(Bucket::new([], Map([]), plan.output, budget, 0))
    index[""] = 0
  }
  let scan = plan.walk((_, row) => {
    let keys = ids.map(i => row.get(i))
    let rounded : Map[String, String] = Map([])
    let mut extra = 0
    for j, id in ids {
      if rounded_hex(keys[j], row.cell(id)) is Some(hex) {
        rounded[grouping[j]] = hex
        extra += hex.length() * 2
      }
    }
    let key = if keys.is_empty() {
      ""
    } else if extra == 0 {
      Json(keys).stringify()
    } else {
      Json(keys).stringify() + Json(rounded).stringify()
    }
    let k = match index.get(key) {
      Some(k) => k
      None => {
        let k = buckets.length()
        require(k < options.max_groups, "profile-limit", "too many groups")
        buckets.push(
          Bucket::new(
            keys,
            rounded,
            plan.output,
            budget,
            key.length() * 2 + extra,
          ),
        )
        index[key] = k
        k
      }
    }
    let bucket = buckets[k]
    bucket.rows += 1
    for j, i in plan.ids {
      bucket.fields[j].add(
        row.get(i),
        row.cell(i),
        options.max_categories,
        budget,
      )
    }
    true
  })
  {
    scan,
    group_by: grouping,
    groups: buckets.map(g => g.finish(options.max_categories)),
  }
}

///|
fn profile_job(p : Params, t : Table) -> Json raise Fault {
  let q = p.query()
  let options = profile_options(
    group_by=p.names("group_by"),
    max_groups=p.size("max_groups", 1000),
    max_categories=p.size("max_categories", 0),
    max_entries=p.size("max_entries", 100000),
    max_bytes=p.size("max_bytes", 33554432),
  )
  p.done()
  Json(t.profile(q, options~))
}
