///|
test "wire precision, moments, text and tagged nulls" {
  let s = schema("D", [numeric("id"), character("g", 6)])
  let b = encode(s, [
    [Number(15.0), Text("城市")],
    [Number(0.0), Text("")],
    [Number(-3.0), Text("x")],
    [Missing('B'), Text("x")],
    [Missing('_'), Text("")],
  ])
  let t = open_table(
    alter(b, inspect_source(Source::bytes(b)).start + 7, b'\x01'),
  )
  let report = t.profile(query(), options=profile_options(max_categories=2))
  let cols = report.groups[0].fields
  let num = cols[0].numbers.unwrap()
  assert_eq(num.mean, 4.0)
  assert_eq(num.integral_count, 3)
  assert_eq(num.negative_count, 1)
  assert_eq(num.inexact_binary64, 1)
  assert_eq(num.zero_count, 1)
  assert_true(cols[0].categories_overflow)
  assert_eq(cols[0].missing_codes[".B"], 1)
  assert_eq(cols[0].missing_codes["._"], 1)
  assert_eq(cols[1].text.unwrap().longest_bytes, 6)
  assert_eq(cols[1].text.unwrap().longest_chars, 2)
  assert_eq(cols[1].categories.unwrap()[0].count, 2)
  assert_eq(cols[1].missing, 2)
  assert_eq(
    t.profile(query(columns=["id"]), options=profile_options(group_by=["g"])).groups.length(),
    3,
  )
}

///|
test "profile caps, empty inputs and fractional observations" {
  let t = sample()
  assert_true(
    fails(() => {
      ignore(
        t.profile(
          query(),
          options=profile_options(group_by=["str"], max_groups=1),
        ),
      )
    }),
  )
  assert_true(
    fails(() => {
      ignore(t.profile(query(), options=profile_options(max_entries=1)))
    }),
  )
  assert_eq(t.profile(query(limit=0)).groups[0].fields[0].numbers, None)
  assert_eq(
    t.profile(query()).groups[0].fields[0].numbers.unwrap().integral_count,
    1,
  )
}
