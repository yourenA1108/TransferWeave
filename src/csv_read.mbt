///|
/// A byte-oriented streaming CSV reader for ASCII-compatible encodings.
/// Both CRLF and LF are accepted. Bare CR is only valid inside quotes.
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct CsvOptions {
  encoding : Encoding
  delimiter : Char
  block : Int32
  max_record : Int32
  max_fields : Int32
}

///|
pub fn csv_options(
  encoding~ : Encoding = Utf8,
  delimiter~ : Char = ',',
  block~ : Int32 = 65536,
  max_record~ : Int32 = 16777216,
  max_fields~ : Int32 = 32767,
) -> CsvOptions {
  { encoding, delimiter, block, max_record, max_fields, }
}

///|
fn CsvOptions::validate(self : CsvOptions) -> Unit raise Fault {
  require(
    self.delimiter == ',' || self.delimiter == '\t' || self.delimiter == ';',
    "csv",
    "unsupported delimiter",
  )
  require(
    self.block > 0 && self.block <= 16777216,
    "csv",
    "invalid reader block size",
  )
  require(
    self.max_record > 0 && self.max_record <= 67108864,
    "csv",
    "invalid record limit",
  )
  require(
    self.max_fields >= 1 && self.max_fields <= 32767,
    "csv",
    "invalid field limit",
  )
}

///|
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct CsvRecord {
  index : Int32
  offset : Int32
  fields : Array[String]
}

///|
priv enum CsvState {
  StartCell
  Unquoted
  Quoted
  ClosingQuote
  CarriageReturn
}

///|
priv struct CsvDecoder {
  options : CsvOptions
  separator : Byte
  visit : (CsvRecord) -> Unit raise Fault
  field : @buffer.Buffer
  mut cells : Array[String]
  mut state : CsvState
  mut record_offset : Int32
  mut field_offset : Int32
  mut records : Int32
}

///|
fn CsvDecoder::new(
  options : CsvOptions,
  start : Int32,
  visit : (CsvRecord) -> Unit raise Fault,
) -> CsvDecoder {
  {
    options,
    separator: options.delimiter.to_int().to_byte(),
    visit,
    field: @buffer.Buffer(),
    cells: [],
    state: StartCell,
    field_offset: start,
    record_offset: start,
    records: 0,
  }
}

///|
fn CsvDecoder::finish_cell(self : CsvDecoder, next : Int32) -> Unit raise Fault {
  require(
    self.cells.length() < self.options.max_fields,
    "csv",
    "too many fields",
    at=self.field_offset,
  )
  let raw = self.field.to_bytes()
  let s = self.options.encoding.decode(raw[:], offset=self.field_offset)
  self.cells.push(s)
  self.field.reset()
  self.field_offset = next
  self.state = StartCell
}

///|
fn CsvDecoder::finish_record(
  self : CsvDecoder,
  next : Int32,
) -> Unit raise Fault {
  self.finish_cell(next)
  let row : CsvRecord = {
    index: self.records,
    offset: self.record_offset,
    fields: self.cells,
  }
  (self.visit)(row)
  self.records += 1
  self.cells = []
  self.record_offset = next
}

///|
fn CsvDecoder::outside(
  self : CsvDecoder,
  b : Byte,
  p : Int32,
) -> Unit raise Fault {
  if b == self.separator {
    self.finish_cell(p + 1)
  } else if b == b'\n' {
    self.finish_record(p + 1)
  } else if b == b'\r' {
    self.state = CarriageReturn
  } else {
    match self.state {
      ClosingQuote =>
        reject("csv", "unexpected character after closing quote", at=p)
      Unquoted if b == b'"' =>
        reject("csv", "quote inside unquoted field", at=p)
      StartCell if b == b'"' => {
        self.state = Quoted
        self.field_offset = p + 1
      }
      _ => {
        self.state = Unquoted
        self.field.write_byte(b)
      }
    }
  }
}

