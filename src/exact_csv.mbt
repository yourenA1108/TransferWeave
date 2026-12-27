///|
/// CSV is a text view by default. A decimal rendering can collapse two
/// IBM fractions into one value. This audit tests the actual formatter,
/// decimal reader and target field together, without retaining all rows.
#derive(ToJson, Eq, @debug.Debug)
pub(all) struct CsvIssue {
  row : Int32
  column : String
  reason : String
  original_hex : String
  reconstructed_hex : String?
}

///|
#derive(ToJson, Eq, @debug.Debug)
pub(all) struct CsvAudit {
  scan : ScanResult
  numeric_changes : Int32
  text_changes : Int32
  unrepresentable : Int32
  samples : Array[CsvIssue]
}

///|
pub fn CsvAudit::lossless(self : CsvAudit) -> Bool {
  self.numeric_changes == 0 &&
  self.text_changes == 0 &&
  self.unrepresentable == 0
}

///|
fn csv_reconstruct(
  f : Field,
  value : Value,
  enc : Encoding,
) -> Bytes raise Fault {
  let rendered = value.render()
  let plain = Encoding::Utf8.decode(@utf8.encode(rendered)[:])
  let reconstructed = match f.kind {
    Numeric => parse_numeric(plain)
    Character => Text(plain)
  }
  let result = @buffer.Buffer(capacity=f.width)
  f.write(result, reconstructed, enc, false)
  result.to_bytes()
}

///|
priv struct CsvAuditState {
  mut numeric : Int32
  mut character : Int32
  mut unrepresentable : Int32
  samples : Array[CsvIssue]
  maximum : Int32
}

///|
fn CsvAuditState::check(
  self : CsvAuditState,
  row : Observation,
  index : Int32,
  id : Int32,
) -> Unit raise Fault {
  let wire = row.cell(id)
  let field = row.plan_.meta.fields[id]
  let encoding = row.plan_.meta.encoding
  // Malformed source bytes are a hard error, never an audit warning.
  let value = row.get(id)
  let restored = Some(csv_reconstruct(field, value, encoding)) catch {
    _ => None
  }
  let reason = match restored {
    None => {
      self.unrepresentable += 1
      "cannot import rendered value"
    }
    Some(b) => {
      if wire.equal_to_bytes(b) {
        return
      }
      match field.kind {
        Numeric => {
          self.numeric += 1
          "numeric bytes changed"
        }
        Character => {
          self.character += 1
          "text bytes changed"
        }
      }
    }
  }
  if self.samples.length() < self.maximum {
    let reconstructed_hex = match restored {
      None => None
      Some(bytes) => Some(cell_hex(bytes[:]))
    }
    self.samples.push({
      row: index,
      column: field.name,
      reason,
      original_hex: cell_hex(wire),
      reconstructed_hex,
    })
  }
}

///|
pub fn Table::csv_audit(
  self : Table,
  q : Query,
  samples~ : Int32 = 20,
) -> CsvAudit raise Fault {
  require(
    samples >= 0 && samples <= 10000,
    "samples",
    "expected 0..10000 samples",
  )
  let plan = self.prepare(q)
  let state : CsvAuditState = {
    numeric: 0,
    character: 0,
    unrepresentable: 0,
    samples: [],
    maximum: samples,
  }
  let scan = plan.walk((index, row) => {
    for id in plan.ids {
      state.check(row, index, id)
    }
    true
  })
  {
    scan,
    numeric_changes: state.numeric,
    text_changes: state.character,
    unrepresentable: state.unrepresentable,
    samples: state.samples,
  }
}

///|
/// Only emit a CSV after verifying the selected cells can be restored
/// byte for byte by this library with the returned schema and adequate limits.
pub fn Table::exact_csv_to(
  self : Table,
  q : Query,
  sink : (String) -> Unit raise Fault,
  delimiter~ : Char = ',',
) -> Schema raise Fault {
  let plan = self.prepare(q)
  let audit = self.csv_audit(q, samples=1)
  if !audit.lossless() {
    let issue = audit.samples[0]
    reject(
      "csv-loss",
      "row \{issue.row}, field \{issue.column}: \{issue.reason}",
    )
  }
  let result = self.csv_to(q, sink, delimiter~)
  require(
    result == audit.scan,
    "source-changed",
    "query changed between passes",
  )
  plan.output
}

///|
fn audit_job(p : Params, t : Table) -> Json raise Fault {
  let q = p.query()
  let samples = p.size("samples", 20)
  p.done()
  let audit = t.csv_audit(q, samples~)
  { "lossless": Json(audit.lossless()), "report": Json(audit) }
}
