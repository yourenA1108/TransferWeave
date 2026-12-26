"""Independent checks: run in a new work directory, never overwrite an input."""
import argparse
import hashlib
import json
import subprocess
import tempfile
import urllib.request
import zlib
from pathlib import Path
import pandas as pd
import pyreadstat as rs
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
BASE = "https://wwwn.cdc.gov/Nchs/Data/Nhanes/Public/2017/DataFiles/"
DIGEST = {
    'DEMO_J':'c0b46e0345ea19404928656277c8b0d10b0cca348a9b2fe4fc3c67e8b7ee73ec',
    'BMX_J':'8d675e42d8826ac98714b2c3dd4c5138a5e353fb4424f7eff5e6db4a01ce838a'
}

def check(ok, message):
    if not ok:
        raise AssertionError(message)

def job(op, *files, opts=None, out=None, dictionary=None, error=None):
    args = ['node', str(ROOT/'tools/xpt.mjs'), op, *map(str, files)]
    if opts is not None:
        args.extend(['--options',json.dumps(opts,ensure_ascii=True)])
    if out:
        args.extend(['--out',str(out)])
    if dictionary:
        args.extend(['--dict',str(dictionary)])
    p = subprocess.run(args,cwd=ROOT,encoding='utf8',capture_output=True)
    if error:
        check(p.returncode != 0 and error in p.stderr, (op,'expected',error,p.stderr[:300]))
        return
    check(p.returncode == 0,(op,p.stderr[:300]))
    return json.loads(p.stdout)

def read(p):
    return rs.read_xport(str(p),disable_datetime_conversion=True)

def same(a,b):
    pd.testing.assert_frame_equal(a,b,check_exact=True,check_dtype=False)

def extended_names(d):
    # pyreadstat 1.3.8 refuses to WRITE blanks in column names. Have ReadStat
    # generate the file and patch ONLY its fixed-width NAMESTR slots, without
    # using our encoder. No extended labels are present in this input.
    names = ['a b', 'a_b', 'A_B1', 'a-b', 'a  b', ' lead', '3 %',
             'unit, "net"', '中文 字段', '1234567号', '界'*10+' x']
    values = pd.DataFrame({f'X{i}': [i+0.25, -i-1.5, i+100.] for i in range(len(names))})
    src, old, back = (d/f'names-{part}.xpt' for part in ['source','legacy','back'])
    rs.write_xport(values, str(src), file_format_version=8, table_name='NAMES')
    raw = bytearray(src.read_bytes())
    check(raw[580:588].rstrip()==b'NAMSTV8', 'unexpected ReadStat descriptor header')
    for i,name in enumerate(names):
        start = 640+140*i
        encoded = name.encode('utf8')
        check(raw[start+88:start+120].rstrip()==f'X{i}'.encode(), 'unexpected long-name slot')
        check(1<=len(encoded)<=32, 'fixture name length')
        # Use a complete code point in the short slot for external readers.
        short = encoded[:8].decode('utf8','ignore').encode('utf8')
        raw[start+8:start+16] = short.ljust(8)
        raw[start+88:start+120] = encoded.ljust(32)
    src.write_bytes(raw)
    values.columns = names
    same(read(src)[0], values)
    info = job('view',src)
    check([f['name'] for f in info['schema']['fields']]==names,'V8 extended name decode')
    job('migrate',src,out=old)
    short_frame,_ = read(old)
    check(list(short_frame)[:5]==['A_B2','A_B','A_B1','A_B3','A__B'], 'reserved alias collision')
    check(len(set(short_frame))==len(names) and all(n.isascii() and n.isidentifier()
          and n==n.upper() and len(n)<=8 for n in short_frame), 'invalid V5 alias')
    same(short_frame.set_axis(names,axis=1),values)
    job('restore',old,dictionary=str(old)+'.json',out=back)
    same(read(back)[0],values)
    check(job('compare',src,back)['identical'], 'restored name, metadata or observations differ')
    print('V8 extended names: ReadStat + patched NAMESTR -> V5 -> V8, 11 names, 33 cells PASS')

