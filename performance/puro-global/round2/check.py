"""Cross-check release hosts, analysis, original diagnostics and application plans."""
import json
from pathlib import Path
import sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from compare import OUT,PERF,CASES,digest
from audit import emit

EXTRA = ('dispatch direct editrow branchrow localfold filtered localxor overlap crossing windows16 late128 '
         'frame40 frame56 frame57 frame58 bigframe pair pair64 triple').split()


def main():
    root = PERF.parent
    inputs = sorted((root/'examples').glob('*/main.cl')) + sorted((PERF/'bench').glob('*.cl'))
    inputs += list(CASES.values())
    archive = PERF/'results/2026-12-25/puro-global/raw'
    old = [k for label in ('edges','held','repaired')
           for k in json.loads((archive/(label+'.json')).read_text())['cases']]
    inputs += [OUT/(k+'.cl') for k in dict.fromkeys(old+EXTRA)]
    result = []
    for check in ('on','off'):
        for src in inputs:
            name = str(src.relative_to(root))
            off = emit('r2',src,'off',check)
            assert emit('r2',src,'analyze',check)==off, name
            for mode in ('off','optimize'):
                now = off if mode=='off' else emit('r2',src,mode,check)
                before = emit('verified',src,mode,check)
                assert now[::2]==before[::2], (name,check,mode,now,before)
                if mode=='off':
                    assert now==before, (name,check)
                assert now==emit('r2plain',src,mode,check), (name,mode,'host')
                result.append(dict(name=name,mode=mode,check=check,status=now[0],
                                   ir=now[1],before=before[1],diagnostic=now[2]))
        print(check,len(inputs),'inputs',flush=True)
    (OUT/'r2audit.json').write_text(json.dumps(result,indent=1)+'\n')


if __name__=='__main__':
    main()
