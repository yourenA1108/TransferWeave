///|
/// Offset is zero based. -1 denotes a value or plan that has no source offset.
#derive(@debug.Debug)
pub suberror Fault {
  Invalid(String, Int32, String)
}

///|
fn[T] reject(code : String, detail : String, at~ : Int32 = -1) -> T raise Fault {
  raise Invalid(code, at, detail)
}

///|
fn require(
  ok : Bool,
  code : String,
  detail : String,
  at~ : Int32 = -1,
) -> Unit raise Fault {
  if !ok {
    reject(code, detail, at~)
  }
}

///|
fn span(start : Int32, n : Int32, total : Int32) -> Unit raise Fault {
  require(
    start >= 0 && n >= 0 && start <= total && n <= total - start,
    "range",
    "need \{n} bytes in \{total}",
    at=start,
  )
}

///|
fn plus(a : Int32, b : Int32) -> Int32 raise Fault {
  require(
    a >= 0 && b >= 0 && a <= 2147483647 - b,
    "size",
    "sum exceeds signed 32-bit limit",
  )
  a + b
}

///|
fn times(a : Int32, b : Int32) -> Int32 raise Fault {
  require(
    a >= 0 && b >= 0 && (b == 0 || a <= 2147483647 / b),
    "size",
    "product exceeds signed 32-bit limit",
  )
  a * b
}

///|
fn padding(n : Int32) -> Int32 {
  (80 - n % 80) % 80
}

///|
#derive(Eq, ToJson, FromJson, @debug.Debug)
pub(all) enum Encoding {
  Ascii
  Latin1
  Windows1252
  Utf8
}

///|
#derive(Eq, ToJson, FromJson, @debug.Debug)
pub(all) enum Version {
  V5
  V8
}

///|
/// Special codes use the actual XPORT byte as a character. Missing('.') is ordinary missing.
#derive(Eq, @debug.Debug)
pub(all) enum Value {
  Number(Double)
  Missing(Char)
  Text(String)
}

///|
/// Preserve the exact integer text for representable binary64 integers.
/// Ordinary JSON number formatting may print a shorter, neighbouring ID.
pub impl ToJson for Value with fn to_json(self) {
  match self {
    Number(n) if n.abs() >= 9007199254740992.0 && !n.is_inf() =>
      Json::array(["Number", Json::number(n, repr=stable_decimal(n))])
    Number(n) => Json::array(["Number", Json(n)])
    Missing(c) => Json::array(["Missing", Json(c)])
    Text(s) => Json::array(["Text", Json(s)])
  }
}

///|
fn valid_code(c : Int32) -> Bool {
  c == 46 || c == 95 || (c >= 65 && c <= 90)
}

///|
fn checked_width(w : Int32) -> Unit raise Fault {
  require(w >= 2 && w <= 8, "numeric-width", "expected 2..8 bytes, got \{w}")
}

///|
/// IBM hexadecimal fractions can carry three more bits than binary64.
/// Convert the complete mantissa once, using round-to-nearest-even.
pub fn decode_number(
  data : BytesView,
  offset~ : Int32 = 0,
) -> Value raise Fault {
  checked_width(data.length())
  let h = data[0].to_int()
  let mut m = 0L
  for i in 1..<data.length() {
    m = (m << 8) | data[i].to_int64()
  }
  if m == 0L {
    if valid_code(h) {
      return Missing(h.to_char().unwrap())
    }
    if h == 0 || h == 128 {
      return Number(0.0)
    }
    reject("mantissa", "invalid zero or missing code \{h}", at=offset)
  }
  require(
    data[1].to_int() >= 16,
    "mantissa",
    "unnormalized IBM fraction",
    at=offset,
  )
  let exp = (h & 127) * 4 - 256 - 8 * (data.length() - 1)
  let scale = ((exp + 1023).to_int64() << 52).reinterpret_as_double()
  let x = m.to_double() * scale
  Number(if h >= 128 { -x } else { x })
}