def independent(d):
    a,b,c = 'long_shared_first','long_shared_second','txt'
    original = pd.DataFrame({a:[1.,None,-2.5],b:[0.,3.1,1000.],c:['car','dog','cat']})
    for version in (5,8):
        frame=original.copy()
        if version==5:
            frame.columns=['FIRST','SECOND','TXT']
        f=d/f'v{version}.xpt'
        rs.write_xport(frame,str(f),file_format_version=version,table_name='EXAMPLE',file_label='Table',
            column_labels={frame.columns[0]:'Long '*12 if version==8 else 'Short',frame.columns[2]:'Comment'},
            variable_format={frame.columns[1]:'DATE9.'})
        if version==5:
            job('verify',f,error='ambiguous')
            check(job('verify',f,opts={'rows':3})['rows']==3,'v5 row hint')
            job('verify',f,opts={'rows':1},error='row-count')
    f=d/'v8.xpt'
    view=job('view',f)
    check([r['values'] for r in view['data']]==[
        [['Number',1],['Number',0],['Text','car']],
        [['Missing','.'],['Number',3.1],['Text','dog']],
        [['Number',-2.5],['Number',1000],['Text','cat']]],'independent V8 read')
    old=d/'legacy.xpt'
    bundle=job('migrate',f,out=old)
    manifest=Path(str(old)+'.json')
    check(bundle['file']['crc32']==f'{zlib.crc32(old.read_bytes()):08x}','CRC32')
    old_frame,_=read(old)
    check(list(old_frame)==['LONG_SHA','LONG_SH1','TXT'],'alias collision')
    old_frame.columns=original.columns
    same(old_frame,original)
    restored=d/'restored.xpt'
    job('restore',old,dictionary=manifest,out=restored)
    before,bm=read(f)
    after,am=read(restored)
    same(before,after)
    check(bm.column_labels==am.column_labels and bm.original_variable_types==am.original_variable_types,'labels or formats')
    check(job('compare',f,restored)['identical'],'representation changed')
    broken=d/'broken.xpt'
    raw=bytearray(old.read_bytes())
    raw[-79]^=1
    broken.write_bytes(raw)
    refuse=d/'should-not-exist.xpt'
    job('restore',broken,dictionary=manifest,out=refuse,error='CRC')
    check(not refuse.exists(),'partial output')
    job('migrate',f,out=old,error='overwrite')
    check(job('verify',old,opts={'rows':3})['verified'],'existing file modified')
    print('ReadStat V5/V8: distinct aliases, 3x3 data, labels, DATE9., zero, missing, CRC and refusal checks passed')
    longfmt=d/'longfmt.xpt'
    rs.write_xport(original,str(longfmt),file_format_version=8,table_name='FMT',
        variable_format={a:'LONGLONGFMT10.2'},column_labels={a:'Long format'})
    header=job('inspect',longfmt)
    check(header['origin']['extended']=='LABELV9','expected long format extension')
    transfer=d/'format-legacy.xpt'
    job('migrate',longfmt,out=transfer)
    back=d/'format-back.xpt'
    job('restore',transfer,dictionary=str(transfer)+'.json',out=back)
    check(read(back)[1].original_variable_types[a]=='LONGLONGFMT10.2','LABELV9 lost')
    print('ReadStat LABELV9 long numeric format restored')
    # Compare arbitrary representable numeric cells against an independent writer.
    rng=np.random.default_rng(317)
    data=rng.uniform(-100,100,(1025,5))
    data[0]=[0,1,-2.5,0.1,8192]
    data[::37,3]=np.nan
    numbers=d/'numbers.xpt'
    rs.write_xport(pd.DataFrame(data,columns=list('ABCDE')),str(numbers),file_format_version=8,table_name='NUMBERS')
    rows=job('view',numbers,opts={'maximum':1025})['data']
    actual=np.array([[v[1] if v[0]=='Number' else np.nan for v in row['values']] for row in rows])
    np.testing.assert_array_equal(actual,read(numbers)[0].values)
    print('ReadStat numeric matrix: 5125/5125 cells equal including NaN positions')

