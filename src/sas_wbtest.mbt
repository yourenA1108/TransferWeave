///|
test "SAS NAMESTR declares long formats and padding even at a record boundary" {
  let f = numeric(
    "longvarname",
    label="X".repeat(47),
    format=Format::parse("LONGFMTNAME."),
  )
  let b = encode(schema("TEMP2", [f]), [[Number(1.0)]])
  // One label entry: 10+11+47+12+1=81 bytes, padded to two records.
  assert_eq(b.length(), 1200)
  assert_eq(word(b, 760), 47)
  assert_eq(word(b, 762), 11)
  assert_eq(word(b, 764), 1)
  assert_eq(word(b, 886), 12)
  assert_eq(word(b, 888), 1)
  assert_eq(b[960], b' ')
  assert_eq(open_table(b).schema().fields[0], f)
  assert_true(fails(() => ignore(open_table(alter(b, 763, b'\x0a')))))
  assert_true(fails(() => ignore(open_table(alter(b, 696, b'Q')))))
  // Older writers left both words zero.
  let legacy = alter(alter(b, 763, b'\x00'), 765, b'\x00')
  assert_eq(open_table(legacy).schema().fields[0], f)
}

///|
test "inline SAS names retain widths and decimals in a mixed LABELV9 entry" {
  let f = Format::parse("BEST12.2")
  assert_eq(extension_format(f, "BEST"), f)
  assert_eq(extension_format(Format::parse("12."), ""), Format::parse("12."))
  assert_true(fails(() => ignore(extension_format(f, "WORDX"))))
  let col = {
    ..numeric("n", format=f),
    informat: Format::parse("DATETIMEZONE18."),
  }
  let b = encode(schema("T", [col]), [[Missing('Z')]])
  assert_eq(word(b, 762), 4)
  assert_eq(word(b, 764), 12)
  let t = open_table(b)
  assert_eq(t.schema().fields[0], col)
  assert_eq(t.value(0, "n"), Missing('Z'))
  assert_true(fails(() => ignore(open_table(alter(b, 765, b'\x0b')))))
}

///|
test "NAMESTR that promises a long format without an extension is invalid" {
  let b = encode(
    schema("T", [numeric("x", format=Format::parse("DATETIME20."))]),
    [[Number(12.0)]],
  )
  assert_eq(word(b, 760), 1)
  assert_eq(word(b, 762), 8)
  assert_eq(word(b, 764), 1)
  assert_true(fails(() => ignore(open_table(alter(b, 763, b'\x09')))))
  assert_true(fails(() => ignore(open_table(alter(b, 765, b'\x09')))))
}
