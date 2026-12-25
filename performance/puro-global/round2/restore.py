"""Reconstruct an intermediate compiler without touching the source checkout."""
from pathlib import Path
import argparse
import os
import shutil
import subprocess as sp

ROOT = Path(__file__).resolve().parents[3]
DELTAS = ROOT/'performance/results/2026-12-25/puro-round2/deltas'
ORDER = ['first','g2','g3','g4','g6','g5','g7','g8','host']


def restore(stage, dest):
    if dest.exists():
        raise FileExistsError('Choose a new directory for the reconstructed checkout')
    dest.mkdir(parents=True)
    with sp.Popen(['git','archive','151c450'],cwd=ROOT,stdout=sp.PIPE) as archive:
        sp.run(['tar','-xf','-','-C',dest],stdin=archive.stdout,check=True)
        assert archive.wait()==0
    shutil.copytree(ROOT/'compiler/src',dest/'compiler/src',dirs_exist_ok=True)
    for name in ('runtime/src/shared.rs','compiler/bootstrap/specialize.py'):
        shutil.copy2(ROOT/name,dest/name)
    for step in reversed(ORDER[ORDER.index(stage)+1:]):
        env = dict(os.environ, GIT_CEILING_DIRECTORIES=str(dest.resolve().parent))
        sp.run(['git','apply','--reverse','--unidiff-zero',DELTAS/(step+'.patch')],
               env=env,cwd=dest,check=True)


if __name__=='__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('stage', choices=ORDER)
    parser.add_argument('dest', type=Path)
    args = parser.parse_args()
    restore(args.stage,args.dest)
