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
pub(all) struct Fingerprint {
  bytes : Int32
  crc32 : String
} derive(Eq, ToJson, FromJson, @debug.Debug)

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
pub(all) enum Payload {
  Direct(Dictionary)
  Segmented(PackedDictionary)
} derive(Eq, ToJson, FromJson, @debug.Debug)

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
pub fn Delivery::restore_to(
  self : Delivery,
  source : Source,
  sink : (Bytes) -> Unit raise Fault,
) -> Schema raise Fault {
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
  // The manifest identifies one emitted table. An in-band header prefix
  // can be a legitimate text field. Keep row, schema and payload checks.
  match self.payload {
    Direct(d) => {
      let t = d.bind(source, single_dataset=true)
      t.restore_to(d, sink)
      layout(d.original).snapshot()
    }
    Segmented(d) => {
      let t = d.bind(source, single_dataset=true)
      t.unpack_to(d, sink)
      layout(d.original).snapshot()
    }
  }
}

///|
pub fn Delivery::rows(self : Delivery) -> Int32 {
  match self.payload {
    Direct(d) => d.rows
    Segmented(d) => d.rows
  }
}