def exact_order(d):
    from fractions import Fraction
    from collections import Counter
    # Independent IBM hexadecimal rational conversion. Vary the three
    # potentially discarded low bits, midpoint parity and exponent limits.
    def number(b):
        sign=-1 if b[0]&128 else 1
        coefficient=int.from_bytes(b[1:],'big')
        return sign*coefficient*Fraction(16)**((b[0]&127)-64-14)
    pairs=[]
    for sign in (0,128):
        for exponent in (0,64,65,77,78,127):
            for hi in (0x10,0x20,0x40,0xf0):
                for low in range(16):
                    a=bytes([sign+exponent,hi])+bytes(5)+bytes([low])
                    b=a[:-1]+bytes([8])
                    pairs.append((a,b))
    for sign in (0,128):
        pairs.append((bytes([sign+65])+b'\xff'*7,bytes([sign+66,16])+bytes(6)))
    raw=d/'ties.csv'
    raw.write_bytes(b'id,x,y\n'+b''.join(f'{i},0,0\n'.encode() for i in range(len(pairs))))
    path=d/'ties.xpt'
    spec={'schema':{'dataset':'T','columns':[{'name':name,'kind':'numeric'} for name in ['id','x','y']]}}
    job('import',raw,opts=spec,out=path)
    wire=bytearray(path.read_bytes())
    offset=wire.index(b'HEADER RECORD*******OBSV8')+80
    values=[]
    for i,(a,b) in enumerate(pairs):
        wire[offset+i*24+8:offset+(i+1)*24]=a+b
        values.append((number(a),number(b)))
    path.write_bytes(wire)
    for expr,rule in [
        (['fields','x','lt','y'],lambda x,y:x<y),
        (['fields','x','gt','y'],lambda x,y:x>y),
        (['fields','x','eq','y'],lambda x,y:x==y),
        (['between','x',-15,15],lambda x,y:-15<=x<=15),
        (['in','x',[-15,15,16,-16]],lambda x,y:x in (-15,15,16,-16)),
        (['ge','x',15],lambda x,y:x>=15),
        (['lt','x',-15],lambda x,y:x<(-15))
    ]:
        expected=[i for i,(x,y) in enumerate(values) if rule(x,y)]
        for op in ('view','sparse'):
            rows=job(op,path,opts={'where':expr,'columns':['id']})['data']
            check([r['index'] for r in rows]==expected,(op,expr))
    counts=Counter(x for x,y in values)
    report=job('profile',path,opts={'columns':['x'],'max_categories':1000})['groups'][0]['fields'][0]
    check(report['numbers']['exact_integral_count']==sum(x.denominator==1 for x,y in values),'integral values')
    check(report['numbers']['inexact_binary64']==sum(Fraction(float(x))!=x for x,y in values),'rounded cells')
    def key(v,h):
        return number(bytes.fromhex(h)) if h else Fraction(v[1])
    cats=report['categories']
    check(len(cats)==len(counts) and {key(c['value'],c.get('rounded_hex')):c['count'] for c in cats}==counts,'categories')
    groups=job('profile',path,opts={'columns':['id'],'group_by':['x']})['groups']
    check(len(groups)==len(counts) and {key(g['keys'][0],g['rounded_key_hex'].get('x')):g['rows'] for g in groups}==counts,'groups')
    print('IBM Fraction oracle:',len(pairs),'pairs, 7 predicates x dense/sparse, categories, groups and exact integer counts PASS')
    large=[1000000000000000128,-1000000000000000128,9007199254740994]
    raw.write_text('id,x,y\n'+''.join(f'{n},1,2\n' for n in large),'ascii')
    f=d/'large.xpt'
    job('import',raw,opts=spec,out=f)
    for op in ('view','sparse'):
        result=[row['values'][0][1] for row in job(op,f)['data']]
        check(all(type(n) is int for n in result) and result==large,'JSON integer identity')
    for n in large:
        check(job('lookup',f,opts={'keys':['id'],'values':[n]})['values'][0][1]==n,'ID lookup')
    print('CLI large integer tokens preserved in view, sparse and lookup')

