"""Measure checked two-task updates with a narrow and a wide record."""
import json
from compare import ENV, OUT, run, schedule, timed, compare, digest

def main():
    report = {}
    for case in ('pair','pair64'):
        programs = {}
        for stage in ('g0','verified'):
            tool = OUT/stage/'clust'
            src = OUT/(case+'.cl')
            exe = OUT/stage/case
            run([tool,'build',src,'--release','--overflow-checks=on','-o',exe],
                env=dict(ENV, CLUST_PURO='optimize',CLUST_RUNTIME_LIB=str(OUT/'g0/libclust_runtime.a')))
            programs[stage] = exe
        for count in (1,2,4):
            env = dict(ENV,CLUST_WORKERS=str(count))
            samples = {stage:dict(run=[], binary=digest(exe.read_bytes())) for stage,exe in programs.items()}
            for r, stage in schedule(list(programs),24):
                row = timed([programs[stage]],b'',b'1000000\n',env)
                if r:
                    samples[stage]['run'].append(row)
            compare(samples,'g0')
            report[case+'-'+str(count)] = samples
            print(case, count, samples['verified']['run_ms_ratio'],flush=True)
    (OUT/'workers.json').write_text(json.dumps(report,indent=1)+'\n')

if __name__ == '__main__':
    main()
