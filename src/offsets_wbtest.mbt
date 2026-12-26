///|
test "locate late differences past the identical hex previews in reordered rows and columns" {
  let a = schema("D", [numeric("id"), character("货 号", 420)])
  let b = schema("D", [character("货 号", 420), numeric("id")])
  let common = "中".repeat(130)
  let x = encode(a, [
    [Number(1.0), Text(common + "A")],
    [Number(2.0), Text("ok")],
  ])
  let y = encode(b, [
    [Text("ok"), Number(2.0)],
    [Text(common + "B"), Number(1.0)],
  ])
  let l = open_table(x)
  let r = open_table(y)
  let options = comparison(keys=["id"])
  let (report, points) = compare_with_offsets(l, r, options~)
  assert_eq(report, compare(l, r, options~))
  assert_eq(report.samples[0].left_hex, report.samples[0].right_hex)
  assert_eq(points, [
    Some({
      within_cell: 390,
      left_offset: Some(l.position(0) + 398),
      right_offset: Some(r.position(1) + 390),
      left_byte: Some(65),
      right_byte: Some(66),
    }),
  ])
}

///|
test "a field ending early has no byte in its neighbour, absent rows have no address" {
  let a = schema("A", [character("code", 2), numeric("id")])
  let b = schema("A", [character("code", 4), numeric("id")])
  let x = open_table(
    encode(a, [[Text("AB"), Number(3.0)], [Text("CD"), Number(1.0)]]),
  )
  let y = open_table(encode(b, [[Text("AB"), Number(3.0)]]))
  let (report, points) = compare_with_offsets(x, y)
  assert_eq(report.left_only, 1)
  assert_eq(points, [
    Some({
      within_cell: 2,
      left_offset: None,
      right_offset: Some(y.position(0) + 2),
      left_byte: None,
      right_byte: Some(32),
    }),
    None,
  ])
  let (_, reverse) = compare_with_offsets(y, x, options=comparison(samples=1))
  assert_eq(reverse, [
    Some({
      within_cell: 2,
      left_offset: Some(y.position(0) + 2),
      right_offset: None,
      left_byte: Some(32),
      right_byte: None,
    }),
  ])
  let (_, none) = compare_with_offsets(y, x, options=comparison(samples=0))
  assert_true(none.is_empty())
}

///|
test "the same byte interpreted under different code pages has no differing offset" {
  let s = schema("D", [character("C", 1)], encoding=Windows1252)
  let wire = encode(s, [[Text("€")]])
  let a = open_table(wire, encoding=Windows1252)
  let b = open_table(wire, encoding=Latin1)
  let (report, points) = compare_with_offsets(a, b)
  assert_eq(report.different_values, 1)
  assert_eq(report.different_bytes, 0)
  assert_eq(points, [None])
}
