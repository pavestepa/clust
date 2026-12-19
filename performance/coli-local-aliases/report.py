"""Summarize paired samples. All percentages are (new / reference - 1) * 100."""
import csv
import json
from random import Random
from statistics import median

from corpus import OUT


def read(name):
    return json.loads((OUT/name).read_text())


def lines(name):
    return {r['name']: r for r in map(json.loads,(OUT/name).read_text().splitlines())}


def delta(ratios, rounds=2000):
    rng = Random(151450)
    v = [100*(r-1) for r in ratios]
    value = round(median(v),3)
    if len(v)<5:
        return [value,None,None]
    boot = sorted(median(rng.choices(v,k=len(v))) for _ in range(rounds))
    return [value,round(boot[rounds//40],3),round(boot[-1-rounds//40],3)]


def pairs(samples, metric, x='new', y='old'):
    a = samples[x]
    b = samples[y]
    assert len(a)==len(b)
    return [v[metric]/u[metric] for v,u in zip(a,b)]


def write_csv(name, rows):
    fields = list(dict.fromkeys(key for row in rows for key in row))
    with (OUT/name).open('w',newline='') as f:
        writer = csv.DictWriter(f, fieldnames=fields,lineterminator='\n')
        writer.writeheader()
        writer.writerows(rows)


def corpus():
    old, new = read('old.json'),read('new.json')
    assert old == new
    hashes = read('objects-old.json')
    assert hashes == read('objects-new.json')
    comp = lines('compilation.jsonl')
    assert set(comp) == set(old)
    data = {}
    for action in ('check','emit-llvm'):
        data[action] = {k:v[action] for k,v in comp.items() if action in v}
        assert set(data[action])=={k for k,v in old.items() if v[action][0]==0}
        assert all(old[k][action+'-alloc'][-1]==0 for k in data[action])
    for key in ('objects','runtime'):
        if (OUT/f'{key}.jsonl').exists():
            data[key] = {k:v['samples'] for k,v in lines(f'{key}.jsonl').items()}
            assert set(data[key])==set(hashes)
    summary = {}
    rows = []
    for key, group in data.items():
        stats = summary[key] = {'count':len(group)}
        for m,metric in enumerate(['wall','rss','cpu']):
            effects = {k:median(pairs(v,m)) for k,v in group.items()}
            stats[metric] = delta(list(effects.values()))
            stats[metric+'_without_docs'] = delta([v for k,v in effects.items() if not k.startswith('docs/')])
            if key=='runtime':
                stable = [k for k in group if median(v[0] for v in group[k]['old'])>=20_000_000]
                stats['long_count'] = len(stable)
                stats[metric+'_long'] = delta([effects[k] for k in stable])
        for name, samples in group.items():
            value,lo,hi = delta(pairs(samples,0),1000)
            row = dict(name=name,stage=key,pairs=len(samples['old']),
                       wall_pct=value,low95_pct=lo,high95_pct=hi,
                       rss_pct=delta(pairs(samples,1),1000)[0],
                       cpu_pct=round(100*(median(pairs(samples,2))-1),3))
            for tag in ('old','new'):
                row[tag+'_ms'] = round(median(v[0] for v in samples[tag])/1e6,5)
                row[tag+'_rss_bytes'] = int(median(v[1] for v in samples[tag]))
                row[tag+'_cpu_ms'] = round(median(v[2] for v in samples[tag])/1e6,5)
            if key in ('check','emit-llvm'):
                counts = new[name][key+'-alloc']
                for field,n in zip(('requests','requested_bytes','peak_live_bytes','end_live_bytes','attempts'),counts):
                    row[field]=n
            rows.append(row)
    write_csv('corpus.csv',rows)
    return summary


def kernels():
    data = read('kernels.json')
    rows = []
    for kind in data['summary']:
        samples = [v for v in data['samples'] if v['kind']==kind]
        for tag in samples[0]['ns']:
            ns = [v['ns'][tag]/v['rounds'] for v in samples]
            val,lo,hi = delta([v['ns']['clust']/v['ns'][tag] for v in samples])
            rss = delta([v['rss']['clust']/v['rss'][tag] for v in samples])
            rows.append(dict(kind=kind,variant=tag,ns_per_round=round(median(ns),5),
                             clust_delta_pct=val,low95_pct=lo,high95_pct=hi,
                             rss_bytes=median(v['rss'][tag] for v in samples),
                             clust_rss_delta_pct=rss[0],rss_low95_pct=rss[1],rss_high95_pct=rss[2]))
    write_csv('kernels.csv',rows)
    rows = []
    for kind in data['summary']:
        for op, group in data['metadata'][kind]['compiler'].items():
            samples = {k:v['samples'] for k,v in group.items()}
            for tag, measures in group.items():
                vals = samples[tag]
                val,lo,hi = delta(pairs(samples,0,tag,'new_control'))
                rss = delta(pairs(samples,1,tag,'new_control'))
                row = dict(kind=kind,operation=op,variant=tag,pairs=len(vals),
                           time_ms=round(median(v[0] for v in vals)/1e6,5),
                           vs_new_control_pct=val,low95_pct=lo,high95_pct=hi,
                           rss_bytes=median(v[1] for v in vals),rss_pct=rss[0],
                           rss_low95_pct=rss[1],rss_high95_pct=rss[2])
                if 'alloc' in measures:
                    for field,n in zip(('requests','requested_bytes','peak_live_bytes','end_live_bytes','attempts'),measures['alloc']):
                        row[field]=n
                rows.append(row)
    write_csv('kernels-compiler.csv',rows)


if __name__ == '__main__':
    summary = corpus()
    if (OUT/'kernels.json').exists():
        kernels()
    for file in ('sequence','sequence-build'):
        if (OUT/f'{file}.json').exists():
            summary[file] = {r['writes']:delta(pairs({'new':r['before']['samples'],
                                                      'old':r['after']['samples']},0))
                             for r in read(file+'.json')}
    if (OUT/'rss-recheck.json').exists():
        extra = read('rss-recheck.json')
        original = lines('compilation.jsonl')[extra['name']]['check']
        combined = {k:v+extra['samples'][k] for k,v in original.items()}
        summary['large_check_rss'] = delta(pairs(combined,1))
    if (OUT/'subset.jsonl').exists():
        summary['runtime_recheck'] = {name:delta(pairs(v['samples'],0))
                                      for name,v in lines('subset.jsonl').items()}
    (OUT/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print(json.dumps(summary,indent=1))
