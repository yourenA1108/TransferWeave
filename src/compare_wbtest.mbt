///|
test "dictionary, values and storage are separate" {
  let a = sample()
  let s = a.schema()
  let b = open_table(
    encode({ ..s, label: "changed", }, [
      a.row(0),
      [Number(-1.25), Missing('A'), Text("城市")],
    ]),
  )
  let d = compare(a, b, options=comparison(samples=1, absolute=0.3))
  assert_eq(d.schema_changes.length(), 1)
  assert_eq(d.different_bytes, 2)
  assert_eq(d.different_values, 1)
  assert_eq(d.within_tolerance, 1)
  assert_eq(d.samples.length(), 1)
  assert_false(d.identical())
  assert_true(compare(a, a).identical())
}

///|
test "unique keys and unmatched rows" {
  let s = schema("T", [numeric("id"), character("x", 5)])
  let a = open_table(
    encode(s, [[Number(1.0), Text("a")], [Number(2.0), Text("b")]]),
  )
  let b = open_table(
    encode(s, [[Number(2.0), Text("b")], [Number(3.0), Text("c")]]),
  )
  let d = compare(a, b, options=comparison(keys=["ID"]))
  assert_eq(d.compared_rows, 1)
  assert_eq(d.left_only, 1)
  assert_eq(d.right_only, 1)
  assert_eq(d.moved_rows, 1)
  assert_eq(d.different_values, 0)
  let idx = a.index_by(["id", "x"])
  assert_eq(idx.lookup([Number(2.0), Text("b")]), Some(1))
  assert_eq(idx.get([Number(0.0), Text("b")]), None)
  assert_true(fails(() => ignore(a.index_by(["id"], max_bytes=1))))
}

///|
test "key validation and raw bit drift" {
  let s = schema("T", [numeric("id")])
  for rows in [[[Missing('.')]], [[Number(1.0)], [Number(1.0)]]] {
    let t = open_table(encode(s, rows))
    assert_true(fails(() => ignore(t.index_by(["id"]))))
  }
  let b = encode(s, [[Number(15.0)]])
  let d = compare(open_table(b), open_table(alter(b, b.length() - 73, b'\x01')))
  assert_eq(d.different_bytes, 1)
  assert_eq(d.different_values, 0)
  assert_eq(d.samples[0].category, "representation")
}
