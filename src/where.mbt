///|
/// Stored numeric comparisons break binary64 ties using the source bytes.
/// Standalone Value comparisons have no wire data. Missing numbers are ordered
/// ._ < . < .A < ... < .Z < finite numbers, as in SAS.
#derive(Eq, ToJson, @debug.Debug)
pub(all) enum Relation {
  Equal
  NotEqual
  Less
  AtMost
  Greater
  AtLeast
}

///|
#derive(ToJson, @debug.Debug)
pub(all) enum Predicate {
  Always
  Check(String, Relation, Value)
  Between(String, Value, Value)
  OneOf(String, Array[Value])
  IsMissing(String)
  StartsWith(String, String)
  Contains(String, String)
  CompareFields(String, Relation, String)
  All(Array[Predicate])
  Any(Array[Predicate])
  Negate(Predicate)
}

///|
fn missing_order(c : Char) -> Int32 {
  match c {
    '_' => 0
    '.' => 1
    _ => c.to_int() - 63
  }
}

///|
pub fn Value::is_missing(self : Value) -> Bool {
  match self {
    Missing(_) | Text("") => true
    _ => false
  }
}

///|
fn Value::check(self : Value, kind : Kind) -> Unit raise Fault {
  match (kind, self) {
    (Numeric, Number(x)) =>
      require(!x.is_nan() && !x.is_inf(), "number", "expected finite number")
    (Numeric, Missing(c)) =>
      require(valid_code(c.to_int()), "missing", "unknown tag")
    (Character, Text(_)) => ()
    _ => reject("type", "predicate and column kinds differ")
  }
}

///|
fn order(a : Value, b : Value) -> Int32 raise Fault {
  match (a, b) {
    (Number(x), Number(y)) => x.compare(y)
    (Text(x), Text(y)) => x.compare(y)
    (Missing(x), Missing(y)) => missing_order(x).compare(missing_order(y))
    (Missing(_), Number(_)) => -1
    (Number(_), Missing(_)) => 1
    _ => reject("type", "incompatible operands")
  }
}

///|
pub fn Value::matches(
  self : Value,
  relation : Relation,
  other : Value,
) -> Bool raise Fault {
  let kind : Kind = match self {
    Text(_) => Character
    _ => Numeric
  }
  self.check(kind)
  other.check(kind)
  relation.accepts(order(self, other))
}

///|
fn Relation::accepts(self : Relation, cmp : Int32) -> Bool {
  match self {
    Equal => cmp == 0
    NotEqual => cmp != 0
    Less => cmp < 0
    AtMost => cmp <= 0
    Greater => cmp > 0
    AtLeast => cmp >= 0
  }
}

///|
priv enum Condition {
  Pass
  Literal(Int32, Relation, Value)
  InRange(Int32, Value, Value)
  Choices(Int32, Array[Value])
  Empty(Int32)
  Prefix(Int32, String)
  Substring(Int32, String)
  Pair(Int32, Relation, Int32)
  Every(Array[Condition])
  Either(Array[Condition])
  Invert(Condition)
}

///|
priv struct Compiler {
  plan_ : Layout
  mut nodes : Int32
}

///|
fn Compiler::text_column(self : Compiler, name : String) -> Int32 raise Fault {
  let i = self.plan_.column(name)
  require(
    self.plan_.meta.fields[i].kind == Character,
    "predicate",
    "text column required for \{name}",
  )
  i
}

///|
fn Compiler::compile(
  self : Compiler,
  p : Predicate,
  depth : Int32,
) -> Condition raise Fault {
  self.nodes += 1
  require(
    depth <= 48 && self.nodes <= 4096,
    "predicate",
    "predicate tree exceeds limits",
  )
  let l = self.plan_
  match p {
    Always => Pass
    Check(name, op, x) => {
      let i = l.column(name)
      x.check(l.meta.fields[i].kind)
      Literal(i, op, x)
    }
    Between(name, lo, hi) => {
      let i = l.column(name)
      let kind = l.meta.fields[i].kind
      lo.check(kind)
      hi.check(kind)
      require(order(lo, hi) <= 0, "range", "lower bound exceeds upper bound")
      InRange(i, lo, hi)
    }
    OneOf(name, values) => {
      let i = l.column(name)
      let kind = l.meta.fields[i].kind
      require(values.length() <= 4096, "predicate", "too many alternatives")
      for x in values {
        x.check(kind)
      }
      Choices(i, values.copy())
    }
    IsMissing(name) => Empty(l.column(name))
    StartsWith(name, s) => Prefix(self.text_column(name), s)
    Contains(name, s) => Substring(self.text_column(name), s)
    CompareFields(a, op, b) => {
      let i = l.column(a)
      let j = l.column(b)
      require(
        l.meta.fields[i].kind == l.meta.fields[j].kind,
        "type",
        "incompatible fields \{a} and \{b}",
      )
      Pair(i, op, j)
    }
    Negate(child) => Invert(self.compile(child, depth + 1))
    All(children) => Every(children.map(c => self.compile(c, depth + 1)))
    Any(children) => Either(children.map(c => self.compile(c, depth + 1)))
  }
}

///|
priv struct Observation {
  plan_ : Layout
  raw : BytesView
  pos : Int32
}

///|
fn Observation::cell(self : Observation, i : Int32) -> BytesView {
  let off = self.plan_.offsets[i]
  let f = self.plan_.meta.fields[i]
  self.raw[off:off + f.width]
}

///|
fn Observation::get(self : Observation, i : Int32) -> Value raise Fault {
  let f = self.plan_.meta.fields[i]
  f.decode(
    self.cell(i),
    self.plan_.meta.encoding,
    self.pos + self.plan_.physical[i],
  )
}

///|
fn Observation::matches(self : Observation, c : Condition) -> Bool raise Fault {
  match c {
    Pass => true
    Literal(i, op, x) => op.accepts(self.literal_order(i, self.get(i), x))
    InRange(i, a, b) => {
      let v = self.get(i)
      self.literal_order(i, v, a) >= 0 && self.literal_order(i, v, b) <= 0
    }
    Choices(i, xs) => {
      let value = self.get(i)
      xs.contains(value) &&
      (!(value is Number(_)) || rounding_direction(self.cell(i)) == 0)
    }
    Empty(i) => self.get(i).is_missing()
    Prefix(i, s) =>
      match self.get(i) {
        Text(t) => t.has_prefix(s[:])
        _ => false
      }
    Substring(i, s) =>
      match self.get(i) {
        Text(t) => t.contains(s[:])
        _ => false
      }
    Pair(i, op, j) => {
      let left = self.get(i)
      let cmp = order(left, self.get(j))
      op.accepts(
        if cmp == 0 {
          compare_tied_cells(left, self.cell(i), self.cell(j))
        } else {
          cmp
        },
      )
    }
    Invert(child) => !self.matches(child)
    Either(children) => {
      for child in children {
        if self.matches(child) {
          return true
        }
      }
      false
    }
    Every(children) => {
      for child in children {
        if !self.matches(child) {
          return false
        }
      }
      true
    }
  }
}
