///|
test "strict job dispatch" {
  let t = sample()
  let b = encode(t.schema(), [t.row(0), t.row(1)])
  let sources = [Source::bytes(b)]
  let out = @buffer.Buffer()
  let json = execute("{\"op\":\"migrate\"}", sources, c => {
    out.write_bytesview(c[:])
  })
  let restored = @buffer.Buffer()
  ignore(
    execute(
      "{\"op\":\"restore\"}",
      [Source::bytes(out.to_bytes())],
      c => restored.write_bytesview(c[:]),
      dictionary=json.stringify(),
    ),
  )
  assert_eq(restored.to_bytes(), b)
  for
    invalid in [
      "{\"op\":\"view\",\"first\":0.5}", "{\"op\":\"view\",\"limits\":1}", "{\"op\":\"count\",\"op\":\"count\"}",
      "{\"op\":\"inspect\",\"single_dataset\":1}", "{\"op\":\"view\",\"limit\":2147483648}",
    ] {
    assert_true(fails(() => ignore(execute(invalid, sources, _ => ()))))
  }
}

///|
test "JSON filters preserve tagged missing" {
  let q = parse_query(
    "{\"where\":[\"and\",[\"eq\",\"long_shared_second\",{\"missing\":\"A\"}],[\"in\",\"str\",[\"abc\",\"efg\"]]]}",
  )
  assert_eq(sample().count(q), 1)
}
