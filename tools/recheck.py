"""Reproduce the local checks from either a Git checkout or an unpacked source archive."""
import argparse
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('--external', action='store_true',help='Run ReadStat and pinned upstream corpus tests')
parser.add_argument('--nhanes', action='store_true',help='Also run the two public CDC datasets (see NOTICE.md)')
parser.add_argument('--cache', type=Path, default=root/'work',help='Reuse verified external fixture downloads')
parser.add_argument('--browser', type=Path,action='append',default=[],help='Chrome or Edge executable, repeatable')
args = parser.parse_args()

def run(*cmd):
    print('\n$',subprocess.list2cmdline(list(map(str,cmd))),flush=True)
    if cmd[0]!='moon':
        subprocess.run(cmd,check=True,cwd=root)
        return
    # Manifest/linker warnings may be emitted by moon itself even under --deny-warn.
    process=subprocess.run(cmd,cwd=root,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
    sys.stdout.buffer.write(process.stdout)
    sys.stdout.buffer.flush()
    process.check_returncode()
    if any(line.lstrip().lower().startswith((b'warning:',b'warning [')) for line in process.stdout.splitlines()):
        raise SystemExit('moon emitted a warning outside compiler diagnostics')

def script(name,*options):
    run(sys.executable,'tools/'+name+'.py',*options)

def interfaces():
    return {f.relative_to(root):f.read_bytes() for f in (root/'src').rglob('*.mbti')}
before=interfaces()
run('moon','version','--all')
run('node','--version')
run('moon','fmt','--check')
for backend in ['wasm-gc','js','wasm']:
    for command in ['check','build','test']:
        mode=['--release'] if command=='build' else []
        run('moon',command,'--target',backend,'--deny-warn',*mode)
    run('moon','run','src/demo','--target',backend,'--deny-warn')
run('moon','info')
if not before or before!=interfaces():
    raise SystemExit('generated API changed; review the local .mbti files')
run('node','tools/stress.mjs')
script('lines')
script('build_lab')
run('moon','package')
script('consumer')
if before!=interfaces():
    raise SystemExit('package verification changed the checked-in public interface')
cache=args.cache.resolve()
if args.external or args.nhanes:
    opts=['--nhanes','--cache',cache] if args.nhanes else []
    script('oracle',*opts)
    script('corpus','--cache',cache/'additional')
    script('sas_reference','--cache',cache)
    script('sas_live','--prepare')
for browser in args.browser:
    opts=['--cdc',cache/'DEMO_J.xpt'] if args.nhanes else []
    script('browser_test','--browser',browser.resolve(),*opts)
print('Requested verification checks passed.',flush=True)
