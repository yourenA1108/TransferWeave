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
  assert_true(fails(() => ignore(schema("a b", [numeric("ok")]).row_width())))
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
