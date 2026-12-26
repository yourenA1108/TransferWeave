// Deterministic range probe and corrupted inputs against the actual JS build.
import {run} from '../_build/js/release/build/bridge/bridge.js'
import assert from 'node:assert/strict'
import {performance} from 'node:perf_hooks'
const call=(request,data,onChunk=()=>{})=>{
  let calls=0,total=0,peak=0
  globalThis.transferWeaveHost={
    sizes:[data.length],
    read(i,pos,n){
      assert.equal(i,0)
      assert.ok(pos>=0 && n>=0 && pos+n<=data.length)
      calls++;total+=n;peak=Math.max(peak,n)
      return data.slice(pos,pos+n)
    },
    send:onChunk
  }
  const r=JSON.parse(run(JSON.stringify(request),1,'',false))
  return {...r,calls,total,peak}
}
function make(n,width) {
  const csv=['id,body,flag']
  for(let i=0;i<n;i++) csv.push(i+',value,'+(i%3))
  const bytes=new TextEncoder().encode(csv.join('\r\n'))
  const schema={dataset:'Wide',columns:[
    {name:'id',kind:'numeric'},
    {name:'body',kind:'character',width},
    {name:'flag',kind:'numeric'}
  ]}
  const chunks=[]
  const r=call({op:'import',schema},bytes,c=>chunks.push(c))
  assert.ok(r.ok,r.error)
  return new Uint8Array(Buffer.concat(chunks))
}
const wide=make(5000,4096)
const q={columns:['id'],first:4800,length:200,where:['eq','flag',2],single_dataset:true}
const sparse=call({op:'sparse',...q},wide)
const dense=call({op:'view',...q},wide)
assert.deepEqual(sparse.result.data,dense.result.data)
assert.equal(sparse.result.data.length,66)
assert.equal(sparse.result.stats.payload_bytes,8*(200+66))
assert.ok(sparse.total<4096 && dense.total>800000)
const t0=performance.now()
const verified=call({op:'verify'},wide)
assert.ok(verified.ok && verified.result.verified)
assert.ok(verified.peak<=65536)
console.log(JSON.stringify({node:process.version,file:wide.length,rows:5000,rowWidth:4112,
  matched:66,sparseBytes:sparse.total,denseBytes:dense.total,largestRead:verified.peak,
  verifyMilliseconds:Math.round(performance.now()-t0)}))
const small=make(3,20)
let seed=0x09042026
function next(n){
  seed=(Math.imul(seed,1664525)+1013904223)>>>0
  return seed%n
}
let rejected=0
for(let i=0;i<2500;i++){
  const x=small.slice()
  const k=1+next(4)
  for(let j=0;j<k;j++) x[next(x.length)]^=1+next(255)
  const r=call({op:'verify'},x)
  if(!r.ok) {
    assert.ok(r.error.length>0)
    rejected++
  }
}
console.log('2500 deterministic mutations, no trap or out-of-range read; controlled errors:',rejected)
// Count actual host callback reads (including headers and final padding probes).
// Run the same input in physical order and with a unique key.
const sequential=make(25000,8)
for (const keys of [[],['id']]) {
  const calls=[0,0]
  let peak=0
  globalThis.transferWeaveHost={
    sizes:[sequential.length,sequential.length],
    read(i,pos,n) {
      assert.ok((i===0 || i===1) && pos>=0 && n>0 && pos+n<=sequential.length)
      calls[i]++
      peak=Math.max(peak,n)
      return sequential.slice(pos,pos+n)
    },
    send(){throw Error('compare emitted a file')}
  }
  const result=JSON.parse(run(JSON.stringify({op:'compare',keys}),2,'',false))
  assert.ok(result.ok && result.result.identical,result.error)
  assert.equal(result.result.report.compared_rows,25000)
  console.log(JSON.stringify({comparison:keys.length?'keyed':'ordered',rows:25000,calls,peak}))
  assert.ok(peak<=65536)
  assert.ok(calls.every(n=>n<=40),'comparison issued too many reads')
}
delete globalThis.transferWeaveHost
