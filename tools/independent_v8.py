"""Generate a V8 member with Python xport, then read all three files with ReadStat.

Uses xport's public record encoders directly. No TransferWeave writer, patches to
third-party code, hand-built records or byte edits are used to make the source.
"""
import argparse
from datetime import datetime
from hashlib import sha256
import locale
from pathlib import Path
import tempfile

import xport
import xport.v56
import xport.v89 as v8
from oracle import ROOT, check, job, read

TABLE = 'Trial Visit 2'
NAMES = ['a b', 'a_b', 'a-b', 'a  b', '3 %', 'unit, "net"']
SHORT = ['A_B1', 'A_B', 'A_B2', 'A__B', 'V3__', 'UNIT___N']
LABEL = 'Field with an embedded space and a label beyond forty bytes'
ROWS = [tuple(10.0*i + j + 0.25 for j in range(len(NAMES))) for i in range(3)]
DIGEST = '5a454dc9a2d299b1ed34760503e1cc1d344459b759e30069a3f38376b0f7f9aa'


def fixture():
    stamp = datetime(2021, 1, 1)
    columns = [
        v8.Namestr(xport.VariableType.NUMERIC, 8, i + 1, name,
                   LABEL if i == 0 else '', xport.Format(), xport.Informat(), i * 8)
        for i, name in enumerate(NAMES)
    ]
    lib = v8.Library(created=stamp, modified=stamp, sas_os='Python', sas_version='3.6.1')
    header = v8.MemberHeader(TABLE, 'Visit records', '', stamp, stamp, 'Python', '3.6.1', columns)
    payload = xport.v56.Observations(ROWS, header)
    return bytes(lib) + bytes(header) + bytes(payload)


def verify(folder):
    source, old, back = (folder / name for name in ('visit8.xpt', 'visit5.xpt', 'visit-back.xpt'))
    content = fixture()
    check(sha256(content).hexdigest() == DIGEST, 'xport 3.6.1 input changed')
    with source.open('xb') as f:
        f.write(content)
    info = job('inspect', source)
    check(info['schema']['dataset'] == TABLE, 'wrong V8 member')
    check([col['name'] for col in info['schema']['fields']] == NAMES, 'wrong source names')
    check(info['schema']['fields'][0]['label'] == LABEL, 'lost source LABELV8')
    job('migrate', source, out=old)
    proof = job('verify-delivery', old, '--against', source, dictionary=str(old) + '.json')
    check(proof['reference_verified'] and proof['rows'] == len(ROWS), 'independent source verification')
    job('restore', old, '--against', source, dictionary=str(old) + '.json', out=back)
    for path in (source, old, back):
        legacy = path == old
        data, metadata = read(path)
        check(metadata.table_name == ('TRIAL_VI' if legacy else TABLE), (path, 'member'))
        check(metadata.column_names == (SHORT if legacy else NAMES), (path, 'names'))
        check(metadata.column_labels[0] == (LABEL[:40].rstrip() if legacy else LABEL), (path, 'label'))
        check(list(data.itertuples(index=False, name=None)) == ROWS, (path, 'data'))
    check(job('compare', source, back)['identical'], 'schema or raw observations changed')
    print('xport 3.6.1 V8 SHA-256', DIGEST)
    print('ReadStat on original, V5 and restored V8: member, 6 names, LABELV8, 18 cells PASS')


if __name__ == '__main__':
    locale.setlocale(locale.LC_TIME, 'C')
    parser = argparse.ArgumentParser()
    parser.add_argument('--save', type=Path, help='New directory for the four generated files')
    args = parser.parse_args()
    if args.save:
        args.save.mkdir(parents=True, exist_ok=False)
        verify(args.save)
    else:
        (ROOT / 'work').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / 'work') as tmp:
            verify(Path(tmp))