def tolerance_oracle(d):
    """Independent exact rational values for 2..8 byte IBM cells."""
    from fractions import Fraction
    from random import Random
    rng = Random(20261227)
    widths = [2, 3, 4, 5, 6, 7, 8, 8]
    names = ['n'+str(i) for i in range(len(widths))]
    spec = {'dataset':'Limits','columns':[
        {'name':name,'kind':'numeric','width':w} for name,w in zip(names,widths)]}
    csv = d/'limits.csv'
    csv.write_text(','.join(names)+'\n'+('0,0,0,0,0,0,0,0\n'*128),'ascii')
    left, right = d/'limits-a.xpt', d/'limits-b.xpt'
    job('import', csv, opts={'schema':spec}, out=left)
    a = bytearray(left.read_bytes())
    b = a.copy()
    pos = a.index(b'HEADER RECORD*******OBSV8')+80
    cases = {}
    def number(x):
        mantissa = int.from_bytes(x[1:],'big')
        return (-1 if x[0]&128 else 1)*mantissa*Fraction(16)**((x[0]&127)-64-2*(len(x)-1))
    def cell(w):
        return bytes([rng.randrange(256),rng.randrange(16,256)]) + rng.randbytes(w-2)
    for i in range(128):
        for j,(name,w) in enumerate(zip(names,widths)):
            x,y = cell(w),cell(w)
            if i < 32:
                # Borders of 1.0 absolute and 0.5 relative at both signs.
                sign = (i%2)<<7
                x = bytes([65+sign,240])+bytes(w-2)
                x = x[:-1]+bytes([x[-1]+i//2])
                y = bytes([65+sign,224 if j%2==0 else 120])+bytes(w-2)
            elif i < 64:
                y = x[:-1]+bytes([x[-1]^1])
            elif i < 80:
                y = bytes([128 if i%2 else 0])+bytes(w-1)
            cases[i,name] = (number(x),number(y),x==y)
            a[pos:pos+w], b[pos:pos+w] = x,y
            pos+=w
    left.write_bytes(a)
    right.write_bytes(b)
    limits = [(0,0),(1,0),(0,0.5),(0,1),(0.1,0.01),(2.0**-260,2.0**-55),(2.0**250,0)]
    for absolute, relative in limits:
        expected={}
        rounded=0
        for key,(x,y,same_bytes) in cases.items():
            if same_bytes:
                continue
            if float(x)==float(y):
                rounded += int(x!=y)
                expected[key]='representation'
            elif abs(x-y)<=max(Fraction(absolute),Fraction(relative)*max(abs(x),abs(y))):
                expected[key]='tolerance'
            else:
                expected[key]='value'
        result=job('compare',left,right,opts={'absolute':absolute,'relative':relative,'samples':len(cases)})
        report=result['report']
        got={(s['left_row'],s['column']):s['category'] for s in report['samples']}
        check(got==expected and len(report['samples'])==len(expected),('cell tolerances',absolute,relative))
        check(not result['identical'] and report['rounded_differences']==rounded
              and report['within_tolerance']==list(expected.values()).count('tolerance')
              and report['different_values']==list(expected.values()).count('value'),'tolerance counts')
    print('IBM tolerance oracle:',len(cases)*len(limits),'cells, widths 2..8, 7 limit pairs PASS')

def rejection_cases(d):
    schema={'schema':{'dataset':'T','columns':[{'name':'id','kind':'numeric'},
                                               {'name':'price','kind':'numeric'}]}}
    raw=d/'orders.csv'
    dest=d/'result.xpt'
    def refuse(*args, **kw):
        job(*args,out=dest,**kw)
        check(not dest.exists() and not Path(str(dest)+'.json').exists(),'published on error')
        check(not list(d.glob('.transferweave-*')),'staging leak')
    # Node's permissive UTF-8 reader used to replace an invalid byte with
    # U+FFFD, silently changing a valid-looking V8 member name.
    raw.write_bytes(b'id,price\r\n1,15\r\n')
    invalid=d/'broken-options.json'
    invalid.write_bytes(json.dumps(schema).encode().replace(b'"T"', b'"A\xffB"'))
    refuse('import',raw,'--options','@'+str(invalid),error='invalid UTF-8 metadata')
    raw.write_bytes(b'id,price\r\n9007199254740993,15\r\n')
    refuse('import',raw,opts=schema,error='precision')
    raw.write_bytes(b'id,price\r\n1,15\r\n2,15\r\n')
    src=d/'orders.xpt'
    job('import',raw,opts=schema,out=src)
    before=bytearray(src.read_bytes())
    start=before.index(b'HEADER RECORD*******OBSV8')+80
    check(before[start+8:start+16].hex()=='41f0000000000000','IBM 15')
    before[start+15]=1
    src.write_bytes(before)
    edits={'keys':['id'],'edits':[{'action':'update','key':[1],
           'changes':[{'column':'price','expected':15,'replacement':16}]}]}
    refuse('revise',src,opts=edits,error='precondition')
    check(src.read_bytes()==before,'source changed')
    old=d/'orders5.xpt'
    job('migrate',src,out=old)
    manifest=str(old)+'.json'
    unedited=d/'same-shape.xpt'
    job('import',raw,opts=schema,out=unedited)
    refuse('restore',old,'--against',unedited,dictionary=manifest,error='row 0, column "price"')
    # Keep normal compare usable by scripts and make strict exit status opt-in.
    flag='--fail-on-difference'
    for other,code in [(unedited,2),(src,0)]:
        result=subprocess.run(['node',str(ROOT/'tools/xpt.mjs'),'compare',src,other,flag,
                               '--options','{"wire_detail":true}'],cwd=ROOT,capture_output=True,encoding='utf8')
        check(result.returncode==code,('strict compare status',code,result.stderr))
        report=json.loads(result.stdout)
        check(report['identical']==(code==0),'status disagrees with report')
        if code==2:
            expected={'within_cell':7,'left_offset':start+15,'right_offset':start+15,
                      'left_byte':1,'right_byte':0}
            check(report['locations']==[expected],'wrong low bit position')
        else:
            check(report['locations']==[],'unchanged cells have no address')
    ordinary=job('compare',src,unedited)
    check(not ordinary['identical'] and 'locations' not in ordinary,'compare compatibility')
    job('verify',src,flag,error='only compare supports')
    job('compare',src,unedited,flag,flag,error='duplicate')
    print('Strict compare: equal 0, changed 2, original byte offsets and default mode PASS')
    refuse('restore',old,'--against',old,dictionary=manifest,error='expected an original V8')
    job('verify-delivery',old,dictionary=manifest,error='--against required')
    job('verify-delivery',old,'--against',src,dictionary=manifest,out=dest,error='unexpected --out')
    job('verify-delivery',old,'--against',unedited,dictionary=manifest,error='reference')
    check(not dest.exists() and not list(d.glob('.transferweave-*')),'unexpected verification output')
    # V5 files can be identical even though their original member names differ.
    for suffix in ('A','B'):
        spec={'schema':dict(schema['schema'],dataset='Trial Visit '+suffix)}
        v8=d/(suffix+'8.xpt')
        job('import',raw,opts=spec,out=v8)
        job('migrate',v8,out=d/(suffix+'5.xpt'))
    check((d/'A5.xpt').read_bytes()==(d/'B5.xpt').read_bytes(),'expected V5 alias collision')
    refuse('restore',d/'A5.xpt','--against',d/'A8.xpt',dictionary=d/'B5.xpt.json',error='dataset')
    job('verify-delivery',d/'A5.xpt','--against',d/'A8.xpt',dictionary=d/'A5.xpt.json')
    print('Byte-identical V5 deliveries, wrong original member rejected with zero output PASS')
    broken=bytearray(old.read_bytes())
    broken[-1]^=1
    bad=d/'wrong.xpt'
    bad.write_bytes(broken)
    refuse('restore',bad,dictionary=manifest,error='file CRC differs')
    job('restore',old,dictionary=manifest,out=dest)
    check(dest.read_bytes()==before,'low IBM bit lost on restore')
    print('CLI: precision, precondition and CRC errors leave no output or staging files; exact retry PASS')

def workflows(d):
    f=d/'input.xpt'
    opts=json.loads((ROOT/'examples/import.json').read_text('utf8'))
    job('import',ROOT/'examples/input.csv',opts=opts,out=f)
    patch=json.loads((ROOT/'examples/revision.json').read_text('utf8'))
    g=d/'edited.xpt'
    job('revise',f,opts=patch,out=g)
    job('revise',g,opts=patch,out=d/'stale.xpt',error='precondition')
    check(job('compare',f,g)['report']['different_values']==1,'wrong update')
    small=d/'project.xpt'
    job('select',g,opts={'columns':['warehouse','shipment_id']},out=small)
    check(job('count',small)['rows']==3,'projection')
    csv=d/'out.csv'
    proof=job('csv',f,opts={'exact':True},out=csv)
    back=d/'again.xpt'
    job('import',csv,opts={'schema':proof['schema'],'block':1},out=back)
    check(job('compare',f,back)['identical'],'CSV changed data')
    wide=d/'wide.xpt'
    job('recode',f,opts={'edits':['shipment_id',{'source':'warehouse','width':700}]},out=wide)
    job('migrate',wide,out=d/'narrow.xpt',error='migration')
    packed=d/'packed.xpt'
    job('pack',wide,out=packed)
    check(read(packed)[0].shape==(3,5),'external segmented V5 shape')
    new=d/'wide-restored.xpt'
    proof=job('verify-delivery',packed,'--against',wide,dictionary=str(packed)+'.json')
    check(proof['reference_verified'] and proof['segmented'],'verify packed input')
    job('unpack',packed,'--against',wide,dictionary=str(packed)+'.json',out=new)
    check(job('compare',wide,new)['identical'],'segment restore')
    stack=d/'append.xpt'
    job('append',small,g,opts={'alignment':'union','source_column':'SourceNo'},out=stack)
    check(job('count',stack)['rows']==6,'append')
    print('CSV exact, revision, stale edit, projection, recode, segmented transport and union append passed')

def nhanes_append(d, demo):
    # Independent producer: two artificial deliveries of real observations.
    # Vary column order and text width without changing any data columns.
    cut=4103
    first=demo.iloc[:cut].copy()
    second=demo.iloc[cut:].copy()
    first['Dispatch']='A'
    second['Dispatch']='Second batch'
    left,right=d/'batch-a.xpt',d/'batch-b.xpt'
    rs.write_xport(first,str(left),file_format_version=8,table_name='First')
    rs.write_xport(second.iloc[:,::-1],str(right),file_format_version=8,table_name='Second')
    batches=[job('inspect',file)['schema']['fields'] for file in [left,right]]
    check([f['name'] for f in batches[0]]==list(first.columns),'first schema')
    check([f['name'] for f in batches[1]]==list(reversed(first.columns)),'reordered fields')
    widths=[batches[0][-1]['width'],batches[1][0]['width']]
    check(widths==[1,12],('producer widths',widths))
    out=d/'appended.xpt'
    plan=job('append',left,right,opts={'source_column':'BatchNo'},out=out)
    check(plan['schema']['fields'][-2]['width']==12,'width truncated')
    expected=pd.concat([first,second],ignore_index=True)
    expected['BatchNo']=np.where(np.arange(len(demo))<cut,1.,2.)
    actual=read(out)[0]
    same(actual,expected)
    check(actual.shape==(9254,48),'append shape')
    print('NHANES split by ReadStat: 4103 + 5151, reversed order, widths 1 -> 12; append exact',actual.size,'cells')

def nhanes(d,cache):
    files=[]
    for stem,digest in DIGEST.items():
        target=cache/(stem+'.xpt')
        if not target.exists():
            data=urllib.request.urlopen(BASE+target.name,timeout=60).read()
            check(hashlib.sha256(data).hexdigest()==digest,'unexpected CDC source')
            target.write_bytes(data)
        check(hashlib.sha256(target.read_bytes()).hexdigest()==digest,'CDC file changed')
        print(stem, target.stat().st_size, digest)
        files.append(target)
    a,b=files
    demo=read(a)[0]
    bmx=read(b)[0]
    check(demo.shape==(9254,46) and bmx.shape==(8704,21),'NHANES shape')
    for f,x in zip(files,[demo,bmx]):
        check(job('verify',f)['rows']==len(x),'wrong number of rows')
    nhanes_append(d,demo)
    joined=d/'combined.xpt'
    counts=job('join',a,b,opts={'keys':['SEQN'],'mode':'left','indicator':'origin'},out=joined)['counts']
    expected=demo.merge(bmx,on='SEQN',how='left',validate='one_to_one')
    got=read(joined)[0]
    same(got[expected.columns],expected)
    check(list(got.origin)==list(np.where(demo.SEQN.isin(bmx.SEQN),'both','left')),'join provenance')
    check(len(got)==9254 and (got.origin=='both').sum()==8704 and (got.origin=='left').sum()==550,'join counts')
    print('NHANES join',counts,'exact cells',expected.size,'plus',len(got),'membership flags')
    head=job('sparse',a,opts={'columns':['SEQN'],'first':0,'length':1,'rows':9254,'single_dataset':True})
    check(head['data'][0]['values'][0][1]==demo.SEQN.iloc[0]==93703,'first ID')
    print('first SEQN',demo.SEQN.iloc[0])
    sparse=job('sparse',a,opts={'columns':['SEQN'],'first':9253,'length':1,'rows':9254,'single_dataset':True})
    check(sparse['data'][0]['values'][0][1]==demo.SEQN.iloc[-1],'last ID')
    check(sparse['stats']['payload_bytes']==8,'sparse cost')
    print('last SEQN',demo.SEQN.iloc[-1], 'sparse bytes excluding directory',sparse['stats']['payload_bytes'])
    groups=job('profile',a,opts={'columns':['RIDAGEYR'],'group_by':['RIAGENDR']})['groups']
    for g in groups:
        xs=demo[demo.RIAGENDR==g['keys'][0][1]].RIDAGEYR
        n=g['fields'][0]['numbers']
        np.testing.assert_allclose([n['mean'],n['sample_deviation']],[xs.mean(),xs.std()],rtol=1e-12)
    raw=a.read_bytes()
    offset=raw.index(b'HEADER RECORD*******OBS')+80
    via_pandas=pd.read_sas(a,format='xport')
    neq=(demo!=via_pandas) & ~(demo.isna() & via_pandas.isna())
    mismatches=list(zip(*np.where(neq.values)))
    for i,j in mismatches:
        p=offset+(i*46+j)*8
        check(raw[p:p+8]==bytes(8) and demo.iloc[i,j]==0 and via_pandas.iloc[i,j]==2.0**-260,'unexplained mismatch')
    check(len(mismatches)==18308,'unexpected pandas behavior with pinned versions')
    print('pandas XPORT differences',len(mismatches),'all verified as 8 zero bytes; ReadStat gives 0')
    print('profile means and sample deviations match at rtol=1e-12')
    legacy=d/'all.xpt'
    job('migrate',joined,out=legacy)
    same(read(legacy)[0].set_axis(got.columns,axis=1),got)
    restored=d/'full.xpt'
    proof=job('verify-delivery',legacy,'--against',joined,dictionary=str(legacy)+'.json')
    check(proof['reference_verified'] and proof['rows']==9254,'NHANES source verification')
    job('restore',legacy,'--against',joined,dictionary=str(legacy)+'.json',out=restored)
    print('NHANES original vs delivery: 9254 rows verified before output')
    check(job('compare',joined,restored)['identical'],'joined round trip')
    print('joined V8 -> V5 -> V8: schema and all observation bytes preserved')

if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--nhanes',action='store_true')
    p.add_argument('--cache',type=Path,default=ROOT/'work')
    args=p.parse_args()
    (ROOT/'work').mkdir(exist_ok=True)
    print('pyreadstat',rs.__version__,'pandas',pd.__version__,'numpy',np.__version__)
    with tempfile.TemporaryDirectory(dir=ROOT/'work') as tmp:
        d=Path(tmp)
        independent(d)
        extended_names(d)
        rejection_cases(d)
        exact_order(d)
        tolerance_oracle(d)
        workflows(d)
        if args.nhanes:
            args.cache.mkdir(parents=True,exist_ok=True)
            nhanes(d,args.cache)
    print('PASS')
