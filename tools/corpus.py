"""Use public upstream fixtures as data only. Never imports downloaded code."""
import argparse
import ast
import hashlib
from functools import lru_cache
from io import BytesIO
from zipfile import ZipFile
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.request import urlopen

import pandas as pd
from oracle import ROOT, job, check, read

PYRS = 'Roche/pyreadstat/59583c8441d1b0025177bd99e8b0b9b8421d1a8a/test_data/basic/'
HAVEN = 'tidyverse/haven/464867bb038fe05016ad9adc93cb432aada30337/tests/testthat/sas/'
XPORT = 'selik/xport/be3413cd13d07ecda2aed1e1143bc150028211ab/test/'
SAS_ROOT = 'cran/SASxport/667c25136fbf5eb4e0cb99fc534d457330f744d2/'
SAS_R = SAS_ROOT + 'tests/'
# The final column is an explicit, independently checked row count.
# None denotes a multi-member library; 0 denotes a zero-column member.
CASES = [
    (PYRS, 'dates_xpt_v8.xpt', '6286f377e43f666672a1cdaafd59312bc5b1fc9dc574d21a0663ea5f31476ffb', 19),
    (PYRS, 'sample.xpt', '2e7791b96e35234d1f7016b4f4b22ddc93b4c27b7cad6ae23cfc8dab692c79ab', 5),
    (HAVEN, 'far-future-dates.xpt', 'bb567c9997d0351c9cefb3f3a5b3b9b7ed4fbf2f265820a1525d72b396fb8adc', 3),
    (XPORT, 'test_v89.py', '8773e0df40f1313f1835dc42f92d0d15123210abe775e85efa913502593d70a5', 4),
    (XPORT+'data/', 'example.xpt', '2072dca6b383b740dbeb3322b94a74b30c2da158fef724b22e5d88598194c252', 0),
    (SAS_R, 'Alfalfa.xpt', 'be45dad87c2f86da5c0ff0eef3251de40d4c43d896a1965fcacfbbcc92612f0d', 40),
    (SAS_R, 'cars.xpt', '42841ed2cc5b9d2faf182d38473017a3a6bc1302282e355ca21a601366ab26a6', 26),
    (SAS_R, 'puromycin.xpt', 'c00a67e5fdd7ad9abe88a0957c648907636d96e8d901feb8c80d6329b0cc5e4e', 23),
    (SAS_R, 'xxx.xpt', 'a5be6fdeb399543c5581de1864de08b2bbd4847eb675586e554406a2e964eba0', 5),
    (SAS_R, 'datetime.xpt', '34831e4b21a9d1552f4de0c6b9bb188a8e5ea9424a0ea390e9d767bbb6135d67', None),
    (SAS_ROOT+'inst/extdata/', 'test2.xpt', '477bae27bedb585309ca9d37baaafdc560919d9dc58334891635f07bd0c2990b', None),
]

@lru_cache(maxsize=4)
def snapshot(repo, revision):
    """One pinned archive per repository. Read only the requested data files."""
    url = f'https://codeload.github.com/{repo}/zip/{revision}'
    try:
        with urlopen(url, timeout=60) as response:
            data = response.read(32 * 1024 * 1024)
    except OSError:
        return None  # Raw downloads below still require the same pinned digest.
    with ZipFile(BytesIO(data)) as archive:
        check(archive.comment == revision.encode(), 'unexpected revision for '+repo)
        directory = archive.namelist()[0].split('/')[0] + '/'
        prefix = f'{repo}/{revision}/'
        selected = {}
        for path, name, digest, _ in CASES:
            if not path.startswith(prefix):
                continue
            file = path.removeprefix(prefix) + name
            entry = archive.getinfo(directory + file)
            check(entry.file_size <= 200000, file + ' exceeds fixture size limit')
            raw = archive.read(entry)
            check(hashlib.sha256(raw).hexdigest() == digest, file + ' snapshot mismatch')
            selected[file] = raw
        return selected

def fixture(prefix, name, digest, cache, work):
    path = cache / (prefix.split('/')[1] + '-' + name)
    if not path.exists():
        owner, repo, revision, folder = prefix.split('/', 3)
        archive = snapshot(owner + '/' + repo, revision)
        if archive is None:
            with urlopen('https://raw.githubusercontent.com/' + prefix + name, timeout=60) as response:
                data = response.read(200001)
        else:
            data = archive[folder + name]
        check(hashlib.sha256(data).hexdigest() == digest, name + ' unexpected download')
        path.write_bytes(data)
    raw = path.read_bytes()
    check(hashlib.sha256(raw).hexdigest() == digest, name + ' modified cache')
    if name.endswith('.py'):
        node = next(n for n in ast.parse(raw).body
                    if isinstance(n, ast.FunctionDef) and n.name == 'library_bytestring')
        # Extract just one bytes literal with no imports or Python execution.
        b = ast.literal_eval(node.body[-1].value)
        check(hashlib.sha256(b).hexdigest() ==
              'ce28e7fc11cfbfcebd76985933b8a1c92a3cb3429d84bb4ba51b775d97853b39',
              'fixture changed')
        path = work/'selik.xpt'
        path.write_bytes(b)
    return path

