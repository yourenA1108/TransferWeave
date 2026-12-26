///|
test "a leading U+FEFF is part of a variable name, not a CSV signature" {
  let s = schema("BOM", [numeric("\ufeffid"), numeric("id")])
  let t = open_table(encode(s, [[Number(5.0), Number(8.0)]]))
  for sep in [',', ';', '\t'] {
    let b = StringBuilder()
    let out = t.exact_csv_to(
      query(),
      line => b.write_string(line),
      delimiter=sep,
    )
    for signature in ["", "\ufeff"] {
      let text = @utf8.encode(signature + b.to_string())
      let options = import_options(csv=csv_options(block=1, delimiter=sep))
      let copy = open_table(import_csv(Source::bytes(text), out, options~))
      assert_eq(copy.schema(), s)
      assert_eq(copy.raw(0), t.raw(0))
    }
  }
}

///|
test "a manifest missing its delivery mode cannot default to ordinary restoration" {
  let m = sample().deliver(_ => ()).manifest().stringify()
  let cut = m.replace_all(old="\"segmented\":false,", new="")
  assert_true(cut != m)
  assert_true(fails(() => ignore(Delivery::parse(cut))))
}
