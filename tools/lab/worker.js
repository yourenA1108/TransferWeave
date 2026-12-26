// The generated page prepends the code of the compiled MoonBit bridge.
function call(options, files, manifest) {
  const chunks = []
  let bytes = 0
  globalThis.transferWeaveHost = {
    sizes: files.map(f => f.byteLength),
    read(i, pos, n) {
      if (pos < 0 || n < 0 || pos+n > files[i].length) throw Error('文件范围错误')
      return files[i].slice(pos, pos+n)
    },
    send(chunk) {
      bytes += chunk.length
      if (bytes > 24 * 1024 * 1024) throw Error('输出超过 24 MiB，请使用命令行。')
      chunks.push(chunk)
    }
  }
  let result
  try {
    result = JSON.parse(run(JSON.stringify(options),files.length,manifest ?? '',manifest !== undefined))
  } finally {
    delete globalThis.transferWeaveHost
  }
  if (!result.ok) throw Error(result.error)
  const output = new Uint8Array(bytes)
  let pos = 0
  for (const chunk of chunks) {
    output.set(chunk,pos)
    pos += chunk.length
  }
  return {value:result.result,output}
}

function restore(v5, text, packed) {
  return call({op:packed ? 'unpack' : 'restore'},[v5],text).output
}

function evaluate({raw, sample, encoding, rows, pair, reference}) {
  let supplied
  let mode = 'file'
  let spec = {encoding}
  if (rows !== undefined) spec.rows = rows
  if (sample) {
    mode = 'example'
    raw = call({op:'import', ...sample.spec},[new TextEncoder().encode(sample.csv)]).output
    spec = {encoding:'utf8'}
  } else if (pair !== undefined) {
    mode = 'pair'
    const parsed = JSON.parse(pair)
    const restored = restore(raw,pair,parsed?.segmented)
    const codecs = {Utf8:'utf8', Latin1:'latin1', Ascii:'ascii', Windows1252:'windows-1252'}
    const enc = codecs[parsed.dictionary.original.encoding]
    if (!enc) throw Error('清单编码不受支持')
    spec = {encoding:enc}
    if (reference !== undefined) {
      mode = 'reference'
      supplied = {v5:raw, delivery:parsed, back:restored}
      raw = reference
      if (rows !== undefined) spec.rows = rows
    } else {
      raw = restored
    }
  }
  const info = call({op:'inspect', ...spec},[raw]).value
  if (supplied && info.schema.version !== 'V8') throw Error('原件必须是 V8 文件。')
  if (info.schema.fields.length > 256) throw Error('超过 256 列，请使用命令行。')
  const bounds = info.bounds
  if (spec.rows === undefined && bounds.declared == null && bounds.minimum !== bounds.maximum) {
    throw Error('文件尾部有歧义。可能为 '+bounds.minimum+' 至 '+bounds.maximum+' 行，请根据交接记录填入准确行数。')
  }
  if (info.schema.version === 'V5') {
    mode = 'upgrade'
    raw = call({op:'upgrade',...spec},[raw]).output
    spec = {encoding:spec.encoding}
  }
  const wide = info.schema.fields.some(f=>f.width>200)
  // In reference mode compare the actual supplied delivery, never a new
  // migration of the reference, which could hide a wrong-but-valid pair.
  const migrated = supplied ? null : call({op:wide?'pack':'migrate',...spec},[raw])
  const delivery = supplied ? supplied.delivery : migrated.value
  const v5 = supplied ? supplied.v5 : migrated.output
  if (delivery.dictionary.legacy.fields.length>256) throw Error('分段后超过 256 列，请使用命令行。')
  const manifest = supplied ? pair : JSON.stringify(delivery,null,2)
  if (v5.byteLength > 16 * 1024 * 1024) throw Error('V5 超过本页重新导入上限，请使用命令行。')
  const back = supplied ? supplied.back : restore(v5,manifest,wide)
  const fresh = {encoding:spec.encoding, single_dataset:true, rows:delivery.dictionary.rows}
  if (back.byteLength > 16 * 1024 * 1024) throw Error('恢复文件超过本页重新导入上限，请使用命令行。')
  const comparison = call({op:'compare',inputs:[spec,fresh],wire_detail:true},[raw,back]).value
  if (!comparison.identical) {
    const r = comparison.report
    const hit = r.samples[0]
    const point = comparison.locations[0]
    let detail = ''
    if (hit?.category==='added') detail = '恢复件从第 '+(hit.right_row+1)+' 行起多出数据。'
    else if (hit?.category==='removed') detail = '原件从第 '+(hit.left_row+1)+' 行起缺少对应行。'
    else if (hit) detail = '首个单元格差异在第 '+(hit.left_row+1)+' 行，列名「'+hit.column+'」。'
    if (point) {
      const address = n=>n==null?'字段已结束':String(n)
      detail += '字节偏移从 0 开始，原件 '+address(point.left_offset)+'，恢复件 '+address(point.right_offset)+'。'
    }
    const title = supplied ? '原始 V8 与恢复结果不符。' : '往返结果存在差异。'
    throw Error(title+'字段或表属性差异 '+r.schema_changes.length+' 项，字节不同 '+r.different_bytes+' 格，未配对行 '+(r.left_only+r.right_only)+' 行。'+detail+'已停用下载。')
  }
  const stages = [raw,v5,back].map((file,i) => {
    const opts = i === 0 ? spec : fresh
    const {schema,start} = call({op:'inspect',...opts},[file]).value
    const columns = schema.fields.slice(0,32).map(f=>f.name)
    const {data} = call({op:'view',...opts,columns,limit:8,wire_detail:true},[file]).value
    return {file,start,schema,data}
  })
  return {mode,encoding:spec.encoding,stages,manifest,report:comparison.report}
}

