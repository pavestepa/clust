"""Rebuild a research variant in target, without modifying production sources."""
from pathlib import Path
import argparse
import subprocess as sp
from compare import OUT, PERF, ENV, run

ROOT = PERF.parent
BASE = '151c450'
EVIDENCE = PERF / 'results/2026-12-25/puro-global'
FILES = {2: ['puro_fields.cl','puro_scan.cl'], 4: ['puro_columns.cl'],
         5: ['puro_ranges.cl','puro_arena.cl'], 8: ['ir_shared.cl']}


def original(name):
    src = next((ROOT / 'compiler/src').glob('*/'+name))
    return run(['git','show',BASE+':'+str(src.relative_to(ROOT))]).stdout.decode()


def stage(folder, disabled, reduction=False, historical=False):
    package = folder / 'package'
    folder.mkdir(exist_ok=True, parents=True)
    run(['python3', ROOT/'compiler/bundle.py','--check','--stage',package])
    if historical:
        # The early experiments used a simpler price for non-power-of-two
        # capacities and checked aggregate metadata before scalar leaves.
        run(['patch','-s','-p1','-i',EVIDENCE/'screening.patch'], cwd=package)
    if reduction:
        run(['patch','-s','-p4','-i',EVIDENCE/'reduction-256.patch'], cwd=package)
    for group in disabled:
        for name in FILES.get(group,[]):
            (package/name).write_text(original(name))
    if 4 in disabled:
        p = package/'puro_network.cl'
        text = p.read_text()
        assert 'crate.puro_columns.full_mask(m.columns[k].leaves.len())' in text
        p.write_text(text.replace('crate.puro_columns.full_mask(m.columns[k].leaves.len())',
                                  'crate.puro_columns.bit(m.columns[k].leaves.len())-1'))
    if 6 in disabled or 7 in disabled:
        p = package/'puro_regions.cl'
        # Last-use analysis and region selection share a file, but no state.
        before, after = original(p.name).split('pub fn exact(')
        current, planner = p.read_text().split('pub fn exact(')
        p.write_text((before if 7 in disabled else current)+'pub fn exact('+
                     (after if 6 in disabled else planner))
    return package


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('name')
    parser.add_argument('--disable',nargs='*',type=int,choices=[2,4,5,6,7,8],default=[])
    parser.add_argument('--reduction',action='store_true')
    parser.add_argument('--historical',action='store_true')
    args = parser.parse_args()
    if not args.name.isalnum() or args.name in ['g0','verified','final']:
        parser.error('Choose an alphanumeric research name distinct from release builds')
    d = OUT/args.name
    package = stage(d,args.disable,args.reduction,args.historical)
    with (d/'driver.ll').open('wb') as out:
        sp.run([OUT/'g0/clust','emit-llvm',package/'driver.cl','--release'],env=ENV,stdout=out,check=True)
    sp.run(['clang','-Wno-override-module','-O0',d/'driver.ll',ROOT/'compiler/io.c','-o',d/'clust'],check=True)
