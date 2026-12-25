# Reproducing the second PURO pass

Run from the root of this research checkout. The [first pass](../README.md) lists the platform
requirements. Use an empty target directory, an offline Cargo cache, and enough space for several
compiler builds. Keep the Git object for `151c450` available. All benchmark results are local.
The socket-pair service tests do not need a database or listener.

## Freeze the releases

[restore.py](restore.py) reconstructs prior compiler sources in new directories using the
[ordered changes](../../results/2026-12-25/puro-round2/deltas). The measured native binaries
precede the Rust frame fix. The last step below verifies the rebuilt CLI after the fix.

```sh
set -eu
export PYTHONDONTWRITEBYTECODE=1
dir=performance/puro-global
study="$dir/round2"
out=target/puro-global
lab="$out/round2"
mkdir -p "$lab" "$out/base"
git archive 151c450 | tar -xf - -C "$out/base"
for step in first g8 host; do
    python3 "$study/restore.py" "$step" "$lab/$step"
done
build_release() {
    (cd "$1" && cargo build --locked --offline --release -p clust -p clust-runtime)
    mkdir -p "$out/$2"
    cp "$1/target/release/clust" "$1/target/release/libclust_runtime.a" "$out/$2/"
    "$out/$2/clust" --version
}
build_release "$out/base" g0
build_release "$lab/first" verified
build_release "$lab/g8" r2plain
build_release "$lab/host" r2
cmp "$out/g0/libclust_runtime.a" "$out/verified/libclust_runtime.a"
python3 "$dir/fixtures.py"
python3 "$study/inputs.py"
```

Check for P8-rounded+P9+P10+P11 on G0, verified and r2. The g8 source has the pre-review
bootstrap hashes and uses the ordinary P8+P9 fallback. Never override the hash checks.

Build the reference server in the reconstructed first checkout. Cargo resolves its runtime
through a path dependency. Selecting the first compiler alone would still link the new runtime.

```sh
cp -R "$dir" "$lab/first/performance/"
mkdir -p "$lab/first/$out/verified"
cp "$out/verified/clust" "$lab/first/$out/verified/"
(cd "$lab/first" && python3 performance/puro-global/service.py verified --levels 1 --rounds 1)
cp "$lab/first/$out/verified-native" "$out/"
```

## Isolated stages

The temporary hosts use unoptimized compiler code and release applications. Keep the
reference runtime fixed for G2 through G7. The G8 runner builds two separate runtime archives
with the same compiler. The single round in r2shared supplies expected outputs only.

```sh
python3 "$dir/compare.py" r2base --reference verified --modes verified:off verified \
    --cases dispatch direct editrow branchrow localfold filtered localxor windows16 late128
measure_stage() {
    stage="$1"
    shift
    python3 "$study/restore.py" "$stage" "$lab/$stage"
    CLUST_STAGE_SOURCE="$lab/$stage" python3 "$study/stage.py" "r2$stage" "$@"
}
measure_stage g2 verified dispatch direct
measure_stage g3 r2g2 localfold filtered localxor
measure_stage g4 r2g3 editrow branchrow direct
measure_stage g6 r2g4 windows16 late128 growth
measure_stage g5 r2g6 overlap crossing windows16
measure_stage g7 r2g5 frame40 frame56 frame57 frame58 bigframe
python3 "$study/runtime.py"
python3 "$dir/compare.py" r2shared --run-only --rounds 1 --reference verified \
    --modes verified:off verified --cases pair pair64 triple
```

## Final comparison and checks

Keep the staged source path unchanged for all four self-emissions. The service comparison
uses a fixed host client, a separate server process, checked response bodies and identical
request counts for each mode and connection level. GET timing excludes insertion, warming
the row, and deleting it after the last measured response.

```sh
python3 compiler/bundle.py --check --stage "$lab/self-src"
"$out/r2plain/clust" emit-llvm "$lab/self-src/driver.cl" --release > "$lab/driver.ll"
clang -Wno-override-module -O2 "$lab/driver.ll" compiler/io.c -o "$lab/stage2"
"$lab/stage2" emit-llvm "$lab/self-src/driver.cl" --release > "$lab/stage2.ll"
python3 "$study/self.py" verified
sh "$study/final.sh"
python3 "$study/self.py" r2-2 verified-2 verified-3 r2-3
python3 "$study/linked.py"
cargo test --locked --offline --release -p clust --test compiler_modes
cargo test --locked --offline --release -p clust --test commands -- \
    puro_regions:: puro_bytes:: managed_vectors:: native_continuations:: --test-threads=3
cargo test --locked --offline --release -p clust-runtime --lib shared::
mkdir -p "$out/aligned"
cp target/release/clust "$out/aligned/"
python3 "$study/validate.py"
python3 "$study/publish.py"
```

The publisher verifies input and output hashes, paired sample sizes, service binaries and
compiler controls before regenerating [measurements.md](../../results/2026-12-25/puro-round2/measurements.md)
and the raw sample archive. Repeat in a separate checkout to preserve the published observations.

## Todo workload length

Run from the repository root after the final comparison. Use the same native and hosted
executables for all cases. The benchmark checks each response and fails on a mismatch.
The first round warms the binaries. The harness also warms each connection before timing.
The four modes rotate through all four positions three times at each length. A complete
run produces 144 timed samples in `target/puro-global/r2-duration.json`.

```sh
python3 -B - <<'PY'
import json
import resource
import sys
from statistics import median

sys.path.insert(0, 'performance/puro-global')
from compare import OUT, digest, interval
from service import pairs

host, native = OUT/'r2-host', OUT/'r2-native'
reference = json.loads((OUT/'r2-todo.json').read_text())
assert digest(host.read_bytes()) == reference['host']
assert digest(native.read_bytes()) == reference['native']
soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
if 0 <= soft < 2300:
    resource.setrlimit(resource.RLIMIT_NOFILE, (2300, hard))

modes = ['native-puro', 'puro', 'hyper', 'arm64']
lengths = [1, 4, 16]
data = dict(host=reference['host'], native=reference['native'], connections=1024, samples=[])
for r in range(13):
    order = lengths[r%3:] + lengths[:r%3]
    for n in (order[::-1] if r % 2 else order):
        start = (r + lengths.index(n)) % len(modes)
        for mode in modes[start:] + modes[:start]:
            exe = native if mode == 'native-puro' else host
            stats = pairs.sample(host, exe, mode, 1024, n*1024, per_step=True)
            if r:
                data['samples'].append(dict(round=r, mode=mode, requests_per_connection=7*n, **stats))
assert len(data['samples']) == 144
(OUT/'r2-duration.json').write_text(json.dumps(data, indent=1) + '\n')
for n in lengths:
    rows = [v for v in data['samples'] if v['requests_per_connection'] == 7*n]
    def values(mode, field):
        return [v[field] for v in rows if v['mode'] == mode]
    for mode in modes:
        print(7*n, mode, *(median(values(mode, field)) for field in
                           ('rps', 'p99_us', 'peak_rss_bytes', 'elapsed_ns')))
    for mode in ('native-puro', 'puro', 'arm64'):
        print(mode, 'vs Hyper', interval([a/b for a, b in
              zip(values(mode, 'rps'), values('hyper', 'rps'))]))
PY
```

The [archived sample set](../../results/2026-12-25/puro-round2/raw/r2-duration.json)
is separate from the main 24-round comparison. Each printed rate ratio uses the named
variant over Hyper with Serde. Values above one favor the named variant. To archive a
repeat, copy the new sample file into the repeat's `raw` directory before running
`publish.py` so its digest is included in the manifest.
