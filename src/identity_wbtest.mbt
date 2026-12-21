///|
test "CSV and JSON identifiers that round to the same binary64 are refused" {
  for
    bad in [
      "9007199254740993", "9.007199254740993e15", "1.0000000000000001", "1000000000000000100",
      "-1000000000000000100",
    ] {
    assert_true(fails(() => ignore(parse_numeric(bad))))
    assert_true(fails(() => ignore(read_literal(parse_json(bad)))))
  }
  for
    ok in [
      "0.10", "-1200.50", "9007199254740992", "9007199254740994", "1000000000000000128",
      "-1000000000000000128",
    ] {
    let value = parse_numeric(ok)
    assert_eq(parse_numeric(value.render()), value)
    assert_eq(read_literal(parse_json(ok)), value)
  }
  assert_eq(
    parse_numeric("1000000000000000128").render(),
    "1000000000000000128",
  )
}

///|
test "CSV import never normalizes a numeric identifier to its neighbour" {
  let raw = Source::bytes(
    b"id,n\r\n9007199254740992,1\r\n9007199254740993,2\r\n",
  )
  let number = schema("T", [numeric("id"), numeric("n")])
  assert_true(fails(() => ignore(plan_import(raw, number))))
  let s = schema("T", [character("id", 16), numeric("n")])
  let t = open_table(import_csv(raw, s))
  let index = t.index_by(["id"])
  assert_eq(index.lookup([Text("9007199254740992")]), Some(0))
  assert_eq(index.lookup([Text("9007199254740993")]), Some(1))
  assert_true(fails(() => ignore(index.lookup([Text("9007199254740993 ")]))))
  assert_true(fails(() => ignore(index.lookup([Number(1.0)]))))
}

///|
test "one extra IBM bit invalidates old-value preconditions for update and delete" {
  let s = schema("Order", [numeric("id"), numeric("price")])
  let b = encode(s, [[Number(1.0), Number(15.0)], [Number(2.0), Number(15.0)]])
  let t = open_table(alter(b, b.length() - 65, b'\x01'))
  let before = t.raw(0)
  let idx = t.index_by(["id"])
  let change : Replacement = {
    column: "price",
    expected: Number(15.0),
    replacement: Number(2.0),
  }
  let invalid : Array[Revision] = [
    Update([Number(1.0)], [change]),
    Remove([Number(1.0)], t.row(0)),
  ]
  for request in invalid {
    assert_true(fails(() => ignore(plan_revision(t, ["id"], [request]))))
    assert_eq(t.raw(0), before)
    assert_eq(idx.lookup([Number(1.0)]), Some(0))
    assert_eq(t.value(1, "price"), Number(15.0))
  }
  let plan = plan_revision(t, ["id"], [Update([Number(2.0)], [change])])
  let r = open_table(plan.encode())
  assert_eq(r.raw(0), before)
  assert_eq(r.value(1, "price"), Number(2.0))
  assert_eq(compare(t, r).different_values, 1)
}
