///|
/// Standard reflected CRC-32 for accidental file mixups, not authentication.
let crc_table : Array[UInt32] = Array::makei(256, i => {
  let mut n = i.reinterpret_as_uint()
  for _ in 0..<8 {
    if (n & 1U) == 1U {
      n = (n >> 1) ^ 0xedb88320U
    } else {
      n = n >> 1
    }
  }
  n
})

///|
priv struct StreamCheck {
  mut state : UInt32
  mut length : Int32
}

///|
fn StreamCheck::new() -> StreamCheck {
  { state: 0xffffffffU, length: 0, }
}

///|
fn StreamCheck::update(self : StreamCheck, b : Bytes) -> Unit raise Fault {
  self.length = plus(self.length, b.length())
  let mut state = self.state
  for byte in b {
    let index = (state.reinterpret_as_int() ^ byte.to_int()) & 255
    state = (state >> 8) ^ crc_table[index]
  }
  self.state = state
}

///|
#derive(Eq, ToJson, FromJson, @debug.Debug)
pub(all) struct Fingerprint {
  bytes : Int32
  crc32 : String
}

///|
fn StreamCheck::finish(self : StreamCheck) -> Fingerprint {
  let h = (self.state ^ 0xffffffffU).to_string(radix=16)
  { bytes: self.length, crc32: "0".repeat(8 - h.length()) + h, }
}

///|
pub fn Source::fingerprint(self : Source) -> Fingerprint raise Fault {
  let checksum = StreamCheck::new()
  let mut pos = 0
  while pos < self.size {
    let left = self.size - pos
    let n = if left > 65536 { 65536 } else { left }
    checksum.update(self.read(pos, n))
    pos += n
  }
  checksum.finish()
}

///|
fn json_fingerprint(j : Json) -> Fingerprint raise Fault {
  let checksum = StreamCheck::new()
  checksum.update(@utf8.encode(j.stringify()))
  checksum.finish()
}

///|
#derive(Eq, ToJson, FromJson, @debug.Debug)
pub(all) enum Payload {
  Direct(Dictionary)
  Segmented(PackedDictionary)
}

///|
pub struct Delivery {
  file : Fingerprint
  mapping : Fingerprint
  priv payload : Payload
}

///|
pub fn Delivery::dictionary(self : Delivery) -> Json {
  match self.payload {
    Direct(d) => Json(d)
    Segmented(d) => Json(d)
  }
}

///|
pub fn Delivery::segmented(self : Delivery) -> Bool {
  self.payload is Segmented(_)
}

///|
pub fn Delivery::manifest(self : Delivery) -> Json {
  {
    "type": "transferweave/1",
    "file": Json(self.file),
    "mapping": Json(self.mapping),
    "segmented": Json(self.segmented()),
    "dictionary": self.dictionary(),
  }
}

///|
fn read_fingerprint(j : Json) -> Fingerprint raise Fault {
  let f : Fingerprint = @json.from_json(j) catch {
    _ => reject("manifest", "invalid fingerprint")
  }
  require(Json(f) == j, "manifest", "unexpected fingerprint keys")
  f
}

///|
pub fn Delivery::parse(s : String) -> Delivery raise Fault {
  let manifest = parse_json(s)
  integer_fields(manifest)
  let p = Params::read(manifest, "manifest")
  require(
    p.text("type", "") == "transferweave/1",
    "manifest",
    "unknown manifest revision",
  )
  let file = read_fingerprint(p.required("file"))
  let mapping = read_fingerprint(p.required("mapping"))
  let segmented = match p.required("segmented") {
    True => true
    False => false
    _ => reject("manifest", "expected boolean delivery mode")
  }
  let raw = p.required("dictionary")
  p.done()
  let payload : Payload = if segmented {
    Segmented(PackedDictionary::parse(raw.stringify()))
  } else {
    Direct(Dictionary::parse(raw.stringify()))
  }
  let result : Delivery = { file, mapping, payload, }
  require(
    json_fingerprint(result.dictionary()) == mapping,
    "manifest",
    "dictionary fingerprint mismatch",
  )
  result
}

///|
/// Bind the dictionary to the exact file emitted by this export.
/// The lower level migration methods are available for intentionally
/// edited legacy data and only enforce schema compatibility.
pub fn Table::deliver(
  self : Table,
  sink : (Bytes) -> Unit raise Fault,
  segmented~ : Bool = false,
) -> Delivery raise Fault {
  let checksum = StreamCheck::new()
  let output = (b : Bytes) => {
    checksum.update(b)
    sink(b)
  }
  let payload : Payload = if segmented {
    Segmented(self.pack_to(output))
  } else {
    Direct(self.migrate_to(output))
  }
  let dictionary = match payload {
    Direct(d) => Json(d)
    Segmented(d) => Json(d)
  }
  { file: checksum.finish(), mapping: json_fingerprint(dictionary), payload, }
}

