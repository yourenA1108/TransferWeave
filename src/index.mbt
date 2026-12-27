///|
/// Unique keys are encoded with byte lengths and normalized numeric widths.
/// Missing keys are rejected rather than matched to other missing values.
pub struct KeyIndex {
  priv input : Table
  priv ids : Array[Int32]
  priv positions : Map[Bytes, Int32]
  key_bytes : Int32
}

///|
fn key_ids(t : Table, names : Array[String]) -> Array[Int32] raise Fault {
  require(!names.is_empty(), "key", "provide at least one key field")
  require(names.length() <= 64, "key", "at most 64 fields per key")
  t.plan().selection(names)
}

///|
fn key_piece(
  out : @buffer.Buffer,
  kind : Kind,
  raw : BytesView,
  enc : Encoding,
) -> Unit raise Fault {
  match kind {
    Character => {
      let text = enc.decode(strip_right(raw))
      require(text != "", "key", "blank character key")
      let data = @utf8.encode(text)
      out.write_byte(b'C')
      out.write_int_be(data.length())
      out.write_bytesview(data[:])
    }
    Numeric => {
      let value = decode_number(raw)
      require(!value.is_missing(), "key", "missing numeric key")
      out.write_byte(b'N')
      if value == Number(0.0) {
        out.write_bytesview(Bytes::make(8, b'\x00')[:])
      } else {
        out.write_bytesview(raw)
        for _ in raw.length()..<8 {
          out.write_byte(b'\x00')
        }
      }
    }
  }
}

///|
fn Observation::key(
  self : Observation,
  ids : Array[Int32],
) -> Bytes raise Fault {
  let out = @buffer.Buffer()
  for i in ids {
    let f = self.plan_.meta.fields[i]
    key_piece(out, f.kind, self.cell(i), self.plan_.meta.encoding)
  }
  out.to_bytes()
}

///|
fn Table::observation(self : Table, i : Int32) -> Observation raise Fault {
  { plan_: self.plan(), pos: self.position(i), raw: self.raw(i)[:], }
}

///|
pub fn Table::index_by(
  self : Table,
  names : Array[String],
  max_rows~ : Int32 = 1000000,
  max_bytes~ : Int32 = 67108864,
) -> KeyIndex raise Fault {
  require(
    self.rows <= max_rows && max_bytes >= 0,
    "index-limit",
    "index exceeds row or byte budget",
  )
  let ids = key_ids(self, names)
  let positions : Map[Bytes, Int32] = Map([])
  let mut key_bytes = 0
  let plan_ = self.plan()
  self.blocks(0, self.rows, 65536, (i, b) => {
    let p = self.position(i)
    for j = 0; j < b.length(); j = j + self.width {
      let row : Observation = { plan_, raw: b[j:j + self.width], pos: p + j, }
      let key = row.key(ids)
      let index = i + j / self.width
      if positions.get(key) is Some(prev) {
        reject("duplicate-key", "rows \{prev} and \{index}", at=p + j)
      }
      require(
        key.length() <= max_bytes - key_bytes,
        "index-limit",
        "key byte budget exceeded",
      )
      key_bytes += key.length()
      positions[key] = index
    }
    true
  })
  { input: self, ids, positions, key_bytes, }
}

///|
pub fn KeyIndex::lookup(
  self : KeyIndex,
  values : Array[Value],
) -> Int32? raise Fault {
  require(
    values.length() == self.ids.length(),
    "arity",
    "incorrect number of key components",
  )
  let out = @buffer.Buffer()
  let meta = self.input.plan().meta
  for j, i in self.ids {
    let field = meta.fields[i]
    let value = values[j]
    value.check(field.kind)
    let raw = match value {
      Number(_) | Missing(_) => encode_number(value)
      Text(s) => {
        require(!s.has_suffix(" "), "key", "lookup key has trailing spaces")
        let data = meta.encoding.encode(s)
        require(
          data.length() <= field.width,
          "key",
          "lookup key exceeds stored width",
        )
        data
      }
    }
    key_piece(out, field.kind, raw[:], meta.encoding)
  }
  self.positions.get(out.to_bytes())
}

///|
pub fn KeyIndex::get(
  self : KeyIndex,
  values : Array[Value],
  columns~ : Array[String] = [],
) -> Array[Value]? raise Fault {
  let t = self.input
  ignore(t.plan().selection(columns))
  match self.lookup(values) {
    None => None
    Some(i) => Some(t.row(i, columns~))
  }
}

///|
priv struct Matching {
  left : Array[Int32]
  right : Array[Int32]
  unmatched : Int32
}

///|
fn match_rows(
  a : Table,
  b : Table,
  names : Array[String],
  max_rows : Int32,
  max_bytes : Int32,
) -> Matching raise Fault {
  let x = key_ids(a, names)
  let y = key_ids(b, names)
  for k, i in x {
    require(
      a.plan().meta.fields[i].kind == b.plan().meta.fields[y[k]].kind,
      "key",
      "incompatible key \{names[k]}",
    )
  }
  require(
    a.rows <= max_rows && b.rows <= max_rows - a.rows,
    "index-limit",
    "combined row budget exceeded",
  )
  let first = a.index_by(names, max_rows~, max_bytes~)
  let second = b.index_by(
    names,
    max_rows~,
    max_bytes=max_bytes - first.key_bytes,
  )
  let left = Array::make(a.rows, -1)
  let right = Array::make(b.rows, -1)
  let mut unmatched = 0
  for key, i in first.positions {
    match second.positions.get(key) {
      None => unmatched += 1
      Some(j) => {
        left[i] = j
        right[j] = i
      }
    }
  }
  { left, right, unmatched, }
}
