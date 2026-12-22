"""Reproduce the local checks from either a Git checkout or an unpacked source archive."""
import argparse
from pathlib import Path
from toolchain import RC2, WARNINGS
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
    subprocess.run(cmd,check=True,cwd=root)

def script(name,*options):
    run(sys.executable,'tools/'+name+'.py',*options)

def interfaces():
    return {f.relative_to(root):f.read_bytes() for f in (root/'src').rglob('*.mbti')}
before=interfaces()
run('moon','version','--all')
run('node','--version')
if RC2:
    print("RC2 compatibility run: deprecation diagnostics 20/27 are non-blocking. "
          "Format and .mbti snapshots use the 0.10.17 release compiler.", flush=True)
    run('moon','check','--target','js,wasm-gc,wasm','--no-mbti')
else:
    run('moon','fmt','--check')
for backend in ['wasm-gc','js','wasm']:
    for command in ['check','build','test']:
        mode=['--release'] if command=='build' else []
        if RC2 and command=='check':
            mode.append('--no-mbti')
        run('moon',command,'--target',backend,*WARNINGS,*mode)
    run('moon','run','src/demo','--target',backend,*WARNINGS)
if not RC2:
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
