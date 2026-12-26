///|
test "paired blocks preserve independent row strides and report cross-block differences in order" {
  let left = schema("Left", [numeric("id"), character("text body", 8)])
  let right = schema("Right", [character("text body", 16), numeric("id")])
  let a = encode(
    left,
    Array::makei(5500, i => [Number(i.to_double()), Text("ok")]),
  )
  let b = encode(
    right,
    Array::makei(5500, i => {
      [
        Text(if i == 2730 || i == 5459 { "bad" } else { "ok" }),
        Number(i.to_double()),
      ]
    }),
  )
  let x = open_table(a)
  let y = open_table(b)
  for keys in [[], ["id"]] {
    let r = compare(x, y, options=comparison(keys~, samples=0))
    assert_eq(r.different_values, 2)
    assert_eq(r.different_bytes, 5500)
    assert_eq(r.compared_rows, 5500)
    assert_eq(r.samples.length(), 0)
    let same_width = encode(
      left,
      Array::makei(5500, i => {
        [
          Number(i.to_double()),
          Text(if i == 4095 || i == 4096 { "bad" } else { "ok" }),
        ]
      }),
    )
    let edges = compare(x, open_table(same_width), options=comparison(keys~))
    assert_eq(edges.samples.map(s => s.left_row), [4095, 4096])
  }
}

///|
test "key alignment coalesces only adjacent runs and skips unmatched rows" {
  let s = schema("K", [numeric("id"), numeric("v")])
  let table = (keys : Array[Int32], slope : Double) => {
    open_table(
      encode(
        s,
        keys.map(k => [Number(k.to_double()), Number(k.to_double() * slope)]),
      ),
    )
  }
  let a = table([1, 2, 3, 4, 5, 6, 7, 8], 1.0)
  let b = table([5, 6, 8, 1, 2, 10, 4, 7], -1.0)
  let d = compare(a, b, options=comparison(keys=["id"]))
  assert_eq(d.samples.map(item => item.left_row), [0, 1, 2, 3, 4, 5, 6, 7, -1])
  assert_eq(d.samples.map(item => item.right_row), [3, 4, -1, 6, 0, 1, 7, 2, 5])
  assert_eq(d.moved_rows, 7)
  assert_eq(d.different_values, 7)
  let empty = table([], 1.0)
  let added = compare(empty, a, options=comparison(samples=2))
  assert_eq(added.right_only, 8)
  assert_eq(added.samples.map(s => s.right_row), [0, 1])
  let removed = compare(a, empty, options=comparison(samples=0))
  assert_eq(removed.left_only, 8)
  assert_true(removed.samples.is_empty())
}

///|
test "rows wider than one block and malformed observations keep source coordinates" {
  let wide = schema("W", [
    character("A", 32767),
    character("B", 32767),
    numeric("x"),
  ])
  let src = encode(
    wide,
    Array::makei(2, i => [Text(""), Text("end"), Number(i.to_double())]),
  )
  let t = open_table(src)
  assert_true(compare(t, t).identical())
  let offset = t.position(1) + 65534
  let bad = alter(src, offset + 1, b'\x01')
  let err = try {
    ignore(compare(t, open_table(bad)))
    ""
  } catch {
    e => e.description()
  }
  assert_true(err.contains("byte \{offset}"))
}
