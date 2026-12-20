///|
test "UTF-8 BOM, quoted newline, escaped quotes and header permutation" {
  let raw = @utf8.encode(
    "name,id\r\n\"中\"\"文,\r\n\",.A\r\nx,-1.25e2",
    bom=true,
  )
  let s = schema("D", [numeric("id"), character("name", 12)])
  for block in 1..<=32 {
    let options = import_options(csv=csv_options(block~))
    let t = open_table(import_csv(Source::bytes(raw), s, options~))
    assert_eq(t.row(0), [Missing('A'), Text("中\"文,\r\n")])
    assert_eq(t.row(1), [Number(-125.0), Text("x")])
    let back = import_csv(
      Source::bytes(@utf8.encode(t.csv(query()))),
      s,
      options~,
    )
    assert_true(compare(t, open_table(back)).identical())
  }
}

///|
test "invalid CSV never reaches an output sink" {
  let s = schema("T", [numeric("id"), character("code", 3)])
  for
    bad in [
      "", "id,id", "id,code\r", "id,code\n1", "id,code\nx,y", "id,code\n1,\"a", "id,code\n2,\"x\"!",
      "id,code\n1,a\"b", "id,code\n1,x ", "id,code\n1,x\n2,wide", "id,code\n,abc",
    ] {
    assert_true(
      fails(() => ignore(plan_import(Source::bytes(@utf8.encode(bad)), s))),
    )
  }
}

///|
test "explicit blank normalization and strict missing codes" {
  let s = schema("T", [numeric("id"), character("code", 3)])
  let p = plan_import(
    Source::bytes(b"id,code\n,hi "),
    s,
    options=import_options(blank_missing=true, trim_end=true),
  )
  assert_eq(p.report().blank_numbers, 1)
  assert_eq(p.report().trimmed_strings, 1)
  for v in [".a", "..", "1e-500", "NaN", "1_2", "1e", "+.", "0x10", "1e200"] {
    assert_true(fails(() => ignore(parse_numeric(v))))
  }
  assert_eq(parse_numeric("._"), Missing('_'))
  assert_eq(parse_numeric("1.5e2"), Number(150.0))
}
