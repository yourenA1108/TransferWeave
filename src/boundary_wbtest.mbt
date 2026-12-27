///|
test "VAX V5 descriptor size is taken from MEMBER, not guessed" {
  let fields = [numeric("a"), numeric("b"), numeric("c"), numeric("d")]
  let bytes = encode(schema("D", fields, version=V5), [
    [Number(1.0), Number(2.0), Number(3.0), Number(4.0)],
  ])
  let header = alter(alter(bytes, 316, b'3'), 317, b'6')
  let out = @buffer.Buffer()
  out.write_bytesview(header[:640])
  for i in 0..<4 {
    let first = 640 + 140 * i
    out.write_bytesview(bytes[first:first + 136])
  }
  blanks(out, 16)
  out.write_bytesview(bytes[1200:])
  let t = open_table(out.to_bytes(), rows=1)
  assert_eq(t.origin().descriptor_size, 136)
  assert_eq(t.value(0, "d"), Number(4.0))
}

///|
test "V5 refuses an appended dataset header and malformed numeric payload" {
  let s = schema("T", [numeric("id")], version=V5)
  let bytes = encode(s, [[Number(1.0)]])
  let buf = @buffer.Buffer()
  buf.write_bytesview(bytes[:])
  buf.write_bytesview(bytes[240:])
  assert_true(
    fails(() => ignore(inspect_source(Source::bytes(buf.to_bytes())))),
  )
  let bad = open_table(alter(bytes, bytes.length() - 79, b'\x01'), rows=1)
  assert_true(fails(() => bad.verify()))
}

///|
test "corrupt extension ordinal, duplicate, length and conflicting row hints fail" {
  let s = schema("D", [
    numeric("first", label="f".repeat(90)),
    numeric("second", label="s".repeat(50)),
  ])
  let b = encode(s, [[Number(1.0), Number(2.0)]])
  let start = 640 + 320 + 80
  for p in [start + 1, start + 3, start + 5, start + 6] {
    assert_true(fails(() => ignore(open_table(alter(b, p, b'\xff')))))
  }
  let second = start + 6 + 5 + 90
  assert_true(fails(() => ignore(open_table(alter(b, second + 1, b'\x01')))))
  assert_true(fails(() => ignore(open_table(b, rows=2))))
}

///|
test "one source shared by two independent readers" {
  let t = sample()
  let a = encode(t.schema(), [t.row(0)])
  let b = encode(t.schema(), [t.row(1)])
  let out = @buffer.Buffer()
  out.write_bytesview(a[:])
  out.write_bytesview(b[:])
  let s = Source::bytes(out.to_bytes())
  let x = inspect_source(s.window(0, a.length())).bind()
  let y = inspect_source(s.window(a.length(), b.length())).bind()
  assert_eq(y.row(0), t.row(1))
  assert_eq(x.row(0), t.row(0))
}

///|
test "batch insertion rejects trailing-space normalization" {
  let t = sample()
  let changes : Array[Revision] = [
    Insert([Number(55.0), Number(3.0), Text("abc ")]),
  ]
  assert_true(
    fails(() => ignore(plan_revision(t, ["long_shared_first"], changes))),
  )
}

///|
test "switching a mutable source after CSV preflight is detected" {
  let mut bytes = b"id\n1\n"
  let input = Source::new(bytes.length(), (p, n) => bytes[p:p + n].to_owned())
  let plan = plan_import(input, schema("T", [numeric("id")]))
  bytes = b"id\n2\n"
  assert_true(fails(() => plan.write_to(_ => ())))
}

///|
test "exact signed and unsigned IBM edge spellings" {
  assert_eq(encode_number(Number(0.0), width=2), b"\x00\x00")
  assert_eq(encode_number(Number(-0.0), width=2), b"\x00\x00")
  assert_eq(
    decode_number(b"\x00\x10"[:]),
    Number((763L << 52).reinterpret_as_double()),
  )
  assert_eq(
    decode_number(b"\x80\x10"[:]),
    Number(-(763L << 52).reinterpret_as_double()),
  )
  assert_true(fails(() => ignore(decode_number(b"\xc1\x00"[:]))))
}
