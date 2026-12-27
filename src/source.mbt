///|
/// A stable, seekable byte source. Each callback must return exactly n bytes.
pub struct Source {
  size : Int32
  priv fetch : (Int32, Int32) -> Bytes raise Fault
  block : Int32
}

///|
pub fn Source::new(
  size : Int32,
  fetch : (Int32, Int32) -> Bytes raise Fault,
  block~ : Int32 = 65536,
) -> Source raise Fault {
  require(size >= 0, "size", "negative input length")
  require(block >= 1 && block <= 16777216, "block", "invalid block size")
  { size, fetch, block, }
}

///|
pub fn Source::bytes(b : Bytes) -> Source {
  { size: b.length(), block: 65536, fetch: (p, n) => b[p:p + n].to_owned(), }
}

///|
fn Source::part(self : Source, p : Int32, n : Int32) -> Bytes raise Fault {
  let b = (self.fetch)(p, n)
  require(
    b.length() == n,
    "short-read",
    "expected \{n}, received \{b.length()}",
    at=p,
  )
  b
}

///|
pub fn Source::read(self : Source, p : Int32, n : Int32) -> Bytes raise Fault {
  span(p, n, self.size)
  if n == 0 {
    return b""
  }
  if n <= self.block {
    return self.part(p, n)
  }
  let out = @buffer.Buffer(capacity=n)
  let mut i = 0
  while i < n {
    let k = if n - i < self.block { n - i } else { self.block }
    out.write_bytesview(self.part(p + i, k)[:])
    i += k
  }
  out.to_bytes()
}

///|
pub fn Source::window(
  self : Source,
  p : Int32,
  n : Int32,
) -> Source raise Fault {
  span(p, n, self.size)
  { size: n, block: self.block, fetch: (pos, len) => self.read(p + pos, len), }
}

///|
priv struct Cursor {
  source : Source
  mut pos : Int32
}

///|
fn Cursor::take(self : Cursor, n : Int32) -> Bytes raise Fault {
  let b = self.source.read(self.pos, n)
  self.pos += n
  b
}

///|
fn Cursor::align(self : Cursor) -> Unit raise Fault {
  let at = self.pos
  let pad = self.take(padding(at))
  require(
    strip_right(pad[:]).is_empty(),
    "padding",
    "expected ASCII spaces",
    at~,
  )
}

///|
fn word(b : Bytes, i : Int32) -> Int32 {
  b[i].to_int() * 256 + b[i + 1].to_int()
}

///|
fn dword(b : Bytes, i : Int32) -> Int32 {
  (word(b, i) << 16) | word(b, i + 2)
}

///|
fn fixed(
  b : Bytes,
  i : Int32,
  n : Int32,
  enc~ : Encoding = Ascii,
) -> String raise Fault {
  let mut stop = i + n
  while stop > i && (b[stop - 1] == b' ' || b[stop - 1] == b'\x00') {
    stop -= 1
  }
  enc.decode(b[i:stop], offset=i)
}

///|
fn record_id(b : Bytes, at : Int32) -> String raise Fault {
  require(
    b[:20].equal_to_bytes(b"HEADER RECORD*******") &&
    b[28:48].equal_to_bytes(b"HEADER RECORD!!!!!!!"),
    "header",
    "missing record signature",
    at~,
  )
  fixed(b, 20, 8)
}

///|
fn Cursor::record(self : Cursor, tag : String) -> Bytes raise Fault {
  let at = self.pos
  let b = self.take(80)
  let found = record_id(b, at)
  require(found == tag, "record", "expected \{tag}, found \{found}", at~)
  b
}

///|
/// Candidate counts are bounded by the last physical record. An all-space
/// observation can be meaningful, even in an IBM numeric column.
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct RowBounds {
  minimum : Int32
  maximum : Int32
  declared : Int32?
}

///|
fn row_bounds(
  source : Source,
  start : Int32,
  width : Int32,
  declared : Int32?,
) -> RowBounds raise Fault {
  let n = source.size - start
  let tail = if n == 0 { b"" } else { source.read(source.size - 80, 80) }
  let pad = tail.length() - strip_right(tail[:]).length()
  let available = if pad == 80 { 79 } else { pad }
  let actual = n - available
  let minimum = if actual == 0 { 0 } else { 1 + (actual - 1) / width }
  let maximum = n / width
  require(
    minimum <= maximum,
    "truncated",
    "incomplete last observation or non-blank padding",
    at=start + maximum * width,
  )
  if declared is Some(count) {
    require(
      count >= minimum && count <= maximum,
      "row-count",
      "declared \{count}, plausible range \{minimum}..\{maximum}",
      at=start,
    )
  }
  { minimum, maximum, declared, }
}

///|
fn RowBounds::resolve(self : RowBounds, rows : Int32?) -> Int32 raise Fault {
  if rows is Some(n) {
    require(
      n >= self.minimum &&
      n <= self.maximum &&
      (self.declared == None || self.declared == Some(n)),
      "row-count",
      "row hint \{n} disagrees with input",
    )
    return n
  }
  if self.declared is Some(n) {
    return n
  }
  require(
    self.minimum == self.maximum,
    "ambiguous",
    "possible counts \{self.minimum}..\{self.maximum}, provide rows",
  )
  self.minimum
}

///|
/// Undeclared V5 data has no length delimiter. Refuse possible additional members.
/// The explicit single_dataset option allows callers with out-of-band provenance
/// to skip this pass for range-backed sources.
fn check_single(source : Source, start : Int32) -> Unit raise Fault {
  let mut pos = start
  while pos < source.size {
    let n = if source.size - pos > 64000 { 64000 } else { source.size - pos }
    let b = source.read(pos, n)
    for i = 0; i < n; i = i + 80 {
      if b[i] == b'H' &&
        (
          b[i:].has_prefix(b"HEADER RECORD*******MEMBER  HEADER RECORD!!!!!!!") ||
          b[i:].has_prefix(b"HEADER RECORD*******MEMBV8  HEADER RECORD!!!!!!!") ||
          b[i:].has_prefix(b"HEADER RECORD*******LIBRARY HEADER RECORD!!!!!!!") ||
          b[i:].has_prefix(b"HEADER RECORD*******LIBV8   HEADER RECORD!!!!!!!")
        ) {
        reject("multiple", "possible second dataset", at=pos + i)
      }
    }
    pos += n
  }
}
