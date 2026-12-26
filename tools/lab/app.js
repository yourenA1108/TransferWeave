const el = id => document.getElementById(id)
const node = (tag,value,cls) => {
  const x = document.createElement(tag)
  if (value !== undefined) x.textContent = value
  if (cls) x.className = cls
  return x
}
const blobURL = (data,type) => URL.createObjectURL(new Blob([data],{type}))
const engine = Uint8Array.from(atob(el('engine').textContent), c=>c.charCodeAt(0))
const source = URL.createObjectURL(new Blob([engine,el('worker').textContent],{type:'text/javascript'}))
const fmt = n=>n.toLocaleString('zh-CN')
const tabs = [...document.querySelectorAll('[data-tab]')]
const labels = tabs.map(b=>b.textContent)
let worker, model, manifest, files = [], name, row=0, column=0
const max = 16*1024*1024

function clear() {
  files.forEach(url=>URL.revokeObjectURL(url))
  files=[]
  el('downloads').replaceChildren()
  el('workspace').hidden = true
  el('outcome').hidden = true
  el('probe').disabled = el('mixup').disabled = false
  model = manifest = null
  if(worker) worker.terminate()
}
function status(text,error=false) {
  el('notice').hidden = !text
  el('notice').textContent = text
  el('notice').className = error?'error':''
}
function fail(message) {
  clear()
  status('未生成交付文件。'+message,true)
}
function launch(request,title) {
  clear()
  name = title
  status('正在逐行检查 '+title+'…')
  worker = new Worker(source)
  worker.onerror = e => fail(e.message || '引擎启动失败，请使用新版 Chrome 或 Edge 打开本地文件。')
  worker.onmessage = ({data}) => {
    if(data.error) { fail(data.error); return }
    if(data.refused || data.mixup) {
      el('outcome').hidden = false
      el('outcome').textContent = data.mixup || '已拒绝恢复改动后的副本。原文件保持不变。 '+data.refused
      el('probe').disabled = el('mixup').disabled = false
      return
    }
    try {
      model = data.result
      manifest = JSON.parse(model.manifest)
      render()
      status('')
      el('workspace').hidden = false
    } catch(e) { fail(e.message) }
  }
  worker.postMessage(request)
}
el('probe').onclick = () => {
  el('outcome').hidden=true
  el('probe').disabled=el('mixup').disabled=true
  const {file,start}=model.stages[1]
  worker.postMessage({probe:true,v5:file,start,manifest:model.manifest})
}
el('mixup').onclick = () => {
  el('outcome').hidden=true
  el('probe').disabled=el('mixup').disabled=true
  worker.postMessage({mixup:true,reference:model.stages[0].file,v5:model.stages[1].file})
}
function loadExample(sample,title) {
  el('form').reset()
  syncInputs()
  launch({sample},title)
}
el('reset').onclick = () => loadExample(sample,'Shipments.xpt')
el('names').onclick = () => loadExample(namesSample,'Names.xpt')
el('select').onclick = () => el('open').showModal()
el('close').onclick = () => el('open').close()
function syncInputs() {
  const paired=!!el('json').files.length
  el('referenceLabel').hidden=!paired
  el('encoding').disabled=paired
  el('rows').disabled=paired && !el('reference').files.length
}
el('json').onchange = () => {
  el('reference').value=''
  el('rows').value=''
  syncInputs()
}
el('reference').onchange=()=>{el('rows').value='';syncInputs()}
el('form').onsubmit = async e => {
  e.preventDefault()
  const f=el('xpt').files[0], side=el('json').files[0]
  el('start').disabled=true
  el('reset').disabled=el('names').disabled=el('select').disabled=true
  el('open').close()
  clear()
  status('正在本机读取文件…')
  try {
    const original=side && el('reference').files[0]
    if([f,side,original].some(file=>file && file.size>max)) throw Error('文件超过 16 MiB，请使用命令行。')
    const raw=new Uint8Array(await f.arrayBuffer())
    const pair=side ? new TextDecoder('utf-8',{fatal:true}).decode(await side.arrayBuffer()):undefined
    const rows=!el('rows').disabled && el('rows').value ? el('rows').valueAsNumber:undefined
    const reference=original ? new Uint8Array(await original.arrayBuffer()):undefined
    launch({raw,pair,rows,reference,encoding:el('encoding').value},f.name)
  } catch(err) { fail(err.message) }
  finally { el('reset').disabled=el('names').disabled=el('select').disabled=el('start').disabled=false }
}
function group(i) {
  return manifest.dictionary.groups?.[i] || {first:i,count:1}
}
function render() {
  const {mode,stages,report,encoding}=model
  const {dictionary:d,segmented}=manifest
  const {fields}=d.original
  const base = name.replace(/\.(xpt|xport)$/i,'')
  el('kind').textContent = {example:'内置示例',file:'本地 V8',pair:'清单恢复',reference:'原件核验',upgrade:'V5 升版'}[mode]
  el('file').textContent = name
  el('meta').textContent = fmt(d.rows)+' 行  ·  '+fields.length+' 列  ·  '+encoding.toUpperCase()+'  ·  '+fmt(stages[0].file.length)+' B (V8)'
  el('verdict').textContent=mode==='reference'?'与原件一致':'往返一致'
  el('members').textContent=stages.map(s=>s.schema.dataset).join(' → ')
  el('mixup').hidden=mode!=='example'
  const notes=[]
  if(mode==='reference') notes.push('已将提供的原始 V8 与 V5 和清单恢复出的文件逐格比较。下载区保留本次输入的原件和交付文件。')
  if(mode==='upgrade') notes.push('已先将 V5 升为 V8。没有配套清单，无法推断以前的长名。')
  if(mode==='pair') notes.push('未提供原始 V8。清单校验通过，下方验证从恢复结果重新导出后能否往返，无法确认是否属于预期批次。')
  if(segmented) notes.push('宽字符字段已分成带长度前缀的多列，请连同清单恢复后再使用。')
  el('note').hidden = !notes.length
  el('note').textContent = notes.join(' ')
  el('checked').textContent = '已核验 '+fmt(report.compared_rows)+' 行 · '+fmt(report.compared_rows*fields.length)+' 个单元格'
  el('metrics').replaceChildren()
  for (const [label,value] of [['字典差异',report.schema_changes.length],['行缺失或移位',report.left_only+report.right_only+report.moved_rows],['值差异',report.different_values],['字节不同的单元格',report.different_bytes]]) {
    const entry=node('div')
    entry.append(node('dt',label),node('dd',value))
    el('metrics').append(entry)
  }
  el('mapping').replaceChildren()
  const used = new Set()
  let collision = false
  fields.forEach((f,i)=>{
    const {first,count}=group(i)
    const legacy=d.legacy.fields.slice(first,first+count)
    const tr=node('tr')
    const prefix=f.name.toUpperCase().slice(0,8)
    if (used.has(prefix)) collision=true
    used.add(prefix)
    for(const [label,title] of [[f.name,f.label],[legacy.map(g=>g.name).join(' + '),legacy.map(g=>g.label).join(' / ')],[stages[2].schema.fields[i].name,stages[2].schema.fields[i].label]]) {
      const td=node('td',label)
      td.title=title
      tr.append(td)
    }
    tr.append(node('td',(f.kind==='Numeric'?'数值':'文本')+' / '+f.width))
    el('mapping').append(tr)
  })
  el('mapcount').textContent=fields.length+' 列 → '+d.legacy.fields.length+' 列 → '+stages[2].schema.fields.length+' 列'
  const extended=fields.some(f=>!/^[a-z_][a-z_0-9]*$/i.test(f.name))
  const reason=extended?'含空格或特殊字符的名称映射为 V5 短名。原有合法短名优先保留。':(collision?'多个字段的前 8 个字符重名，已分配不同短名。':'')
  el('reason').textContent=reason+'悬停查看标签。原始名称与标签保存在 JSON 清单中。'
  el('crc').textContent='V5 · CRC-32  '+manifest.file.crc32.toUpperCase()
  for(const [title,suffix,data] of [['起始 V8','.source.xpt',stages[0].file],['交付 V5','.legacy.xpt',stages[1].file],['配套清单','.legacy.xpt.json',new TextEncoder().encode(model.manifest)],['恢复 V8','.restored.xpt',stages[2].file]]) {
    const a=node('a',title)
    a.href=blobURL(data,suffix.endsWith('json')?'application/json':'application/octet-stream')
    files.push(a.href)
    a.download=base+suffix
    a.append(node('span',fmt(data.length)+' B'),node('b','↓'))
    el('downloads').append(a)
  }
  row=column=0
  if(stages[0].data.length) {
    const missing=stages[0].data[0].values.findIndex(v=>v[0]==='Missing')
    if(missing>=0) column=missing
  }
  show(0)
}
function display([tag,v]) {
  if(tag==='Missing') return v==='.'?'.':'.'+v
  if(tag==='Number' && Number.isInteger(v) && !Number.isSafeInteger(v)) return BigInt(v).toString()
  return String(v).length>100 ? String(v).slice(0,100)+'…' : String(v)
}
function show(i) {
  tabs.forEach((b,j)=>b.setAttribute('aria-pressed', String(i===j)))
  const {schema,data}=model.stages[i]
  el('grid').classList.toggle('compact',schema.fields.length<=3)
  const head=node('tr')
  head.append(node('th','#'))
  for(const f of schema.fields.slice(0,32)) {
    const th=node('th',f.name)
    th.title=f.label
    head.append(th)
  }
  el('cols').replaceChildren(head)
  el('body').replaceChildren()
  data.forEach(({index,values,rounded_hex},r)=>{
    const tr=node('tr')
    tr.append(node('td',index+1))
    values.forEach((v,j)=>{
      const td=node('td')
      const rounded=Object.hasOwn(rounded_hex,schema.fields[j].name)
      const text=(rounded?'≈ ':'')+display(v)
      const button=node('button',text,'value'+(v[0]==='Missing'?' missing':''))
      button.setAttribute('aria-label','第 '+(r+1)+' 行 '+schema.fields[j].name+' '+text)
      if (rounded) button.title='此值无法精确表示为双精度数，点击查看原始字节。'
      const groups=manifest.dictionary.groups
      const field=i===1 && groups ? groups.findIndex(g=>j>=g.first && j<g.first+g.count):j
      button.dataset.field=field
      button.onclick=()=>{ row=r;column=field;highlight() }
      td.append(button)
      tr.append(td)
    })
    el('body').append(tr)
  })
  el('limit').textContent = data.length ? '显示前 '+data.length+' 行、'+Math.min(32,schema.fields.length)+' 列。点选单元格查看字节。数字预览按双精度显示。':'文件没有观测行，仅核对字段字典。'
  el('bytes').hidden=!data.length
  if(data.length) {
    if(i===1 && group(column).first>=32) column=0
    highlight()
  }
  el('grid').scrollLeft=0
}
function highlight() {
  const {first,count}=group(column)
  for(const b of el('body').querySelectorAll('button')) {
    b.setAttribute('aria-pressed',String(b.closest('tr').sectionRowIndex===row && +b.dataset.field===column))
  }
  const f=model.stages[0].schema.fields[column]
  el('cell').textContent='第 '+(row+1)+' 行 · '+f.name
  el('hex').replaceChildren()
  let cut=false
  model.stages.forEach(({file,start,schema},i)=>{
    const index=i===1?first:column
    const sum=fs=>fs.reduce((n,x)=>n+x.width,0)
    const offset=start+row*sum(schema.fields)+sum(schema.fields.slice(0,index))
    const width=sum(schema.fields.slice(index,index+(i===1?count:1)))
    const hex=[...file.subarray(offset,offset+Math.min(width,16))].map(b=>b.toString(16).padStart(2,'0')).join(' ').toUpperCase()
    const line=node('div',undefined,'byte')
    line.append(node('span',labels[i]),node('code',hex+(width>16?' …':'')),node('b','@ '+offset))
    el('hex').append(line)
    cut ||= width>16
  })
  const v=model.stages[0].data[row].values[column]
  const rounded=Object.hasOwn(model.stages[0].data[row].rounded_hex,f.name)
  el('explain').textContent=rounded?'≈ 表示双精度预览有舍入。筛选和往返核对仍区分 IBM 数值低位。':(count>1?'V5 是带长度前缀的承载列，已拼接恢复。':v[0]==='Missing'?display(v)+' 是 SAS 缺失标记，首字节保留缺失类别。':f.kind==='Numeric'?'IBM 十六进制浮点数按原始字节传递。':'定长文本按字节存储，末尾用空格填充。')+(cut?'长字段仅显示前 16 字节。':'')+'偏移从 0 开始。'
}
tabs.forEach((b,i)=>b.onclick=()=>show(i))
el('reset').click()
