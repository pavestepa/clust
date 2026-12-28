"""Rebuild A8.2 tables and check raw measurements against the pinned A8.1 controls."""
from pathlib import Path
from statistics import median
from itertools import permutations
import contextlib
import io
import shutil
import sys
import tempfile

HERE = Path(__file__).resolve().parent
BASE = HERE.parents[2]
sys.path[:0] = [str(BASE/'universality'), str(BASE/'todo')]
import entries as e
import entry_layout as layout
from semantic import digest, paired, measure


def read(name, folder=HERE):
    return e.read(folder/(name+'.json'))


def previous(name):
    return read(name,e.ARCHIVE)


def tables():
    summaries = {'a8.2':e.advance.summarize, 'alt-a8.2':e.advance.summarize,
                 'edits':e.summarize_edits, 'guard':lambda p:e.summarize_edits(p,'guard-'),
                 'a8.2-http':e.todo.summarize, 'replay':e.todo.app.summarize,
                 'cost':e.todo.app.summarize, 'builds':e.builds.summarize}
    with tempfile.TemporaryDirectory() as tmp:
        for name, summarize in summaries.items():
            dest = Path(tmp)/(name+'.json')
            shutil.copyfile(HERE/dest.name, dest)
            with contextlib.redirect_stdout(io.StringIO()):
                summarize(dest)
            assert dest.with_suffix('.csv').read_bytes()==(HERE/(name+'.csv')).read_bytes(), name
            print(name, 'reproduced', flush=True)


def controls(data, ref):
    for name,value in ref['binaries'].items():
        assert data['binaries'][name]==value, name


def workloads(compiler):
    count = 0
    for prefix in ('','alt-'):
        raw = read(prefix+e.STAGE)
        b = raw['build']
        ref = previous(prefix+'a8')['build']
        assert raw['runner']==digest(Path(measure.__file__))
        assert b['candidate']==compiler and b['runner']==digest(e.RUNNER)
        assert b['stage']==e.STAGE and b['prefix']==prefix and b['cases_per_build']==1040
        assert b['script']==digest(Path(e.advance.__file__))
        for key in ('source','fixtures','candidate_ir','object','object_bytes'):
            assert b[key]==ref[key], (prefix,key)
        controls(b,ref)
        count += len(raw['samples'])
    edits = read('edits')
    build = edits['build']
    ref = previous('edits')['build']
    assert build['compiler']==compiler and build['runner']==digest(e.RUNNER)
    assert edits['runner']==digest(Path(measure.__file__))
    controls(build,ref)
    for k in ('fixtures','answers','inputs','cases_per_build'):
        assert build[k]==ref[k]
    assert build['inputs']==read('builds')['inputs']
    for case in e.NAMES:
        hashes = build['same_path'][case]
        assert hashes['a8']==hashes[e.STAGE]
    guard = read('guard')
    b = guard['build']
    assert b['compiler']==compiler and b['script']==digest(BASE/'universality/entry_focus.py')
    assert b['cases_per_build']==1040 and guard['runner']==edits['runner']
    assert b['graph']['a8']==b['graph'][e.STAGE]
    assert set(b['binaries'])=={'guard-'+m for m in e.MODES}
    for key in e.NAMES:
        assert b['fixtures'][key]['sha256']==build['fixtures'][key]['sha256']
        if key in ('world','logs'):
            test = read('cases')['cases'][key+'-guard']
            assert b['sources'][key]['cl']==test['source']
            assert b['fixtures'][key]['sha256']==test['input']
            assert b['fixtures'][key]['expected']*test['timing']['calls']==test['timing']['result']
            assert not b['plans']['a8'][key] and b['plans'][e.STAGE][key]==test['plans'][e.STAGE]
        else:
            assert b['fixtures'][key]==build['fixtures'][key]
            assert all(value==build['inputs'][key][lang][1] for lang,value in b['sources'][key].items())
    assert len(b['compilation'])==2*len(e.MODES)**2
    for case in ('world','logs'):
        for mode in e.MODES:
            rows = [r for r in b['compilation'] if r['case']==case and r['mode']==mode]
            assert sorted(s['position'] for s in rows)==list(range(len(e.MODES)))
            assert [s['round'] for s in rows]==list(range(1,len(e.MODES)+1))
            for s in rows:
                assert s['ns']==sum(v['ns'] for v in s['steps'].values())>0
                assert s['rss_bytes']==max(v['rss_bytes'] for v in s['steps'].values())>0
    print(count,'unmodified CPU samples,',len(edits['samples']),'edited,',len(guard['samples']),'guarded,',
          len(b['compilation']),'additional builds')