def compare_values(view, frame):
    cols = view['schema']['fields']
    check([f['name'] for f in cols] == list(frame.columns), 'column identity')
    check(len(view['data']) == len(frame), 'row count')
    for i, row in enumerate(view['data']):
        check(row['index'] == i and len(row['values']) == len(cols), 'row shape')
        for j, (tag, value) in enumerate(row['values']):
            expected = frame.iloc[i,j]
            if tag == 'Missing':
                equal = pd.isna(expected)
            elif tag == 'Text':
                equal = isinstance(expected,str) and value == expected
            else:
                equal = tag == 'Number' and value == expected
            check(equal, (i,j,tag,value,expected))

def verify_case(prefix, name, digest, rows, cache, tmp):
    p = fixture(prefix, name, digest, cache, tmp)
    if rows == 0:
        raw=p.read_bytes()
        mark=raw.index(b'HEADER RECORD*******NAMESTR')
        check(raw[mark+48:mark+58]==b'0000000000' and raw[mark+80:].startswith(b'HEADER RECORD*******OBS'),name)
        job('inspect',p,error='no variables')
        print(name,'zero-column member refused')
        return 0
    if rows is None:
        check(p.read_bytes().count(b'HEADER RECORD*******MEMBER  HEADER RECORD!!!!!!!') > 1, name)
        job('verify',p,error='multiple')
        print(name,'multiple members refused')
        return 0
    info = job('inspect',p)
    origin = info['origin']
    hints = {}
    if info['bounds'].get('declared') is None and info['bounds']['minimum'] != info['bounds']['maximum']:
        job('verify',p,error='ambiguous')
        hints={'rows':rows}
    view = job('view',p,opts=hints)
    if prefix == XPORT:
        # The upstream fixture's separate expected dataset uses a zero-based
        # Byte label reference. ReadStat assumes one-based labels for this file.
        check(origin['ordinal_base']==0,'wrong ordinal base')
        fields=view['schema']['fields']
        check(fields[3]['label']=='Integer' and len(fields[4]['label'])==80,'label association')
        ref=pd.DataFrame([[0,0,0,0,0,'a'],[1,1,1,1,1,'1'],
                          [9227469/8388608,1.1,2,2,2,'☃'],[None]*5+['']],
                         columns=['Float','Double','Long','Int','Byte','Str'])
    else:
        ref,metadata=read(p)
        check([f['label'] for f in view['schema']['fields']]==[s or '' for s in metadata.column_labels],
              name+' labels')
    check(len(ref)==rows,'external row hint')
    compare_values(view,ref)
    if name=='dates_xpt_v8.xpt':
        check(origin['numeric_first_positions'],'grouped offsets not recognized')
        check(view['data'][0]['values'][1]==['Text','1959-12-30 23:59:59'],'wire order')
    if view['schema']['version']=='V8':
        before=p
    else:
        before=tmp/(name+'.v8.xpt')
        job('upgrade',p,opts=hints,out=before)
    old=tmp/(name+'.v5.xpt')
    after=tmp/(name+'.restored.xpt')
    job('migrate',before,opts=hints,out=old)
    job('restore',old,dictionary=str(old)+'.json',out=after)
    check(job('compare',before,after,opts={'inputs':[hints,{}]})['identical'],name+' roundtrip')
    compare_values(job('view',after),ref)
    # Compare wire observations directly, independent of MoonBit ordering logic.
    raw=p.read_bytes()
    n=rows*sum(col['width'] for col in view['schema']['fields'])
    obs=raw.index(b'HEADER RECORD*******OBS')+80
    for dst in [old,after]:
        data=dst.read_bytes()
        off=data.index(b'HEADER RECORD*******OBS')+80
        check(data[off:off+n]==raw[obs:obs+n], name+' raw observations')
    print(name,ref.shape,'checked',ref.size,'cells and',n,'raw bytes')
    return ref.size

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--cache',type=Path,default=ROOT/'work/additional')
    cache=parser.parse_args().cache
    cache.mkdir(parents=True,exist_ok=True)
    (ROOT/'work').mkdir(exist_ok=True)
    with TemporaryDirectory(dir=ROOT/'work') as tmp:
        count=sum(verify_case(*case,cache,Path(tmp)) for case in CASES)
    check(count==685, 'unexpected corpus coverage')
    print('PASS',len(CASES),'upstream cases,',count,'logical cells')
