///|
test "three kinds of missing and predicate composition" {
  let t = sample()
  let q = query(
    filter=All([
      Check("long_shared_second", Less, Number(0.0)),
      Negate(Check("long_shared_second", Equal, Missing('_'))),
      Any([StartsWith("str", "a"), IsMissing("str")]),
    ]),
    columns=["str", "long_shared_second"],
    budget=1,
  )
  assert_eq(t.csv(q), "str,long_shared_second\r\nabc,.A\r\n")
  let subset = open_table(t.project(q))
  assert_eq(subset.rows, 1)
  assert_eq(subset.row(0), t.collect(q)[0])
  assert_eq(
    t.count(
      query(
        filter=CompareFields("long_shared_first", Greater, "long_shared_second"),
      ),
    ),
    2,
  )
  assert_true(
    fails(() => ignore(t.count(query(filter=Contains("long_shared_first", ""))))),
  )
  assert_true(
    fails(() => {
      ignore(t.count(query(filter=Between("str", Text("z"), Text("a")))))
    }),
  )
}

///|
test "window ordering, callback stop and collection cap" {
  let t = sample()
  assert_eq(t.collect(query(skip=1, limit=1)), [t.row(1)])
  assert_eq(t.count(query(first=2)), 0)
  assert_true(fails(() => ignore(t.collect(query(), maximum=1))))
  assert_true(fails(() => ignore(t.count(query(first=2, length=1)))))
  let result = t.scan(query(), (_, _) => false)
  assert_eq(result.examined, 1)
  assert_eq(result.stopped, true)
  assert_eq(t.count(query(limit=0)), 0)
}

///|
test "projection preserves raw widths and CSV quotes" {
  let t = open_table(
    encode(schema("T", [character("A", 10), numeric("X", width=3)]), [
      [Text("a,\"b\n"), Number(1.0)],
    ]),
  )
  assert_eq(t.csv(query()), "A,X\r\n\"a,\"\"b\n\",1\r\n")
  assert_eq(open_table(t.project(query(columns=["X"]))).raw(0), b"\x41\x10\x00")
}
