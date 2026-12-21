///|
/// Sign of the difference between the exact IBM value and its nearest
/// binary64 value. Called only on validated, finite numeric cells.
/// Shorter fractions fit in binary64. At 56 bits at most three low bits
/// are discarded. A tie rounds to an even retained significand.
fn rounding_direction(raw : BytesView) -> Int32 {
  if raw.length() != 8 {
    return 0
  }
  let high = raw[1].to_int()
  let step = if high >= 128 {
    8
  } else if high >= 64 {
    4
  } else if high >= 32 {
    2
  } else {
    1
  }
  let tail = raw[7].to_int()
  let extra = tail & (step - 1)
  if extra == 0 {
    return 0
  }
  let up = extra * 2 > step || (extra * 2 == step && (tail & step) != 0)
  let sign = if raw[0].to_int() >= 128 { -1 } else { 1 }
  if up {
    -sign
  } else {
    sign
  }
}

///|
/// Distinct converted numbers are already ordered monotonically. For a
/// tie, compare validated normalized magnitudes, extending short mantissas
/// on the right. Nonzero values that tie necessarily have the same sign.
fn compare_tied_cells(x : Value, a : BytesView, b : BytesView) -> Int32 {
  guard x is Number(v) && v != 0.0 else { return 0 }
  for k in 0..<8 {
    let left = if k < a.length() { a[k].to_int() } else { 0 }
    let right = if k < b.length() { b[k].to_int() } else { 0 }
    if left != right {
      return if v < 0.0 { right.compare(left) } else { left.compare(right) }
    }
  }
  0
}

///|
/// Relative to a literal, only a tie needs the original observation.
/// The literal denotes a typed binary64 (including signed zero).
fn Observation::literal_order(
  self : Observation,
  i : Int32,
  v : Value,
  rhs : Value,
) -> Int32 raise Fault {
  let cmp = order(v, rhs)
  if cmp == 0 && v is Number(_) {
    rounding_direction(self.cell(i))
  } else {
    cmp
  }
}

///|
fn rounded_hex(v : Value, raw : BytesView) -> String? {
  if v is Number(_) && rounding_direction(raw) != 0 {
    Some(cell_hex(raw))
  } else {
    None
  }
}
