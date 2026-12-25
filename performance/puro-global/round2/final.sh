#!/bin/sh
# Use matched CLI builds with the corresponding runtime beside each host.
set -eu
export PYTHONDONTWRITEBYTECODE=1
dir=performance/puro-global
out=target/puro-global
for tool in verified r2; do
    "$out/$tool/clust" --version | grep -F 'P8-rounded+P9+P10+P11'
done
python3 "$dir/round2/self.py" r2
cmp "$out/round2/driver.ll" "$out/round2/r2.ll"
python3 "$dir/round2/check.py"
python3 "$dir/compare.py" r2cases --reference verified --own-runtime \
    --modes verified:off verified r2:off r2 --cases dispatch direct editrow branchrow \
    localfold filtered localxor overlap crossing windows16 late128 frame40 frame56 frame57 frame58 bigframe pair pair64 triple
python3 "$dir/compare.py" r2apps --reference verified --own-runtime \
    --modes g0 verified:off verified r2:off r2 rust --build growth
python3 "$dir/service.py" r2 --reference verified --reuse-reference --rounds 24
python3 "$dir/compare.py" r2confirm --reference verified --own-runtime --rounds 24 --run-only \
    --modes verified r2 --cases dispatch editrow branchrow localfold filtered localxor pair pair64 frame40 frame57
python3 "$dir/compare.py" r2cost --reference g0 --own-runtime --rounds 24 \
    --modes g0 verified r2 --cases windows16 late128
python3 "$dir/service.py" r2 --reference verified --reuse-reference --rounds 24 --reads
python3 "$dir/compare.py" r2controls --reference verified --modes verified r2 --own-runtime --rounds 24 --run-only
python3 "$dir/compare.py" r2original --reference g0 --modes g0:off g0 r2:off r2 --own-runtime --run-only \
    --cases dispatch direct editrow branchrow localfold filtered localxor overlap crossing windows16 late128 \
    frame40 frame56 frame57 frame58 bigframe pair pair64 triple
python3 "$dir/compare.py" r2guards --reference verified --modes verified r2 --own-runtime \
    --rounds 24 --cases dispatch editrow branchrow pair64
