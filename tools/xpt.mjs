// Node supplies seekable files and staged output. All XPORT operations run in MoonBit.
import fs from 'node:fs'
import path from 'node:path'
import { run } from '../_build/js/release/build/bridge/bridge.js'

const [action, ...args] = process.argv.slice(2)
const files = []
let options = '{}', out, dict, against
const staged = [], published = [], inputs = []
function readMetadata(name) {
  const raw = fs.readFileSync(name)
  try {
    return new TextDecoder('utf-8', {fatal:true}).decode(raw)
  } catch {
    throw Error('invalid UTF-8 metadata: ' + name)
  }
}
function argument(flag) {
  const arg = args.shift()
  if (!arg || arg.startsWith('--')) throw Error('missing argument for ' + flag)
  return arg
}
function stage(dest) {
  const name = path.resolve(dest)
  if (fs.existsSync(name)) throw Error('refusing to overwrite ' + name)
  const folder = fs.mkdtempSync(path.join(path.dirname(name), '.transferweave-'))
  const temp = path.join(folder,'data')
  const entry = { name, folder, temp, fd:null }
  staged.push(entry)
  entry.fd = fs.openSync(temp,'wx')
  return entry
}
function write(file,b) {
  if (!file) throw Error('output path missing')
  for (let i=0;i<b.length;) {
    const n=fs.writeSync(file.fd,b,i,b.length-i)
    if (!n) throw Error('short write')
    i+=n
  }
}
try {
  if (!action || action==='--help') {
    console.log('node tools/xpt.mjs <action> input.xpt ... [--options JSON|@file] [--out path] [--dict path] [--against original-v8.xpt] [--fail-on-difference]')
    console.log('import preflight inspect verify verify-delivery sparse profile preview revise count view csv-audit csv select lookup compare join append plan migrate restore pack unpack upgrade widths recode')
  } else {
    const seen = new Set()
    while (args.length) {
      const a=args.shift()
      if (!a.startsWith('--')) { files.push(a); continue }
      if (seen.has(a)) throw Error('duplicate '+a)
      seen.add(a)
      if (a==='--fail-on-difference') {
        if (action!=='compare') throw Error('only compare supports --fail-on-difference')
        continue
      }
      const v=argument(a)
      if (a==='--out') out=v
      else if (a==='--dict') dict=v
      else if (a==='--against') against=v
      else if (a==='--options') options=v.startsWith('@') ? readMetadata(v.slice(1)) : v
      else throw Error('unknown flag '+a)
    }
    const writes=['import','revise','pack','unpack','csv','select','migrate','restore','upgrade','recode','append','join'].includes(action)
    if (writes !== Boolean(out)) throw Error(writes ? '--out required' : 'unexpected --out')
    const delivery=['restore','unpack','verify-delivery'].includes(action)
    if (delivery !== Boolean(dict)) throw Error(delivery ? '--dict required' : 'unexpected --dict')
    if (against && !delivery) throw Error('unexpected --against')
    if (delivery && files.length!==1) throw Error('supply one V5 file and use --against for the original V8')
    if (action==='verify-delivery' && !against) throw Error('--against required')
    if (against) files.push(against)
    const opts=options.trim()
    if (!opts.startsWith('{') || !opts.endsWith('}')) throw Error('expected options object')
    const inner=opts.slice(1,-1).trim()
    // Preserve duplicate keys and numeric literals for the strict MoonBit parser.
    const request='{"op":'+JSON.stringify(action)+(inner ? ','+inner : '')+'}'
    const dictionary=dict ? readMetadata(dict) : ''
    for (const name of files) {
      const fd=fs.openSync(name,'r')
      inputs.push(fd)
    }
    const sizes=inputs.map(fd=>{
      const stat=fs.fstatSync(fd)
      if (!stat.isFile() || stat.size>2147483647) throw Error('expected a regular file smaller than 2 GiB')
      return stat.size
    })
    const data=out ? stage(out) : null
    const side=['migrate','pack'].includes(action) ? stage(out+'.json') : null
    globalThis.transferWeaveHost={
      sizes,
      read(i,p,n) {
        const b=new Uint8Array(n)
        for (let j=0;j<n;) {
          const k=fs.readSync(inputs[i],b,j,n-j,p+j)
          if (!k) throw Error('unexpected end of file')
          j+=k
        }
        return b
      },
      send(b) { write(data,b) }
    }
    const response=JSON.parse(run(request,inputs.length,dictionary,Boolean(dict)))
    if (!response.ok) throw Error(response.error)
    // JSON.stringify alone can shorten an exact large integer to its neighbour.
    // Preserve the mathematical integer represented by the JS number.
    const result=JSON.stringify(response.result,(_key,v)=>
      Number.isInteger(v) && !Number.isSafeInteger(v) ? JSON.rawJSON(BigInt(v).toString()) : v)
    if (side) write(side,Buffer.from(result+'\n'))
    for (const f of staged) {
      fs.fsyncSync(f.fd)
      fs.closeSync(f.fd)
      f.fd=null
    }
    for (const f of staged) {
      fs.linkSync(f.temp,f.name)
      published.push(f.name)
    }
    console.log(result)
    if (seen.has('--fail-on-difference') && !response.result.identical) process.exitCode=2
  }
} catch(e) {
  for (const name of published) fs.unlinkSync(name)
  console.error(e.message)
  process.exitCode=1
} finally {
  for (const fd of inputs) fs.closeSync(fd)
  for (const f of staged) {
    if (f.fd!==null) fs.closeSync(f.fd)
    if (fs.existsSync(f.temp)) fs.unlinkSync(f.temp)
    fs.rmdirSync(f.folder)
  }
  delete globalThis.transferWeaveHost
}
