"""Validate and publish the second PURO pass without disclosing checkout paths."""
import json
from pathlib import Path
from statistics import median, geometric_mean
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from compare import OUT, PERF, digest, interval, CASES
from report import MIB, read, bounds, metric, table, spread
from check import EXTRA


DEST = PERF/'results/2026-12-25/puro-round2'
STEPS = 'r2g2 r2g3 r2g4 r2g6 r2g5 r2g7'.split()
SELF = ['r2self-'+host+suffix for host in ('verified','r2') for suffix in ('','-2','-3')]


def ratio(a, b, field='run', index=0):
    assert len(a[field]) == len(b[field]) and len(a[field]) >= 12
    return bounds(interval([y[index]/x[index] for x, y in zip(a[field], b[field])]))


def live(row, i=2):
    if not row.get('vectors'):
        return '—'
    count, total, peak, end = row['vectors']
    assert end == 0
    return count if i == 0 else f'{[total,peak][i-1]/MIB:.3f}'


def stages(out):
    out.extend(['## Isolated changes', '',
                'Every row compares a stage with its immediate predecessor. Intermediate compiler '
                'hosts were linked at -O0. G2 used a release reference, so its emission ratio is omitted. '
                'Applications were optimized throughout. Vector payload excludes other heap use.', ''])
    rows = []
    for label in STEPS:
        batch = read(label)
        previous = batch['args']['reference']
        for name, result in batch['cases'].items():
            s = result['samples']
            a, b = s[previous], s[label]
            emission = bounds(b['emit_ms_ratio']) if label!='r2g2' and b['emit'] else '—'
            rows.append([label[2:].upper(),name,metric(a),metric(b),bounds(b['run_ms_ratio']),
                         live(a),live(b),emission,'same' if a['ir']==b['ir'] else 'changed'])
    table(out,['Stage','Input','Before ms','After ms','Run ratio [95% CI]','Before MiB','After MiB',
               'Emit ratio [95% CI]','IR'],rows)
    out.extend(['### G8 runtime only', '',
                'Both binaries use the first release compiler. Each run performs a million '
                'updates. Configured worker count does not imply concurrent writers.', ''])
    rows = []
    for key, s in read('r2g8').items():
        assert len(s['after']['run'])==len(s['before']['run'])==24
        case, workers = key.split('-')
        rows.append([case,workers,metric(s['before']),metric(s['after']),bounds(s['after']['run_ms_ratio'])])
    table(out,['Input','Workers','Before ms','After ms','Run ratio [95% CI]'],rows)


