///|
test "V8 a b survives selection, legal short-name reservations and restoration" {
  let s = schema("CARGO", [
    numeric("a b"),
    numeric("a_b"),
    numeric("A_B1"),
    character("a-b", 12),
    numeric("A  B"),
  ])
  let row = [
    Number(15.0),
    Missing('A'),
    Number(3.0),
    Text("pier"),
    Missing('_'),
  ]
  let original = encode(s, [row])
  let t = open_table(original)
  assert_eq(t.value(0, "A B"), Number(15.0))
  assert_eq(t.row(0, columns=["a  b", "a b"]), [Missing('_'), Number(15.0)])
  let (bytes, d) = t.migrate()
  let saved = Dictionary::parse(d.serialize())
  let legacy = saved.bind(Source::bytes(bytes))
  assert_eq(legacy.schema().fields.map(f => f.name), [
    "A_B2", "A_B", "A_B1", "A_B3", "A__B",
  ])
  assert_eq(legacy.raw(0), t.raw(0))
  let restored = legacy.restore(saved)
  assert_eq(restored, original)
  assert_true(compare(t, open_table(restored)).identical())
}

///|
test "V8 encoded byte limit, leading blanks, right padding and invalid names" {
  let exact = "汉".repeat(10) + " x"
  let s = schema("Names", [numeric(exact), numeric(" a  b   "), numeric("a b")])
  let data = encode(s, [[Number(1.0), Number(2.0), Number(3.0)]])
  let t = open_table(data)
  assert_eq(t.schema().fields[0].name, exact)
  assert_eq(t.schema().fields[1].name, " a  b")
  assert_eq(s.fields[1].name, " a  b   ")
  assert_eq(t.value(0, " A  B "), Number(2.0))
  assert_eq(t.value(0, "A B"), Number(3.0))
  assert_true(fails(() => ignore(t.value(0, "a  b"))))
  for bad in ["", "   ", "a\u0000b", exact + "x"] {
    assert_true(fails(() => ignore(schema("D", [numeric(bad)]).row_width())))
  }
  assert_true(
    fails(() => {
      ignore(schema("D", [numeric("a b "), numeric("A B")]).row_width())
    }),
  )
  assert_true(
    fails(() => {
      ignore(schema("D", [numeric("汉")], encoding=Ascii).row_width())
    }),
  )
  for bad in ["a b", "a-b", "1abc", "雨", "a ", "x12345678"] {
    assert_true(
      fails(() => ignore(schema("D", [numeric(bad)], version=V5).row_width())),
    )
  }
  assert_true(
    fails(() => ignore(schema("a b", [numeric("ok")], version=V5).row_width())),
  )
  assert_true(fails(() => ignore(Format::parse("a b."))))
}

///|
test "LABELV8 and LABELV9 names use file bytes, even across a UTF8 short-name split" {
  for
    pair in [
      (Utf8, "1234567号 费率"),
      (Latin1, "coût payé"),
      (Windows1252, "debt €"),
      (Ascii, "a b"),
    ] {
    let (enc, name) = pair
    for long_format in [false, true] {
      let fmt = if long_format {
        Format::parse("LONGLONGFMT10.2")
      } else {
        Format::new("")
      }
      let s = schema(
        "D",
        [numeric(name, label="abc".repeat(21), format=fmt)],
        encoding=enc,
      )
      let b = encode(s, [[Missing('Q')]])
      let t = open_table(b, encoding=enc)
      assert_eq(t.schema(), s)
      assert_eq(
        t.origin().extended,
        if long_format {
          "LABELV9"
        } else {
          "LABELV8"
        },
      )
      assert_eq(word(b, 882), enc.encode(name).length())
      let first = if long_format { 890 } else { 886 }
      let raw = enc.encode(name)
      assert_eq(b[first:first + raw.length()].to_owned(), raw)
      assert_true(
        fails(() => ignore(open_table(alter(b, first, b'Z'), encoding=enc))),
      )
      if enc == Utf8 {
        assert_eq(b[648:656].to_owned(), b"1234567 ")
        let split = alter(b, 655, raw[7])
        assert_eq(open_table(split).schema(), s)
        assert_true(fails(() => ignore(open_table(alter(split, 728, b'\xff')))))
      }
      let (old, d) = t.migrate()
      let back = d.bind(Source::bytes(old)).restore(d)
      assert_eq(back, b)
    }
  }
}

