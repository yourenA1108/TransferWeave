"""Exercise the generated file:// lab offline. Needs Playwright and a local browser."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import zlib

from playwright.sync_api import sync_playwright

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('--browser', type=Path, help='Path to Chrome or Edge')
parser.add_argument('--cdc',type=Path,help='Optional local DEMO_J.xpt previously verified by oracle.py')
parser.add_argument('--page',type=Path,default=root/'work/TransferWeave.html')
parser.add_argument('--visit', type=Path, help='Directory produced by independent_v8.py --save')
args = parser.parse_args()

def require(condition, why):
    if not condition:
        raise AssertionError(why)

def cli(action, *files, **options):
    cmd = ['node',str(root/'tools/xpt.mjs'),action,*map(str,files)]
    for key,value in options.items():
        cmd += ['--'+key,str(value)]
    return json.loads(subprocess.check_output(cmd,cwd=root,encoding='utf8'))

def fixture(folder, width):
    name = 'Text'+str(width)
    data=folder/(name+'.csv')
    xpt=folder/(name+'.xpt')
    value='12345678' if width==8 else '南'*65+'A'+'京'*60
    data.write_text('description\n'+value+'\n','utf8')
    spec={'dataset':name,'columns':[{'name':'description','kind':'character','width':width}]}
    cli('import',data,options=json.dumps({'schema':spec}),out=xpt)
    return xpt

def test(browser, folder):
    net, errors = [], []
    context=browser.new_context(accept_downloads=True,offline=True,viewport={'width':1340,'height':1024})
    context.on('request',lambda req: net.append(req.url) if req.url.startswith(('http:','https:')) else None)
    page=context.new_page()
    page.set_default_timeout(15000)
    page.on('pageerror',lambda e: errors.append(str(e)))
    page.on('console',lambda m: errors.append(m.text[:200]) if m.type=='error' else None)
    page.goto(args.page.resolve().as_uri())
    at=page.locator

    def ready():
        page.wait_for_selector('#workspace:visible, #notice.error:visible')
        require(at('#workspace').is_visible(),at('#notice').text_content())
        require(at('#metrics dd').all_text_contents()==['0']*4,'nonzero difference')

    def upload(xpt, pair=None, rows='', error=None, reference=None):
        at('#select').click()
        at('#xpt').set_input_files(xpt)
        at('#json').set_input_files(pair or [])
        if pair:
            at('#reference').set_input_files(reference or [])
        if not pair or reference:
            at('#rows').fill(str(rows))
        at('#start').click()
        if error:
            at('#notice.error').wait_for()
            require(error in at('#notice').inner_text(),at('#notice').inner_text())
            require(at('#workspace').is_hidden() and at('#downloads a').count()==0,'stale results')
        else:
            ready()
            require(at('#file').inner_text()==xpt.name,'wrong file')

    def download(i, name):
        with page.expect_download() as event:
            at('#downloads a').nth(i).click()
        path = folder/name
        event.value.save_as(path)
        return path

    ready()
    require('SHIPMEN1' in at('#mapping').inner_text(),'collision')
    require(at('#hex code').all_text_contents()==['41 00 00 00 00 00 00 00']*3,'missing A')
    at('[data-tab="1"]').click()
    require('SHIPMEN1' in at('#cols').inner_text(),'V5 headers')
    at('#body tr').nth(2).locator('button').nth(1).click()
    at('[data-tab="2"]').click()
    require(at('#hex code').all_text_contents()==['5F 00 00 00 00 00 00 00']*3,'missing underscore')
    require('南京' in at('#body').inner_text(),'UTF-8')
    at('#probe').click()
    at('#outcome').wait_for()
    require('file CRC differs' in at('#outcome').inner_text(),'changed copy accepted')
    def mixup(expected):
        at('#mixup').click()
        page.wait_for_selector('#outcome:visible, #notice.error:visible')
        msg=at('#outcome').inner_text()
        require('两份 V5 逐字节相同' in msg and expected in msg,(msg,at('#notice').text_content()))
    mixup('Shipments B')
    now=download(0,'now.xpt')
    old=download(1,'old.xpt')
    side=download(2,'old.xpt.json')
    back=download(3,'back.xpt')
    require(now.read_bytes()==back.read_bytes(),'sample bytes')
    require(json.loads(side.read_text('utf8'))['file']['crc32']==format(zlib.crc32(old.read_bytes()),'08x'),'CRC')
    cli('restore',old,dict=side,out=folder/'node.xpt')
    require((folder/'node.xpt').read_bytes()==now.read_bytes(),'Node restore after browser download')
    upload(old,side)
    require(at('#kind').inner_text()=='清单恢复','paired restore')
    require(at('#mixup').is_hidden(),'sample action leaked into user files')
    broken=folder/'broken.xpt'
    broken.write_bytes(old.read_bytes()[:-1]+b'!')
    upload(broken,side,error='file CRC differs')
    upload(now)
    require(at('#kind').inner_text()=='本地 V8','local V8')
    drift=bytearray(now.read_bytes())
    drift[drift.index(b'HEADER RECORD*******OBSV8')+80+7]=1
    drifted=folder/'rounded.xpt'
    drifted.write_bytes(drift)
    upload(drifted)
    first=at('#body button').first
    require(first.inner_text()=='≈ 1001','rounding indicator')
    first.click()
    require('舍入' in at('#explain').inner_text(),'rounding explanation')
    diff=cli('compare',now,drifted)['report']
    require(diff['rounded_differences']==1 and diff['different_bytes']==1,'hidden difference')
    at('#names').click()
    ready()
    mapping = at('#mapping tr')
    require(mapping.nth(0).locator('td').all_text_contents()[:3]==['a b','A_B1','a b'],'space collision')
    require(mapping.nth(1).locator('td').all_text_contents()[:3]==['a_b','A_B','a_b'],'short reservation')
    require(mapping.nth(2).locator('td').all_text_contents()[:3]==['a-b','A_B2','a-b'],'punctuation')
    require(mapping.nth(3).locator('td').first.inner_text()=='a  b','display collapsed spaces')
    require(mapping.nth(4).locator('td').first.inner_text()==' 仓库名','display lost leading space')
    mixup('Batch 07 仓库 B')
    print('Matching V5 bytes with the other manifest caught in both built-in examples PASS')
    named=download(0,'names.xpt')
    names5=download(1,'names5.xpt')
    names_side=download(2,'names5.json')
    require(download(3,'names8.xpt').read_bytes()==named.read_bytes(),'extended name round trip')
    cli('restore',names5,dict=names_side,out=folder/'restored-names.xpt')
    require((folder/'restored-names.xpt').read_bytes()==named.read_bytes(),'extended name browser to CLI')
    upload(names5,names_side)
    require('a  b' in at('#cols th').all_text_contents(),'restored column display')
    require('未提供原始 V8' in at('#note').inner_text(),'missing reference must be explicit')
    upload(names5,names_side,reference=named)
    require(at('#kind').inner_text()=='原件核验','reference verification mode')
    require(at('#members').inner_text()=='Batch 07 仓库 → BATCH_07 → Batch 07 仓库','member mapping')
    require(download(1,'kept5.xpt').read_bytes()==names5.read_bytes(),'replaced supplied V5')
    require(download(2,'kept.json').read_bytes()==names_side.read_bytes(),'replaced supplied manifest')
    upload(old,side,reference=drifted,error='第 1 行')
    offset=drift.index(b'HEADER RECORD*******OBSV8')+80+7
    require(f'原件 {offset}，恢复件 {offset}' in at('#notice').inner_text(),'wrong offset')
    upload(old,side,reference=named,error='原始 V8 与恢复结果不符')
    upload(old,side,reference=old,error='原件必须是 V8')
    print('V8 names, source vs restored including IBM low bits and different table, paired restore and CLI PASS')
    # The UI preview stops at row 8 and column 32. Compare past both edges.
    def batch(tag, last, prefix=8):
        csv=folder/(tag+'.csv')
        source=folder/(tag+'.xpt')
        names=['id'+str(i) for i in range(33)]
        spec={'dataset':'Batch 2','columns':[{'name':n,'kind':'numeric'} for n in names]}
        data=[','.join(names)]+[','.join(['1']*33)]*prefix+[','.join(['1']*32+[last])]
        csv.write_text('\n'.join(data)+'\n','utf8')
        cli('import',csv,options=json.dumps({'schema':spec}),out=source)
        return source
    valid, wrong = batch('batch', '15'), batch('other', '16')
    legacy=folder/'batch5.xpt'
    cli('migrate',valid,out=legacy)
    upload(legacy,Path(str(legacy)+'.json'),reference=wrong,error='第 9 行，列名「id32」')
    upload(legacy,Path(str(legacy)+'.json'),reference=batch('shorter','1',7),error='恢复件从第 9 行起多出数据')
    require('第 0 行' not in at('#notice').inner_text(),'invalid zero row')
    print('Wrong batch outside preview, accurate file offsets and short reference refused PASS')
    if args.visit:
        visit=args.visit
        upload(visit/'visit5.xpt',visit/'visit5.xpt.json',reference=visit/'visit8.xpt')
        require(at('#members').inner_text()=='Trial Visit 2 → TRIAL_VI → Trial Visit 2','external member mapping')
        require(download(0,'external.xpt').read_bytes()==(visit/'visit8.xpt').read_bytes(),'external source replaced')
        require(download(3,'external-back.xpt').read_bytes()==(visit/'visit-back.xpt').read_bytes(),'external restore mismatch')
        print('External V8 + original V5 and JSON, actual browser downloads PASS')
    narrow=fixture(folder,8)
    v5=folder/'narrow.xpt'
    cli('migrate',narrow,out=v5)
    upload(v5,error='有歧义')
    upload(v5,rows=1)
    require(at('#kind').inner_text()=='V5 升版','row hint')
    wide=fixture(folder,410)
    upload(wide)
    require('承载列' in at('#explain').inner_text(),'segmented')
    segmented=download(1,'wide.xpt')
    manifest=download(2,'wide.json')
    upload(segmented,manifest,reference=wide)
    require(download(3,'wide-back.xpt').read_bytes()==wide.read_bytes(),'reassembled text')
    print('Rounding indicator, offline downloads + Node restore, V8 / V5, paired CRC refusal, row hint, segmented UTF-8 PASS')
    if args.cdc:
        upload(args.cdc)
        require('9,254 行' in at('#checked').inner_text() and '425,684' in at('#checked').inner_text(),'CDC')
        require(at('#body tr').count()==8,'preview window')
        print('CDC DEMO_J: 9254 rows / 425684 cells, eight-row preview PASS')
    at('#reset').click()
    ready()
    page.set_viewport_size({'width':390,'height':840})
    require(page.evaluate('document.documentElement.scrollWidth <= innerWidth'),'mobile overflow')
    require(at('#grid').evaluate('e=>e.scrollWidth<=e.clientWidth'),'sample overflow')
    at('#names').click()
    ready()
    require(at('#mapping tr').nth(3).locator('td').first.inner_text()=='a  b','mobile space folding')
    require(page.evaluate('document.documentElement.scrollWidth <= innerWidth'),'mobile names overflow')
    at('#select').click()
    require(at('#open').evaluate('e=>e.scrollWidth<=e.clientWidth'),'dialog overflow')
    at('#close').click()
    require(not errors and not net,(errors,net))
    print('Chromium',browser.version,'390px layout PASS; page errors 0, HTTP(S) requests 0')
    context.close()

(root/'work').mkdir(exist_ok=True)
with sync_playwright() as pw, tempfile.TemporaryDirectory(dir=root/'work') as tmp:
    browser=pw.chromium.launch(executable_path=args.browser,headless=True,downloads_path=tmp)
    try:
        test(browser,Path(tmp))
    finally:
        browser.close()
