///|
/// An explicit column transform, applied before writing. Auto-sizing uses
/// actual encoded lengths, including values in the last input block.
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct ColumnEdit {
  source : String
  name : String?
  label : String?
  width : Int32?
  format : Format?
  informat : Format?
}

///|
pub fn column_edit(
  source : String,
  name? : String,
  label? : String,
  width? : Int32,
  format? : Format,
  informat? : Format,
) -> ColumnEdit {
  { source, name, label, width, format, informat, }
}

///|
#derive(Eq, ToJson, @debug.Debug)
pub(all) enum Sizing {
  Preserve
  Grow
  Compact
}

///|
#derive(@debug.Debug)
pub(all) struct RecodeOptions {
  encoding : Encoding?
  sizing : Sizing
  columns : Array[ColumnEdit]
  dataset : String?
  label : String?
}

///|
pub fn recode_options(
  encoding? : Encoding,
  sizing~ : Sizing = Grow,
  columns~ : Array[ColumnEdit] = [],
  dataset? : String,
  label? : String,
) -> RecodeOptions {
  { encoding, sizing, columns: columns.copy(), dataset, label, }
}

///|
#derive(Eq, ToJson, @debug.Debug)
pub(all) struct WidthReport {
  field : String
  source_width : Int32
  required : Int32
  output_width : Int32
  widest_row : Int32?
}

///|
pub struct RecodePlan {
  priv input : Table
  priv target : Layout
  priv ids : Array[Int32]
  priv report : Array[WidthReport]
}

///|
pub fn RecodePlan::schema(self : RecodePlan) -> Schema {
  self.target.snapshot()
}

///|
pub fn RecodePlan::widths(self : RecodePlan) -> Array[WidthReport] {
  self.report.copy()
}

///|
/// The minimum lossless width is determined from the original IBM bytes.
/// Rounding via an intermediate Double would lose low mantissa bits.
fn compact_numeric(raw : BytesView) -> Int32 {
  let mut width = raw.length()
  while width > 2 && raw[width - 1] == b'\x00' {
    width -= 1
  }
  width
}

///|
fn Observation::required_width(
  self : Observation,
  id : Int32,
  enc : Encoding,
) -> Int32 raise Fault {
  let value = self.get(id)
  match value {
    Text(s) => enc.encode(s).length()
    _ => compact_numeric(self.cell(id))
  }
}

///|
fn select_width(
  option : Sizing,
  requested : Int32?,
  old : Int32,
  needed : Int32,
) -> Int32 {
  if requested is Some(n) {
    return n
  }
  match option {
    Preserve => old
    Grow => if old >= needed { old } else { needed }
    Compact => needed
  }
}

///|
fn RecodeOptions::edits(self : RecodeOptions, l : Layout) -> Array[ColumnEdit] {
  if self.columns.is_empty() {
    l.meta.fields.map(f => column_edit(f.name))
  } else {
    self.columns.copy()
  }
}

///|
/// No header is emitted by planning. Verify charset representability,
/// collisions and every proposed narrowing before the caller opens a sink.
pub fn plan_recode(
  t : Table,
  options : RecodeOptions,
) -> RecodePlan raise Fault {
  let l = t.plan()
  let enc = options.encoding.unwrap_or(l.meta.encoding)
  let edits = options.edits(l)
  let ids = l.selection(edits.map(e => e.source))
  let required = ids.map(i => {
    if l.meta.fields[i].kind == Numeric {
      2
    } else {
      1
    }
  })
  let widest : Array[Int32?] = Array::make(ids.length(), None)
  let fields = []
  for j, i in ids {
    let old = l.meta.fields[i]
    let e = edits[j]
    let replacement : Field = {
      ..old,
      name: e.name.unwrap_or(old.name),
      label: e.label.unwrap_or(old.label),
      width: e.width.unwrap_or(old.width),
      format: e.format.unwrap_or(old.format),
      informat: e.informat.unwrap_or(old.informat),
    }
    fields.push(replacement)
  }
  let draft : Schema = {
    ..l.meta,
    dataset: options.dataset.unwrap_or(l.meta.dataset),
    label: options.label.unwrap_or(l.meta.label),
    version: V8,
    encoding: enc,
    fields,
  }
  ignore(layout(draft))
  t.blocks(0, t.rows, 65536, (first, b) => {
    let p = t.position(first)
    for off = 0; off < b.length(); off = off + t.width {
      let index = first + off / t.width
      let row : Observation = {
        plan_: l,
        raw: b[off:off + t.width],
        pos: p + off,
      }
      for j, i in ids {
        let n = row.required_width(i, enc)
        if n > required[j] {
          required[j] = n
          widest[j] = Some(index)
        }
      }
    }
    true
  })
  let report = []
  for j, i in ids {
    let old = l.meta.fields[i]
    let n = required[j]
    let width = select_width(options.sizing, edits[j].width, old.width, n)
    require(
      width >= n,
      "narrowing",
      "\{old.name} requires \{n} bytes, requested \{width}",
    )
    fields[j] = { ..fields[j], width, }
    report.push({
      field: old.name,
      source_width: old.width,
      required: n,
      output_width: width,
      widest_row: widest[j],
    })
  }
  let target = layout(draft)
  ignore(times(t.rows, target.width))
  { input: t, target, ids, report, }
}

///|
fn RecodePlan::convert(
  self : RecodePlan,
  row : Observation,
) -> Bytes raise Fault {
  let out = @buffer.Buffer(capacity=self.target.width)
  for j, i in self.ids {
    let field = self.target.meta.fields[j]
    match field.kind {
      Character =>
        field.write(out, row.get(i), self.target.meta.encoding, false)
      Numeric => {
        let cell = row.cell(i)
        ignore(row.get(i))
        if field.width < cell.length() {
          require(
            compact_numeric(cell) <= field.width,
            "source-changed",
            "numeric value no longer fits",
          )
          out.write_bytesview(cell[:field.width])
        } else {
          copy_widened(out, field, cell)
        }
      }
    }
  }
  out.to_bytes()
}

///|
pub fn RecodePlan::write_to(
  self : RecodePlan,
  sink : (Bytes) -> Unit raise Fault,
) -> Unit raise Fault {
  let t = self.input
  let w = Writer::new(self.target.meta, t.rows, sink)
  let plan_ = t.plan()
  t.blocks(0, t.rows, 65536, (i, b) => {
    let p = t.position(i)
    for j = 0; j < b.length(); j = j + t.width {
      let row : Observation = { plan_, raw: b[j:j + t.width], pos: p + j, }
      w.copy_rows(self.convert(row))
    }
    true
  })
  w.finish()
}

///|
pub fn recode(t : Table, options : RecodeOptions) -> Bytes raise Fault {
  let out = @buffer.Buffer()
  plan_recode(t, options).write_to(b => out.write_bytesview(b[:]))
  out.to_bytes()
}
