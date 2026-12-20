///|
fn fails(f : () -> Unit raise Fault) -> Bool {
  try {
    f()
    false
  } catch {
    _ => true
  }
}

///|
test "schema validation and selection" {
  let s = schema("Study", [numeric("A"), character("B", 5)])
  assert_eq(s.row_width(), 13)
  assert_eq(s.select(["b", "A"]).fields[0].name, "B")
  assert_true(fails(() => ignore(s.select(["a", "A"]))))
  assert_true(fails(() => ignore(s.select(["X"]))))
  assert_true(
    fails(() => ignore(schema("D", [numeric("A"), numeric("a")]).row_width())),
  )
  assert_true(
    fails(() => {
      ignore(schema("D", [character("A", 201)], version=V5).row_width())
    }),
  )
}

///|
test "format grammar" {
  for s in ["DATE9.", "$CHAR20.", "10.2", "SOME_LONG_NAME.", "", "BEST."] {
    assert_eq(Format::parse(s).statement(), s)
  }
  assert_true(fails(() => ignore(Format::parse("DATE9.2.3"))))
}

///|
test "fixed width is a byte contract" {
  let s = schema("T", [numeric("A"), character("B", 4)])
  let row = [Missing('_'), Text("月!")]
  assert_eq(s.unpack(s.pack(row)), row)
  assert_true(fails(() => ignore(s.pack([Number(3.0), Text("月球")]))))
  assert_true(fails(() => ignore(s.pack([Number(3.0)]))))
}
