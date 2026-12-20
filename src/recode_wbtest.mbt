///|
test "windows to UTF8 measures bytes before writing" {
  let t = open_table(
    encode(
      schema("T", [character("city", 2), numeric("N")], encoding=Windows1252),
      [[Text("A"), Number(1.0)], [Text("€é"), Missing('Q')]],
    ),
    encoding=Windows1252,
  )
  let options = recode_options(encoding=Utf8, sizing=Compact, columns=[
    column_edit("N", name="renamed"),
    column_edit("city"),
  ])
  let p = plan_recode(t, options)
  assert_eq(p.widths()[1].widest_row, Some(1))
  assert_eq(p.widths()[1].required, 5)
  assert_eq(p.schema().fields[0].width, 2)
  let r = open_table(recode(t, options))
  assert_eq(r.row(1), [Missing('Q'), Text("€é")])
  assert_true(
    fails(() => ignore(plan_recode(t, { ..options, sizing: Preserve, }))),
  )
  assert_true(
    fails(() => ignore(plan_recode(t, { ..options, encoding: Some(Ascii), }))),
  )
}

///|
test "numeric narrowing must be lossless" {
  let b = encode(schema("T", [numeric("id")]), [[Number(15.0)]])
  let t = open_table(alter(b, b.length() - 73, b'\x01'))
  assert_true(
    fails(() => {
      ignore(recode(t, recode_options(columns=[column_edit("id", width=7)])))
    }),
  )
  let c = open_table(recode(t, recode_options(sizing=Compact)))
  assert_true(compare(t, c).identical())
}
