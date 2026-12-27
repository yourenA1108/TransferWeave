///|
test "a full header prefix can be ordinary text inside a verified delivery" {
  let marker = "HEADER RECORD*******MEMBER  HEADER RECORD!!!!!!!"
  let s = schema("Text", [character("description", 80)])
  let t = open_table(encode(s, [[Text(marker)], [Text("after")]]))
  for segmented in [false, true] {
    let b = @buffer.Buffer()
    let d = t.deliver(chunk => b.write_bytesview(chunk[:]), segmented~)
    let raw = b.to_bytes()
    let source = Source::bytes(raw)
    assert_true(fails(() => ignore(inspect_source(source))))
    if !segmented {
      let (_, dict) = t.migrate()
      assert_true(fails(() => ignore(dict.bind(source))))
      assert_eq(dict.bind(source, single_dataset=true).rows, 2)
    }
    let result = @buffer.Buffer()
    ignore(
      Delivery::parse(d.manifest().stringify()).restore_to(source, chunk => {
        result.write_bytesview(chunk[:])
      }),
    )
    assert_true(compare(t, open_table(result.to_bytes())).identical())
    let mut writes = 0
    let damaged = Source::bytes(alter(raw, raw.length() - 80, b'X'))
    assert_true(fails(() => ignore(d.restore_to(damaged, _ => writes += 1))))
    assert_eq(writes, 0)
  }
}
