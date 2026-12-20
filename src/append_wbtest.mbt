///|
test "append by name with width promotion and provenance" {
  let a = open_table(
    encode(schema("T", [numeric("A", width=3), character("B", 3)]), [
      [Missing('Q'), Text("x")],
      [Number(-4.0), Text("ok")],
    ]),
  )
  let b = open_table(
    encode(schema("D", [character("b", 12), numeric("a")]), [
      [Text("hello"), Number(123.5)],
    ]),
  )
  let inputs = [a, b]
  let plan = plan_append(inputs)
  assert_eq(plan.schema().row_width(), 20)
  assert_true(plan.changes().length() > 0)
  let t = open_table(
    append(inputs, options=append_options(source_column="SRC")),
  )
  assert_eq(t.rows, 3)
  assert_eq(t.row(0), [Missing('Q'), Text("x"), Number(1.0)])
  assert_eq(t.row(1), [Number(-4.0), Text("ok"), Number(1.0)])
  assert_eq(t.row(2), [Number(123.5), Text("hello"), Number(2.0)])
}

///|
test "missing columns require explicit policy" {
  let a = open_table(
    encode(schema("T", [numeric("A"), numeric("B")]), [
      [Number(1.0), Number(2.0)],
    ]),
  )
  let b = open_table(
    encode(schema("S", [character("C", 10), numeric("A")]), [
      [Text("new"), Number(3.0)],
    ]),
  )
  assert_true(fails(() => ignore(append([a, b]))))
  let u = open_table(append([a, b], options=append_options(alignment=Union)))
  assert_eq(u.row(0), [Number(1.0), Number(2.0), Text("")])
  assert_eq(u.row(1), [Number(3.0), Missing('.'), Text("new")])
  let i = open_table(
    append([a, b], options=append_options(alignment=Intersection)),
  )
  assert_eq(i.row(1), [Number(3.0)])
}

///|
test "reject incompatible types, conflicting labels and encodings" {
  let a = open_table(encode(schema("S", [numeric("A")]), []))
  let b = open_table(
    encode(schema("S", [numeric("A", label="description")]), []),
  )
  let c = open_table(encode(schema("S", [character("A", 5)]), []))
  let d = open_table(
    encode(schema("S", [numeric("A")], encoding=Latin1), []),
    encoding=Latin1,
  )
  for other in [b, c, d] {
    assert_true(fails(() => ignore(plan_append([a, other]))))
  }
  assert_eq(
    plan_append([a, b], options=append_options(metadata=FillEmpty)).schema().fields[0].label,
    "description",
  )
  assert_true(
    fails(() => {
      ignore(plan_append([a], options=append_options(source_column="a")))
    }),
  )
}
