///|
fn demo() -> Unit raise @x.Fault {
  let s = @x.schema("StoreRecords", [
    @x.numeric(
      "shipment_identifier",
      label="Identifier supplied by the warehouse management system",
    ),
    @x.numeric("shipment_inspected"),
    @x.character("warehouse", 16),
  ])
  let input = @x.encode(s, [
    [Number(101.0), Missing('A'), Text("南京")],
    [Number(102.0), Number(1.0), Text("广州")],
  ])
  let table = @x.open_table(input)
  let (legacy, d) = table.migrate()
  println("V5 columns: " + d.legacy.fields.map(f => f.name).join(", "))
  let mapping = @x.Dictionary::parse(d.serialize())
  let restored = @x.open_table(
    mapping.bind(@x.Source::bytes(legacy)).restore(mapping),
  )
  let result = @x.compare(table, restored)
  println("rows: \{result.compared_rows}, identical: \{result.identical()}")
  if !result.identical() {
    abort("shipment round trip changed data")
  }
  println(restored.csv(@x.query(filter=IsMissing("shipment_inspected"))))
  // The V5 aliases must protect a legal name even when it appears second.
  let names = @x.schema("Batch 07", [
    @x.numeric("a b"),
    @x.numeric("a_b"),
    @x.numeric("a-b"),
  ])
  let original = @x.encode(names, [[Number(15.0), Missing('A'), Missing('_')]])
  let (short, dict) = @x.open_table(original).migrate()
  let aliases = dict.legacy.fields.map(f => f.name)
  let back = dict.bind(@x.Source::bytes(short)).restore(dict)
  if aliases != ["A_B1", "A_B", "A_B2"] || back != original {
    abort("name collision or lost missing code")
  }
  println("a b, a_b, a-b -> " + aliases.join(", ") + " -> V8 bytes identical")
}

///|
fn main {
  demo() catch {
    e => abort(e.description())
  }
}
