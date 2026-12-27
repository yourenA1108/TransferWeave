///|
#derive(Eq, ToJson, @debug.Debug)
pub(all) enum JoinMode {
  Inner
  Left
  Full
  RequireBoth
}

///|
#derive(@debug.Debug)
pub(all) struct JoinOptions {
  keys : Array[String]
  mode : JoinMode
  right_prefix : String
  indicator : String?
  dataset : String?
  max_rows : Int32
  max_key_bytes : Int32
}

///|
pub fn join_options(
  keys : Array[String],
  mode~ : JoinMode = RequireBoth,
  right_prefix~ : String = "",
  indicator? : String,
  dataset? : String,
  max_rows~ : Int32 = 1000000,
  max_key_bytes~ : Int32 = 67108864,
) -> JoinOptions {
  {
    keys: keys.copy(),
    mode,
    right_prefix,
    indicator,
    dataset,
    max_rows,
    max_key_bytes,
  }
}

///|
#derive(ToJson, Eq, @debug.Debug)
pub(all) struct JoinCounts {
  matched : Int32
  left_only : Int32
  right_only : Int32
  written : Int32
}

///|
pub struct JoinPlan {
  priv a : Table
  priv b : Table
  priv mode : JoinMode
  priv mapping : Matching
  priv output : Layout
  priv right_key : Map[Int32, Int32]
  priv extras : Array[Int32]
  priv indicator : Bool
  counts : JoinCounts
}

///|
/// Both sides must have unique nonmissing keys. Fail before output
/// if the user did not explicitly choose how to handle unmatched rows.
pub fn plan_join(
  a : Table,
  b : Table,
  options : JoinOptions,
) -> JoinPlan raise Fault {
  let left = a.plan().meta
  let right = b.plan().meta
  require(
    left.encoding == right.encoding,
    "encoding",
    "transcode inputs before joining",
  )
  let x = key_ids(a, options.keys)
  let y = key_ids(b, options.keys)
  let right_key : Map[Int32, Int32] = Map([])
  let exclude : Map[Int32, Bool] = Map([])
  let fields = left.fields.copy()
  for k, i in x {
    let j = y[k]
    let u = left.fields[i]
    let v = right.fields[j]
    require(
      u.kind == v.kind && u.format == v.format && u.informat == v.informat,
      "key",
      "storage kind or interpretation differs for \{u.name}",
    )
    right_key[i] = j
    exclude[j] = true
    if options.mode == Full && v.width > u.width {
      fields[i] = { ..u, width: v.width, }
    }
  }
  let extras = []
  for j, f in right.fields {
    if exclude.contains(j) {
      continue
    }
    let name = options.right_prefix + f.name
    fields.push({ ..f, name, })
    extras.push(j)
  }
  if options.indicator is Some(name) {
    fields.push(character(name, 5, label="Key membership (left, right, both)"))
  }
  let dataset = options.dataset.unwrap_or(left.dataset)
  let output = layout({ ..left, dataset, fields, version: V8, })
  let mode = options.mode
  let mapping = match_rows(
    a,
    b,
    options.keys,
    options.max_rows,
    options.max_key_bytes,
  )
  let left_only = mapping.unmatched
  let matched = a.rows - left_only
  let right_only = b.rows - matched
  let written = match mode {
    Inner => matched
    Left => a.rows
    Full => plus(a.rows, right_only)
    RequireBoth => {
      require(
        left_only == 0 && right_only == 0,
        "unmatched",
        "\{left_only} left-only and \{right_only} right-only keys",
      )
      matched
    }
  }
  ignore(times(written, output.width))
  {
    a,
    b,
    mode,
    mapping,
    output,
    right_key,
    extras,
    indicator: options.indicator != None,
    counts: { matched, left_only, right_only, written, },
  }
}

///|
pub fn JoinPlan::schema(self : JoinPlan) -> Schema {
  self.output.snapshot()
}

///|
fn emit_cell(
  out : @buffer.Buffer,
  field : Field,
  row : Observation,
  id : Int32,
) -> Unit raise Fault {
  ignore(row.get(id))
  copy_widened(out, field, row.cell(id))
}

///|
fn JoinPlan::assemble(
  self : JoinPlan,
  i : Int32,
  j : Int32,
) -> Bytes raise Fault {
  let out = @buffer.Buffer(capacity=self.output.width)
  let right = if j >= 0 { Some(self.b.observation(j)) } else { None }
  let n = self.a.plan().offsets.length()
  let fields = self.output.meta.fields
  if i >= 0 {
    let left = self.a.observation(i)
    for k in 0..<n {
      emit_cell(out, fields[k], left, k)
    }
  } else {
    guard right is Some(row) else { reject("join", "both inputs absent") }
    for k in 0..<n {
      match self.right_key.get(k) {
        Some(id) => emit_cell(out, fields[k], row, id)
        None => put_missing(out, fields[k])
      }
    }
  }
  for k, id in self.extras {
    match right {
      Some(row) => emit_cell(out, fields[n + k], row, id)
      None => put_missing(out, fields[n + k])
    }
  }
  if self.indicator {
    ascii_field(
      out,
      if i < 0 {
        "right"
      } else if j < 0 {
        "left"
      } else {
        "both"
      },
      5,
    )
  }
  out.to_bytes()
}

///|
pub fn JoinPlan::write_to(
  self : JoinPlan,
  sink : (Bytes) -> Unit raise Fault,
) -> Unit raise Fault {
  let w = Writer::new(self.output.meta, self.counts.written, sink)
  for i, j in self.mapping.left {
    if j < 0 && self.mode == Inner {
      continue
    }
    w.copy_rows(self.assemble(i, j))
  }
  if self.mode == Full {
    for j, i in self.mapping.right {
      if i < 0 {
        w.copy_rows(self.assemble(-1, j))
      }
    }
  }
  w.finish()
}

///|
pub fn join(a : Table, b : Table, options : JoinOptions) -> Bytes raise Fault {
  let plan = plan_join(a, b, options)
  let out = @buffer.Buffer()
  plan.write_to(b => out.write_bytesview(b[:]))
  out.to_bytes()
}
