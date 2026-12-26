///|
test "restore via serialized dictionary" {
  let t = sample()
  let (raw, d) = t.migrate()
  let dict = Dictionary::parse(d.serialize())
  let legacy = dict.bind(Source::bytes(raw))
  assert_eq(legacy.schema().fields[0].name, "LONG_SHA")
  assert_eq(legacy.schema().fields[1].name, "LONG_SH1")
  let back = open_table(legacy.restore(dict))
  assert_eq(back.schema(), t.schema())
  for i in 0..<t.rows {
    assert_eq(back.raw(i), t.raw(i))
  }
  assert_eq(open_table(legacy.upgrade()).rows, t.rows)
}

///|
test "prevent alias collisions and partial unicode labels" {
  let label = "一二三四五六七八九十一二三四五六七八九十"
  let s = schema("X", [
    numeric("abcdefgh-long"),
    numeric("abcdefgh"),
    numeric("abcdefg1"),
  ])
  assert_eq(migration_plan(s, 1).legacy.fields[0].name, "ABCDEFG2")
  s.fields[0] = numeric(
    "abcdefgh_long",
    label~,
    format=Format::parse("MINE_LONG10.2"),
  )
  let d = migration_plan(s, 1)
  assert_eq(d.legacy.fields[0].name, "ABCDEFG2")
  assert_eq(d.legacy.fields[0].label, "一二三四五六七八九十一二三")
  assert_eq(d.legacy.fields[0].format.name, "")
  assert_eq(d.legacy.fields[1].name, "ABCDEFGH")
}

///|
test "reject invalid sidecar and over-wide v5 column" {
  let (b, d) = sample().migrate()
  let t = d.bind(Source::bytes(b))
  assert_true(fails(() => ignore(t.restore({ ..d, rows: d.rows + 1, }))))
  assert_true(
    fails(() => ignore(Dictionary::parse("{\"revision\":1,\"revision\":2}"))),
  )
  d.legacy.fields[0] = numeric("WRONG")
  assert_true(fails(() => ignore(t.restore(d))))
  assert_true(
    fails(() => ignore(migration_plan(schema("S", [character("X", 201)]), 0))),
  )
}

///|
test "raw transfer preserves unrepresentable extra IBM bits" {
  let b = encode(schema("S", [numeric("N")]), [[Number(15.0)]])
  let t = open_table(alter(b, b.length() - 73, b'\x01'))
  assert_true(t.raw(0) != encode_number(t.value(0, "N")))
  let (raw, d) = t.migrate()
  let r = open_table(d.bind(Source::bytes(raw)).restore(d))
  assert_eq(r.raw(0), t.raw(0))
}
