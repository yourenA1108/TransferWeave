///|
test "rejected observations fetch no wide columns" {
  let s = schema("D", [
    numeric("id"),
    character("payload", 20000),
    numeric("pick"),
    numeric("rank"),
  ])
  let bytes = encode(
    s,
    Array::makei(20, i => {
      [
        Number(i.to_double()),
        Text("wide"),
        Number((i % 2).to_double()),
        Number(20.0),
      ]
    }),
  )
  let mut fetched = 0
  let source = Source::new(
    bytes.length(),
    (p, n) => {
      fetched += n
      bytes[p:p + n].to_owned()
    },
    block=7,
  )
  let t = inspect_source(source).bind()
  let q = query(
    columns=["pick", "id"],
    filter=All([
      Check("pick", Equal, Number(1.0)),
      CompareFields("pick", Less, "rank"),
    ]),
    skip=2,
    limit=4,
  )
  let expected = t.collect(q)
  fetched = 0
  let plan = t.sparse_plan(q)
  assert_eq(plan.cost().filter_bytes, 16)
  assert_eq(plan.cost().result_bytes, 8)
  let rows = []
  let r = plan.scan((_, values) => {
    rows.push(values)
    true
  })
  assert_eq(rows, expected)
  assert_eq(fetched, 12 * 16 + 4 * 8)
  assert_eq(r.payload_bytes, fetched)
  assert_eq(r.scan.examined, 12)
  assert_eq(r.regions, 16)
}

///|
test "gather physical gaps and empty conditions" {
  let t = sample()
  for
    filter in [
      Always,
      All([]),
      Any([]),
      IsMissing("long_shared_second"),
      StartsWith("str", "a"),
    ] {
    for cols in [["str", "long_shared_first"], ["long_shared_second"], []] {
      let q = query(columns=cols, filter~)
      for gap in [0, 8, 25] {
        assert_eq(t.sparse_plan(q, gap~).collect(), t.collect(q))
      }
    }
  }
}