def placement():
    guard = read('guard')
    raw = read('layout')
    b = raw['build']
    assert b['script'] == digest(Path(layout.__file__))
    assert raw['runner'] == guard['runner']
    for key in ('compiler', 'answers', 'fixtures'):
        assert b[key] == guard['build'][key]
    assert b['sources'] == {k: v['cl'] for k, v in guard['build']['sources'].items()}
    assert b['order'] == layout.ORDERS
    assert set(b['objects']) == set(layout.MODES)
    for case in e.NAMES:
        identical = b['objects']['a8'][case] == b['objects'][e.STAGE][case]
        assert identical == (case not in ('logs', 'world')), case
    names = {'layout-'+order+'-'+mode for order in layout.ORDERS for mode in layout.MODES}
    assert names == set(b['address']) == set(b['binaries']) == set(raw['cases']['graph']['modes'])
    assert b['address']['layout-first-a8'] == b['address']['layout-first-a8.2']
    for mode in layout.MODES:
        assert b['address']['layout-first-'+mode] != b['address']['layout-last-'+mode]
    assert raw['cases']['graph']['reps'] == guard['cases']['graph']['reps']
    assert raw['comparisons'] == layout.summarize(raw)
    print(len(raw['samples']), 'graph observations in two link orders')


def cases():
    data = read('cases')
    assert data['script']==digest(BASE/'universality/entry_checks.py')
    assert data['checks']==digest(BASE/'universality/fragment_checks.py')==previous('continuations')['script']
    assert data['inputs']==134 and len(data['cases'])==12
    for case in ('world','logs'):
        assert data['faults'][case]=={'a8':[0,91],'a8.2':[0,91]}
    for key,case in data['cases'].items():
        assert case['checked']==(34 if key.startswith('words-') else 268)
        assert case['ir']['a8']!=case['ir'][e.STAGE]
        assert case['plans']['a8']==[]
        for marker in ('LIRA A8.2 ', 'SEAL A8.2 ', 'ARCO A8.2 '):
            assert any(line.startswith(marker) for line in case['plans'][e.STAGE])
        if key.endswith('-guard'):
            timing = case['timing']
            rows = timing['samples']
            for mode in ('a8',e.STAGE):
                group = rows[mode]
                assert [s['round'] for s in group]==list(range(1,25))
                assert sorted(s['position'] for s in group)==[0]*12+[1]*12
                assert timing['ns'][mode]==round(median(s['ns'] for s in group)/timing['calls'],4)
            assert timing['ratio']==list(paired(rows['a8'],rows[e.STAGE]))
    print(sum(s['checked'] for s in data['cases'].values()),'differential checks')


def services():
    data = read('a8.2-http')
    ref = previous('a8-http')
    assert data['runner']==digest(e.RUNNER) and data['script']==digest(Path(e.todo.network.__file__))
    assert data['sources']==ref['sources'] and data['stage']==e.STAGE
    controls(data, ref)
    for prefix in ('','records-'):
        new, old = data['evidence'][prefix+e.STAGE], ref['evidence'][prefix+'a8']
        assert sorted(new['tests'])==sorted(old['tests'])
        assert all(new[k]==old[k] for k in ('ir','offers','source','limits','object'))
        assert data['binaries'][prefix+e.STAGE]==data['binaries'][prefix+'a8']
    print(len(data['samples']), 'network samples,',sum(s['requests'] for s in data['samples']), 'replies')
    replay = read('replay')
    assert replay['script']==digest(Path(e.todo.__file__))
    old = previous('replay')
    for case in ('crud','steady'):
        current, before = replay[case], old[case]
        for k in ('input_sha256','requests','input_bytes'):
            assert current[k]==before[k]
        outputs = dict(before['output_sha256'])
        outputs[e.STAGE] = outputs['a8']
        assert current['output_sha256']==outputs
    for mode in e.todo.RUN:
        if mode in e.todo.STAGES:
            assert replay['evidence'][mode]['ir']==old['evidence']['a8']['ir']
        else:
            assert replay['binaries'][mode]==old['binaries'][mode]
    costs = read('cost')
    assert costs['script']==digest(Path(e.todo.app.__file__))
    for name, old in previous('cost')['modules'].items():
        new = costs['modules'][name]
        assert new['source']==old['source']
        hashes = dict(old['hashes'])
        hashes[e.STAGE] = hashes['a8']
        assert new['hashes']==hashes
    builds = read('builds')
    assert builds['script']==digest(Path(e.builds.__file__))
    for k in ('crates','transport','inputs'):
        assert builds[k]==previous('builds')[k]
    print(len(builds['samples']), 'native builds,',sum(len(m['samples']) for m in costs['modules'].values()),
          'checked emissions,',sum(len(rows) for name in ('crud','steady') for rows in replay[name]['samples'].values()),
          'standalone runs')


