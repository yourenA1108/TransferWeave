///|
test "never select the wrong key through rounded JSON input" {
  for s in ["1.0000000000000001", "1e-600", "9007199254740993"] {
    assert_true(fails(() => ignore(read_literal(parse_json(s)))))
  }
  for s in ["1.0", "1.000e0", "0.1e+1", "10e-1"] {
    assert_eq(read_literal(parse_json(s)), Number(1.0))
  }
  assert_true(
    fails(() => ignore(parse_query("{\"first\":1.0000000000000001}"))),
  )
  assert_true(fails(() => ignore(parse_query("{\"limit\":0.1}"))))
}

///|
test "decimal spellings retain sign, exponent and resolution" {
  assert_eq(decimal_parts("-1.2300e2"), ("-123", 0))
  assert_eq(decimal_parts("0.00012"), ("12", -5))
  assert_eq(decimal_parts("200"), ("2", 2))
  assert_eq(decimal_parts("-0.00"), ("0", 0))
}
