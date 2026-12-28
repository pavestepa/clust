"""Recompute the archived benchmark tables on the original raw timings."""
from pathlib import Path
import argparse
import contextlib
import io
import json
import shutil
import sys
import tempfile
from statistics import median

HERE = Path(__file__).resolve().parent
BASE = HERE.parents[2]
sys.path[:0] = [str(BASE/'universality'), str(BASE/'todo')]
import advance
import review
import review_builds
import review_bench as todo
import review_checks
from semantic import digest, paired


def read(name):
    return json.loads((HERE/(name+'.json')).read_bytes())


def edit_plans(compiler):
    """Explain the exact changes used for the object builds, outside the timer."""
    from semantic import emit
    evidence = read('builds')
    assert digest(compiler) == evidence['compiler']
    plans = {}
    with tempfile.TemporaryDirectory() as work:
        source = Path(work)/'domain.cl'
        for case in review_builds.NAMES:
            versions = []
            for i, contents in enumerate(review_builds.kernel(case, 'cl')):
                source.write_text(contents)
                assert digest(source) == evidence['inputs'][case]['cl'][i]
                ir, report = emit(compiler, 'a7', True, source)
                assert ir == emit(compiler, 'a7', False, source)[0]
                decisions = [s for s in report.splitlines()
                             if s.startswith(('LIRA ', 'SEAL ', 'ARCO ', 'SEM '))]
                versions.append(dict(source=digest(source), ir_bytes=len(ir), plans=decisions))
            plans[case] = versions
    return plans


