"""Optional comparison. Run with MoonBit rc2 and the oracle packages.
Downloads immutable upstream snapshots into work. No upstream source is distributed.
"""
import argparse
import hashlib
import io
import json
import re
import subprocess
import tempfile
import urllib.request
import zipfile
from pathlib import Path
import pandas as pd
import pyreadstat as rs
from oracle import check, job

root=Path(__file__).resolve().parents[1]
cases=[
 ('any07557-wq/-MoonXPT','bad7ec0158c5585b3a2ba1b0fe99528cfa1ffd7a','any07557/moonxpt',
  ['.'],'read_library(input_from_bytes(b))','moonx.zip'),
 ('ihb2032/MoonFrame','4012aa967407557227240d5cf7194ce81f903e40','ihb2032/MoonFrame',
  ['internal/xport','series','types','internal/buffer','internal/numeric','internal/order','internal/column','internal/text'],
  'read_xport_frame(b)','frame3.zip')]

DIGESTS = {
    'moonx.zip': '0bea512548e58145c3006f0261396d5b68bd1f2d8a360c5bf0930dd578599282',
    'frame3.zip': '912ed48c083029e80530daf5924fc7fa2e5039adc6ad36fa34ab3c874e35edcb',
}

# These tests are injected into the two pinned readers. Their expected cells
# come from examples/input.csv, independently of TransferWeave's decoder.
MOONXPT = r'''
  let options = { ..ReadOptions::default(), row_hints: { "SHIPMENT": 3L } }
  let reader = Reader::new(input_from_bytes(b, chunk_size=17), options~)
  let meta = reader.next_dataset().unwrap()
  let names = ["SHIPMENT", "SHIPMEN1", "WAREHOUS"]
  assert_true(meta.variables.length() == names.length())
  for i in 0..<3 {
    assert_true(text_field(meta.variables[i].name, Ascii) == names[i])
  }
  let expected : Array[NumericValue] = [Missing(b'A'), Finite(1.0), Missing(b'_')]
  let text = ["North, bay 1", "南京", "广州"]
  for i in 0..<3 {
    let row = reader.next_row().unwrap()
    assert_true(row.values[0] == Numeric(Finite(1001.0 + i.to_double())))
    assert_true(row.values[1] == Numeric(expected[i]))
    let raw = @utf8.encode(text[i])
    let padded = Bytes::makei(32, j => if j < raw.length() { raw[j] } else { b' ' })
    assert_true(row.values[2] == Character(padded))
  }
  assert_true(reader.next_row() is None)
  assert_true(reader.next_dataset() is None)
'''

MOONFRAME = r'''
  let (columns, rows) = read_xport_frame(b)
  assert_true(rows == 3 && columns.length() == 3)
  let names = ["SHIPMENT", "SHIPMEN1", "WAREHOUS"]
  let text = ["North, bay 1", "南京", "广州"]
  for i in 0..<3 {
    assert_true(columns[i].0 == names[i])
    assert_true(columns[0].1.get(i).as_float() == 1001.0 + i.to_double())
    assert_true(columns[2].1.get(i).as_string() == text[i])
  }
  // MoonFrame intentionally maps all SAS missing tags to its Null scalar.
  assert_true(columns[1].1.is_null(0))
  assert_true(columns[1].1.get(1).as_float() == 1.0)
  assert_true(columns[1].1.is_null(2))
'''

def delivery(tmp):
    """Produce V5 with the public CLI; keep the JSON away from both V5 readers."""
    original,legacy,back=(tmp/f'{s}.xpt' for s in ('original','legacy','back'))
    spec=json.loads((root/'examples/import.json').read_text('utf8'))
    job('import',root/'examples/input.csv',opts=spec,out=original)
    job('migrate',original,out=legacy)
    manifest=legacy.with_suffix('.xpt.json')
    job('restore',legacy,dictionary=manifest,out=back)
    result=job('compare',original,back)
    check(result['identical'] and result['report']['compared_rows']==3, 'round trip differs')
    view=job('view',back)
    check([row['values'][1] for row in view['data']]==[
        ['Missing','A'],['Number',1],['Missing','_']], 'lost missing tag')
    # Simulate a different but structurally valid observation under the same manifest.
    changed=tmp/'changed.xpt'
    payload=legacy.read_bytes()
    check(payload.count(b'North, bay 1')==1,'warehouse not unique')
    changed.write_bytes(payload.replace(b'North, bay 1',b'North, bay 2'))
    refused=tmp/'refused.xpt'
    job('restore',changed,dictionary=manifest,out=refused,error='file CRC differs')
    check(not refused.exists(),'published a damaged delivery')
    print('V8 -> V5 + manifest -> V8: 3 rows, .A and ._ retained; one-byte edit refused')
    return original,legacy

