///|
test "keyed changes preserve unaffected raw fields and leave source intact" {
  let t = sample()
  let keys = ["long_shared_first"]
  let item : Replacement = {
    column: "str",
    expected: Text("abc"),
    replacement: Text("new"),
  }
  let p = plan_revision(t, keys, [
    Update([Number(1.0)], [item]),
    Remove([Number(-1.5)], t.row(1)),
    Insert([Number(2.0), Missing('C'), Text("last")]),
  ])
  assert_eq(p.changed_rows(), [0, 1])
  assert_eq(p.info.output_rows, 2)
  let r = open_table(p.encode())
  assert_eq(r.row(0), [Number(1.0), Missing('A'), Text("new")])
  assert_eq(r.row(1), [Number(2.0), Missing('C'), Text("last")])
  assert_eq(r.raw(0)[:16], t.raw(0)[:16])
  assert_eq(t.row(0)[2], Text("abc"))
}

///|
test "no partially applied batch" {
  let t = sample()
  let keys = ["long_shared_first"]
  let item : Replacement = {
    column: "str",
    expected: Text("abc"),
    replacement: Text("new"),
  }
  let change : Revision = Update([Number(1.0)], [item])
  let bad : Array[Revision] = [
    Remove([Number(1.2)], t.row(0)),
    Remove([Number(-1.5)], t.row(0)),
    Insert(t.row(1)),
    change,
    Update([Number(-1.5)], [item]),
    Update([Number(-1.5)], [{ ..item, column: "long_shared_first", }]),
    Insert([Number(3.0), Missing('!'), Text("a")]),
  ]
  for e in bad {
    assert_true(fails(() => ignore(plan_revision(t, keys, [change, e]))))
    assert_eq(t.row(0)[2], Text("abc"))
  }
}

///|
test "trailing space edit rejected rather than disappearing" {
  let t = sample()
  let patch : Revision = Update([Number(1.0)], [
    { column: "str", expected: Text("abc"), replacement: Text("xyz "), },
  ])
  assert_true(
    fails(() => ignore(plan_revision(t, ["long_shared_first"], [patch]))),
  )
}
