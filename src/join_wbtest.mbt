///|
test "full outer join preserves wider right key and distinguishes missing matches" {
  let a = open_table(
    encode(schema("T", [numeric("X"), character("id", 1)]), [
      [Number(2.0), Text("a")],
      [Number(3.0), Text("b")],
    ]),
  )
  let b = open_table(
    encode(schema("B", [character("ID", 3), numeric("X")]), [
      [Text("b"), Missing('C')],
      [Text("abc"), Number(8.0)],
    ]),
  )
  let options = join_options(
    ["id"],
    right_prefix="B_",
    indicator="source",
    mode=Full,
  )
  let plan = plan_join(a, b, options)
  assert_eq(plan.counts, {
    matched: 1,
    left_only: 1,
    right_only: 1,
    written: 3,
  })
  let t = open_table(join(a, b, options))
  assert_eq(t.row(0), [Number(2.0), Text("a"), Missing('.'), Text("left")])
  assert_eq(t.row(1), [Number(3.0), Text("b"), Missing('C'), Text("both")])
  assert_eq(t.row(2), [Missing('.'), Text("abc"), Number(8.0), Text("right")])
  assert_true(
    fails(() => ignore(plan_join(a, b, { ..options, mode: RequireBoth, }))),
  )
  assert_true(
    fails(() => ignore(plan_join(a, b, { ..options, right_prefix: "", }))),
  )
  assert_eq(plan_join(a, b, { ..options, mode: Inner, }).counts.written, 1)
  assert_eq(plan_join(a, b, { ..options, mode: Left, }).counts.written, 2)
}