def programs(out):
    out.extend(['## Matched release hosts', '',
                'Times in milliseconds. First and second refer to the end of each pass. '
                'Off disables PURO. Rust is available for the application controls. '
                'Ratios compare second to first with PURO enabled. The last column gives '
                'an independent 24-pair follow-up where available.', ''])
    repeat = {**read('r2confirm')['cases'], **read('r2controls')['cases']}
    original = read('r2original')['cases']
    assert set(original)==set(EXTRA) and set(CASES)<=set(repeat)
    rows, compiler, memory, controls = [], [], [], []
    for label, inputs in [('r2apps',CASES), ('r2cases', EXTRA)]:
        batch = read(label)
        assert set(batch['cases'])==set(inputs)
        for case, info in batch['cases'].items():
            s = info['samples']
            a, b = s['verified'], s['r2']
            assert len(a['run'])==len(b['run'])==len(b['emit'])==12
            assert s['verified:off']['ir']==s['r2:off']['ir']
            check = '—'
            for series in (repeat,original):
                if case in series:
                    assert all(series[case][k]==info[k] for k in ('source','input','output','checks'))
                    assert series[case]['samples']['r2']['ir']==b['ir']
            if case in repeat:
                r = repeat[case]['samples']['r2']
                assert len(r['run'])==24
                check = bounds(r['run_ms_ratio'])
            rows.append([case,*(metric(s.get(k)) for k in ('verified:off','verified','r2:off','r2','rust')),
                         f'{spread(b):.3f}',bounds(b['run_ms_ratio']),check])
            compiler.append([case,metric(a,'emit_ms'),metric(b,'emit_ms'),bounds(b['emit_ms_ratio']),
                             metric(a,'emit_rss',MIB),metric(b,'emit_rss',MIB),a['size'],b['size'],
                             'same' if a['ir']==b['ir'] else 'changed'])
            memory.append([case,metric(a,'run_rss',MIB),metric(b,'run_rss',MIB),bounds(b['run_rss_ratio']),
                           live(a,0),live(b,0),live(a,1),live(b,1),live(a),live(b)])
            control = original[case]['samples'] if case in original else s
            controls.append([case,metric(control.get('g0:off')),metric(control['g0']),metric(control['r2']),
                             ratio(control['g0'],control['r2']),ratio(s['r2:off'],b),
                             ratio(s['rust'],b) if 'rust' in s else '—'])
    table(out,['Input','First off','First','Second off','Second','Rust','Second MAD',
               'Run ratio [95% CI]','Follow-up ratio [95% CI]'],rows)
    out.extend(['### External controls','',
                'G0 is revision `151c450`. Application G0 times come from the main release matrix. '
                'The targeted G0 comparison uses an additional run-only series. COLI and Rust ratios '
                'use the main series. Each ratio divides second-pass time by the indicated control.', ''])
    table(out,['Input','G0 off ms','G0 ms','Second ms','vs G0 [95% CI]','vs COLI [95% CI]',
               'vs Rust [95% CI]'],controls)
    apps = [c['samples'] for c in read('r2apps')['cases'].values()]
    out.extend(['Geometric means give each of the twelve controls equal weight. '
                'The ratios use absolute medians. Targeted cases are excluded.', ''])
    table(out,['Reference','Second / reference','Faster by median'],
          [[label, f"{geometric_mean(s['r2']['run_ms']/s[k]['run_ms'] for s in apps):.4f}",
            sum(s['r2']['run_ms']<s[k]['run_ms'] for s in apps)]
           for k,label in [('g0','G0'),('verified','First'),('r2:off','COLI'),('rust','Rust')]])
    out.extend(['### Program memory','',
                'RSS is peak process memory. Vector allocation counts, requested bytes and peak '
                'live payload come from separate instrumented executions. Every traced balance ends at zero.', ''])
    table(out,['Input','First RSS MiB','Second RSS MiB','RSS ratio [95% CI]','First calls',
               'Second calls','First requested MiB','Second requested MiB','First live MiB','Second live MiB'],memory)
    out.extend(['### Emission and executable size',''])
    table(out,['Input','First ms','Second ms','Emit ratio [95% CI]','First RSS MiB',
               'Second RSS MiB','First bytes','Second bytes','IR'],compiler)
    out.extend(['### Planning cost follow-up','',
                'Twenty-four pairs for the two emission regressions in the first pass.', ''])
    rows = []
    for name, info in read('r2cost')['cases'].items():
        s = info['samples']
        a, b, c = s['g0'], s['verified'], s['r2']
        assert len(c['emit'])==24
        rows.append([name,metric(a,'emit_ms'),metric(b,'emit_ms'),metric(c,'emit_ms'),
                     ratio(a,c,'emit'),ratio(b,c,'emit')])
    table(out,['Input','G0 ms','First ms','Second ms','vs G0 [95% CI]','vs first [95% CI]'],rows)
    out.extend(['### Targeted emission follow-up','',
                'Twenty-four additional pairs on the four inputs whose initial median paired '
                'emission time exceeded the first release by more than 2%.', ''])
    rows = []
    initial = read('r2cases')['cases']
    guards = read('r2guards')['cases']
    assert set(guards)=={'dispatch','editrow','branchrow','pair64'}
    for name, info in guards.items():
        s = info['samples']
        a, b = s['verified'], s['r2']
        assert len(b['emit'])==24 and b['ir']==initial[name]['samples']['r2']['ir']
        rows.append([name,metric(a,'emit_ms'),metric(b,'emit_ms'),ratio(a,b,'emit'),ratio(a,b)])
    table(out,['Input','First ms','Second ms','Emit ratio [95% CI]','Run ratio [95% CI]'],rows)


