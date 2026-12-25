#!/bin/sh
# Run from the repository root with the release CLI and G0 archive in place.
set -eu
export PYTHONDONTWRITEBYTECODE=1
dir=performance/puro-global
out=target/puro-global
"$out/g0/clust" --version
"$out/verified/clust" --version
cmp "$out/g0/libclust_runtime.a" "$out/verified/libclust_runtime.a"
python3 "$dir/fixtures.py"
python3 "$dir/service.py" verified --reference g0
python3 "$dir/compare.py" combined --modes g0:off g0 verified:off verified rust --build growth
python3 "$dir/compare.py" edges --modes g0:off g0 verified:off verified --cases \
    wide32 wide33 wide48 wide63 wide64 wide65 pair pair64 shared shared64 \
    reduce127 reduce128 reduce129 windows12 windows13 windows16 windows24 late127 late128 late129
# The frozen optimizer fails on the named result. Use its COLI-only output.
python3 "$dir/compare.py" repaired --modes g0:off verified:off verified --reference g0:off \
    --cases forward relayed smallfold
python3 "$dir/compare.py" held --modes g0:off g0 verified:off verified --cases wide57 windows14 late92
python3 "$dir/verify.py" verified weak retention
