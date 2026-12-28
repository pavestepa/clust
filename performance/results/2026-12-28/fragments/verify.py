"""Recompute all A8.1 tables and check the measured controls without a compiler."""
import contextlib
import io
from pathlib import Path
from itertools import permutations
import shutil
from statistics import median
import sys
import tempfile

HERE = Path(__file__).resolve().parent
BASE = HERE.parents[2]
sys.path[:0] = [str(BASE/'universality'), str(BASE/'todo')]
import fragments as f
import fragment_layout
from semantic import digest


def read(name, folder=HERE):
    return f.read(folder/(name+'.json'))


def previous(name):
    return read(name, f.ARCHIVE)


def binary_controls(current, prior):
    for name, value in prior['binaries'].items():
        assert current['binaries'][name]==value, name


def tables():
    summaries = {'a8':f.advance.summarize, 'alt-a8':f.advance.summarize,
                 'edits':f.summarize_edits, 'a8-http':f.todo.summarize,
                 'replay':f.todo.app.summarize, 'cost':f.todo.app.summarize,
                 'builds':f.builds.summarize}
    with tempfile.TemporaryDirectory() as tmp:
        for name, summarize in summaries.items():
            dest = Path(tmp)/(name+'.json')
            shutil.copyfile(HERE/dest.name, dest)
            with contextlib.redirect_stdout(io.StringIO()):
                summarize(dest)
            assert dest.with_suffix('.csv').read_bytes()==(HERE/(name+'.csv')).read_bytes(), name
            print(name, 'reproduced', flush=True)


def workloads(compiler):
    count = 0
    for prefix in ('','alt-'):
        raw = read(prefix+'a8')
        b = raw['build']
        ref = previous(prefix+'a7')['build']
        assert raw['runner']==digest(Path(f.measure.__file__))
        assert b['candidate']==compiler and b['runner']==digest(f.RUNNER)
        assert b['stage']=='a8' and b['prefix']==prefix and b['cases_per_build']==1040
        assert b['script']==digest(Path(f.advance.__file__))
        for key in ('source','fixtures','candidate_ir','object','object_bytes'):
            assert b[key]==ref[key], (prefix,key)
        binary_controls(b, ref)
        count += len(raw['samples'])
    edits = read('edits')
    build = edits['build']
    assert build['compiler']==compiler and build['runner']==digest(f.RUNNER)
    assert edits['runner']==digest(Path(f.measure.__file__))
    assert build['cases_per_build']==1040
    assert set(build['binaries'])=={'edit-'+m for m in f.EDIT_MODES}
    clean = read('a8')['build']
    assert build['inputs']==read('builds')['inputs']==previous('builds')['inputs']
    for case in f.NAMES:
        orig = clean['fixtures'][case]
        assert build['fixtures'][case]==dict(orig, expected=orig['expected']+1)
        for mode, plans in build['plans'].items():
            for tag in ('LIRA A8 ', 'SEAL A8 ', 'ARCO A8 '):
                assert any(s.startswith(tag) for s in plans[case])==(case in ('world','logs') and mode=='a8')
            if case in ('world','logs'):
                label = 'SEM S1 ' if case=='world' else 'SEM S2 '
                assert any(s.startswith(label) for s in plans[case])==(mode=='a8')
    layout = read('layout')
    assert layout['build']['compiler']==compiler
    assert layout['build']['script']==digest(Path(fragment_layout.__file__))
    assert layout['runner']==edits['runner'] and layout['build']['fixtures']==build['fixtures']
    assert layout['comparisons']==fragment_layout.summarize(layout)
    assert layout['cases']['graph']['reps']==edits['cases']['graph']['reps']
    for mode in ('edit-a7','edit-a8'):
        assert layout['build']['binaries'][mode]==build['binaries'][mode]
    symbols = layout['build']['address']
    assert symbols['edit-a7']!=symbols['edit-a8'] and symbols['first-a7']==symbols['first-a8']
    objects = read('objects')
    assert objects['compiler']==compiler and objects['script']==digest(BASE/'universality/fragment_objects.py')
    for mode in ('a7','a8'):
        for key in ('ir','object'):
            assert objects['modules'][mode][key]==layout['build']['modules'][mode]['graph'][key]
    for key in ('without_path','instructions'):
        assert objects['modules']['a7'][key]==objects['modules']['a8'][key]
    assert objects['same_path_a8']==objects['modules']['a7']
    print(count, 'unmodified CPU samples,',len(edits['samples']),'edited,',len(layout['samples']),'graph repeats')


def services():
    data = read('a8-http')
    ref = previous('a7-http')
    assert data['runner']==digest(f.RUNNER) and data['script']==digest(Path(f.todo.network.__file__))
    assert data['sources']==ref['sources'] and data['stage']=='a8'
    binary_controls(data, ref)
    for prefix in ('','records-'):
        new, old = data['evidence'][prefix+'a8'], ref['evidence'][prefix+'a7']
        assert sorted(new['tests'])==sorted(old['tests'])
        assert all(new[k]==old[k] for k in ('ir','offers','source','limits','object'))
        assert data['binaries'][prefix+'a8']==data['binaries'][prefix+'a7']
    print(len(data['samples']), 'network samples,',sum(s['requests'] for s in data['samples']), 'replies')
    replay = read('replay')
    assert replay['script']==digest(Path(f.todo.__file__))
    old = previous('replay')
    for case in ('crud','steady'):
        current, before = replay[case], old[case]
        for k in ('input_sha256','requests','input_bytes'):
            assert current[k]==before[k]
        assert current['output_sha256']==dict(before['output_sha256'], a8=before['output_sha256']['a7'])
    for mode in f.todo.RUN:
        if mode in f.todo.STAGES:
            assert replay['evidence'][mode]['ir']==old['evidence']['a7']['ir']
        else:
            assert replay['binaries'][mode]==old['binaries'][mode]
    costs = read('cost')
    assert costs['script']==digest(Path(f.todo.app.__file__))
    for name, old in previous('cost')['modules'].items():
        new = costs['modules'][name]
        assert new['source']==old['source']
        assert new['hashes']==dict(old['hashes'], a8=old['hashes']['a7'])
    builds = read('builds')
    assert builds['script']==digest(Path(f.builds.__file__))
    for k in ('crates','transport','inputs'):
        assert builds[k]==previous('builds')[k]
    print(len(builds['samples']), 'native builds,',sum(len(m['samples']) for m in costs['modules'].values()),
          'checked emissions,',sum(len(rows) for name in ('crud','steady') for rows in replay[name]['samples'].values()),
          'standalone runs')


