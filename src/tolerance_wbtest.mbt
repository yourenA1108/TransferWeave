///|
test "the first discarded IBM bit can cross both positive tolerance boundaries" {
  let s = schema("t", [numeric("a b")])
  for sign in [1.0, -1.0] {
    let original = encode(s, [[Number(sign * 15.0)]])
    let exact = open_table(original)
    let just_above = open_table(alter(original, exact.position(0) + 7, b'\x01'))
    assert_eq(just_above.value(0, "a b"), exact.value(0, "a b"))
    for
      test_case in [
        (14.0, comparison(absolute=1.0)),
        (7.5, comparison(relative=0.5)),
      ] {
      let (threshold, options) = test_case
      let other = open_table(encode(s, [[Number(sign * threshold)]]))
      assert_eq(compare(exact, other, options~).within_tolerance, 1)
      let beyond = compare(just_above, other, options~)
      assert_eq(beyond.within_tolerance, 0)
      assert_eq(beyond.different_values, 1)
      assert_eq(beyond.samples[0].category, "value")
      assert_eq(compare(other, just_above, options~).different_values, 1)
    }
  }
}

///|
test "a nonzero opposite-signed minimum IBM fraction cannot disappear at relative one" {
  let s = schema("t", [numeric("x", width=2)])
  let a = open_table(encode(s, [[Number(1.0)]]))
  let tiny = open_table(encode(s, [[Number(-5.397605346934028e-79)]]))
  let d = compare(a, tiny, options=comparison(absolute=1.0, relative=1.0))
  assert_eq(d.different_values, 1)
  assert_eq(d.within_tolerance, 0)
}