///|
fn CsvDecoder::push(
  self : CsvDecoder,
  chunk : Bytes,
  base : Int32,
) -> Unit raise Fault {
  for i, b in chunk {
    let p = base + i
    require(
      p - self.record_offset < self.options.max_record,
      "csv",
      "record byte limit exceeded",
      at=p,
    )
    match self.state {
      CarriageReturn => {
        require(b == b'\n', "csv", "expected LF after CR", at=p)
        self.finish_record(p + 1)
      }
      Quoted =>
        if b == b'"' {
          self.state = ClosingQuote
        } else {
          self.field.write_byte(b)
        }
      ClosingQuote if b == b'"' => {
        self.field.write_byte(b)
        self.state = Quoted
      }
      _ => self.outside(b, p)
    }
  }
}

///|
fn CsvDecoder::finish(self : CsvDecoder, n : Int32) -> Unit raise Fault {
  match self.state {
    Quoted => reject("csv", "unterminated quote", at=self.field_offset)
    CarriageReturn => reject("csv", "missing final LF", at=n)
    _ => if self.record_offset < n { self.finish_record(n) }
  }
}

///|
pub fn read_csv(
  source : Source,
  visit : (CsvRecord) -> Unit raise Fault,
  options~ : CsvOptions = csv_options(),
) -> Int32 raise Fault {
  options.validate()
  let mut pos = 0
  if options.encoding == Utf8 &&
    source.size >= 3 &&
    source.read(0, 3) == b"\xef\xbb\xbf" {
    pos = 3
  }
  let decoder = CsvDecoder::new(options, pos, visit)
  while pos < source.size {
    let remaining = source.size - pos
    let n = if remaining < options.block { remaining } else { options.block }
    decoder.push(source.read(pos, n), pos)
    pos += n
  }
  decoder.finish(source.size)
  decoder.records
}

///|
/// Strict decimal input. Accept signs, leading zeros, a decimal point
/// and scientific notation. No locale inference or nonfinite spellings.
fn decimal_syntax(s : String) -> Bool {
  let n = s.length()
  let mut i = 0
  if i < n && (s[i] == 43 || s[i] == 45) {
    i += 1
  }
  let mut digits = 0
  while i < n && s[i] >= 48 && s[i] <= 57 {
    i += 1
    digits += 1
  }
  if i < n && s[i] == 46 {
    i += 1
    while i < n && s[i] >= 48 && s[i] <= 57 {
      digits += 1
      i += 1
    }
  }
  if digits == 0 {
    return false
  }
  if i < n && (s[i] == 69 || s[i] == 101) {
    i += 1
    if i < n && (s[i] == 43 || s[i] == 45) {
      i += 1
    }
    let begin = i
    while i < n && s[i] >= 48 && s[i] <= 57 {
      i += 1
    }
    if begin == i {
      return false
    }
  }
  i == n
}

///|
fn nonzero_significand(s : String) -> Bool {
  for c in s {
    if c == 'e' || c == 'E' {
      break
    }
    if c >= '1' && c <= '9' {
      return true
    }
  }
  false
}

///|
pub fn parse_numeric(
  s : String,
  blank_missing~ : Bool = false,
) -> Value raise Fault {
  let text = s.trim().to_owned()
  if text == "." || (text == "" && blank_missing) {
    return Missing('.')
  }
  if text.length() == 2 && text[0] == 46 {
    let tag = text[1].to_int()
    if tag != 46 && valid_code(tag) {
      return Missing(tag.to_char().unwrap())
    }
  }
  require(
    text.length() <= 128 && decimal_syntax(text),
    "numeric",
    "invalid decimal or SAS missing tag",
  )
  let x = @string.parse_double(text[:]) catch {
    _ => reject("numeric", "unrepresentable decimal")
  }
  require(
    !x.is_nan() && !x.is_inf() && !(x == 0.0 && nonzero_significand(text)),
    "numeric",
    "overflow or underflow",
  )
  check_decimal_identity(text, x)
  ignore(encode_number(Number(x)))
  Number(x)
}
