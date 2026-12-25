"""Publish paired observations without copying host binaries or checkout paths."""
import json
from statistics import median
import subprocess as sp
from compare import OUT, PERF, digest, interval

DEST = PERF/'results/2026-12-25/puro-global'
RAW = DEST/'raw'
MIB = 1024**2
SERIES = ('g0 apps g0more g0extra boundaries limits calibration g0-todo g0-verify g0-retention '
          'injection trial2 trial3 trial4 trial5 trial6 g7-retention trial8 smoke workers '
          'confirmation controls combined edges repaired held audit verified-todo repeat-todo '
          'verified-verify verified-retention ablation without2 without4 without5 without6 '
          'without7-retention without8 handlers builds g0-layouts fixed-layouts verified-layouts').split()


def read(name):
    return json.loads((OUT/(name+'.json')).read_text().replace(str(PERF.parent),'$ROOT'))


def bounds(sample):
    mid, lo, hi = sample
    return f'{mid:.3f} [{lo:.3f}, {hi:.3f}]'


def metric(row, field='run_ms', scale=1):
    if not row or field not in row:
        return '—'
    return f'{row[field]/scale:.3f}'


def spread(row):
    return median(abs(v[0]-row['run_ms']) for v in row['run'])


def table(out, header, rows):
    out.append('| '+' | '.join(header)+' |')
    out.append('|'+'|'.join(['---']+['---:']*(len(header)-1))+'|')
    out.extend('| '+' | '.join(map(str,row))+' |' for row in rows)
    out.append('')


def programs(out, names):
    rows, compiler = [], []
    for series in names:
        batch = read(series)
        baseline = batch['args']['reference']
        for name, result in batch['cases'].items():
            s = result['samples']
            a, b = s[baseline], s['verified']
            assert len(b['run'])==len(a['run'])==12
            assert s['verified:off']['ir']==s['g0:off']['ir']
            rows.append([name, metric(s['g0:off']), metric(s.get('g0')),metric(s['verified:off']),
                         metric(b), metric(s.get('rust')),f'{spread(b):.3f}',bounds(b['run_ms_ratio']),
                         metric(a,'run_rss',MIB),metric(b,'run_rss',MIB)])
            compiler.append([name,metric(a,'emit_ms'),metric(b,'emit_ms'),bounds(b['emit_ms_ratio']),
                             metric(a,'emit_rss',MIB),metric(b,'emit_rss',MIB),a['size'],b['size'],
                             'same' if a['ir']==b['ir'] else 'changed'])
    table(out,['Workload','G0 off','G0 PURO','Final off','Final PURO','Rust','Final MAD',
               'Time ratio [95% CI]','Base MiB','Final MiB'],rows)
    out.extend(['### Emission and executable sizes',''])
    table(out,['Workload','Base ms','Final ms','Time ratio [95% CI]','Base MiB','Final MiB',
               'Base bytes','Final bytes','IR'],compiler)


def builds(out):
    results = read('builds')
    assert len(results)==38
    out.extend(['## Linked build limits','',
                'Each of twelve rounds builds the original source to a fresh executable, then overwrites '
                'that output after one source edit. Dependencies are warm. Each ratio divides final PURO '
                'median build time by the indicated median for the same source. The limit is 1.50 for '
                'each available comparison. All times are in milliseconds. The raw series includes '
                'peak RSS and separate paired intervals.', ''])
    rows = []
    for case, record in results.items():
        s, gates = record['samples'], record['gates']
        row = [case]
        for phase in ('build','edit'):
            row.extend(metric(s.get(name),phase+'_ms') for name in ('verified:off','verified','rust'))
            for name in ('verified:off','rust'):
                row.append(metric(gates.get(phase+'-'+name),'ratio'))
        passed = all(g['passed'] for g in gates.values())
        row.append(('both' if 'rust' in s else 'Clust only') if passed else 'over budget')
        rows.append(row)
    table(out,['Case','Clean off','PURO','Rust','P/C','P/R','Edit off','PURO','Rust','P/C','P/R','Pass'],rows)


def service(out,label):
    report = read(label)
    assert report['prior']==report['native']
    samples = report['samples']
    rows = []
    for count in (1,16,64,256,1024):
        def series(mode, field):
            return [r[field] for r in samples if r['connections']==count and r['mode']==mode]
        before = series('before-native-puro','rps')
        after = series('native-puro','rps')
        assert len(after)==len(before)==(24 if label=='repeat-todo' else 12)
        rate = interval([a/b for a,b in zip(before,after)])
        tail = interval([a/b for a,b in zip(series('native-puro','p99_us'),series('before-native-puro','p99_us'))])
        stats = [round(median(series(mode,'rps'))) for mode in
                 ('before-native-coli','before-native-puro','native-coli','native-puro','hyper','arm64')]
        rows.append([count,*stats,bounds(rate),
                     *(f'{median(series(mode,"p99_us")):.1f}' for mode in ('before-native-puro','native-puro')),bounds(tail)])
    table(out,['Connections','G0 off','G0 PURO','Final off','Final PURO','Hyper','ARM64',
               'Inverse throughput ratio [95% CI]','Base p99 µs','Final p99 µs','p99 ratio [95% CI]'],rows)


