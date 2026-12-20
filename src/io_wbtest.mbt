///|
fn sample() -> Table raise Fault {
  open_table(
    encode(
      schema("Long_Dataset", [
        numeric(
          "long_shared_first",
          label="Tag for the first item with a label longer than forty bytes",
        ),
        numeric("long_shared_second"),
        character("str", 9),
      ]),
      [
        [Number(1.0), Missing('A'), Text("abc")],
        [Number(-1.5), Missing('_'), Text("城市")],
      ],
    ),
  )
}

///|
fn alter(bytes : Bytes, offset : Int32, v : Byte) -> Bytes {
  Bytes::makei(bytes.length(), i => if i == offset { v } else { bytes[i] })
}

///|
test "long names and extensions survive" {
  let t = sample()
  assert_eq(t.origin().extended, "LABELV8")
  assert_eq(
    t.schema().fields[0].label,
    "Tag for the first item with a label longer than forty bytes",
  )
  assert_eq(t.row(1, columns=["STR", "long_shared_second"]), [
    Text("城市"),
    Missing('_'),
  ])
  let s = t.schema()
  s.fields[0] = {
    ..s.fields[0],
    format: Format::parse("LONGFORMAT10.2"),
    informat: Format::parse("OTHER_LONG."),
  }
  let r = open_table(encode(s, [t.row(0)]))
  assert_eq(r.origin().extended, "LABELV9")
  assert_eq(r.schema(), s)
  assert_true(t.schema() != s)
}

///|
test "ambiguous V5 never discards an all blank row" {
  let b = encode(schema("S", [character("C", 8)], version=V5), [
    [Text("abc")],
    [Text("")],
  ])
  let d = inspect_source(Source::bytes(b))
  assert_eq(d.bounds.minimum, 1)
  assert_eq(d.bounds.maximum, 10)
  assert_true(fails(() => ignore(d.bind())))
  assert_true(fails(() => ignore(d.bind(rows=0))))
  assert_eq(d.bind(rows=2).value(1, "C"), Text(""))
}

///|
test "all proper prefixes of declared file rejected" {
  let b = encode(schema("T", [numeric("X"), character("T", 120)]), [
    [Number(1.0), Text("ok")],
  ])
  for n in 0..<b.length() {
    assert_true(fails(() => ignore(open_table(b[:n].to_owned()))))
  }
  for p in [0, 80, 240, 320, 400, 560, 641, 647, 727, b.length() - 1] {
    assert_true(fails(() => ignore(open_table(alter(b, p, b'\xff')))))
  }
}

///|
test "callback errors, row contract, re-entry and finalization" {
  let s = schema("T", [numeric("X")])
  let mut sent = 0
  let w = Writer::new(s, 1, b => sent += b.length())
  assert_true(fails(() => w.finish()))
  assert_true(fails(() => w.push([Text("a")])))
  w.push([Number(2.0)])
  assert_true(fails(() => w.push([Number(2.0)])))
  w.finish()
  assert_eq(sent, w.size)
  assert_true(fails(() => w.finish()))
  let bad = Writer::new(s, 1, b => if b.length() == 8 { reject("disk", "full") })
  assert_true(fails(() => bad.push([Number(1.0)])))
  assert_eq(bad.written(), 0)
  assert_true(fails(() => bad.finish()))
}

///|
test "short reads and one-byte sources" {
  let b = encode(schema("T", [numeric("X")]), [[Missing('Z')]])
  let a = Source::new(
    b.length(),
    (p, n) => {
      if n > 1 {
        reject("block", "oversized")
      }
      b[p:p + n].to_owned()
    },
    block=1,
  )
  assert_eq(inspect_source(a).bind().value(0, "x"), Missing('Z'))
  assert_true(
    fails(() => ignore(inspect_source(Source::new(80, (_, _) => b"")))),
  )
  assert_true(fails(() => ignore(a.window(2147483647, 2))))
}

///|
test "zero rows and physical record alignment" {
  for v in [V5, V8] {
    for n in 0..<16 {
      let b = encode(
        schema("D", [numeric("N"), character("C", 7)], version=v),
        Array::make(n, [Number(0.0), Text("a")]),
      )
      assert_eq(b.length() % 80, 0)
      assert_eq(open_table(b, rows=n).rows, n)
    }
  }
}
