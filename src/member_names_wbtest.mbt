///|
test "member names use encoded bytes in the member header and survive V5" {
  for
    pair in [
      (Utf8, "抽查 记录"),
      (Windows1252, "Cost €"),
      (Latin1, "Coût été"),
      (Ascii, "3.5 %"),
      (Utf8, "汉".repeat(10) + " x"),
    ] {
    let (enc, name) = pair
    let s = schema(name, [numeric("a b"), numeric("a_b")], encoding=enc)
    let raw = encode(s, [[Number(3.0), Missing('A')]])
    let encoded = enc.encode(name)
    assert_true(raw[408:408 + encoded.length()].equal_to_bytes(encoded))
    let t = open_table(raw, encoding=enc)
    assert_eq(t.schema(), s)
    let (v5, d) = t.migrate()
    let saved = Dictionary::parse(d.serialize())
    let old = saved.bind(Source::bytes(v5))
    assert_true(v5_name(old.schema().dataset))
    assert_eq(old.restore(saved), raw)
    assert_eq(saved.original.dataset, name)
  }
}

///|
test "member, variable and short-name rules are separate" {
  let many = "汉".repeat(10) + " xx"
  for
    bad in [
      "", " ", " a", ".abc", "a\u0000b", "a/b", "a\\b", "x*y", "x?y", "a\"b", "x<y",
      "a>b", "a|b", "a:b", "a-b", "tab#123", many,
    ] {
    assert_true(fails(() => ignore(schema(bad, [numeric("a b")]).row_width())))
  }
  assert_true(
    fails(() => {
      ignore(schema("仓库", [numeric("x")], encoding=Ascii).row_width())
    }),
  )
  for name in ["a b", "123", "仓库", "d.e", "a#12"] {
    assert_true(
      fails(() => ignore(schema(name, [numeric("X")], version=V5).row_width())),
    )
    assert_eq(schema(name, [numeric(" a-b")]).row_width(), 8)
  }
  let d = migration_plan(schema("________", [numeric("x")]), 1)
  assert_eq(d.legacy.dataset, "________")
}

///|
test "canonical member names survive segmented transport and recoding" {
  let s = schema("费用 表  ", [character("a b", 240)])
  let original = encode(s, [[Text("X")]])
  let t = open_table(original)
  assert_eq(t.schema().dataset, "费用 表")
  let (bytes, d) = t.pack_legacy()
  let saved = PackedDictionary::parse(Json(d).stringify())
  let old = saved.bind(Source::bytes(bytes))
  assert_eq(old.unpack_legacy(saved), original)
  assert_true(
    fails(() => ignore(plan_recode(t, recode_options(encoding=Ascii)))),
  )
  let ascii = recode(t, recode_options(encoding=Ascii, dataset="Cost 2026"))
  assert_eq(open_table(ascii, encoding=Ascii).schema().dataset, "Cost 2026")
}
