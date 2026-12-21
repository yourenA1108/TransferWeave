///|
/// Normalize the decimal spelling without first rounding to binary64.
/// The value is an integer coefficient times a power of ten. Trailing
/// zeros, decimal points and exponent notation do not affect identity.
fn decimal_parts(raw : String) -> (String, Int32) raise Fault {
  require(
    raw.length() <= 128 && decimal_syntax(raw),
    "precision",
    "invalid decimal token",
  )
  let s = raw.to_lower()
  let (body, exponent) = match s.split_once("e") {
    None => (s, 0)
    Some((a, b)) => {
      let negative = b.has_prefix("-")
      let digits = if negative || b.has_prefix("+") { b[1:] } else { b }
      let magnitude = decimal(digits.to_owned(), 10000, "exponent")
      (a.to_owned(), if negative { -magnitude } else { magnitude })
    }
  }
  let negative = body.has_prefix("-")
  let unsigned = if negative || body.has_prefix("+") {
    body[1:].to_owned()
  } else {
    body
  }
  let (digits, scale) = match unsigned.split_once(".") {
    None => (unsigned, exponent)
    Some((left, right)) =>
      (left.to_owned() + right.to_owned(), exponent - right.length())
  }
  let nonzero = digits.trim_start(chars="0")
  if nonzero.is_empty() {
    return ("0", 0)
  }
  let coefficient = nonzero.trim_end(chars="0")
  let zeros = nonzero.length() - coefficient.length()
  let sign = if negative { "-" } else { "" }
  (sign + coefficient.to_owned(), scale + zeros)
}

///|
/// For magnitudes >= 2^53, binary64's shortest representation can be a
/// decimal integer *different* from the one actually stored. Derive the
/// exact integer from the significand and exponent before accepting an ID.
fn stable_decimal(x : Double) -> String {
  if x.abs() < 9007199254740992.0 || x.is_inf() || x.is_nan() {
    return x.to_string()
  }
  let bits = x.abs().reinterpret_as_int64()
  let e = (bits >> 52).to_int() - 1023
  let m = (bits & 0x000fffffffffffffL) | 0x0010000000000000L
  let integer = @bigint.BigInt::from_int64(m) << (e - 52)
  let sign = if x < 0.0 { "-" } else { "" }
  sign + integer.to_string()
}

///|
/// Fractional values use the shortest round-trip spelling, with decimal
/// point placement, redundant zeros and scientific notation normalized.
fn check_decimal_identity(raw : String, x : Double) -> Unit raise Fault {
  require(
    decimal_parts(raw) == decimal_parts(stable_decimal(x)),
    "precision",
    "literal changes on binary64 conversion; use a character field to preserve exact digits",
  )
}

///|
fn literal_number(v : Json) -> Double raise Fault {
  let x = as_double(v, "literal")
  if v is Number(_, repr=Some(raw)) {
    check_decimal_identity(raw, x)
  }
  x
}

///|
fn integer_fields(j : Json) -> Unit raise Fault {
  match j {
    Number(_, repr=Some(raw)) =>
      ignore(decimal(raw, 2147483647, "dictionary integer"))
    Object(obj) =>
      for _, v in obj {
        integer_fields(v)
      }
    Array(xs) =>
      for v in xs {
        integer_fields(v)
      }
    _ => ()
  }
}
