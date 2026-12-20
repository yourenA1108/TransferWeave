"""Optional comparison. Run with MoonBit rc2 and the oracle packages.
Downloads immutable upstream snapshots into work. No upstream source is distributed.
"""
import argparse
import io
import re
import subprocess
import tempfile
import urllib.request
import zipfile
from pathlib import Path
import pandas as pd
import pyreadstat as rs

root=Path(__file__).resolve().parents[1]
cases=[
 ('any07557-wq/-MoonXPT','bad7ec0158c5585b3a2ba1b0fe99528cfa1ffd7a','any07557/moonxpt',
  ['.'],'read_library(input_from_bytes(b))','moonx.zip'),
 ('ihb2032/MoonFrame','4012aa967407557227240d5cf7194ce81f903e40','ihb2032/MoonFrame',
  ['internal/xport','series','types','internal/buffer','internal/numeric','internal/order','internal/column','internal/text'],
  'read_xport_frame(b)','frame3.zip')]

def fixture(tmp,v):
    names=['long_shared_first','long_shared_second','txt'] if v==8 else ['FIRST','SECOND','TXT']
    df=pd.DataFrame({names[0]:[1.,None,-2.5],names[1]:[0.,3.1,1000.],names[2]:['car','dog','cat']})
    file=tmp/f'probe{v}.xpt'
    rs.write_xport(df,str(file),file_format_version=v,table_name='EXAMPLE',file_label='Table',
        column_labels={names[0]:'Long '*12 if v==8 else 'Short',names[2]:'Comment'},
        variable_format={names[1]:'DATE9.'})
    return file

def stage(tmp,archive,module,dirs,body,files):
    target=tmp/module.split('/')[-1]
    target.mkdir()
    (target/'moon.mod').write_text(f'name = "{module}"\nversion = "0.0.1"\nwarnings = "-implicit_impl_as_method"\n','utf8')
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
    for v,f in files.items():
        literal=''.join('\\x%02x'%b for b in f.read_bytes())
        source+=f'test "v{v}" {{let b=b"{literal}"; try {{ignore({body});println("accepted v{v}")}} catch {{e=>println("rejected v{v}: "+e.to_string())}}}}\n'
    (target/dirs[0]/'probe_wbtest.mbt').write_text(source,'utf8')
    result=subprocess.run(['moon','test','--target','wasm-gc'],cwd=target,capture_output=True,encoding='utf8')
    print(module,result.stdout.strip())
    if result.returncode or 'accepted v5' not in result.stdout or 'rejected v8' not in result.stdout:
        raise RuntimeError('recheck baseline scope and result: '+result.stderr[-500:])

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--cache',type=Path,default=root/'work')
    args=parser.parse_args()
    args.cache.mkdir(parents=True,exist_ok=True)
    (root/'work').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root/'work') as tmp:
        tmp=Path(tmp)
        files={v:fixture(tmp,v) for v in (5,8)}
        for repo,sha,mod,dirs,body,cache in cases:
            path=args.cache/cache
            if not path.exists():
                url=f'https://codeload.github.com/{repo}/zip/{sha}'
                path.write_bytes(urllib.request.urlopen(url,timeout=60).read())
            with zipfile.ZipFile(io.BytesIO(path.read_bytes())) as archive:
                if archive.comment.decode()!=sha:
                    raise ValueError('snapshot ID differs')
                stage(tmp,archive,mod,dirs,body,files)
        for v,f in files.items():
            cmd=['node',str(root/'tools/xpt.mjs'),'verify',str(f)]
            if v==5:
                cmd+=['--options','{"rows":3}']
            print('TransferWeave',v,subprocess.check_output(cmd,encoding='utf8').strip())