def builds(out):
    data = read('r2builds')
    assert set(data)==set(CASES)|set(EXTRA)
    gates = [g for r in data.values() for g in r['gates'].values()]
    passed = sum(g['passed'] for g in gates)
    assert len(gates)==86
    out.extend(['## Linked builds', '',
                f'{passed} of {len(gates)} comparisons met the 1.50 median time limit. '
                'Each of twelve rounds uses a fresh executable, then rebuilds over it after one edit. '
                'Dependencies are warm. Ratios divide second-pass PURO by COLI alone or Rust. '
                'Times in milliseconds. Peak RSS and individual samples are in the raw data.', ''])
    rows = []
    for case, r in data.items():
        row = [case]
        for phase in ('build','edit'):
            assert all(len(s[phase])==12 for s in r['samples'].values())
            row.extend(metric(r['samples'].get(k),phase+'_ms') for k in ('r2:off','r2','rust'))
            row.extend(metric(r['gates'].get(phase+'-'+k),'ratio') for k in ('r2:off','rust'))
        rows.append(row)
    table(out,['Input','Off','PURO','Rust','P/C','P/R','Edit off','PURO','Rust','P/C','P/R'],rows)


def service(out, name, title):
    result = read(name)
    out.extend(['### '+title, '',
                'Paired throughput ratios divide first by second, so lower is better for both '
                'ratios. Rates are requests per second. Tail latencies are in microseconds.', ''])
    rows, detail = [], []
    modes = ['before-native-coli','before-native-puro','native-coli','native-puro','hyper','arm64']
    assert len(result['samples'])==720 and result['requests_per_round']==7168
    for count in (1,16,64,256,1024):
        def series(mode, field):
            data = [v for v in result['samples'] if v['connections']==count and v['mode']==mode]
            assert [v['round'] for v in data]==list(range(1,25))
            return [v[field] for v in data]
        def values(field):
            return [series(k,field) for k in ('before-native-puro','native-puro')]
        a, b = values('rps')
        x, y = values('p99_us')
        rows.append([count,round(median(a)),round(median(b)),bounds(interval([i/j for i,j in zip(a,b)])),
                     round(median(x),1),round(median(y),1),bounds(interval([j/i for i,j in zip(x,y)]))])
        for mode in modes:
            detail.append([count,mode,round(median(series(mode,'rps'))),
                           *[round(median(series(mode,k)),2) for k in ('p50_us','p95_us','p99_us')],
                           round(median(series(mode,'peak_rss_bytes'))/MIB,2)])
    table(out,['Connections','First','Second','Inverse rate [95% CI]','First p99','Second p99',
               'p99 ratio [95% CI]'],rows)
    table(out,['Connections','Server','Requests/s','p50 µs','p95 µs','p99 µs','Server RSS MiB'],detail)


