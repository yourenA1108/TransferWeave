"""Offline once cached. No SAS runtime and no execution of downloaded code."""
import argparse
import hashlib
from io import BytesIO
from pathlib import Path
import re
from tempfile import TemporaryDirectory
from urllib.request import urlopen
from zipfile import ZipFile

from pandas.io.sas.sas7bdat import SAS7BDATReader
from pypdf import PdfReader
import pyreadstat as rs
from oracle import ROOT, check, job, read, same

REV = '59583c8441d1b0025177bd99e8b0b9b8421d1a8a'
FILES = {
    'dates_xpt.sas7bdat':'73278e57ae3a69e0365506ae2f294925dd2728d5fe407bd65f7e724b1178634b',
    'dates_xpt_v8.xpt':'6286f377e43f666672a1cdaafd59312bc5b1fc9dc574d21a0663ea5f31476ffb',
    'sample.sas7bdat':'007425379a0504f5c54a7c0bb8f9776670a2456d3692f37907d38e080ac4b07b',
    'sample.xpt':'2e7791b96e35234d1f7016b4f4b22ddc93b4c27b7cad6ae23cfc8dab692c79ab',
    'sas.xpt5':'f53b9c250f0f4545708e12928a388465c0842f3ee2e82ea24223e556e9144e04',
    'sas.xpt8':'2ea9c0722a3bcd99e2213c6b5281d9cc0b31eff28ced99cea6868e7457ca1ca4',
}
BASE = 'https://support.sas.com/content/dam/SAS/support/en/technical-papers/record-layout-of-a-sas-version-'
PAPERS = {
    'v5.pdf':('5-or-6-data-set-in-sas-transport-xport-format.pdf',
              'c7c82e664651fdf7c74134b3536af2ba1c5c2834ca91ea427e886eea0b118ac3'),
    'v8.pdf':('8-or-9-data-set-in-sas-transport-format.pdf',
              '62c4ae9e4f525f018937a750aaf7c24490e77bf6c6cfcd842ba8a1f9f2c062e7'),
}

def verified(path, digest, fetch):
    data=path.read_bytes() if path.is_file() else fetch()
    check(hashlib.sha256(data).hexdigest()==digest,'unexpected contents: '+path.name)
    if not path.exists():
        path.write_bytes(data)

def download(url):
    with urlopen(url,timeout=90) as response:
        return response.read(32*1024*1024)

def inputs(cache):
    cache.mkdir(exist_ok=True,parents=True)
    for name,(suffix,digest) in PAPERS.items():
        verified(cache/name,digest,lambda:download(BASE+suffix))
    directory=cache/'sas-reference'
    directory.mkdir(exist_ok=True)
    if all((directory/name).exists() for name in FILES):
        for name,digest in FILES.items():
            verified(directory/name,digest,None)
    else:
        data=download('https://codeload.github.com/Roche/pyreadstat/zip/'+REV)
        with ZipFile(BytesIO(data)) as z:
            for name,digest in FILES.items():
                key='pyreadstat-'+REV+'/test_data/basic/'+name
                check(z.getinfo(key).file_size<=131072,'unexpected fixture size')
                verified(directory/name,digest,lambda:z.read(key))
    return directory

def list_records(pdf,first,end,expected):
    # LIST prints the upper nibble on ZONE, the lower nibble on NUMR.
    # The first 80 low nibbles exclude a possible next record line number.
    text='\n'.join(page.extract_text() for page in PdfReader(str(pdf)).pages[first:end])
    rows=[]
    for z,n in re.findall(r'ZONE\s+([0-9A-F\s]+?)NUMR\s+([0-9A-F\s]+)',text):
        hi,lo=''.join(z.split()),''.join(n.split())[:80]
        check(len(hi)==len(lo)==80,'truncated record in SAS LIST')
        rows.append(bytes(int(a+b,16) for a,b in zip(hi,lo)))
    check(len(rows)==expected,'unexpected SAS LIST page layout')
    return rows

def header(name,param='0'*30):
    return ('HEADER RECORD*******'+name.ljust(8)+'HEADER RECORD!!!!!!!'+param).ljust(80).encode('ascii')

def paper_cases(cache):
    # Reconstruct plain-text headers separately. Do not use the codec for
    # any bytes of these inputs. V5's sixth hex line begins a repeated LIST.
    v5=list_records(cache/'v5.pdf',8,10,6)
    stamp=b'13APR89:10:20:06'
    meta=b'6.06    bsd4.2'
    member='000000000000000001600000000140'
    old=b''.join([header('LIBRARY'),(b'SAS     SAS     SASLIB  '+meta).ljust(64)+stamp,stamp.ljust(80),
                  header('MEMBER',member),header('DSCRPTR'),(b'SAS     ABC     SASDATA '+meta).ljust(64)+stamp,
                  stamp.ljust(80),header('NAMESTR','0000000002'+'0'*20),*v5[:4],header('OBS'),v5[4]])
    yield 'paper-v5',old,4
    rows=list_records(cache/'v8.pdf',6,11,13)
    def prefix(lib,ds,n):
        date=lib[-16:].ljust(80)
        return b''.join([header('LIBV8'),lib,date,header('MEMBV8',member),header('DSCPTV8'),ds,
                         date,header('NAMSTV8',str(n).zfill(10)+'0'*20)])
    obs=header('OBSV8','1'.rjust(15))
    yield 'paper-v8',prefix(rows[0],rows[1],2)+b''.join(rows[2:6])+obs+rows[6],1
    yield 'paper-v9',prefix(rows[7],rows[8],1)+rows[9]+rows[10]+header('LABELV9','1')+rows[11]+b' '*80+obs+rows[12],1

