"""Check linked clean and local edits against both application build limits."""
import json
from compare import OUT, CASES, ENV, logs, digest, run, timed, compare, schedule, interval


def edit(case, source):
    old, new = {
        'histogram': ('24000000', '23999999'), 'sieve': ('16000000', '15999999'),
        'distance': ('4800', '4801'), 'logs': ('>= 500', '>= 501'),
        'signal': ('6364136223846793005', '6364136223846793007'),
        'reduce': ('314159', '314157'), 'wide': ('524288', '524287'),
        'dispatch': ('*397', '*401'), 'direct': ('*397', '*401'),
        'editrow': ('*397', '*401'), 'branchrow': ('*397', '*401'),
        'localfold': ('x*17', 'x*19'), 'localxor': ('x*17', 'x*19'),
        'filtered': ('x*17', 'x*19'), 'frame': ('30000', '29999'),
        'bigframe': ('30000', '29999'), 'triple': ('% 1024', '% 1023'),
        'pair': ('% 1024', '% 1023'), 'shared': ('1000000', '999999'),
    }.get(case.rstrip('0123456789'), ('1664525', '1664527'))
    assert old in source, case
    return source.replace(old, new)


def benchmark(case, info, stage='verified', runtime='g0'):
    src = CASES.get(case, OUT/(case+'.cl'))
    assert digest(src.read_bytes())==info['source']
    checks = '--overflow-checks='+info['checks']
    folder = OUT/'linked'/case
    folder.mkdir(exist_ok=True, parents=True)
    data = b'\x02' if src.parent.name=='parity' else b'Q'
    if case=='logs':
        logs.corpus(folder/'logs.txt',120000)
        data = (folder/'logs.txt').read_bytes()
    assert digest(data)==info['input']
    modes = [stage+':off',stage]
    if 'rust' in info['samples']:
        modes.append('rust')
    samples = {mode:dict(build=[],edit=[]) for mode in modes}
    edited = None
    for r, mode in schedule(modes,12):
        exe = folder/mode
        exe.unlink(missing_ok=True)
        if mode=='rust':
            original = src.with_suffix('.rs')
            copy = folder/original.name
            cmd = ['rustc','--edition=2021','-Copt-level=3','-Ccodegen-units=1',
                   '-C'+checks[2:],copy,'-o',exe]
            env, expected = ENV, b''
        else:
            original = src
            copy = folder/src.name
            cmd = [OUT/stage/'clust','build',copy,'--release',checks,'-o',exe]
            env = dict(ENV, CLUST_PURO='off' if mode.endswith(':off') else 'optimize',
                       CLUST_CARGO='/missing', CLUST_RUSTC='/missing',
                       CLUST_RUNTIME_LIB=str(OUT/runtime/'libclust_runtime.a'))
            expected = f'built {exe}\n'.encode()
        text = original.read_text()
        for phase, contents in [('build',text),('edit',edit(case,text))]:
            copy.write_text(contents)
            obs = timed(cmd,b'',expected,env)
            if r:
                samples[mode][phase].append(obs)
            else:
                value = digest(run([exe],input=data,env=ENV).stdout)
                if phase=='edit' and edited is None:
                    edited = value
                assert value==(edited if phase=='edit' else info['output']), (case, mode, phase)
    compare(samples,stage+':off')
    gates = {}
    for phase in ('build','edit'):
        final = samples[stage]
        for ref in modes:
            if ref==stage:
                continue
            ratio = final[phase+'_ms']/samples[ref][phase+'_ms']
            pairs = [a[0]/b[0] for a,b in zip(final[phase], samples[ref][phase])]
            gates[phase+'-'+ref] = dict(ratio=ratio,interval=interval(pairs),passed=ratio<=1.50)
    return dict(samples=samples, edited_output=edited, gates=gates)


if __name__=='__main__':
    path = OUT/'builds.json'
    result = {}
    batches = ('combined','edges','held','repaired')
    programs = {name: info for label in batches
                for name, info in json.loads((OUT/(label+'.json')).read_text())['cases'].items()}
    assert len(programs)==38 and __debug__
    for name in programs:
        edit(name, CASES.get(name, OUT/(name+'.cl')).read_text())
        if 'rust' in programs[name]['samples']:
            edit(name, CASES[name].with_suffix('.rs').read_text())
    for name, info in programs.items():
        result[name] = benchmark(name,info)
        path.write_text(json.dumps(result,indent=1)+'\n')
        print(name, {k:round(v['ratio'],3) for k,v in result[name]['gates'].items()},flush=True)
