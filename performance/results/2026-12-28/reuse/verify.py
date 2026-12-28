"""Rebuild A8.4 tables and check raw measurements against the pinned A8.3 controls."""
from pathlib import Path
from statistics import median
from itertools import permutations
from hashlib import sha256
from unittest.mock import patch
import argparse
import contextlib
import io
import re
import shutil
import subprocess as sp
import sys
import tempfile

HERE = Path(__file__).resolve().parent
BASE = HERE.parents[2]
sys.path[:0] = [str(BASE/'universality'), str(BASE/'todo')]
import reuse as e
import reuse_checks as growth
import reuse_edits as cache
import compose_checks as checks
import compose_focus as focus
import compose_records as records
from semantic import digest, paired, measure


def read(name, folder=HERE):
    return e.read(folder/(name+'.json'))


def previous(name):
    return read(name,e.ARCHIVE)


def tables():
    summaries = {'a8.4':e.advance.summarize, 'alt-a8.4':e.advance.summarize,
                 'edits':e.summarize, 'paired':lambda p:e.summarize(p,'composed-first-'),
                 'a8.4-http':e.todo.summarize, 'replay':e.todo.app.summarize,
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
        ref = previous(prefix+e.PRIOR)['build']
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
        assert hashes[e.PRIOR]==hashes[e.STAGE]
    raw = read('paired')
    b = raw['build']
    assert b['compiler']==compiler and b['script']==digest(e.RUNNER)
    assert b['driver']==digest(Path(focus.__file__))
    assert b['checks']==digest(Path(checks.__file__))
    assert b['cases_per_build']==1040 and raw['runner']==edits['runner']
    assert b['answers']!=build['answers']
    assert b['graph']['composed-first-'+e.PRIOR]==b['graph']['composed-first-'+e.STAGE]
    expected = {'composed-first-'+m for m in e.MODES} | {'composed-last-'+m for m in checks.MODES}
    assert set(b['binaries'])==set(b['graph'])==expected
    for key in e.NAMES:
        assert b['fixtures'][key]['sha256']==build['fixtures'][key]['sha256']
        same = b['objects'][e.PRIOR][key] == b['objects'][e.STAGE][key]
        assert same, key
        if key in focus.FOCUS:
            test = read('cases')['cases'][key+'-'+key]
            assert b['fixtures'][key]['sha256']==test['input']
            assert b['fixtures'][key]['expected']*test['timing']['calls']==test['timing']['result']
            for mode in checks.MODES:
                expected = [s.replace('::combined ', '::'+key+' ') for s in test['plans'][mode]
                            if not s.startswith('SEAL ')]
                plans = b['plans'][mode][key]
                assert [s for s in plans if not s.startswith('ARCO A8.4 ')]==expected
                assert any(s.startswith('ARCO A8.4 ') for s in plans)==(mode==e.STAGE)
        else:
            assert b['fixtures'][key]==build['fixtures'][key]
            assert all(value==build['inputs'][key][lang][1] for lang,value in b['sources'][key].items())
    assert len(b['compilation'])==2*len(e.MODES)**2
    for case in focus.FOCUS:
        for mode in e.MODES:
            rows = [r for r in b['compilation'] if r['case']==case and r['mode']==mode]
            assert sorted(s['position'] for s in rows)==list(range(len(e.MODES)))
            assert [s['round'] for s in rows]==list(range(1,len(e.MODES)+1))
            for s in rows:
                check_steps(s)
    print(count,'unmodified CPU samples,',len(edits['samples']),'edited,',len(raw['samples']),'paired,',
          len(b['compilation']),'additional builds')


def check_steps(s):
    assert s['ns']==sum(v['ns'] for v in s['steps'].values())>0
    assert s['rss_bytes']==max(v['rss_bytes'] for v in s['steps'].values())>0
    assert s['size']>0


def sources():
    # Reconstruct the sources even on systems without a populated target directory.
    log = (BASE/'logquery/main.cl').read_text()
    shared = log[log.index('fn locate('):log.index('// A value above')]
    text = (BASE/'universality/kernels.cl').read_text().replace('// LOGQUERY_FUNCTIONS', shared)
    with tempfile.TemporaryDirectory() as tmp, patch.object(e.builds,'OUT',Path(tmp)):
        path = Path(tmp)/'kernels.cl'
        path.write_text(text)
        assert digest(path)==read(e.STAGE)['build']['source']
        for case, values in read('paired')['build']['sources'].items():
            for language, key in values.items():
                assert sha256(focus.kernel(case,language).encode()).hexdigest()==key, (case,language)
        for case, values in read('cases')['cases'].items():
            assert sha256(checks.source(case).encode()).hexdigest()==values['source'], case


def placement():
    ref = read('paired')
    raw = read('layout')
    assert raw['runner']==ref['runner']
    assert all(value==ref['build'][k] for k,value in raw['build'].items())
    assert raw['comparisons']==focus.layout_summary(raw)
    assert raw['cases']['graph']['reps']==ref['cases']['graph']['reps']
    print(len(raw['samples']), 'graph observations in two link orders')


def linked():
    """Compare code in the original Mach-O executables if they are available."""
    for stem, prefix, suffix in ((e.STAGE,'','-app'), ('alt-'+e.STAGE,'alt-','-app'), ('edits','edit-','')):
        hashes = read(stem)['build']['binaries']
        sections = []
        for mode in checks.MODES:
            path = e.OUT/(prefix+mode+suffix)
            assert digest(path)==hashes[path.name]
            lines = sp.check_output(['otool','-t',path]).splitlines()[2:]
            assert len(lines)>100
            if stem=='edits':
                # The linked host code differs. Compare the graph itself,
                # stopping exactly at the start of the next symbol.
                symbols = sp.check_output(['nm','-n',path]).splitlines()
                index = next(i for i,s in enumerate(symbols) if s.endswith(b' _graph'))
                start, stop = [int(s.split()[0],16) for s in symbols[index:index+2]]
                words = [(int(address,16)+4*i, word) for address,*row in map(bytes.split,lines)
                         for i,word in enumerate(row) if start<=int(address,16)+4*i<stop]
                assert words and len(words)*4==stop-start
                sections.append(words)
            else:
                sections.append(lines)
        assert sections[0]==sections[1]
        print(stem, 'linked graph matches' if stem=='edits' else 'linked text matches')
    for key, row in read('growth')['cases'].items():
        sections = []
        for mode in checks.MODES:
            path = e.WORK/('growth-'+key+'-'+mode.replace('.','_')+'.dylib')
            ir = path.with_suffix('.ll')
            assert digest(ir)==row['modes'][mode]['ir']
            shared = mode==e.STAGE and int(key)>3
            assert ir.read_bytes().count(b'call fastcc i64 @clust.a84.sum.')==(int(key) if shared else 0)
            code = sp.check_output(['otool','-tvV',path],text=True)
            calls = re.findall(r'\bbl\s+_clust\.a84\.sum\.[0-9]+',code)
            assert len(calls)==int(shared), (key,mode,calls)
            sections.append(sp.check_output(['otool','-t',path]).splitlines()[2:])
        assert (sections[0]==sections[1])==(int(key)<=3)
    print('Reduction controls match and the outlined programs each have one native call')


def separators():
    ref = read('paired')
    data = read('separators')
    b = data['build']
    assert b['script']==digest(Path(records.__file__))
    assert data['runner']==ref['runner'] and b['compiler']==ref['build']['compiler']
    assert b['binaries']=={k:ref['build']['binaries'][k] for k in ref['cases']['logs']['modes']}
    for name, value in records.datasets().items():
        fixture = 'composition-'+name
        assert data['cases'][name]==dict(ref['cases']['logs'],fixture=fixture)
        assert b['fixtures'][fixture]==records.describe(value)
    for k,value in ref['build']['fixtures']['logs'].items():
        assert b['fixtures']['composition-lines'][k]==value
    assert data['comparisons']==records.summarize(data)
    print(len(data['samples']), 'observations for three delimiter distributions')


def cases():
    data = read('cases')
    assert data['script']==digest(Path(checks.__file__))
    assert set(data['cases'])==set(checks.CASES)
    assert data['portable']['checked']==len(checks.inputs('world-world'))
    assert data['portable']['ir']!=data['cases']['world-world']['ir'][e.STAGE]
    timed = {'words','logs-logs','world-world','logs-world','world-logs'}
    for key,case in data['cases'].items():
        assert case['checked']==len(checks.inputs(key))*len(checks.MODES)
        # Source origins embed the directory. Compare emitted IR at one path
        # and compare the fixture, plans and oracle against the earlier run.
        control = previous('cases')['cases'][key]
        assert case['source']==control['source'] and case['plans'][e.PRIOR]==control['plans'][e.PRIOR]
        assert case['ir'][e.PRIOR]==case['ir'][e.STAGE]
        for mode in checks.MODES:
            plans = case['plans'][mode]
            n = checks.fragment_count(key,mode)
            assert sum(s.startswith('LIRA A8 ') for s in plans)==n
            assert any(s.startswith('SEAL A8.3 ') for s in plans)==(n>1)
            assert any(s.startswith('ARCO A8.3 ') and s.endswith('fragments='+str(n)) for s in plans)==(n>1)
        assert ('timing' in case)==(key in timed)
        if key in timed:
            timing = case['timing']
            rows = timing['samples']
            for mode in checks.MODES:
                group = rows[mode]
                assert [s['round'] for s in group]==list(range(1,25))
                assert sorted(s['position'] for s in group)==[0]*12+[1]*12
                assert timing['ns'][mode]==round(median(s['ns'] for s in group)/timing['calls'],4)
                assert len(case['builds'][mode])==12
                for build in case['builds'][mode]:
                    check_steps(build)
            assert timing['ratio']==list(paired(rows[e.PRIOR],rows[e.STAGE]))
    print(sum(s['checked'] for s in data['cases'].values())+data['portable']['checked'],'differential checks')


def reductions():
    current = read('growth')
    assert current['script']==digest(Path(growth.__file__))
    pilot = read('pilot')
    assert pilot['compiler']!=current['compiler']
    assert pilot['cases']['6']['modes'][e.STAGE]['selected']==4
    for run in (pilot, current):
        assert set(run['cases'])==set(map(str,range(2,7)))
        for key,row in run['cases'].items():
            n = int(key)
            assert row['source']==sha256(growth.program(n).encode()).hexdigest()
            assert set(row['modes'])==set(checks.MODES)
            assert set(row['timing'])=={'33','65538'}
            for mode,group in row['modes'].items():
                assert group['checked']==len(checks.inputs('words'))
                assert len(group['builds'])==12
                assert len({build['size'] for build in group['builds']})==1
                for build in group['builds']:
                    check_steps(build)
                if run is current:
                    assert group['selected']==n
                    if mode==e.STAGE:
                        charge = (n-1)*(64 if n>3 else 704)
                        assert group['plans'][-1]==f'ARCO A8.4 m0::both estimated-extra-bytes={charge} budget=1792 deferred=0'
                        outlined = [p for p in group['plans'] if 'outlined sum kernel=' in p]
                        assert len(outlined)==(n if n>3 else 0) and len(set(outlined))<=1
                        assert (group['ir']==row['modes'][e.PRIOR]['ir'])==(n<=3)
            for size,timing in row['timing'].items():
                assert timing['result']==growth.answer(n,bytes([255])*int(size))*timing['calls']
                rows = timing['samples']
                for mode in checks.MODES:
                    group = rows[mode]
                    assert [s['round'] for s in group]==list(range(1,25))
                    assert sorted(s['position'] for s in group)==[0]*12+[1]*12
                    assert timing['ns'][mode]==round(median(s['ns'] for s in group)/timing['calls'],4)
                assert timing['ratio']==list(paired(rows[e.PRIOR],rows[e.STAGE]))
    print(sum(m['checked'] for c in current['cases'].values() for m in c['modes'].values()),
          'growth checks and both versions of the size policy verified')


def invalidation():
    data = read('cache')
    assert data['script']==digest(Path(cache.__file__))
    assert set(data['checks'])=={'control','type','helper','abi','caller','target','policy','stride'}
    for key,row in data['checks'].items():
        name = 'm0::combined' if key in ('target','helper') else 'm0::both'
        assert row['cold']['events'][name]=='miss'
        assert row['edited']['events'][name]==('hit' if key=='caller' else 'miss')
        assert row['warm']['events'][name]=='hit'
        for field in ('ir','fragments','verified'):
            assert row['warm'][field]==row['edited'][field]==row['independent'][field]
    assert data['checks']['stride']['warm']['fragments']==1
    assert data['checks']['helper']['warm']['fragments']==0
    assert set(data['cases'])==set(e.NAMES)|{'caller','todo'}
    for name,row in data['cases'].items():
        edit = row['edited']
        assert row['original']!=row['source']
        assert row['before']['ir']!=edit['ir']==row['identical']['ir']==row['uncached']['ir']
        assert all(v=='hit' for v in row['identical']['events'].values())
        if name in e.NAMES:
            assert edit['events']=={'m0::'+k:'miss' if k==name else 'hit' for k in e.NAMES}
        if name=='caller':
            assert edit['events']['m0::both']=='hit' and edit['fragments']==6
        if name=='todo':
            assert not edit['events'] and row['bytes']==0
        assert set(row['samples'])==set(cache.LANES)
        assert cache.summarize(row)==row['summary']
    print(len(data['checks']),'invalidation checks,',
          sum(len(r) for c in data['cases'].values() for r in c['samples'].values()),'cache build samples')


def services():
    data = read('a8.4-http')
    ref = previous('a8.3-http')
    assert data['runner']==digest(e.RUNNER) and data['script']==digest(Path(e.todo.network.__file__))
    assert data['sources']==ref['sources'] and data['stage']==e.STAGE
    controls(data, ref)
    for prefix in ('','records-'):
        new, old = data['evidence'][prefix+e.STAGE], ref['evidence'][prefix+e.PRIOR]
        assert sorted(new['tests'])==sorted(old['tests'])
        assert all(new[k]==old[k] for k in ('ir','offers','source','limits','object'))
        assert data['binaries'][prefix+e.STAGE]==data['binaries'][prefix+e.PRIOR]
    print(len(data['samples']), 'network samples,',sum(s['requests'] for s in data['samples']), 'replies')
    replay = read('replay')
    assert replay['script']==digest(Path(e.todo.__file__))
    old = previous('replay')
    for case in ('crud','steady'):
        current, before = replay[case], old[case]
        for k in ('input_sha256','requests','input_bytes'):
            assert current[k]==before[k]
        outputs = dict(before['output_sha256'])
        outputs[e.STAGE] = outputs[e.PRIOR]
        assert current['output_sha256']==outputs
    for mode in e.todo.RUN:
        if mode in e.todo.STAGES:
            assert replay['evidence'][mode]['ir']==old['evidence'][e.PRIOR]['ir']
        else:
            assert replay['binaries'][mode]==old['binaries'][mode]
    costs = read('cost')
    assert costs['script']==digest(Path(e.todo.app.__file__))
    for name, old in previous('cost')['modules'].items():
        new = costs['modules'][name]
        assert new['source']==old['source']
        hashes = dict(old['hashes'])
        hashes[e.STAGE] = hashes[e.PRIOR]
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
    assert result['script']==digest(BASE/'universality/compose_release.py')
    assert result['programs'].keys()==old['programs'].keys()
    for name, modes in result['programs'].items():
        ref = old['programs'][name]
        for k in ('default',e.PRIOR):
            assert modes[k]==ref[k], (name,k)
        for k in ('status','diagnostics'):
            assert modes[e.STAGE][k]==modes[e.PRIOR][k]
    assert result['changed']==[k for k,v in result['programs'].items() if v[e.STAGE]!=v[e.PRIOR]]
    assert result['independent']==old['independent']
    repeat = result['order']
    replay = read('replay')
    assert len(set(repeat['text'].values()))==1
    assert repeat['corpus']==replay['crud']['input_sha256'] and repeat['requests']==replay['crud']['requests']
    expected = list(permutations([e.STAGE,e.PRIOR,'f3']))*20
    assert len(repeat['samples'])==360
    for r, sequence in enumerate(expected, 1):
        samples = [s for s in repeat['samples'] if s['round']==r]
        assert [(s['position'],s['mode']) for s in samples]==list(enumerate(sequence))
    groups = {m:[s for s in repeat['samples'] if s['mode']==m] for m in [e.STAGE,e.PRIOR,'f3']}
    for mode, group in groups.items():
        assert repeat['binaries'][mode]==replay['binaries'][mode]
        assert list(paired(group,groups[e.STAGE]))==repeat['ratios'][mode]
    print(len(result['programs']), 'inventory programs,',len(result['independent']), 'independent applications')
    boot = read('bootstrap')
    assert boot['script']==result['script']
    assert not any(boot['audit']['hooks'].values())
    assert boot['audit']['observed']!=boot['audit']['reviewed']
    assert boot['audit']['decision']=='keep P8+P9'
    assert set(boot['summary'])=={'default',e.PRIOR,e.STAGE} and len(boot['samples'])==9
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
    assert boot['same_ir']==(boot['summary'][e.PRIOR]['ir']==boot['summary'][e.STAGE]['ir'])
    assert len(boot['modules'])==14
    for name, key in [('kernels.cl','primary'), ('equivalent.cl','equivalent'),
                      ('http','http'), ('application','application')]:
        assert boot['modules'][name]==read('cost')['modules'][key]['hashes'][e.STAGE]
    for name in ('world-world','logs-logs','words-three','alternatives','words-partial','world-logs'):
        assert boot['modules'][name+'.cl']==read('cases')['cases'][name]['ir'][e.STAGE]
    assert boot['modules']['records']==read('a8.4-http')['evidence']['records-a8.4']['ir']
    print(boot['files'], 'compiler sources,',boot['fixed_point']['ir_bytes'],'IR bytes,',
          len(boot['modules']), 'additional modules')


def main():
    if not __debug__:
        raise RuntimeError('Assertions required')
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--linked', action='store_true', help='also inspect original Darwin binaries with otool and nm')
    args = parser.parse_args()
    e.setup()
    compiler = read(e.STAGE)['build']['candidate']
    for name in ('a8.4-http','replay','cost','builds','cases','growth','cache','parity','bootstrap'):
        assert read(name)['compiler']==compiler, name
    workloads(compiler)
    placement()
    sources()
    cases()
    reductions()
    invalidation()
    separators()
    services()
    validation()
    tables()
    if args.linked:
        linked()
    print('All A8.4 controls and summaries verified')


if __name__=='__main__':
    main()
