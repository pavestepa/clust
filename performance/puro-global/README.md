# Reproduce the global PURO comparison

This page describes the first pass. For the second pass follow the [updated instructions](round2/README.md).
To repeat the original experiment, reconstruct the `first` checkout with [restore.py](round2/restore.py)
and copy the experiment scripts and first-pass results into the same relative paths there.

Run from the root of a fresh checkout containing the candidate. Keep revision `151c450` available locally. The [study](../results/2026-12-25/puro-global/README.md) uses Apple Silicon, Python 3.9+, Clang, Cargo with cached dependencies, `patch`, and the [Todo socket harness](../todo/socket_bench.py) with libpq and `pg_config`. It needs sufficient file descriptors for 1,024 socket pairs. No database is modified. Use an empty `target/puro-global` directory and leave Python assertions enabled. Clear compiler and Cargo target overrides first. Staged drivers and intermediate LLVM files can take several GiB.

## Release comparison

```sh
export PYTHONDONTWRITEBYTECODE=1
dir=performance/puro-global
out=target/puro-global
mkdir -p "$out/g0" "$out/verified" "$out/frozen" "$out/base"
git archive 151c450 Cargo.lock Cargo.toml cli compiler stdlib runtime > "$out/frozen/source.tar"
git archive 151c450 | tar -xf - -C "$out/base"
(cd "$out/base" && cargo build --locked --offline --release -p clust -p clust-runtime)
cp "$out/base/target/release/clust" "$out/base/target/release/libclust_runtime.a" "$out/g0/"
cargo build --locked --offline --release -p clust -p clust-runtime
cp target/release/clust target/release/libclust_runtime.a "$out/verified/"
"$out/g0/clust" --version
"$out/verified/clust" --version
cmp "$out/g0/libclust_runtime.a" "$out/verified/libclust_runtime.a"
```

Check for `P8-rounded+P9+P10+P11` on both hosts before comparing compiler performance. If a changed source or toolchain triggers fallback, record that configuration and reestablish a matching baseline. Preserve bootstrap verification.

```sh
sh "$dir/final.sh"
python3 "$dir/builds.py"
python3 "$dir/workers.py"
python3 "$dir/service.py" verified --reference g0 --rounds 24 --label repeat
python3 "$dir/compare.py" controls --run-only --rounds 24 --modes g0 verified \
    --cases graph logs database histogram windows gather backedge growth
cargo test --locked --offline --release -p clust --test commands -- puro_regions:: managed_vectors:: --test-threads=2
cargo test --locked --offline --release -p clust --test compiler_modes
cargo test --locked --offline --release -p clust --test commands -- native_continuations:: --skip tcp --test-threads=2
cargo test --locked --offline --release -p clust-runtime --lib shared::
```

The `combined`, `edges`, `held` and `repaired` files contain the main results. Suffix `:off` means planner off. Application builds explicitly select a runtime and make the Rust compiler unavailable to the native CLI. Programs run with checked overflow except for signal and fixed-array reductions. The generated inputs and local edits are in [fixtures.py](fixtures.py) and [builds.py](builds.py). Running the reference on the original named result with PURO enabled can reproduce a segmentation fault. The release comparison only uses its successful off-mode result.

## Historical and single-change controls

The intermediate release `final` uses the G0 bootstrap verifier with candidate compiler sources. Recreate this control in a separate checkout. The old hashes will select the normal P8+P9 fallback. The matched release result is always named `verified`.

```sh
mkdir -p "$out/plain" "$out/final" "$out/cal"
git archive 151c450 | tar -xf - -C "$out/plain"
cp -R compiler/src/. "$out/plain/compiler/src/"
(cd "$out/plain" && cargo build --locked --offline --release -p clust -p clust-runtime)
cp "$out/plain/target/release/clust" "$out/plain/target/release/libclust_runtime.a" "$out/final/"
cp "$out/g0/clust" "$out/cal/"
python3 "$dir/fixtures.py"
python3 "$dir/verify.py" g0 weak retention layouts
python3 "$dir/service.py" g0
python3 "$dir/inject.py"
python3 "$dir/stages.py" fixed --historical --disable 2 4 5 6 7 8
python3 "$dir/stages.py" g2 --historical --disable 4 5 6 7 8
python3 "$dir/stages.py" g3 --historical --reduction --disable 4 5 6 7 8
python3 "$dir/stages.py" g4 --historical --reduction --disable 5 6 7 8
python3 "$dir/stages.py" g5 --historical --reduction --disable 6 7 8
python3 "$dir/stages.py" g6 --historical --reduction --disable 7 8
python3 "$dir/stages.py" g7 --historical --reduction --disable 8
python3 "$dir/stages.py" g8 --historical --reduction
python3 "$dir/verify.py" g7 retention
python3 "$dir/verify.py" fixed layouts
python3 "$dir/verify.py" verified layouts
python3 "$dir/handlers.py"
python3 "$dir/audit.py"
python3 "$dir/ablate.py"
```

The stage builder changes only private copies. The [screening patch](../results/2026-12-25/puro-global/screening.patch) reconstructs the earlier capacity score and column check order. The [length patch](../results/2026-12-25/puro-global/reduction-256.patch) replays the deferred G3 experiment. The individual removals use the current code without either historical patch. `handlers.py` checks the generated inputs from the earlier service builds, so it requires a single matching Cargo output per handler.

The following replay reads only the inputs that completed in each original file. The initial runs stopped on an instrumentation issue and on the failing G0 executable. The final matrix includes the missing controls.

```sh
python3 - <<'PY'
import json
from pathlib import Path
import subprocess
import sys
archive = Path('performance/results/2026-12-25/puro-global/raw')
for name in 'g0 apps g0more g0extra boundaries limits calibration trial2 trial3 trial4 trial5 trial6 trial8 confirmation smoke'.split():
    batch = json.loads((archive/(name+'.json')).read_text())
    a = batch['args']
    args = [sys.executable, 'performance/puro-global/compare.py', name, '--modes', *a['modes'],
            '--reference', a['reference'], '--cases', *batch['cases'], '--rounds', str(a['rounds']),
            '--build', *a['build']]
    if a.get('run_only'):
        args.append('--run-only')
    subprocess.run(args, check=True)
PY
```

## Self-emission and publication

Use identical source paths across the three emissions. The report checks host hashes, the frozen runtime, the six removals, service identity and control results. Run publication only in a checkout intended to receive new results. It replaces the dated JSON and generated tables.

```sh
python3 compiler/bundle.py --check --stage "$out/final-source"
"$out/final/clust" emit-llvm "$out/final-source/driver.cl" --release > "$out/final/driver.ll"
clang -Wno-override-module -O2 "$out/final/driver.ll" compiler/io.c -o "$out/final/stage2"
"$out/final/stage2" emit-llvm "$out/final-source/driver.cl" --release > "$out/final/stage2.ll"
"$out/verified/clust" emit-llvm "$out/final-source/driver.cl" --release > "$out/verified/driver.ll"
cmp "$out/final/driver.ll" "$out/final/stage2.ll"
cmp "$out/final/driver.ll" "$out/verified/driver.ll"
python3 "$dir/report.py"
```
