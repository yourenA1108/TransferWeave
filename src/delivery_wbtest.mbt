///|
test "CRC32 check vector and bounds" {
  assert_eq(Source::bytes(b"123456789").fingerprint(), {
    bytes: 9,
    crc32: "cbf43926",
  })
  assert_eq(Source::bytes(b"").fingerprint().crc32, "00000000")
}

///|
test "same schema, different observations must not share a delivery" {
  let t = sample()
  for segmented in [true, false] {
    let b = @buffer.Buffer()
    let d = t.deliver(raw => b.write_bytesview(raw[:]), segmented~)
    let j = d.manifest().stringify()
    let verified = Delivery::parse(j)
    let original = b.to_bytes()
    let wrong = alter(original, original.length() - 80, b'\x42')
    let mut writes = 0
    assert_true(
      fails(() => {
        ignore(verified.restore_to(Source::bytes(wrong), _ => writes += 1))
      }),
    )
    assert_eq(writes, 0)
    assert_eq(verified.restore_to(Source::bytes(original), _ => ()), t.schema())
  }
}