def exchange(source, rows, tmp):
    prefix=tmp/source.name
    hints={'rows':rows}
    view=job('view',source,opts=hints)
    before=source
    if view['schema']['version']=='V5':
        before=Path(str(prefix)+'.up')
        job('upgrade',source,opts=hints,out=before)
    legacy=Path(str(prefix)+'.old')
    after=Path(str(prefix)+'.back')
    delivery=job('migrate',before,opts=hints,out=legacy)
    restored=job('restore',legacy,'--against',before,opts=hints,dictionary=str(legacy)+'.json',out=after)
    check(restored['reference_verified'],'reference check '+source.name)
    check(job('compare',before,after,opts={'inputs':[hints,{}]})['identical'],'round trip '+source.name)
    return view,legacy,after,delivery['dictionary']

def compare_paper(name,raw,rows,tmp):
    source=tmp/(name+'.xpt')
    source.write_bytes(raw)
    view,old,back,_=exchange(source,rows,tmp)
    actual=[r['values'] for r in view['data']]
    if name=='paper-v5':
        check(actual==[[['Number',1],['Text','a']],[['Number',2],['Text','B']],
                       [['Missing','.'],['Text','']],[['Missing','A'],['Text','*']]],name)
    elif name=='paper-v8':
        check(actual==[[['Number',18993],['Text','xyz']]],name)
    else:
        check(actual==[[['Number',1]]] and view['schema']['fields'][0]['format']['name']=='LONGFMTNAME',name)
    generated=old if name=='paper-v5' else back
    check(generated.read_bytes()[640:]==raw[640:],name+' descriptor/extension/observation mismatch')
    print(name,'SAS LIST bytes from 640 through EOF equal:',len(raw)-640)

def native_pair(folder,stem,transport,tmp):
    original=folder/(stem+'.sas7bdat')
    with SAS7BDATReader(str(original),convert_dates=False,encoding='utf-8') as reader:
        native=reader.read()
        descriptors=[(c.label,c.format,c.length) for c in reader.columns]
    external,meta=rs.read_sas7bdat(str(original),disable_datetime_conversion=True)
    same(native,external)
    view,legacy,after,dictionary=exchange(folder/transport,len(native),tmp)
    fields=view['schema']['fields']
    names=list(native.columns)
    if view['schema']['version']=='V5':
        names=[n.upper() for n in names]
    check([f['name'] for f in fields]==names,stem+' names')
    for j,f in enumerate(fields):
        fmt=f['format']
        check((f['label'],fmt['name'],f['width'])==descriptors[j],stem+' native metadata '+f['name'])
        statement=fmt['name']+str(fmt['width'] or '')+'.'+str(fmt['decimals'] or '')
        check(statement==(meta.original_variable_types[native.columns[j]] or '.'),stem+' format width')
    check(len(view['data'])==len(native),stem+' rows')
    for i,row in enumerate(view['data']):
        check(len(row['values'])==len(names) and row['index']==i,'row shape')
        for j,pair in enumerate(row['values']):
            value=native.iat[i,j]
            expected=(['Text',value] if isinstance(value,str) else
                      ['Missing','.'] if value!=value else ['Number',value])
            check(pair==expected,(stem,i,j,pair,expected))
    for f,key in [(legacy,'legacy'),(after,'original')]:
        out,metadata=read(f)
        columns=dictionary[key]['fields']
        check(list(out.columns)==[c['name'] for c in columns],'exported names')
        check([s or '' for s in metadata.column_labels]==[c['label'] for c in columns],'exported labels')
        same(out.set_axis(native.columns,axis=1),native)
    print(stem,'native SAS7BDAT vs XPT and both exports:',native.size,'values,',len(names),'descriptors PASS')

def verify(cache,tmp):
    directory=inputs(cache)
    for name,raw,rows in paper_cases(cache):
        compare_paper(name,raw,rows,tmp)
    for key in ['sas.xpt5','sas.xpt8']:
        view,_,_,_=exchange(directory/key,10,tmp)
        check([r['values'] for r in view['data']]==[[['Number',n]] for n in range(1,11)],key)
    print('SAS 9.1 marked XPT5 and XPT8: 1..10 in both files PASS')
    native_pair(directory,'dates_xpt','dates_xpt_v8.xpt',tmp)
    native_pair(directory,'sample','sample.xpt',tmp)
    print('PASS reference files only. No local SAS process invoked.')

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--cache',type=Path,default=ROOT/'work')
    opts=parser.parse_args()
    (ROOT/'work').mkdir(exist_ok=True)
    with TemporaryDirectory(dir=ROOT/'work') as tmp:
        verify(opts.cache,Path(tmp))