def validation():
    checks = read('continuations')
    assert checks['script']==digest(BASE/'universality/fragment_checks.py')
    assert checks['inputs']==128
    for name in ('logs','world'):
        values = checks['cases']
        assert values[name+'-fault']=={'a7':[0,91],'a8':[0,91]}
        for suffix in ('plus','left','branch'):
            test = values[name+'-'+suffix]
            assert test['checked']==2*checks['inputs'] and test['ir']['a7']!=test['ir']['a8']
        assert values[name+'-plus']['source']==read('edits')['build']['inputs'][name]['cl'][1]
    result = read('parity')
    old = previous('validation')
    assert result['script']==digest(BASE/'universality/fragment_release.py')
    assert result['programs'].keys()==old['inventory']['programs'].keys()
    for name, modes in result['programs'].items():
        ref = old['inventory']['programs'][name]['modes']
        for k in ('default','a7'):
            assert all(v==ref[k][field] for field,v in modes[k].items()), (name,k)
        for k in ('status','diagnostics'):
            assert modes['a8'][k]==modes['a7'][k]
    assert result['changed']==[k for k,v in result['programs'].items() if v['a8']!=v['a7']]
    assert result['independent']=={k:v['answers'] for k,v in old['independent'].items()}
    repeat = result['order']
    replay = read('replay')
    assert len(set(repeat['text'].values()))==1
    assert repeat['corpus']==replay['crud']['input_sha256'] and repeat['requests']==replay['crud']['requests']
    expected = list(permutations(['a8','a7','f3']))*20
    assert len(repeat['samples'])==360
    for r, sequence in enumerate(expected, 1):
        samples = [s for s in repeat['samples'] if s['round']==r]
        assert [(s['position'],s['mode']) for s in samples]==list(enumerate(sequence))
    groups = {m:[s for s in repeat['samples'] if s['mode']==m] for m in ['a8','a7','f3']}
    for mode, group in groups.items():
        assert repeat['binaries'][mode]==replay['binaries'][mode]
        assert list(f.paired(group,groups['a8']))==repeat['ratios'][mode]
    assert result['typed']['source']==digest(BASE/'universality/fragments.cl')
    sizes = [0,1,7,15,16,17,31,32,33,63,64,257,4097,65536,65537,65538,131073]
    for mode in ('a7', 'a8'):
        assert result['typed']['modes'][mode]['answers']=={str(n):7+n*65536 for n in sizes}
    print(len(result['programs']), 'inventory programs,',len(result['independent']), 'independent applications')
    boot = read('bootstrap')
    assert boot['script']==result['script']
    assert not any(boot['audit']['hooks'].values())
    assert boot['audit']['observed']!=boot['audit']['reviewed']
    assert boot['audit']['decision']=='keep P8+P9'
    assert set(boot['summary'])=={'default','a7','a8'} and len(boot['samples'])==9
    for mode, summary in boot['summary'].items():
        group = [s for s in boot['samples'] if s['mode']==mode]
        assert [s['round'] for s in group]==[1,2,3]
        assert sorted(s['position'] for s in group)==[0,1,2]
        assert summary['seconds']==round(median(s['ns'] for s in group)/1e9,4)
        assert summary['peak_mib']==round(median(s['rss_bytes'] for s in group)/2**20,3)
        assert all(s['ir']==summary['ir'] for s in group)
        if mode=='a8':
            assert all(s['ir_bytes']==boot['fixed_point']['ir_bytes'] for s in group)
    assert boot['fixed_point']['ir']==boot['summary']['a8']['ir']
    assert len(boot['modules'])==10
    for name, key in [('kernels.cl','primary'), ('equivalent.cl','equivalent'),
                      ('http','http'), ('application','application')]:
        assert boot['modules'][name]==read('cost')['modules'][key]['hashes']['a8']
    for name in ('world-plus','logs-branch'):
        assert boot['modules'][name+'.cl']==checks['cases'][name]['ir']['a8']
    assert boot['modules']['records']==read('a8-http')['evidence']['records-a8']['ir']
    print(boot['files'], 'compiler sources,',boot['fixed_point']['ir_bytes'],'IR bytes,',
          len(boot['modules']), 'additional modules')


def main():
    if not __debug__:
        raise RuntimeError('Assertions required')
    f.setup()
    compiler = read('a8')['build']['candidate']
    for name in ('a8-http','replay','cost','builds','continuations','parity','bootstrap'):
        assert read(name)['compiler']==compiler, name
    workloads(compiler)
    services()
    validation()
    tables()
    print('All A8.1 controls and summaries verified')


if __name__=='__main__':
    main()
