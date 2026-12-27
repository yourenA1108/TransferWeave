"""Assemble a single offline lab from the installed MoonBit compiler and this tree."""
import base64
import html
import json
import os
from pathlib import Path
import re
import subprocess

root = Path(__file__).resolve().parents[1]
web = root/'tools/lab'
build = root/'_build/js/release/build/bridge/bridge.js'
core = Path(os.environ.get('MOON_TOOLCHAIN_ROOT') or os.environ.get('MOON_HOME') or Path.home()/'.moon')/'lib/core'
subprocess.run(['moon','build','--release','--target','js','--deny-warn'],cwd=root,check=True)

def read(p):
    return p.read_text('utf8')

def version(p):
    return re.search(r'^version\s*=\s*"([^"]+)"',read(p/'moon.mod'),re.M)[1]

def embed(data):
    return base64.b64encode(data).decode('ascii')

def script_value(value):
    return json.dumps(value,ensure_ascii=True).replace('<',r'\u003c')

sample = {
    'csv':read(root/'examples/input.csv'),
    'spec':json.loads(read(root/'examples/import.json'))
}
names = {
    'csv':read(root/'examples/names.csv'),
    'spec':json.loads(read(root/'examples/names.json'))
}
licenses = '\n\n'.join([
    'TransferWeave '+version(root), read(root/'LICENSE'),
    'MoonBit core '+version(core)+' · https://github.com/moonbitlang/core',
    read(core/'LICENSE'),read(core/'NOTICE')
])
# One worker script avoids cross-origin blob imports under file://.
bridge = read(build)
export = re.search(r'export\s*\{\s*([\w$]+)\s+as\s+run\s*\}\s*;?\s*$',bridge)
if not export:
    raise ValueError('unexpected MoonBit JS export, verify the bridge build')
bridge = bridge[:export.start()] + '\nconst run = ' + export[1] + ';\n'
parts = {
    'STYLE': read(web/'lab.css'),
    'APP': read(web/'app.js'),
    'WORKER': read(web/'worker.js'),
    'ENGINE': embed(bridge.encode('utf8')),
    'SAMPLE': script_value(sample),
    'NAMES': script_value(names),
    'LICENSE': html.escape(licenses),
    'VERSION': html.escape(version(root))
}
page = read(web/'index.html')
for name,value in parts.items():
    mark = '@@'+name+'@@'
    if page.count(mark)!=1:
        raise ValueError(mark)
    page = page.replace(mark,value)
if re.search('@@[A-Z]+@@',page):
    raise ValueError('unresolved token')
output = root/'work/TransferWeave.html'
output.parent.mkdir(exist_ok=True)
output.write_bytes(page.encode('utf8'))
print('Offline lab',output.name,output.stat().st_size,'bytes / MoonBit core',version(core))
