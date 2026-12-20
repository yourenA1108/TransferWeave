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
  println(restored.csv(@x.query(filter=IsMissing("shipment_inspected"))))
}

///|
fn main {
  demo() catch {
    e => abort(e.description())
  }
}
