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

function evaluate({raw, sample, encoding, rows, pair}) {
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
    raw = restore(raw,pair,parsed?.segmented)
    const codecs = {Utf8:'utf8', Latin1:'latin1', Ascii:'ascii', Windows1252:'windows-1252'}
    const enc = codecs[parsed.dictionary.original.encoding]
    if (!enc) throw Error('清单编码不受支持')
    spec = {encoding:enc}
  }
  const info = call({op:'inspect', ...spec},[raw]).value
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
  const {value:delivery, output:v5} = call({op:wide?'pack':'migrate',...spec},[raw])
  if (delivery.dictionary.legacy.fields.length>256) throw Error('分段后超过 256 列，请使用命令行。')
  const manifest = JSON.stringify(delivery,null,2)
  if (v5.byteLength > 16 * 1024 * 1024) throw Error('V5 超过本页重新导入上限，请使用命令行。')
  const back = restore(v5,manifest,wide)
  const fresh = {encoding:spec.encoding, single_dataset:true, rows:delivery.dictionary.rows}
  if (back.byteLength > 16 * 1024 * 1024) throw Error('恢复文件超过本页重新导入上限，请使用命令行。')
  const comparison = call({op:'compare',inputs:[spec,fresh]},[raw,back]).value
  if (!comparison.identical) throw Error('往返结果存在差异，已停用下载。请使用 CLI compare 查看明细。')
  const stages = [raw,v5,back].map((file,i) => {
    const opts = i === 0 ? spec : fresh
    const {schema,start} = call({op:'inspect',...opts},[file]).value
    const columns = schema.fields.slice(0,32).map(f=>f.name)
    const {data} = call({op:'view',...opts,columns,limit:8,wire_detail:true},[file]).value
    return {file,start,schema,data}
  })
  return {mode,encoding:spec.encoding,stages,manifest,report:comparison.report}
}

self.onmessage = ({data}) => {
  try {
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
