///|
fn neighbours() -> Table raise Fault {
  let s = schema("Exact", [numeric("id"), numeric("x"), numeric("y", width=3)])
  let b = encode(s, [
    [Number(1.0), Number(15.0), Number(15.0)],
    [Number(2.0), Number(15.0), Number(15.0)],
    [Number(3.0), Number(-15.0), Number(-15.0)],
    [Number(4.0), Number(-15.0), Number(-15.0)],
  ])
  let start = inspect_source(Source::bytes(b)).start
  open_table(
    alter(alter(b, start + 19 + 15, b'\x01'), start + 3 * 19 + 15, b'\x01'),
  )
}

///|
test "literal and stored-field comparisons agree in dense and sparse paths" {
  let t = neighbours()
  let a = Number(15.0)
  let b = Number(-15.0)
  let cases : Array[(Predicate, Array[Int32])] = [
    (Check("x", Equal, a), [1]),
    (Check("x", Greater, a), [2]),
    (Check("x", Less, b), [4]),
    (Check("x", AtLeast, b), [1, 2, 3]),
    (Check("x", AtMost, a), [1, 3, 4]),
    (OneOf("x", [a, b]), [1, 3]),
    (Between("x", b, a), [1, 3]),
    (CompareFields("x", NotEqual, "y"), [2, 4]),
    (CompareFields("y", Less, "x"), [2]),
    (CompareFields("y", Greater, "x"), [4]),
  ]
  for item in cases {
    let (predicate, ids) = item
    let q = query(columns=["id"], filter=predicate)
    let expected = ids.map(i => [Number(i.to_double())])
    assert_eq(t.collect(q), expected)
    assert_eq(t.sparse_plan(q).collect(), expected)
    assert_eq(open_table(t.project(q)).collect(query()), expected)
  }
}

///|
test "grouping and categories preserve rounded keys and enforce caps" {
  let t = neighbours()
  let q = query(columns=["x"])
  let p = t.profile(q, options=profile_options(group_by=["x"]))
  assert_eq(p.groups.length(), 4)
  assert_eq(p.groups[1].rounded_key_hex["x"], "41f0000000000001")
  assert_eq(p.groups[3].rounded_key_hex["x"], "c1f0000000000001")
  assert_true(
    fails(() => {
      ignore(
        t.profile(q, options=profile_options(group_by=["x"], max_groups=3)),
      )
    }),
  )
  let col = t.profile(q, options=profile_options(max_categories=4)).groups[0].fields[0]
  let cat = col.categories.unwrap()
  assert_eq(cat.length(), 4)
  assert_eq(cat.filter(x => x.rounded_hex != None).length(), 2)
  assert_eq(col.numbers.unwrap().integral_count, 4)
  assert_eq(col.numbers.unwrap().exact_integral_count, 2)
  assert_true(
    t.profile(q, options=profile_options(max_categories=3)).groups[0].fields[0].categories_overflow,
  )
}

///|
test "ties to even, opposite signs and normalization boundary" {
  let raw = b"\x41\xf0\x00\x00\x00\x00\x00\x00"
  for i in 0..<16 {
    let positive = alter(raw, 7, i.to_byte())
    let negative = alter(positive, 0, b'\xc1')
    let direction = if i == 0 || i == 8 {
      0
    } else if i <= 4 || (i > 8 && i < 12) {
      1
    } else {
      -1
    }
    assert_eq(rounding_direction(positive[:]), direction)
    assert_eq(rounding_direction(negative[:]), -direction)
  }
  let lower = b"\x41\xff\xff\xff\xff\xff\xff\xff"
  let upper = b"\x42\x10"
  assert_eq(decode_number(lower[:]), decode_number(upper[:]))
  assert_eq(compare_tied_cells(Number(16.0), lower[:], upper[:]), -1)
  assert_eq(compare_tied_cells(Number(0.0), b"\x80\x00"[:], b"\x00\x00"[:]), 0)
}

///|
test "difference separates hidden numeric drift from width-only changes" {
  let t = neighbours()
  let first = open_table(t.project(query(columns=["x"], first=0, length=1)))
  let second = open_table(t.project(query(columns=["x"], first=1, length=1)))
  let d = compare(first, second, options=comparison(samples=0))
  assert_false(d.identical())
  assert_eq(d.rounded_differences, 1)
  assert_eq(d.different_values, 0)
  let short = open_table(
    encode(schema("Exact", [numeric("x", width=2)]), [[Number(15.0)]]),
  )
  assert_eq(compare(first, short).rounded_differences, 0)
}

///|
test "large integer JSON values retain their actual digits" {
  let value : Value = Number(1000000000000000128.0)
  assert_eq(Json(value).stringify(), "[\"Number\",1000000000000000128]")
}