def main():
    if not __debug__:
        raise RuntimeError('Run the report with assertions enabled')
    RAW.mkdir(parents=True,exist_ok=True)
    verified = read('verified-verify')
    assert len(verified)==20 and all(v['ir_match'] and v['actual']==v['reference'] for v in verified.values())
    removed = read('ablation')
    assert len(removed)==6 and all(v['same_as_previous'] for v in removed.values())
    assert all(len(set(s['hashes'].values()))==1 for s in read('handlers').values())
    assert len(read('audit'))==256
    info = dict(revision=sp.check_output(['git','rev-parse','151c450'],text=True).strip(),
                platform=read('combined')['system'], cpu='arm64 (model unavailable)',
                sha256={k:digest((OUT/k).read_bytes()) for k in [
                    'frozen/source.tar','g0/clust','g0/libclust_runtime.a','final/clust','verified/clust',
                    'verified/libclust_runtime.a','final/driver.ll','final/stage2.ll','verified/driver.ll']})
    hashes = info['sha256']
    assert hashes['g0/libclust_runtime.a']==hashes['verified/libclust_runtime.a']
    assert hashes['final/driver.ll']==hashes['final/stage2.ll']==hashes['verified/driver.ll']
    for name in ('combined','edges','held','repaired'):
        batch = read(name)
        assert set(batch['args']['cases'])==set(batch['cases'])
        for stage in ('verified','g0:off'):
            assert hashes[stage.split(':')[0]+'/clust']==batch['tools'][stage][0]
    out = ['# Paired application measurements','',
           'Run and LLVM emission times are medians in milliseconds. MAD is the median absolute deviation in milliseconds. '
           'MiB columns are process peak RSS. The time ratio is the median paired cost, final divided by base. '
           'Each interval uses 5,000 paired bootstrap resamples. A ratio below one favors the candidate. '
           'The Rust column is present when the same workload has a checked-in Rust implementation.', '',
           '## Release matrix','',
           'Each workload has twelve measured rounds after warm-up. G0 PURO is the base. '
           'Signal and fixed-array reductions use wrapping arithmetic. All other cases use checked arithmetic.', '']
    programs(out,['combined','edges','held'])
    out.extend(['## Forwarding controls','', 'The original PURO executable failed on a named result. '
                'These rows use the frozen COLI-only compiler as the base and omit G0 PURO timing.', ''])
    programs(out,['repaired'])
    builds(out)
    out.extend(['## Todo CRUD over private socket pairs','',
                'Each independent round replays 1,024 cycles. Values are median requests per second. '
                'The ratio uses G0 PURO throughput divided by final PURO throughput. Lower is better.', '',
                '### Initial twelve rounds',''])
    service(out,'verified-todo')
    out.extend(['### Independent twenty-four rounds',''])
    service(out,'repeat-todo')
    out.extend(['## Individual removals','',
                'Each disabled build retains the correctness fixes. The reference column names the removed change. '
                'G7 uses allocation snapshots from the retention probe.', ''])
    rows = []
    for group in (2,4,5,6,8):
        name='without'+str(group)
        case,record=next(iter(read(name)['cases'].items()))
        base,full=record['samples'][name],record['samples']['verified']
        rows.append(['G'+str(group),case,metric(base),metric(full),bounds(full['run_ms_ratio']),
                     metric(base,'run_rss',MIB),metric(full,'run_rss',MIB)])
    table(out,['Removed','Input','Without ms','Final ms','Time ratio [95% CI]','Without MiB','Final MiB'],rows)
    out.extend(['### G7 retention','',
                'The largest input uses a 16 MiB source. Shown in bytes for input 11. Both snapshots agree. '
                'Every run finishes with zero live vector bytes.', ''])
    rows = []
    for copies in (1,8,9,16):
        for observer in (False,True):
            row = [copies, 'yes' if observer else 'no']
            for stage in ('g0','without7','verified'):
                [sample] = [s for s in read(stage+'-retention') if s['copies']==copies and
                            s['observer']==observer and s['input']==11 and s['mode']=='optimize']
                assert sample['before']==sample['after'] and sample['end']==0
                row.append(sample['before'])
            rows.append(row)
    table(out,['Copies','Later observer','G0','Without G7','Final'],rows)
    for name in SERIES:
        (RAW/(name+'.json')).write_text(json.dumps(read(name),indent=1)+'\n')
    (DEST/'manifest.json').write_text(json.dumps(info,indent=2)+'\n')
    (DEST/'measurements.md').write_text('\n'.join(out).rstrip()+'\n')


if __name__=='__main__':
    main()