def host(out):
    observations = [read(label) for label in SELF]
    hashes = {v['sha256'] for v in observations}
    for path in ('driver.ll','stage2.ll','r2.ll','verified.ll'):
        hashes.add(digest((OUT/'round2'/path).read_bytes()))
    assert len(hashes)==1
    audit = read('r2audit')
    assert len(audit)==432
    out.extend(['## Compiler controls','',
                'The first release compiler, the second unpinned compiler, its self-built successor '
                'and the reviewed second release compiler produced identical LLVM for one staged package. '
                f'SHA-256 `{hashes.pop()}`. Times include file output. The three observations per release '
                'host are descriptive only.', ''])
    table(out,['Host','Trial','Wall ms','User s','Peak RSS MiB'],
          [[v['stage'],i%3+1,metric(v,'wall_ms'),metric(v,'user_s'),metric(v,'peak_rss_bytes',MIB)]
           for i,v in enumerate(observations)])
    rows = []
    for checks in ('on','off'):
        for mode in ('off','optimize'):
            entries = [v for v in audit if v['mode']==mode and v['check']==checks]
            assert len(entries)==108
            rows.append([checks,mode,len(entries),sum(v['status']!=0 for v in entries),
                         sum(v['ir']!=v['before'] for v in entries)])
    table(out,['Overflow checks','Planner','Inputs','Unchanged rejections','Changed IR'],rows)
    parity = read('r2parity')
    assert parity['checked']==len(audit) and len(parity['records'])==14
    handlers = read('r2handlers')
    assert len(handlers)==4 and all(len(set(r['hashes'].values()))==1 for r in handlers.values())
    out.extend(['After synchronizing Rust frame sizing, the rebuilt CLI reproduced every native '
                'audit result above. Both backends agreed on LLVM and execution for five frame probes '
                'and two published examples in both overflow modes.', ''])


def main():
    if not __debug__:
        raise RuntimeError('Enable assertions when checking the evidence')
    out = ['# PURO second pass measurements','',
           'A ratio below one favors the new stage. Each interval describes the median of '
           'paired ratios with 5,000 bootstrap resamples. Other columns show absolute medians. '
           'A dash means no sample. Timing on a shared machine is exploratory.', '']
    programs(out)
    builds(out)
    out.extend(['## In-memory Todo','',
                'The two native server builds run with their own runtime. The same client checks '
                '7,168 responses per round. Each cell has one warmup and 24 measured rounds. '
                'The ARM64 implementation uses a handwritten codec with the Hyper transport.', ''])
    service(out,'r2-todo','Seven-operation CRUD')
    service(out,'r2reads-todo','GET on a seeded row')
    stages(out)
    host(out)
    raw = DEST/'raw'
    raw.mkdir(parents=True, exist_ok=True)
    names = STEPS+SELF+['r2audit','r2base','r2g8','r2shared','r2cases','r2apps','r2builds',
                       'r2confirm','r2-todo','r2reads-todo','r2controls','r2cost','r2original',
                       'r2parity','r2handlers','r2guards']
    hashes = {k:digest((OUT/k).read_bytes()) for k in (
        'g0/clust','g0/libclust_runtime.a','verified/clust','verified/libclust_runtime.a',
        'r2/clust','r2/libclust_runtime.a','aligned/clust','r2plain/clust','verified-native','r2-native')}
    assert hashes['aligned/clust']==read('r2parity')['compiler']
    for name in names:
        batch = read(name)
        if name.endswith('-todo'):
            assert hashes['verified-native']==batch['prior'] and hashes['r2-native']==batch['native']
            assert hashes['verified/clust']==batch['reference'] and hashes['r2/clust']==batch['compiler']
        if isinstance(batch,dict) and 'tools' in batch:
            for k, stamp in batch['tools'].items():
                if k.split(':')[0] in ('verified','r2','g0'):
                    assert hashes[k.split(':')[0]+'/clust']==stamp[0], (name,k)
        (raw/(name+'.json')).write_text(json.dumps(batch,indent=1)+'\n')
    (DEST/'measurements.md').write_text('\n'.join(out))
    files = [DEST/'measurements.md',*sorted(raw.glob('*.json')),*sorted((DEST/'deltas').glob('*.patch'))]
    manifest = dict(base='151c450',platform=read('r2apps')['system'],binaries=hashes,
                    files={str(f.relative_to(DEST)):digest(f.read_bytes()) for f in files})
    (DEST/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')


if __name__=='__main__':
    main()