def check():
    if not __debug__:
        raise RuntimeError('Assertions required')
    build = read('a7')['build']
    compiler = build['candidate']
    if 'a7' not in advance.STAGES:
        advance.STAGES = [*advance.STAGES, 'a7']
    todo.setup_replay()
    tables = {'a7':advance.summarize, 'alt-a7':advance.summarize,
              'a7-http':todo.summarize, 'replay':todo.app.summarize,
              'cost':todo.app.summarize, 'builds':review_builds.summarize}
    with tempfile.TemporaryDirectory() as tmp:
        for name, fn in tables.items():
            dest=Path(tmp)/(name+'.json')
            shutil.copyfile(HERE/dest.name,dest)
            with contextlib.redirect_stdout(io.StringIO()):
                fn(dest)
            assert dest.with_suffix('.csv').read_bytes() == (HERE/(name+'.csv')).read_bytes(), name
    count = 0
    for prefix in ('','alt-'):
        raw = read(prefix+'a7')
        b = raw['build']
        prev = json.loads((review.ARCHIVE/(prefix+'a6.json')).read_bytes())['build']
        assert b['candidate']==compiler and b['runner']==digest(Path(review.__file__))
        assert b['script']==digest(Path(advance.__file__))
        assert b['stage']=='a7' and b['same_object'] and b['object']!=b['a6_object']
        assert b['cases_per_build']==1040 and b['fixtures']==prev['fixtures']
        assert b['candidate_ir']==prev['f3_ir'] and b['source']==prev['source']
        assert all(b['binaries'][k]==v for k,v in prev['binaries'].items())
        count+=len(raw['samples'])
    http=read('a7-http')
    ref=json.loads((review.ARCHIVE/'a6-http.json').read_bytes())
    assert http['runner']==digest(Path(todo.__file__))
    assert all(http['binaries'][k]==v for k,v in ref['binaries'].items())
    for prefix in ('','records-'):
        new, old = http['evidence'][prefix+'a7'],ref['evidence'][prefix+'a6']
        assert new['same_ir']
        assert sorted(new['tests'])==sorted(old['tests'])
        assert all(new[k]==old[k] for k in ('ir','offers','source','limits','object'))
        assert http['binaries'][prefix+'a7'] == http['binaries'][prefix+'a6']
    assert http['script'] == digest(Path(todo.network.__file__))
    assert http['sources'] == ref['sources']
    print(count, 'CPU samples',len(http['samples']),'network samples',
          sum(r['requests'] for r in http['samples']),'replies')
    for name in ('a7-http','cost','replay','builds','variants','validation','bootstrap'):
        assert read(name)['compiler']==compiler, name
    replay=read('replay')
    assert replay['script']==digest(Path(todo.__file__))
    prior=json.loads((review.ARCHIVE/'replay.json').read_bytes())
    for name in ('crud', 'steady'):
        current, previous = replay[name], prior[name]
        for key in ('input_sha256','requests','input_bytes'):
            assert current[key]==previous[key]
        for mode, value in previous['output_sha256'].items():
            assert current['output_sha256'][mode]==value
        assert current['output_sha256']['a7']==previous['output_sha256']['a6']
    for mode in todo.RUN:
        if mode in todo.STAGES:
            assert replay['evidence'][mode]['ir']==prior['evidence']['a6']['ir']
        else:
            assert replay['binaries'][mode]==prior['binaries'][mode]
    assert read('builds')['script']==digest(Path(review_builds.__file__))
    builds=read('builds')
    edits=read('edits')
    assert set(edits)==set(review_builds.NAMES)
    for name,versions in edits.items():
        assert [row['source'] for row in versions]==builds['inputs'][name]['cl']
    for case, label in [('world','ARCO weighted schedule=udot256'),('logs','SEM S2 ')]:
        assert [any(s.startswith(label) for s in v['plans']) for v in edits[case]]==[True,False]
    costs = read('cost')
    assert costs['script']==digest(Path(todo.app.__file__))
    earlier = json.loads((review.ARCHIVE/'cost.json').read_bytes())
    assert costs['modules'].keys()==earlier['modules'].keys()
    for name, old in earlier['modules'].items():
        current = costs['modules'][name]
        assert current['source']==old['source']
        assert all(current['hashes'][k]==v for k,v in old['hashes'].items())
        assert current['hashes']['a7']==current['hashes']['a5']
    for name in ('variants','validation','bootstrap'):
        assert read(name)['script']==digest(Path(review_checks.__file__)), name
    validation=read('validation')
    eligibility=validation['eligibility']
    assert {k:v['additional'] for k,v in eligibility['details'].items()}=={
        'relations':3, 'effects':3, 'observations':0, 'planning':0}
    assert sorted(map(int,eligibility['short']))==[1,15,16,17,31,32,33]
    for n, items in eligibility['short'].items():
        assert len({item['object_bytes'] for item in items.values()})==1
        assert items['a7']==items['a6' if int(n)<16 else 'a5']
    inventory = validation['inventory']
    assert len(inventory['programs']) == inventory['reference']+inventory['additional']
    assert inventory['reference']==68 and inventory['additional']>0
    assert sum(r['modes']['default']['status'] != 0 for r in inventory['programs'].values())==inventory['rejected']
    assert inventory['changed']==[name for name,r in inventory['programs'].items()
                                  if r['modes']['a7'] != r['modes']['f3']]
    for name, module in [('primary','kernels'), ('equivalent','alt-kernels'),
                         ('http','http'), ('application','application')]:
        assert costs['modules'][name]['hashes']['a7']==validation['modules'][module]
    for row in inventory['programs'].values():
        assert list(row['modes']) == review_checks.SETTINGS
        ref = row['modes']['default']
        assert all(m['status']==ref['status'] and m['diagnostics']==ref['diagnostics']
                   for m in row['modes'].values())
    assert validation['oracles']==digest(Path(review_checks.oracles.__file__))
    assert set(validation['independent'])==set(review_checks.oracles.CASES)
    for row in validation['independent'].values():
        for name in ('default','f3','a6','a7'):
            samples = [s for s in row['samples'] if s['mode']==name]
            assert [s['round'] for s in samples]==list(range(1,9))
            assert sorted(s['position'] for s in samples)==[0,0,1,1,2,2,3,3]
            assert all(s['ms']>0 and s['peak_rss_bytes']>0 for s in samples)
        assert len(row['samples'])==32 and len(row['answers'])==4
    repeat=validation['order']
    assert len(set(repeat['text'].values()))==1
    assert repeat['corpus']==replay['crud']['input_sha256']
    assert repeat['requests']==replay['crud']['requests']
    assert len(repeat['samples'])==360
    samples={m:[s for s in repeat['samples'] if s['mode']==m] for m in ['a7','a6','f3']}
    for mode, group in samples.items():
        assert repeat['binaries'][mode]==replay['binaries'][mode]
        assert [s['round'] for s in group]==list(range(1,121))
        assert sorted(s['position'] for s in group)==sorted(list(range(3))*40)
        assert list(paired(group,samples['a7']))==repeat['ratios'][mode]
    groups=read('variants')['groups']
    assert set(groups)=={'graph','relations','effects'}
    for name,group in groups.items():
        assert len(group['results'])==(5 if name=='graph' else 3)
        assert group['modules']['a7']==validation['modules']['kernels' if name=='graph' else name]
        keys=group['modes']
        assert group['modules'][keys[0]] != group['modules'][keys[1]] == group['modules']['a7']
        for values in group['results'].values():
            samples=values['samples']
            assert set(samples)==set(keys)
            for mode, rows in samples.items():
                assert [s['round'] for s in rows]==list(range(1,25))
                assert sorted(s['position'] for s in rows)==sorted(list(range(3))*8)
                assert values['ns'][mode]==round(median(s['ns'] for s in rows)/values['calls'],4)
            assert values['ratio']==list(paired(samples[keys[0]], samples[keys[-1]]))
            assert values['unchanged_control']==list(paired(samples[keys[1]],samples[keys[-1]]))
    boot=read('bootstrap')
    assert boot['modules']==validation['modules']
    assert not any(boot['audit']['hooks'].values())
    assert boot['audit']['occurrences']==dict(rounded_p8=1,p10=1,p11=0)
    assert '3940' not in boot['audit']['signatures']
    assert 'i64 @clust.f1088(' in boot['audit']['signatures']['1088']
    assert boot['audit']['mask_constants']==0 and boot['audit']['decision']=='keep P8+P9'
    assert set(boot['summary'])=={'default','a6','a7'}
    assert len(boot['samples'])==9
    assert boot['audit']['observed']!=boot['audit']['reviewed']
    assert boot['fixed_point']['ir']==boot['summary']['a7']['ir']
    for mode, summary in boot['summary'].items():
        group=[s for s in boot['samples'] if s['mode']==mode]
        assert sorted(s['position'] for s in group)==[0,1,2]
        assert summary['seconds']==round(median(s['ns'] for s in group)/1e9,4)
        assert summary['peak_mib']==round(median(s['rss_bytes'] for s in group)/2**20,3)
        assert all(s['ir']==summary['ir'] for s in group)
    print('All tables and release controls verified')


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--compiler', type=Path, help='Also reproduce plans for the build edits')
    args = parser.parse_args()
    check()
    if args.compiler:
        assert edit_plans(args.compiler.resolve()) == read('edits')
        print('Build edits and explanations reproduced')
