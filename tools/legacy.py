"""Make a separate 0.10.17 source tree. Never edit the release sources in place."""
import argparse
from pathlib import Path
import re
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def lower(text):
    # Each derived declaration is a top-level, formatter-delimited block.
    methods = {'Eq': 'Eq::{not_equal, equal}', 'ToJson': 'ToJson::{to_json}',
               'FromJson': '@json.FromJson::{from_json}', '@debug.Debug': '@debug.Debug::{to_repr}'}
    chunks = text.split('///|')
    for index, chunk in enumerate(chunks):
        trait = re.search(r'^#derive\(([^\n]+)\)\n', chunk, re.M)
        if not trait:
            continue
        body = chunk[trait.end():]
        if not re.fullmatch(r'(?:(?:pub(?:\(\w+\))?|priv) )?(struct|enum|suberror) [^\n]+\{\n[^}]*\}\s*', body):
            raise ValueError('Cannot lower derive without reviewing this declaration: '+body[:80])
        chunks[index] = chunk[:trait.start()] + body.rstrip() + f' derive({trait[1]})\n\n'
        # 0.10.17 promotes trait methods implicitly. Make those legacy call sites explicit.
        name = re.search(r'(?:struct|enum|suberror) (\w+)', body)[1]
        for item in trait[1].split(','):
            chunks[index] += f'///|\npub extend {name} with {methods[item.strip()]}\n\n'
    source = '///|'.join(chunks)
    for name in re.findall(r'^pub impl ToJson for (\w+) with fn to_json', text, re.M):
        source += f'\n///|\npub extend {name} with ToJson::{{to_json}}\n'
    if '#derive(' in source:
        raise ValueError('Unconverted derive attribute')
    return source.replace('@buffer.Buffer(capacity=', '@buffer.Buffer(size_hint=')


def export(out):
    versions = subprocess.check_output(['moon','version','--all'], encoding='utf8')
    if not re.search(r'^moonc v?0\.10\.17(?:\+|\s)', versions, re.M):
        raise SystemExit('Use the 0.10.17 compiler for this export.')
    out.mkdir(parents=True, exist_ok=False)
    for name in ('moon.mod', 'README.md', 'CHANGELOG.md', 'LICENSE', 'NOTICE.md', 'requirements-dev.txt'):
        shutil.copyfile(ROOT/name, out/name)
    for dirname in ('src', 'docs', 'examples', 'tools'):
        for file in (ROOT/dirname).rglob('*'):
            if file.is_symlink() or not file.is_file() or file.suffix not in {
                    '.mbt','.pkg','.py','.js','.mjs','.css','.html','.sas','.md','.txt','.csv','.json'}:
                continue
            dest = out / file.relative_to(ROOT)
            dest.parent.mkdir(exist_ok=True, parents=True)
            if file.suffix == '.mbt':
                dest.write_bytes(lower(file.read_text('utf8')).encode('utf8'))
            else:
                shutil.copyfile(file, dest)
    # Copy packaging rules even when the export's parent does not ignore it.
    # Otherwise the offline HTML and local XPT fixtures can leak into moon package.
    rules = ROOT/'.gitignore'
    if rules.is_file():
        shutil.copyfile(rules, out/'.gitignore')
    else:
        (out/'.gitignore').write_text('/work/\n/_build/\n/target/\n/.mooncakes/\n__pycache__/\n*.xpt\n*.zip\n','utf8')
    if shutil.which('git'):
        status = subprocess.run(['git', 'check-ignore', '-q', 'moon.mod'],
                                cwd=out, stderr=subprocess.DEVNULL).returncode
        if status != 1:  # ignored ancestor or no enclosing Git worktree
            subprocess.run(['git', 'init', '-q'], cwd=out, check=True)
    for cmd in (['fmt'], ['check','--target','js,wasm-gc,wasm','--deny-warn'], ['info']):
        subprocess.run(['moon',*cmd], cwd=out, check=True)
    print('0.10.17 source export ready:', out)


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('destination',type=Path,help='A new directory outside the checkout')
    target = ap.parse_args().destination.resolve()
    if target.is_relative_to(ROOT):
        ap.error('Choose a new directory outside the checkout.')
    export(target)