///|
/// By default, narrowing is permitted only when no bits are discarded.
/// Values outside the normalized IBM exponent range always fail.
pub fn encode_number(
  value : Value,
  width~ : Int32 = 8,
  truncate~ : Bool = false,
) -> Bytes raise Fault {
  checked_width(width)
  match value {
    Text(_) => reject("type", "text in numeric cell")
    Missing(c) => {
      require(valid_code(c.to_int()), "missing", "expected '.', '_' or A..Z")
      Bytes::makei(width, i => {
        if i == 0 {
          c.to_int().to_byte()
        } else {
          b'\x00'
        }
      })
    }
    Number(x) => {
      if x == 0.0 {
        return Bytes::make(width, b'\x00')
      }
      require(!x.is_nan() && !x.is_inf(), "nonfinite", "use Missing for nulls")
      let bits = x.reinterpret_as_int64()
      let e = ((bits >> 52).to_int() & 2047) - 1023
      require(e >= -260 && e <= 251, "exponent", "outside normalized IBM range")
      let fraction = (bits & 0x000fffffffffffffL) | 0x0010000000000000L
      let sig = fraction << (e & 3)
      let cut = 8 * (8 - width)
      if !truncate && sig >> cut << cut != sig {
        reject("precision", "\{x} needs a wider numeric field")
      }
      let header = (e >> 2) + 65 + (if x < 0.0 { 128 } else { 0 })
      Bytes::makei(width, i => {
        if i == 0 {
          header.to_byte()
        } else {
          (sig >> (8 * (7 - i))).to_byte()
        }
      })
    }
  }
}

///|
let west : Array[Int32] = [
  8364, -1, 8218, 402, 8222, 8230, 8224, 8225, 710, 8240, 352, 8249, 338, -1, 381,
  -1, -1, 8216, 8217, 8220, 8221, 8226, 8211, 8212, 732, 8482, 353, 8250, 339, -1,
  382, 376,
]

///|
/// The wire format does not declare a charset. The caller chooses explicitly.
pub fn Encoding::decode(
  self : Encoding,
  data : BytesView,
  offset~ : Int32 = 0,
) -> String raise Fault {
  if self == Utf8 {
    @utf8.decode(data, ignore_bom=false) catch {
      _ => reject("utf8", "invalid byte sequence", at=offset)
    }
  } else {
    let b = StringBuilder()
    for i, v in data {
      let n = v.to_int()
      let u = match self {
        Ascii if n > 127 => -1
        Windows1252 if n >= 128 && n < 160 => west[n - 128]
        _ => n
      }
      require(
        u >= 0,
        "encoding",
        "byte \{n} is undefined in selected encoding",
        at=offset + i,
      )
      b.write_char(u.to_char().unwrap())
    }
    b.to_string()
  }
}

///|
pub fn Encoding::encode(self : Encoding, s : String) -> Bytes raise Fault {
  if self == Utf8 {
    let bytes = @utf8.encode(s)
    require(self.decode(bytes[:]) == s, "unicode", "invalid Unicode string")
    return bytes
  }
  let out = @buffer.Buffer()
  for c in s {
    let n = c.to_int()
    if n < 128 {
      out.write_byte(n.to_byte())
      continue
    }
    match self {
      Latin1 if n <= 255 => out.write_byte(n.to_byte())
      Windows1252 if n >= 160 && n <= 255 => out.write_byte(n.to_byte())
      Windows1252 => {
        guard west.search(n) is Some(k) else {
          reject("encoding", "character \{c} not in windows-1252")
        }
        out.write_byte((128 + k).to_byte())
      }
      _ => reject("encoding", "character \{c} not in selected encoding")
    }
  }
  out.to_bytes()
}

///|
pub fn Value::render(self : Value) -> String {
  match self {
    Number(x) => stable_decimal(x)
    Missing('.') => "."
    Missing(c) => ".\{c}"
    Text(s) => s
  }
}