///|
test "short-only producers, malformed long names and encoded recoding" {
  let s = schema("D", [numeric("a b")])
  let b = encode(s, [[Number(1.0)]])
  let short_only = Bytes::makei(b.length(), i => {
    if i >= 728 && i < 760 {
      b' '
    } else {
      b[i]
    }
  })
  assert_eq(open_table(short_only).schema(), s)
  assert_true(fails(() => ignore(open_table(alter(b, 729, b'\x00')))))
  let west = schema("D", [numeric("é".repeat(17))], encoding=Latin1)
  let t = open_table(encode(west, [[Number(1.0)]]), encoding=Latin1)
  assert_true(
    fails(() => ignore(plan_recode(t, recode_options(encoding=Utf8)))),
  )
  let options = recode_options(encoding=Utf8, columns=[
    column_edit("é".repeat(17), name="新 名"),
  ])
  assert_eq(open_table(recode(t, options)).value(0, "新 名"), Number(1.0))
}

///|
test "canonical source column in append and exact multiline CSV headers" {
  let s = schema("A", [numeric("a b"), character(" a,\"b\"\n", 8)])
  let b = encode(s, [[Number(3.0), Text("East")]])
  let t = open_table(b)
  let csv = @utf8.encode(t.csv(query()))
  let rebuilt = open_table(import_csv(Source::bytes(csv), s))
  assert_true(compare(t, rebuilt).identical())
  let result = open_table(
    append([t, rebuilt], options=append_options(source_column="batch id  ")),
  )
  assert_eq(result.row(1), [Number(3.0), Text("East"), Number(2.0)])
  assert_eq(result.value(0, "BATCH ID"), Number(1.0))
  assert_true(
    fails(() => {
      ignore(plan_append([t], options=append_options(source_column="A B ")))
    }),
  )
}

///|
test "packed transport restores extended names, even when carriers compete for aliases" {
  let s = schema("Ledger", [
    character("会计 备注", 420),
    numeric("p0000001"),
    numeric("a b"),
    numeric("a-b"),
  ])
  let b = encode(s, [
    [Text("南".repeat(110)), Missing('A'), Number(1.0), Missing('_')],
  ])
  let t = open_table(b)
  let (bytes, d) = t.pack_legacy()
  let side = PackedDictionary::parse(Json(d).stringify())
  let old = side.bind(Source::bytes(bytes))
  assert_eq(old.schema().fields[0].name, "P0000002")
  assert_eq(old.unpack_legacy(side), b)
  side.original.fields[0] = character("会计备注", 420)
  assert_true(fails(() => side.validate()))
}

///|
test "short stems and four-digit suffixes do not steal a later legal name" {
  let fields = Array::makei(1030, i => numeric("C / 1234" + i.to_string()))
  fields.push(numeric("C___1234"))
  fields.push(numeric("C___1231"))
  fields.push(numeric("3 stages"))
  let s = schema("Batch", fields)
  let d = migration_plan(s, 0)
  let names = d.legacy.fields.map(f => f.name)
  assert_eq(names[1030], "C___1234")
  assert_eq(names[1031], "C___1231")
  assert_eq(names[1032], "V3_STAGE")
  for n in names {
    assert_true(v5_name(n))
  }
  assert_eq(d.legacy.row_width(), s.row_width())
}

///|
test "non-Latin aliases reserve existing V names, even for an earlier column" {
  let s = schema("D", [
    numeric("进 价"),
    numeric("售价"),
    numeric("V0000001"),
    numeric("________abc"),
  ])
  let d = migration_plan(s, 0)
  assert_eq(d.legacy.fields.map(f => f.name), [
    "V0000002", "V0000003", "V0000001", "________",
  ])
  assert_eq(d.original, s)
}
