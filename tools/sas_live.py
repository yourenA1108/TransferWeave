"""Local licensed SAS gate. --prepare creates inputs only and never records a pass."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from oracle import ROOT, check, job, read, same

LABEL='Unique reference from the regional warehouse dispatch register'
VALUES=[[['Number',1001],['Missing','A'],['Text','East']],
        [['Number',1002],['Number',1],['Text','Central']],
        [['Number',1003],['Missing','_'],['Text','West']]]

def check_file(path,modern):
    # Require all fields, exact row order, and both distinct missing tags.
    result=job('view',path,opts={'rows':3})
    fields=result['schema']['fields']
    check(result['schema']['dataset'].upper()=='TWTEST','unexpected TWTEST member')
    check([f['kind'] for f in fields]==['Numeric','Numeric','Character'],'wrong shipment types')
    check(result['schema']['version']==('V8' if modern else 'V5'),'wrong wire version')
    expected=['SHIPMENT_ID','SHIPMENT_STATUS','DEPOT'] if modern else ['SHIPMENT','SHIPMEN1','DEPOT']
    check([f['name'].upper() for f in fields]==expected,'unexpected column identity')
    check([f['width'] for f in fields]==[8,8,32],'unexpected column width')
    check([r['values'] for r in result['data']]==VALUES,'values or missing tags changed')
    if modern:
        check(fields[0]['label']==LABEL and fields[0]['format']['name'].upper()=='TWLONGFMT','long metadata lost')

def prepare(folder):
    for sub in ('modern','classic','source','scratch'):
        (folder/sub).mkdir()
    csv=folder/'input.csv'
    csv.write_bytes(b'shipment_id,shipment_status,depot\r\n1001,.A,East\r\n1002,1,Central\r\n1003,._,West\r\n')
    spec={'dataset':'TWTEST','columns':[
        {'name':'shipment_id','kind':'numeric','label':LABEL,'format':'TWLONGFMT.'},
        {'name':'shipment_status','kind':'numeric'},
        {'name':'depot','kind':'character','width':32}]}
    first=folder/'source.xpt'
    legacy=folder/'to_sas_v5.xpt'
    current=folder/'to_sas_v8.xpt'
    job('import',csv,opts={'schema':spec},out=first)
    job('migrate',first,out=legacy)
    job('restore',legacy,'--against',first,dictionary=str(legacy)+'.json',out=current)
    check(first.read_bytes()==current.read_bytes(),'source round trip')
    check_file(current,True)
    check_file(legacy,False)
    for path in (current,legacy):
        values,meta=read(path)
        check(values.shape==(3,3) and meta.table_name.upper()=='TWTEST','external shipment metadata')
    check(read(legacy)[1].column_labels[0]==LABEL[:40].rstrip(),'legacy label prefix changed')
    names=['a b','a_b','a-b']
    source=folder/'names.csv'
    source.write_bytes(b'a b,a_b,a-b\r\n15,1001,.A\r\n-7,1002,._\r\n')
    named=folder/'names_v8.xpt'
    spec={'dataset':'TWNAMES','columns':[{'name':n,'kind':'numeric'} for n in names]}
    job('import',source,opts={'schema':spec},out=named)
    check_names(named)
    # Negative controls only. Change just the member, leaving all values intact.
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        for origin, validate, member in [(current, lambda path: check_file(path,True),'TWTEST'),
                                          (named,check_names,'TWNAMES')]:
            wrong=Path(tmp)/(member+'.xpt')
            job('recode',origin,opts={'dataset':'WRONG'},out=wrong)
            try:
                validate(wrong)
            except AssertionError as e:
                check(str(e)=='unexpected '+member+' member','wrong refusal: '+str(e))
            else:
                raise AssertionError('wrong '+member+' member accepted')
    print('TWTEST and TWNAMES metadata controls: same cells, wrong members rejected')
    shutil.copyfile(ROOT/'tools/sas_roundtrip.sas',folder/'run.sas')

def check_names(path):
    view=job('view',path,opts={'rows':2})
    expected=['A B','A_B','A-B']
    check(view['schema']['version']=='V8','expected V8 names fixture')
    check(view['schema']['dataset'].upper()=='TWNAMES','unexpected TWNAMES member')
    check([(f['kind'],f['width']) for f in view['schema']['fields']]==[('Numeric',8)]*3,
          'TWNAMES type or width changed')
    check([f['name'].upper() for f in view['schema']['fields']]==expected,'SAS names changed')
    check([r['values'] for r in view['data']]==[
        [['Number',15],['Number',1001],['Missing','A']],
        [['Number',-7],['Number',1002],['Missing','_']]],'SAS named cells changed')
    values,meta=read(path)
    check(meta.table_name.upper()=='TWNAMES','ReadStat disagrees on member')
    check([n.upper() for n in values.columns]==expected,'ReadStat disagrees on names')
    check(values.shape==(2,3) and values.iloc[:,:2].values.tolist()==[[15,1001],[-7,1002]]
          and values.iloc[:,2].isna().all(),'ReadStat disagrees on values')
    return values

def verify_log(log):
    for marker in ('TW_VERIFIED classic.twtest','TW_VERIFIED recent.twtest','TW_VERIFIED recent.twnames'):
        check(re.search('^'+re.escape(marker)+r'\s*$',log,re.M|re.I),marker+' missing')
    version=re.search(r'^TW_FINISHED\s+(\S+)',log,re.M)
    check(version is not None,'missing SAS release')
    check(not re.search(r'^\s*(ERROR|WARNING)(?:\s+\d+-\d+)?:',log,re.M|re.I),'SAS error or warning')
    return version[1]

def execute(folder,sas):
    executable=shutil.which(sas)
    if not executable:
        raise SystemExit('NOT RUN: licensed SAS executable not found. Use --sas with its installed path.')
    check(not any(c in str(folder) for c in '"&%'),'use a directory without SAS macro characters')
    args=[executable,'-sysin',str(folder/'run.sas'),'-log',str(folder/'sas.log'),'-print',str(folder/'sas.lst'),
          '-work',str(folder/'scratch'),'-nosplash','-noterminal']
    env=dict(os.environ,TW_RUN=str(folder))
    subprocess.run(args,cwd=folder,env=env,timeout=300,check=True)
    version=verify_log((folder/'sas.log').read_text('utf8',errors='replace'))
    import pyreadstat as rs
    native=next(p for p in (folder/'source').iterdir() if p.name.lower()=='twtest.sas7bdat')
    expected=rs.read_sas7bdat(str(native),disable_datetime_conversion=True)[0]
    for modern in (False,True):
        path=folder/('from_sas_v8.xpt' if modern else 'from_sas_v5.xpt')
        check_file(path,modern)
        result=read(path)[0]
        same(result.set_axis(expected.columns,axis=1),expected)
    named=check_names(folder/'from_sas_names.xpt')
    native_names=next(p for p in (folder/'source').iterdir() if p.name.lower()=='twnames.sas7bdat')
    expected_names=rs.read_sas7bdat(str(native_names),disable_datetime_conversion=True)[0]
    check([n.upper() for n in expected_names.columns]==['A B','A_B','A-B'],'native member columns')
    same(named.set_axis(expected_names.columns,axis=1),expected_names)
    (folder/'verified.json').write_text(json.dumps({'sas':version,'rows':3,'names_rows':2,
        'checked':['V5','LABELV9','VALIDVARNAME=ANY']}),'utf8')
    print('SAS live two-way verification PASS',version)

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    choice=parser.add_mutually_exclusive_group()
    choice.add_argument('--sas',default='sas',help='Local Base SAS executable')
    choice.add_argument('--prepare',action='store_true',help='Check synthetic inputs only')
    args=parser.parse_args()
    (ROOT/'work').mkdir(exist_ok=True)
    folder=Path(tempfile.mkdtemp(prefix='sas-run-',dir=ROOT/'work'))
    print('Evidence directory:',folder,flush=True)
    prepare(folder)
    if args.prepare:
        print('Inputs verified. SAS runtime NOT RUN.')
    else:
        execute(folder,args.sas)
