///|
fn put_word(b : @buffer.Buffer, n : Int32) -> Unit {
  b.write_byte((n >> 8).to_byte())
  b.write_byte(n.to_byte())
}

///|
fn put_fixed(out : @buffer.Buffer, b : Bytes, width : Int32) -> Unit {
  let n = if b.length() > width { width } else { b.length() }
  out.write_bytesview(b[:n])
  blanks(out, width - n)
}

///|
fn ascii_field(out : @buffer.Buffer, s : String, n : Int32) -> Unit {
  put_fixed(out, @utf8.encode(s), n)
}

///|
fn header(
  out : @buffer.Buffer,
  tag : String,
  param~ : String = "000000000000000000000000000000",
) -> Unit {
  out.write_bytesview(b"HEADER RECORD*******"[:])
  ascii_field(out, tag, 8)
  out.write_bytesview(b"HEADER RECORD!!!!!!!"[:])
  ascii_field(out, param, 32)
}

///|
fn left_pad(n : Int32, width : Int32, c : Char) -> String {
  let b = StringBuilder()
  let s = n.to_string()
  for _ in s.length()..<width {
    b.write_char(c)
  }
  b.write_string(s)
  b.to_string()
}

///|
fn write_descriptor(
  out : @buffer.Buffer,
  f : Field,
  index : Int32,
  pos : Int32,
  name : Bytes,
  short_name : Bytes,
  label : Bytes,
  v8 : Bool,
) -> Unit {
  put_word(out, if f.kind == Numeric { 1 } else { 2 })
  put_word(out, 0)
  put_word(out, f.width)
  put_word(out, index + 1)
  put_fixed(out, short_name, 8)
  put_fixed(out, label, 40)
  ascii_field(out, f.format.name, 8)
  put_word(out, f.format.width)
  put_word(out, f.format.decimals)
  put_word(out, if f.right { 1 } else { 0 })
  put_word(out, 0)
  ascii_field(out, f.informat.name, 8)
  put_word(out, f.informat.width)
  put_word(out, f.informat.decimals)
  out.write_int_be(pos)
  if v8 {
    put_fixed(out, name, 32)
    // SAS XPT2LOC uses these NAMESTR lengths to defer long names to
    // LABELV9. SAS LENGTH returns one for an empty, blank-filled field.
    put_word(out, label.length())
    put_word(out, if f.format.name == "" { 1 } else { f.format.name.length() })
    put_word(
      out,
      if f.informat.name == "" {
        1
      } else {
        f.informat.name.length()
      },
    )
    out.write_bytesview(Bytes::make(14, b'\x00')[:])
  } else {
    out.write_bytesview(Bytes::make(52, b'\x00')[:])
  }
}

///|
fn extended_record(
  out : @buffer.Buffer,
  f : Field,
  index : Int32,
  name : Bytes,
  label : Bytes,
  v9 : Bool,
) -> Unit {
  let fmt = if f.format.statement() == "" {
    b" "
  } else {
    @utf8.encode(f.format.statement())
  }
  let inf = if f.informat.statement() == "" {
    b" "
  } else {
    @utf8.encode(f.informat.statement())
  }
  put_word(out, index + 1)
  put_word(out, name.length())
  put_word(out, label.length())
  if v9 {
    put_word(out, fmt.length())
    put_word(out, inf.length())
  }
  out.write_bytesview(name[:])
  out.write_bytesview(label[:])
  if v9 {
    out.write_bytesview(fmt[:])
    out.write_bytesview(inf[:])
  }
}