def tree_digest(archive):
    """Hash relative names and file bytes; GitHub can rename the ZIP root."""
    entries={}
    prefix=None
    for info in archive.infolist():
        head,slash,name=info.filename.partition('/')
        if prefix is None:
            prefix=head
        check(slash and head==prefix and head, 'inconsistent snapshot root')
        if info.is_dir():
            continue
        check(name not in entries and '\\' not in name and
              all(part not in ('','.','..') for part in name.split('/')), 'invalid snapshot path')
        entries[name]=info
    digest=hashlib.sha256()
    for name,info in sorted(entries.items()):
        digest.update(name.encode('utf8')+b'\0')
        digest.update(hashlib.sha256(archive.read(info)).digest())
    return digest.hexdigest()

def fixture(tmp,v):
    names=['long_shared_first','long_shared_second','txt'] if v==8 else ['FIRST','SECOND','TXT']
    df=pd.DataFrame({names[0]:[1.,None,-2.5],names[1]:[0.,3.1,1000.],names[2]:['car','dog','cat']})
    file=tmp/f'probe{v}.xpt'
    rs.write_xport(df,str(file),file_format_version=v,table_name='EXAMPLE',file_label='Table',
        column_labels={names[0]:'Long '*12 if v==8 else 'Short',names[2]:'Comment'},
        variable_format={names[1]:'DATE9.'})
    return file

def stage(tmp,archive,module,dirs,body,files,legacy):
    target=tmp/module.split('/')[-1]
    target.mkdir()
    (target/'moon.mod').write_text(f'name = "{module}"\nversion = "0.0.1"\n','utf8')
    for pkg in dirs:
        dest=target/pkg
        dest.mkdir(parents=True,exist_ok=True)
        # Read only production code. Omit optional test dependencies.
        for name in archive.namelist():
            path=Path(*Path(name).parts[1:])
            if path.parent!=Path(pkg) or path.name.endswith('test.mbt'):
                continue
            if path.suffix=='.mbt':
                (dest/path.name).write_bytes(archive.read(name))
            if path.name=='moon.pkg':
                s=archive.read(name).decode('utf8')
                first=re.search(r'import\s*\{[^}]*\}',s)
                (dest/path.name).write_text(first[0] if first else '','utf8')
    source=''
    rejection=('XptError(d) => d.reason' if dirs==['.']
               else '@types.DataError::Unsupported(detail) => detail')
    for v,f in files.items():
        literal=''.join('\\x%02x'%b for b in f.read_bytes())
        source+=f'''test "v{v}" {{
  let b=b"{literal}"
  try {{
    ignore({body})
    println("accepted v{v}")
  }} catch {{
    err => {{
      let detail = match err {{
        {rejection}
        other => raise other
      }}
      println("rejected v{v}: "+detail)
    }}
  }}
}}
'''
    literal=''.join('\\x%02x'%b for b in legacy.read_bytes())
    probe=MOONXPT if dirs==['.'] else MOONFRAME
    source+=f'test "delivered V5" {{\n  let b=b"{literal}"\n{probe}\n  println("delivery PASS")\n}}\n'
    (target/dirs[0]/'probe_wbtest.mbt').write_text(source,'utf8')
    for backend in ('wasm-gc','js','wasm'):
        result=subprocess.run(['moon','test','--target',backend],cwd=target,capture_output=True,encoding='utf8')
        print(module,backend,result.stdout.strip(),flush=True)
        reason='XPORT V8 is not supported' if dirs==['.'] else 'LIBV8'
        lines=result.stdout.splitlines()
        ok=all(any(line.startswith('rejected v'+v+': ') and reason in line for line in lines)
               for v in ('8','8-shipment'))
        if result.returncode or not ok or 'accepted v5' not in lines or 'delivery PASS' not in lines:
            detail='\n'.join(part[:800] for part in result.stderr.split('Error: ')[1:])
            raise RuntimeError('recheck baseline scope and result: '+(detail or result.stdout or result.stderr[-1200:]))

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--cache',type=Path,default=root/'work')
    args=parser.parse_args()
    args.cache.mkdir(parents=True,exist_ok=True)
    (root/'work').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root/'work') as tmp:
        tmp=Path(tmp)
        files={v:fixture(tmp,v) for v in (5,8)}
        original,legacy=delivery(tmp)
        files['8-shipment']=original
        for repo,sha,mod,dirs,body,cache in cases:
            path=args.cache/cache
            if not path.exists():
                url=f'https://codeload.github.com/{repo}/zip/{sha}'
                with urllib.request.urlopen(url,timeout=60) as response:
                    data=response.read(64*1024*1024)
            else:
                data=path.read_bytes()
            with zipfile.ZipFile(io.BytesIO(data)) as archive:
                if archive.comment.decode()!=sha:
                    raise ValueError('snapshot ID differs')
                check(tree_digest(archive)==DIGESTS[cache], 'snapshot content differs: '+cache)
                if not path.exists():
                    path.write_bytes(data)
                stage(tmp,archive,mod,dirs,body,files,legacy)
        for v,f in files.items():
            cmd=['node',str(root/'tools/xpt.mjs'),'verify',str(f)]
            if v==5:
                cmd+=['--options','{"rows":3}']
            report=json.loads(subprocess.check_output(cmd,encoding='utf8'))
            check(report['verified'] and report['rows']==3, 'expected three verified rows')
            print('TransferWeave',v,report)
