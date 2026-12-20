///|
test "reject rounded numeric before CSV output" {
  let data = encode(schema("T", [numeric("x")]), [[Number(15.0)]])
  let raw = alter(data, data.length() - 73, b'\x01')
  let t = open_table(raw)
  let audit = t.csv_audit(query())
  assert_eq(audit.numeric_changes, 1)
  assert_false(audit.lossless())
  let mut writes = 0
  assert_true(fails(() => ignore(t.exact_csv_to(query(), _ => writes += 1))))
  assert_eq(writes, 0)
  assert_true(t.csv_audit(query(limit=0)).lossless())
}

///|
test "strict CSV with projected dictionary" {
  let t = sample()
  let q = query(columns=["str", "long_shared_second"])
  let b = StringBuilder()
  let fields = t.exact_csv_to(q, s => b.write_string(s))
  let imported = import_csv(Source::bytes(@utf8.encode(b.to_string())), fields)
  assert_true(
    compare(open_table(t.project(q)), open_table(imported)).identical(),
  )
}