///|
fn Layout::header_bytes(self : Layout, rows : Int32) -> Bytes raise Fault {
  let s = self.meta
  let out = @buffer.Buffer()
  let v8 = s.version == V8
  let stamp = "01JAN00:00:00:00"
  header(out, if v8 { "LIBV8" } else { "LIBRARY" })
  ascii_field(out, "SAS     SAS     SASLIB  9.4     MoonBit", 64)
  ascii_field(out, stamp, 16)
  ascii_field(out, stamp, 80)
  header(
    out,
    if v8 {
      "MEMBV8"
    } else {
      "MEMBER"
    },
    param="000000000000000001600000000140",
  )
  header(out, if v8 { "DSCPTV8" } else { "DSCRPTR" })
  ascii_field(out, "SAS", 8)
  put_fixed(out, s.encoding.encode(s.dataset), s.version.name_size())
  ascii_field(out, "SASDATA 9.4     MoonBit", if v8 { 24 } else { 48 })
  ascii_field(out, stamp, 16)
  ascii_field(out, stamp, 32)
  put_fixed(out, s.encoding.encode(s.label), 40)
  ascii_field(out, s.dataset_type, 8)
  let count = left_pad(s.fields.length(), 10, '0')
  header(
    out,
    if v8 {
      "NAMSTV8"
    } else {
      "NAMESTR"
    },
    param=count + "00000000000000000000",
  )
  let ext : Array[(Int32, Bytes)] = []
  let mut long_format = false
  for i, f in s.fields {
    let label = if v8 && f.label == "" {
      b" "
    } else {
      s.encoding.encode(f.label)
    }
    let name = s.encoding.encode(f.name)
    let short_name = if name.length() > 8 && s.encoding == Utf8 {
      s.encoding.encode(abbreviated(f.name, Utf8, 8))
    } else {
      name
    }
    write_descriptor(out, f, i, self.offsets[i], name, short_name, label, v8)
    if f.format.name.length() > 8 || f.informat.name.length() > 8 {
      long_format = true
      ext.push((i, label))
    } else if label.length() > 40 {
      ext.push((i, label))
    }
  }
  blanks(out, padding(out.length()))
  if !ext.is_empty() {
    header(
      out,
      if long_format {
        "LABELV9"
      } else {
        "LABELV8"
      },
      param=ext.length().to_string(),
    )
    for entry in ext {
      let (i, b) = entry
      let f = s.fields[i]
      extended_record(out, f, i, s.encoding.encode(f.name), b, long_format)
    }
    blanks(out, padding(out.length()))
  }
  if v8 {
    header(out, "OBSV8", param=left_pad(rows, 15, ' '))
  } else {
    header(out, "OBS")
  }
  out.to_bytes()
}

///|
/// Once a sink fails the writer is poisoned. A short or unfinished output
/// must not be published. Use a temporary file for non-transactional sinks.
pub struct Writer {
  priv plan_ : Layout
  priv sink : (Bytes) -> Unit raise Fault
  priv mut state : WriterState
  priv mut count : Int32
  expected : Int32
  size : Int32
}

///|
priv enum WriterState {
  Ready
  Sending
  Finished
  Failed
}

///|
pub fn Writer::new(
  s : Schema,
  rows : Int32,
  sink : (Bytes) -> Unit raise Fault,
) -> Writer raise Fault {
  let l = layout(s)
  let data = times(rows, l.width)
  let h = l.header_bytes(rows)
  let size = plus(h.length(), plus(data, padding(data)))
  sink(h)
  { plan_: l, sink, state: Ready, count: 0, expected: rows, size, }
}

///|
pub fn Writer::written(self : Writer) -> Int32 {
  self.count
}

///|
fn Writer::ready(self : Writer) -> Unit raise Fault {
  match self.state {
    Ready => ()
    Finished => reject("writer", "already finished")
    Sending => reject("writer", "recursive sink callback")
    Failed => reject("writer", "previous sink failure")
  }
}

///|
fn Writer::send(self : Writer, raw : Bytes) -> Unit raise Fault {
  self.state = Sending
  errdefer {
    self.state = Failed
  }
  (self.sink)(raw)
  self.state = Ready
}

///|
fn Writer::copy_rows(self : Writer, raw : Bytes) -> Unit raise Fault {
  self.ready()
  let width = self.plan_.width
  require(raw.length() % width == 0, "row", "incomplete raw observation")
  let n = raw.length() / width
  require(n <= self.expected - self.count, "row-count", "too many observations")
  self.send(raw)
  self.count += n
}

///|
pub fn Writer::push(
  self : Writer,
  values : Array[Value],
  truncate~ : Bool = false,
) -> Unit raise Fault {
  self.ready()
  self.copy_rows(self.plan_.pack(values, truncate))
}

///|
pub fn Writer::finish(self : Writer) -> Unit raise Fault {
  self.ready()
  require(
    self.count == self.expected,
    "row-count",
    "wrote \{self.count}, expected \{self.expected}",
  )
  let n = padding(self.count * self.plan_.width)
  if n > 0 {
    self.send(Bytes::make(n, b' '))
  }
  self.state = Finished
}

///|
pub fn encode(
  s : Schema,
  rows : Array[Array[Value]],
  truncate~ : Bool = false,
) -> Bytes raise Fault {
  let out = @buffer.Buffer()
  let w = Writer::new(s, rows.length(), b => out.write_bytesview(b[:]))
  for row in rows {
    w.push(row, truncate~)
  }
  w.finish()
  out.to_bytes()
}
