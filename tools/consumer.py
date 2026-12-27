"""Exercise the local archive or install the published version in a new module."""
import argparse
from pathlib import Path
import re, subprocess, tempfile, zipfile

parser=argparse.ArgumentParser()
parser.add_argument('--registry',action='store_true',help='install the published version with moon add')
args=parser.parse_args()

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
    if args.registry:
        if any((p/'moon.work').exists() for p in app.resolve().parents):
            raise SystemExit('Registry verification requires a directory outside any moon.work')
        (app/'moon.mod').write_text('name = "check/downstream"\nversion = "0.1.0"\n','utf8')
        subprocess.run(['moon','update'],cwd=app,check=True)
        subprocess.run(['moon','add',name+'@'+version],cwd=app,check=True)
        dependency=app/'.mooncakes'/name
        if not dependency.is_dir() or not dependency.resolve().is_relative_to(app.resolve()):
            raise ValueError('missing isolated registry dependency')
        if '"'+name+'@'+version+'"' not in (app/'moon.mod').read_text('utf8'):
            raise ValueError('unexpected dependency in consumer manifest')
        # Post-release documentation and external QA tools can change on main.
        def sources(base):
            files=[base/'moon.mod',base/'LICENSE']
            files.extend(f for f in (base/'src').rglob('*') if f.is_file())
            return {f.relative_to(base):f.read_bytes() for f in files}
        current,installed=sources(root),sources(dependency)
        different=[str(p) for p in current.keys() | installed.keys() if current.get(p)!=installed.get(p)]
        if different:
            raise ValueError('registry and checkout differ: '+str(sorted(different)))
        print('Registry and checkout match',name+'@'+version,len(current),'source, manifest and license files')
    else:
        with zipfile.ZipFile(archive) as z:
            members=z.namelist()
            if not members:
                raise ValueError('empty moon package: extract the source outside a parent Git ignored directory')
            required = {'LICENSE','README.md','NOTICE.md','moon.mod'}
            required.update('examples/'+p.name for p in (root/'examples').iterdir() if p.is_file() and p.suffix in {'.csv','.json'})
            for base in ['src','tools','docs']:
                for path in (root/base).rglob('*'):
                    if path.suffix in {'.mbt','.mbti','.pkg','.md','.mjs','.js','.css','.html','.py','.sas'}:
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
            unexpected=[n for n in members if n.startswith(('work/','_build/','.git/','.mooncakes/'))
                        or n.lower().endswith(('.xpt','.zip','.exe','.pyc'))]
            if unexpected:
                raise ValueError('unexpected packaged data: '+str(unexpected[:6]))
            print(archive.name,len(members),'members',flush=True)
            z.extractall(lib)
        (Path(tmp)/'moon.work').write_text('members = ["consumer", "dependency"]\n','utf8')
        (app/'moon.mod').write_text('name = "check/downstream"\nversion = "0.1.0"\nimport { "'+name+'@'+version+'" }\n','utf8')
    (app/'moon.pkg').write_text('import { "'+name+'" @x }\npkgtype(kind: "executable")\n','utf8')
    (app/'main.mbt').write_text(r'''
fn check() -> Unit raise @x.Fault {
  let s=@x.schema("Downstream",[ @x.numeric("identifier"), @x.character("description",20) ])
  let b=@x.encode(s,[[Number(42.0),Text("warehouse")],[Missing('B'),Text("unknown")]])
  let t=@x.open_table(b)
  let (legacy,d)=t.migrate()
  let delivery=t.deliver(_=>())
  delivery.verify_against(@x.Source::bytes(legacy),t)
  let mut checked=0
  ignore(delivery.restore_checked_to(@x.Source::bytes(legacy),t,c=>checked+=c.length()))
  if checked!=b.length(){abort("checked delivery length")}
  let old=d.bind(@x.Source::bytes(legacy))
  let r=@x.open_table(old.restore(d))
  if !@x.compare(t,r).identical(){abort("round trip")}
  if r.count(@x.query(filter=IsMissing("identifier")))!=1 {abort("tag lost")}
  if @x.open_table(@x.append([t,r])).rows!=4 {abort("append")}
  if r.value(0,"description")!=Text("warehouse"){abort("text")}
  let ext=@x.schema("Batch 07 仓库",[@x.numeric("a b"),@x.numeric("a_b"),@x.character("中文 字段",8)])
  let data=@x.encode(ext,[[Number(42.0),Missing('_'),Text("南京")]])
  let input=@x.open_table(data)
  let (old_names,side)=input.migrate()
  let bound=@x.Dictionary::parse(side.serialize())
  let previous=bound.bind(@x.Source::bytes(old_names))
  if previous.schema().dataset!="BATCH_07" || bound.original.dataset!="Batch 07 仓库"{abort("member name")}
  if previous.value(0,"A_B1")!=Number(42.0) || previous.value(0,"A_B")!=Missing('_'){abort("alias collision")}
  if previous.restore(bound)!=data || input.value(0,"A B")!=Number(42.0){abort("V8 extended names")}
  let a=@x.encode(@x.schema("Precision",[@x.numeric("k")]),[[Number(15.0)],[Number(15.0)]])
  let start=@x.inspect_source(@x.Source::bytes(a)).start
  let changed=Bytes::makei(a.length(), i => if i==start+15 { b'\x01' } else { a[i] })
  let u=@x.open_table(changed)
  if u.count(@x.query(filter=Check("k",Greater,Number(15.0))))!=1 {abort("lost precision in filter")}
  if @x.compare(@x.open_table(a),u).rounded_differences!=1 {abort("hidden change")}
  let (_,points)=@x.compare_with_offsets(@x.open_table(a),u)
  if points.length()!=1 || points[0].unwrap().right_offset!=Some(start+15) {abort("wrong byte position")}
  if u.profile(@x.query(),options=@x.profile_options(group_by=["k"])).groups.length()!=2 {abort("group collapse")}
  // Use all three opaque plan types from an independent package. A successful
  // library check alone cannot prove that a downstream user can call them.
  let csv = @x.Source::bytes(b"id,code\n1,North\n2,South\n")
  let fields = @x.schema("STOPS", [@x.numeric("id"), @x.character("code", 8)])
  let incoming : @x.ImportPlan = @x.plan_import(csv, fields)
  if incoming.report().rows != 2 || incoming.schema().dataset != "STOPS" { abort("CSV import plan") }
  let mut imported = 0
  incoming.write_to(b => imported += b.length())
  let raw = @x.import_csv(csv,fields)
  if imported != raw.length() { abort("CSV write size") }
  let records = @x.open_table(raw)
  let edit : @x.RecodePlan = @x.plan_recode(records, @x.recode_options(sizing=Compact))
  if edit.schema().fields[1].width != 5 { abort("compact width") }
  let mut emitted = 0
  edit.write_to(b => emitted += b.length())
  if emitted == 0 { abort("empty recode") }
  let pick : @x.SparsePlan = records.sparse_plan(@x.query(columns=["code"]))
  if pick.cost().result_bytes != 8 || pick.collect() != [[Text("North")],[Text("South")]] {
    abort("sparse plan")
  }
  println("consumer PASS")
}
fn main {check() catch {e=>abort(e.description())}}
''','utf8')
    for backend in ['wasm-gc','js','wasm']:
        result=subprocess.run(['moon','run','.','--target',backend,'--deny-warn'],cwd=app,capture_output=True,encoding='utf8')
        if result.returncode or 'consumer PASS' not in result.stdout or re.search(
                r'^\s*warning[: ]',result.stderr+'\n'+result.stdout,re.I|re.M):
            raise RuntimeError(result.stderr[:1300]+result.stdout[:200])
        print(backend,result.stdout.strip())
