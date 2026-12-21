"""Smoke-test the actual local moon package archive via an explicit local moon.work."""
from pathlib import Path
import re, subprocess, tempfile, zipfile

root = Path(__file__).resolve().parents[1]
manifest = (root/'moon.mod').read_text('utf8')
name = re.search(r'^name\s*=\s*"([^"]+)"',manifest,re.M)[1]
version = re.search(r'^version\s*=\s*"([^"]+)"',manifest,re.M)[1]
archive = root/'_build/publish'/(name.replace('/','-')+'-'+version+'.zip')
(root/'work').mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=root/'work') as tmp:
    lib = Path(tmp)/'dependency'
    app = Path(tmp)/'consumer'
    app.mkdir()
    with zipfile.ZipFile(archive) as z:
        members=z.namelist()
        if not members:
            raise ValueError('empty moon package: extract the source outside a parent Git ignored directory')
        required = {'LICENSE','README.md','NOTICE.md','moon.mod','examples/input.csv','examples/import.json'}
        for base in ['src','tools','docs']:
            for path in (root/base).rglob('*'):
                if path.suffix in {'.mbt','.mbti','.pkg','.md','.mjs','.js','.css','.html','.py'}:
                    required.add(path.relative_to(root).as_posix())
        missing=required-set(members)
        if missing:
            raise ValueError('incomplete archive: '+str(sorted(missing)))
        if len(members)!=len(set(members)):
            raise ValueError('duplicate file in package')
        for n in members:
            file=(root/n).resolve()
            if not file.is_relative_to(root) or not file.is_file() or file.read_bytes()!=z.read(n):
                raise ValueError('package differs from current source: '+n)
        if any(n.startswith(('work/','_build/','.git/')) or n.endswith(('.xpt','.zip','.exe')) for n in members):
            raise ValueError('unexpected packaged data')
        print(archive.name,len(members),'members',flush=True)
        z.extractall(lib)
    (Path(tmp)/'moon.work').write_text('members = ["consumer", "dependency"]\n','utf8')
    (app/'moon.mod').write_text('name = "check/downstream"\nversion = "0.1.0"\nimport { "'+name+'@'+version+'" }\n','utf8')
    (app/'moon.pkg').write_text('import { "'+name+'" @x }\noptions(is_main: true)\n','utf8')
    (app/'main.mbt').write_text(r'''
fn check() -> Unit raise @x.Fault {
  let s=@x.schema("Downstream",[ @x.numeric("identifier"), @x.character("description",20) ])
  let b=@x.encode(s,[[Number(42.0),Text("warehouse")],[Missing('B'),Text("unknown")]])
  let t=@x.open_table(b)
  let (legacy,d)=t.migrate()
  let old=d.bind(@x.Source::bytes(legacy))
  let r=@x.open_table(old.restore(d))
  if !@x.compare(t,r).identical(){abort("round trip")}
  if r.count(@x.query(filter=IsMissing("identifier")))!=1 {abort("tag lost")}
  if @x.open_table(@x.append([t,r])).rows!=4 {abort("append")}
  if r.value(0,"description")!=Text("warehouse"){abort("text")}
  println("consumer PASS")
}
fn main {check() catch {e=>abort(e.description())}}
''','utf8')
    for backend in ['wasm-gc','js']:
        result=subprocess.run(['moon','run','.','--target',backend,'--deny-warn'],cwd=app,capture_output=True,encoding='utf8')
        if result.returncode or 'consumer PASS' not in result.stdout:
            raise RuntimeError(result.stderr[:1300]+result.stdout[:200])
        print(backend,result.stdout.strip())
