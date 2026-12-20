///|
test "logical long columns survive legacy transport without splitting emoji" {
  let text = "A".repeat(196) +
    "🚌" +
    " ".repeat(190) +
    "城市" +
    "🚌".repeat(10)
  let s = schema("LongNameDataset", [
    numeric("P0000001"),
    character("description", 600),
    character("short", 200),
  ])
  let t = open_table(
    encode(s, [
      [Missing('B'), Text(text), Text("ok")],
      [Number(1.0), Text(""), Text("")],
    ]),
  )
  assert_true(fails(() => ignore(t.migrate())))
  let (data, d) = t.pack_legacy()
  assert_eq(d.legacy.fields[1].name, "P0000002")
  assert_eq(d.groups[1].count, 4)
  let parsed = PackedDictionary::parse(Json(d).stringify())
  let physical = parsed.bind(Source::bytes(data))
  physical.verify()
  let back = open_table(physical.unpack_legacy(parsed))
  assert_true(compare(t, back).identical())
  let p = physical.position(0) + 8
  for i in [p, p + 199] {
    let corrupt = d.bind(Source::bytes(alter(data, i, b'x')))
    assert_true(fails(() => ignore(corrupt.unpack_legacy(d))))
  }
}

///|
test "segmentation boundaries including last byte and empty slots" {
  for width in [201, 393, 394, 395, 591, 1024, 32767] {
    let s = schema("W", [character("note", width)])
    let t = open_table(encode(s, [[Text("x".repeat(width))]]))
    let (b, d) = t.pack_legacy()
    let v5 = d.bind(Source::bytes(b))
    let v8 = open_table(v5.unpack_legacy(d))
    assert_eq(v8.raw(0), t.raw(0))
  }
}
