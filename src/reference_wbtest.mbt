///|
test "same V5 bytes may represent two different original V8 dictionaries" {
  let make = (name : String) => {
    open_table(encode(schema(name, [numeric("a b")]), [[Number(15.0)]]))
  }
  let one = make("Trial Visit A")
  let two = make("Trial Visit B")
  let (first, _) = one.migrate()
  let (other, _) = two.migrate()
  assert_eq(first, other)
  let d = two.deliver(_ => ())
  let sources = [Source::bytes(first), one.directory.source]
  let mut writes = 0
  let err = try {
    ignore(
      execute(
        "{\"op\":\"restore\"}",
        sources,
        _ => writes += 1,
        dictionary=d.manifest().stringify(),
      ),
    )
    ""
  } catch {
    e => e.description()
  }
  assert_true(err.contains("reference") && err.contains("dataset"))
  assert_eq(writes, 0)
}

///|
test "reference comparison rejects late low-bit edits in direct and packed deliveries before the first write" {
  for packed in [false, true] {
    let meta = schema("Trial 2", [
      character("测 量", if packed { 420 } else { 20 }),
      numeric("rate x"),
    ])
    let data = Array::makei(5000, i => {
      [Text(if i == 0 { "汉" } else { "" }), Number(15.0)]
    })
    let file = encode(meta, data)
    let input = open_table(file)
    let target = @buffer.Buffer()
    let manifest = input
      .deliver(chunk => target.write_bytesview(chunk[:]), segmented=packed)
      .manifest()
      .stringify()
    let legacy = Source::bytes(target.to_bytes())
    let at = input.position(4999) + input.width - 1
    let wrong = alter(file, at, b'\x01')
    assert_eq(open_table(wrong).value(4999, "rate x"), Number(15.0))
    let mut writes = 0
    let request = if packed {
      "{\"op\":\"unpack\"}"
    } else {
      "{\"op\":\"restore\"}"
    }
    let message = try {
      ignore(
        execute(
          request,
          [legacy, Source::bytes(wrong)],
          _ => writes += 1,
          dictionary=manifest,
        ),
      )
      ""
    } catch {
      e => e.description()
    }
    assert_true(
      message.contains("row 4999") &&
      message.contains("rate x") &&
      message.contains("byte \{at}"),
    )
    assert_eq(writes, 0)
    let parsed = Delivery::parse(manifest)
    let mut largest = 0
    let bounded = Source::new(
      file.length(),
      (p, n) => {
        if n > largest {
          largest = n
        }
        file[p:p + n].to_owned()
      },
      block=4093,
    )
    let ref_table = inspect_source(bounded).bind()
    parsed.verify_against(legacy, ref_table)
    let b = @buffer.Buffer()
    let restored = parsed.restore_checked_to(legacy, ref_table, c => {
      b.write_bytesview(c[:])
    })
    assert_eq(restored, meta)
    assert_eq(b.to_bytes(), file)
    assert_true(largest > 0 && largest <= 4093)
  }
}

///|
test "reference check validates empty tables, encoding, labels, counts and damaged files" {
  let s = schema(
    "Réseau 2",
    [numeric("prix €", label="réel")],
    encoding=Windows1252,
  )
  for row_count in [0, 1] {
    let values = Array::makei(row_count, _ => [Missing('_')])
    let source = encode(s, values)
    let original = open_table(source, encoding=Windows1252)
    let buf = @buffer.Buffer()
    let d = original.deliver(c => buf.write_bytesview(c[:]))
    let old = buf.to_bytes()
    let legacy = Source::bytes(old)
    let mut writes = 0
    let result = execute(
      "{\"op\":\"verify-delivery\"}",
      [legacy, Source::bytes(source)],
      _ => writes += 1,
      dictionary=d.manifest().stringify(),
    )
    let expected : Json = {
      "reference_verified": true,
      "segmented": false,
      "rows": Json(row_count),
    }
    assert_eq(result, expected)
    let changed = { ..s, fields: [numeric("prix €", label="autre")], }
    let more = encode(s, [[Number(0.0)], [Missing('A')]])
    for wrong in [encode(changed, values), more] {
      let table = open_table(wrong, encoding=Windows1252)
      assert_true(
        fails(() => {
          ignore(d.restore_checked_to(legacy, table, _ => writes += 1))
        }),
      )
    }
    let broken = Source::bytes(alter(old, 0, b'!'))
    assert_true(
      fails(() => {
        ignore(d.restore_checked_to(broken, original, _ => writes += 1))
      }),
    )
    assert_eq(writes, 0)
  }
}