def validation():
    result = read('parity')
    old = previous('parity')
    assert result['script']==digest(BASE/'universality/entry_release.py')
    assert result['programs'].keys()==old['programs'].keys()
    for name, modes in result['programs'].items():
        ref = old['programs'][name]
        for k in ('default','a8'):
            assert modes[k]==ref[k], (name,k)
        for k in ('status','diagnostics'):
            assert modes[e.STAGE][k]==modes['a8'][k]
    assert result['changed']==[k for k,v in result['programs'].items() if v[e.STAGE]!=v['a8']]
    assert result['independent']==old['independent']
    repeat = result['order']
    replay = read('replay')
    assert len(set(repeat['text'].values()))==1
    assert repeat['corpus']==replay['crud']['input_sha256'] and repeat['requests']==replay['crud']['requests']
    expected = list(permutations([e.STAGE,'a8','f3']))*20
    assert len(repeat['samples'])==360
    for r, sequence in enumerate(expected, 1):
        samples = [s for s in repeat['samples'] if s['round']==r]
        assert [(s['position'],s['mode']) for s in samples]==list(enumerate(sequence))
    groups = {m:[s for s in repeat['samples'] if s['mode']==m] for m in [e.STAGE,'a8','f3']}
    for mode, group in groups.items():
        assert repeat['binaries'][mode]==replay['binaries'][mode]
        assert list(paired(group,groups[e.STAGE]))==repeat['ratios'][mode]
    print(len(result['programs']), 'inventory programs,',len(result['independent']), 'independent applications')
    boot = read('bootstrap')
    assert boot['script']==result['script']
    assert not any(boot['audit']['hooks'].values())
    assert boot['audit']['observed']!=boot['audit']['reviewed']
    assert boot['audit']['decision']=='keep P8+P9'
    assert set(boot['summary'])=={'default','a8',e.STAGE} and len(boot['samples'])==9
    for mode, summary in boot['summary'].items():
        group = [s for s in boot['samples'] if s['mode']==mode]
        assert [s['round'] for s in group]==[1,2,3]
        assert sorted(s['position'] for s in group)==[0,1,2]
        assert summary['seconds']==round(median(s['ns'] for s in group)/1e9,4)
        assert summary['peak_mib']==round(median(s['rss_bytes'] for s in group)/2**20,3)
        assert all(s['ir']==summary['ir'] for s in group)
        if mode==e.STAGE:
            assert all(s['ir_bytes']==boot['fixed_point']['ir_bytes'] for s in group)
    assert boot['fixed_point']['ir']==boot['summary'][e.STAGE]['ir']
    assert len(boot['modules'])==11
    for name, key in [('kernels.cl','primary'), ('equivalent.cl','equivalent'),
                      ('http','http'), ('application','application')]:
        assert boot['modules'][name]==read('cost')['modules'][key]['hashes'][e.STAGE]
    for name in ('world-guard','logs-conditional','words-join'):
        assert boot['modules'][name+'.cl']==read('cases')['cases'][name]['ir'][e.STAGE]
    assert boot['modules']['records']==read('a8.2-http')['evidence']['records-a8.2']['ir']
    print(boot['files'], 'compiler sources,',boot['fixed_point']['ir_bytes'],'IR bytes,',
          len(boot['modules']), 'additional modules')


def main():
    if not __debug__:
        raise RuntimeError('Assertions required')
    e.setup()
    compiler = read(e.STAGE)['build']['candidate']
    for name in ('a8.2-http','replay','cost','builds','cases','parity','bootstrap'):
        assert read(name)['compiler']==compiler, name
    workloads(compiler)
    placement()
    cases()
    services()
    validation()
    tables()
    print('All A8.2 controls and summaries verified')


if __name__=='__main__':
    main()
