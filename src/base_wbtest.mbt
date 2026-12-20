///|
test "normalized IBM hex and tagged missing" {
  assert_eq(decode_number(b"\x41\x10"[:]), Number(1.0))
  assert_eq(encode_number(Number(-2.5), width=2), b"\xc1\x28")
  assert_eq(encode_number(Number(16.0), width=3), b"\x42\x10\x00")
  assert_eq(decode_number(b"\x2e\x00"[:]), Missing('.'))
  for n in 65..<=90 {
    let v = Missing(n.to_char().unwrap())
    assert_eq(decode_number(encode_number(v)[:]), v)
  }
  for j in -260..<=251 {
    let x = ((j + 1023).to_int64() << 52).reinterpret_as_double()
    for y in [x, -x, x * 1.9999999999999998] {
      assert_eq(decode_number(encode_number(Number(y))[:]), Number(y))
    }
  }
}

///|
test "reject data loss" {
  assert_true(
    try {
      ignore(encode_number(Number(1.1), width=3))
      false
    } catch {
      _ => true
    },
  )
  assert_true(
    try {
      ignore(encode_number(Number(1.0e90)))
      false
    } catch {
      _ => true
    },
  )
  assert_true(
    try {
      ignore(decode_number(b"\x40\x01"[:]))
      false
    } catch {
      _ => true
    },
  )
  assert_true(
    try {
      ignore(encode_number(Missing('a')))
      false
    } catch {
      _ => true
    },
  )
}

///|
test "charset is explicit" {
  assert_eq(Windows1252.decode(b"\x80\xc9"[:]), "€É")
  assert_eq(Windows1252.encode("€É"), b"\x80\xc9")
  assert_true(
    try {
      ignore(Windows1252.decode(b"\x81"[:]))
      false
    } catch {
      _ => true
    },
  )
  assert_true(
    try {
      ignore(Ascii.encode("é"))
      false
    } catch {
      _ => true
    },
  )
  assert_true(
    try {
      ignore(Utf8.decode(b"\xfe"[:]))
      false
    } catch {
      _ => true
    },
  )
}