// Change only the part of the sample member name beyond byte eight.
// Verify that the actual V5 files match before demonstrating the mix-up.
function mixup(reference,v5) {
  const original=call({op:'inspect'},[reference]).value.schema.dataset
  const other=original+' B'
  const copy=call({op:'recode',dataset:other,sizing:'preserve'},[reference]).output
  const alternative=call({op:'migrate'},[copy])
  if (v5.length!==alternative.output.length || !v5.every((byte,i)=>byte===alternative.output[i])) {
    throw Error('两份 V5 不同，无法演示相同短名。')
  }
  const side=JSON.stringify(alternative.value)
  const wrong=restore(v5,side,false)
  if (call({op:'inspect'},[wrong]).value.schema.dataset!==other) throw Error('未能重现清单误配。')
  try {
    call({op:'verify-delivery'},[v5,reference],side)
  } catch(e) {
    if (!e.message.includes('reference: schema differs at table (dataset)')) throw e
    return '已拦截错配。两份 V5 逐字节相同，另一份清单也能通过文件校验，却会把「'+original+'」恢复成「'+other+'」。对照 V8 原件后发现表名不同。下载文件保持不变。'
  }
  throw Error('未检出错配清单。')
}

self.onmessage = ({data}) => {
  try {
    if (data.mixup) {
      self.postMessage({mixup:mixup(data.reference,data.v5)})
      return
    }
    if (data.probe) {
      // Structured cloning makes this a private copy of the downloadable V5.
      const {v5,start,manifest} = data
      v5[Math.min(v5.length-1,start)] ^= 1
      try {
        restore(v5,manifest,JSON.parse(manifest).segmented)
      } catch (e) {
        if (!e.message.includes('file CRC differs')) throw e
        self.postMessage({refused:e.message})
        return
      }
      throw Error('未能检出文件变化')
    }
    const result = evaluate(data)
    self.postMessage({result},result.stages.map(s=>s.file.buffer))
  } catch(e) {
    self.postMessage({error:String(e.message || e).slice(0,540)})
  }
}
