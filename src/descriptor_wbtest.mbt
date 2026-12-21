///|
test "V8 grouped metadata, interleaved wire data" {
  let s = schema("D", [
    numeric("a"),
    character("key", 3),
    numeric("b"),
    character("name", 5),
  ])
  let row = [Number(-4.5), Text("UTC"), Number(203.0), Text("Third")]
  let bytes = encode(s, [row])
  let first = alter(bytes, 640 + 140 + 87, b'\x10')
  let grouped = alter(first, 640 + 280 + 87, b'\x08')
  let t = open_table(grouped)
  assert_eq(t.row(0), row)
  assert_true(t.origin().numeric_first_positions)
  assert_eq(t.value(0, "key"), Text("UTC"))
  assert_eq(t.sparse_plan(query(columns=["b", "key"])).collect(), [
    [Number(203.0), Text("UTC")],
  ])
  assert_true(fails(() => ignore(open_table(first))))
  assert_true(
    fails(() => ignore(open_table(alter(grouped, 640 + 420 + 87, b'\x12')))),
  )
  let (old, dict) = t.migrate()
  let restored = open_table(dict.bind(Source::bytes(old)).restore(dict))
  assert_false(restored.origin().numeric_first_positions)
  assert_true(compare(t, restored).identical())
}

///|
test "ordinal base is consistent across all descriptors and long label entries" {
  let s = schema("D", [numeric("one"), numeric("two", label="long".repeat(13))])
  let b = encode(s, [[Number(1.0), Number(2.0)]])
  let half = alter(b, 647, b'\x00')
  let desc = alter(half, 787, b'\x01')
  let allzero = alter(desc, 1041, b'\x01')
  assert_true(fails(() => ignore(open_table(half))))
  assert_true(fails(() => ignore(open_table(desc))))
  let t = open_table(allzero)
  assert_eq(t.origin().ordinal_base, 0)
  assert_eq(t.schema(), s)
  assert_eq(t.row(0), [Number(1.0), Number(2.0)])
}

///|
test "invalid base or extension must not alias a different name" {
  let s = schema("D", [numeric("one", label="abc".repeat(30)), numeric("two")])
  let b = encode(s, [[Number(1.0), Number(2.0)]])
  assert_true(fails(() => ignore(open_table(alter(b, 647, b'\x02')))))
  assert_true(fails(() => ignore(open_table(alter(b, 1041, b'\x02')))))
}
