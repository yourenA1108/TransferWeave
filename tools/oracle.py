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

def rejection_cases(d):
    schema={'schema':{'dataset':'T','columns':[{'name':'id','kind':'numeric'},
                                               {'name':'price','kind':'numeric'}]}}
    raw=d/'orders.csv'
    dest=d/'result.xpt'
    def refuse(*args, **kw):
        job(*args,out=dest,**kw)
        check(not dest.exists() and not Path(str(dest)+'.json').exists(),'published on error')
        check(not list(d.glob('.transferweave-*')),'staging leak')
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
    job('unpack',packed,dictionary=str(packed)+'.json',out=new)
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
    job('restore',legacy,dictionary=str(legacy)+'.json',out=restored)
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
        rejection_cases(d)
        workflows(d)
        if args.nhanes:
            args.cache.mkdir(parents=True,exist_ok=True)
            nhanes(d,args.cache)
    print('PASS')