///|
fn Delivery::original_schema(self : Delivery) -> Schema {
  match self.payload {
    Direct(d) => d.original
    Segmented(d) => d.original
  }
}

///|
/// A successful file check is necessary but not sufficient: two original
/// tables can yield identical V5 bytes after shortening labels and names.
fn Delivery::bind_file(self : Delivery, source : Source) -> Table raise Fault {
  require(
    source.size == self.file.bytes,
    "manifest",
    "file size differs from delivery",
  )
  require(
    source.fingerprint() == self.file,
    "manifest",
    "file CRC differs from delivery",
  )
  // An in-band MEMBER signature may be a legitimate text field.
  match self.payload {
    Direct(d) => d.bind(source, single_dataset=true)
    Segmented(d) => d.bind(source, single_dataset=true)
  }
}

///|
fn Delivery::write_bound(
  self : Delivery,
  legacy : Table,
  sink : (Bytes) -> Unit raise Fault,
) -> Schema raise Fault {
  match self.payload {
    Direct(d) => legacy.restore_to(d, sink)
    Segmented(d) => legacy.unpack_to(d, sink)
  }
  layout(self.original_schema()).snapshot()
}

///|
pub fn Delivery::restore_to(
  self : Delivery,
  source : Source,
  sink : (Bytes) -> Unit raise Fault,
) -> Schema raise Fault {
  self.write_bound(self.bind_file(source), sink)
}

///|
/// Report the first differing field and the absolute offset in the V8
/// reference. Never include the cell contents in an error.
fn Table::check_wire(
  self : Table,
  index : Int32,
  expected : BytesView,
  actual : BytesView,
) -> Unit raise Fault {
  if expected == actual {
    return
  }
  let l = self.plan()
  for i, field in l.meta.fields {
    let start = l.offsets[i]
    for j in start..<(start + field.width) {
      if expected[j] != actual[j] {
        let name = Json(field.name).stringify()
        reject(
          "reference",
          "observation differs at row \{index}, column \{name}",
          at=self.position(index) + j,
        )
      }
    }
  }
  reject("reference", "row widths disagree")
}

///|
/// Verify the bytes that would be restored, not just the values visible
/// through Double. Read corresponding blocks of whole rows on both sides.
/// Packed rows are at least as wide as the original, so the V5 block also
/// bounds the reference read. At most one joined row is kept at a time.
fn Delivery::checked_file(
  self : Delivery,
  source : Source,
  reference : Table,
) -> Table raise Fault {
  let expected = self.original_schema()
  require(
    reference.plan().meta.version == V8,
    "reference",
    "expected an original V8 table",
  )
  require(
    reference.rows == self.rows(),
    "reference",
    "row count differs from original",
  )
  if reference.plan().meta != expected {
    let changes = reference.schema().differences(expected)
    if !changes.is_empty() {
      let first = changes[0]
      let where_ = if first.field == "" {
        "table"
      } else {
        Json(first.field).stringify()
      }
      reject("reference", "schema differs at \{where_} (\{first.attribute})")
    }
    reject("reference", "schema differs from original")
  }
  let legacy = self.bind_file(source)
  let plan_ = legacy.plan()
  legacy.blocks(0, legacy.rows, 65536, (first, block) => {
    let count = block.length() / legacy.width
    let raw = reference.directory.source.read(
      reference.position(first),
      count * reference.width,
    )
    let base = legacy.position(first)
    for k in 0..<count {
      let p = k * legacy.width
      let q = k * reference.width
      let cell = block[p:p + legacy.width]
      let row = raw[q:q + reference.width]
      match self.payload {
        Direct(_) => {
          plan_.validate_raw(cell, base + p)
          reference.check_wire(first + k, row, cell)
        }
        Segmented(d) => {
          let obs : Observation = { plan_, pos: base + p, raw: cell, }
          let joined = d.join_row(obs, reference.width)
          reference.check_wire(first + k, row, joined[:])
        }
      }
    }
    true
  })
  legacy
}

///|
/// Validate the V5 file and manifest against an independently supplied
/// original V8 table. Checks schema, row order and raw observation bytes.
/// No output file or full-size reconstructed table is needed.
pub fn Delivery::verify_against(
  self : Delivery,
  source : Source,
  reference : Table,
) -> Unit raise Fault {
  ignore(self.checked_file(source, reference))
}

///|
/// Like restore_to, but verify the entire delivery against the original
/// before invoking the sink. Both sources must stay stable throughout.
pub fn Delivery::restore_checked_to(
  self : Delivery,
  source : Source,
  reference : Table,
  sink : (Bytes) -> Unit raise Fault,
) -> Schema raise Fault {
  let legacy = self.checked_file(source, reference)
  self.write_bound(legacy, sink)
}

///|
pub fn Delivery::rows(self : Delivery) -> Int32 {
  match self.payload {
    Direct(d) => d.rows
    Segmented(d) => d.rows
  }
}
