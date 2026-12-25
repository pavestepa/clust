#!/usr/bin/env python3
"""Compare PostgreSQL-capable R345c variants under checked HTTP/1.1 load."""
import argparse
import csv
import io
import json
import os
from pathlib import Path
import platform
from statistics import median
import subprocess as sp
import sys
import time

# Use the same binaries, workload, clock and paired estimates as the stream study.
import run as streams
from run import pairs, stages
import async_bench
from compare import database, pg_path
import live
from reports import atomic, create_directory

OUT = pairs.ROOT / 'target/stream-postgres'
# PostgreSQL suspends inside the handler. Only these options apply to that driver.
NATIVE = {'r345c': [], 'r7': ['r7'], 'r11general': ['r11general'],
          'r7-send': ['r7', 'r11general']}
LABELS = {'r345c': 'R345c', 'r7': 'R7', 'r11general': 'R345c + send cache',
          'r7-send': 'R7 + send cache', 'hyper': 'Rust Hyper', 'arm64': 'Hyper + ARM64 codec'}
SCHEMA = 'CREATE TABLE todo (id integer PRIMARY KEY, title text NOT NULL, done boolean NOT NULL)'
COUNTERS = """SELECT (SELECT count(*) FROM todo), n_tup_ins, n_tup_upd, n_tup_del
              FROM pg_stat_user_tables WHERE relid = 'todo'::regclass"""


def options(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--check', action='store_true', help='build and check in memory without a cluster')
    mode.add_argument('--quick', action='store_true', help='one short PostgreSQL correctness run')
    parser.add_argument('--connections', type=int, nargs='+', help='default 1 16 64 256 1024')
    parser.add_argument('--pool', type=int, default=16, help='PostgreSQL sessions per server')
    parser.add_argument('--cycles', type=int, help='total timed seven-request cycles per sample')
    parser.add_argument('--rounds', type=int, help='default one rotation through all six positions')
    parser.add_argument('--transport', choices=['unix', 'tcp'], default='unix',
                        help='HTTP over preconnected Unix sockets or loopback TCP')
    parser.add_argument('--results', type=Path, default=OUT / 'runs')
    args = parser.parse_args(argv)
    short = args.quick or args.check
    args.connections = args.connections or ([1, 16] if short else list(async_bench.LEVELS))
    if args.rounds is None:
        args.rounds = 1 if short else len(LABELS)
    if args.cycles is None:
        args.cycles = max(64, max(args.connections)) if short else 4096
    if not __debug__ or min(args.rounds, args.pool, args.cycles, *args.connections) < 1:
        parser.error('Enable assertions and use positive counts')
    if len(set(args.connections)) != len(args.connections) or any(
            args.cycles % n for n in args.connections):
        parser.error('Provide unique connection counts that divide --cycles evenly')
    return args


def build(args):
    live.configure()  # Select a full PostgreSQL installation and clear inherited DSNs.
    async_bench.ensure_descriptors(2 * max(1024, *args.connections), args.pool)
    sp.run(['cargo', 'build', '--locked', '--release', '-p', 'clust'],
           cwd=pairs.ROOT, check=True)
    folder = OUT / 'build'
    folder.mkdir(exist_ok=True, parents=True)
    pairs.OUT = folder
    # socket_bench captures its environment at import time, before live.configure().
    pairs.ENV = dict(os.environ, CARGO_PROFILE_RELEASE_OVERFLOW_CHECKS='true',
                     CARGO_PROFILE_RELEASE_OPT_LEVEL='3', CARGO_INCREMENTAL='0')
    host = pairs.build('host', pairs.COMPILER, 'host')
    sp.run([host], check=True)
    for name, flags in NATIVE.items():
        streams.build(folder, name, flags)
    paths = {name: folder / name for name in NATIVE}
    if len({pairs.digest(p) for p in paths.values()}) != len(paths):
        raise RuntimeError('Expected distinct native builds')
    return {**paths, 'hyper': host, 'arm64': host}


def schedule(args):
    modes = list(LABELS)
    for r in range(args.rounds):
        counts = args.connections if r % 2 == 0 else args.connections[::-1]
        for n in counts:
            offset = (r + args.connections.index(n)) % len(modes)
            for pos, name in enumerate(modes[offset:] + modes[:offset], 1):
                yield dict(round=r + 1, position=pos, connections=n, mode=name)


def write_counts(dsn, cycles):
    # The server closes its sessions after the timed interval. Allow PostgreSQL
    # time to publish their counters. Every cycle includes two different PATCHes.
    expected = (0, cycles, 2 * cycles, cycles)
    deadline = time.monotonic() + 5
    while True:
        actual = tuple(map(int, async_bench.sql(dsn, COUNTERS).split('|')))
        if actual == expected:
            return dict(inserts=actual[1], updates=actual[2], deletes=actual[3])
        if actual[0] or time.monotonic() >= deadline:
            raise RuntimeError(f'Unexpected PostgreSQL rows and write counts {actual}, expected {expected}')
        time.sleep(0.1)


def measure(paths, args, case, dsn):
    name, n = case['mode'], case['connections']
    env = pairs.ENV
    pairs.ENV = dict(env, CLUST_IO_BACKEND='kqueue')
    try:
        if dsn:
            # Give every sample a fresh relation and fresh statistics.
            async_bench.sql(dsn, SCHEMA)
            pairs.ENV.update(TODO_PAIR_DATABASE=dsn, TODO_PAIR_POOL=str(args.pool))
        elif not args.check:
            raise RuntimeError('A PostgreSQL sample requires a private cluster')
        variant = 'native-puro' if name in NATIVE else name
        row = pairs.sample(paths['hyper'], paths[name], variant, n, args.cycles,
                           tcp=args.transport == 'tcp', timeout=300, per_step=True)
        if dsn:
            row['writes'] = write_counts(dsn, args.cycles + n)  # One warm-up cycle per client.
            async_bench.sql(dsn, 'DROP TABLE todo')
    finally:
        pairs.ENV = env
    requests = args.cycles * 7
    if (row['rps'] != round(requests * 1e9 / row['elapsed_ns'])
            or not 0 < row['p50_us'] <= row['p95_us'] <= row['p99_us']
            or row['peak_rss_bytes'] <= 0):
        raise ValueError(f'Invalid measurements for {case}')
    return dict(**case, requests=requests, **row)


def summarize(args, samples):
    if len(samples) != args.rounds * len(args.connections) * len(LABELS):
        raise ValueError('Incomplete measurements')
    for row, expected in zip(samples, schedule(args)):
        if any(row[key] != value for key, value in expected.items()) or 'writes' not in row:
            raise ValueError('Missing PostgreSQL verification or incorrect sample order')
    lines = [
        '# R345c with PostgreSQL', '',
        f'HTTP over {args.transport}, {args.pool} database sessions, {args.rounds} rounds, '
        f'{7 * args.cycles:,} timed requests per sample. Each connection also ran seven warm-up requests.',
        'CPU and peak RSS cover the server process only. Rates and latencies are medians. '
        'Changes use paired throughput ratios against R345c at the same concurrency.', '',
        '| Streams | Server | Req/s | vs R345c | p50 µs | p95 µs | p99 µs | CPU ms | RSS MiB |',
        '| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |',
    ]
    for n in args.connections:
        group = [s for s in samples if s['connections'] == n]
        for mode, label in LABELS.items():
            runs = [s for s in group if s['mode'] == mode]
            rate, p50, p95, p99, cpu, rss = (median(s[k] for s in runs) for k in stages.METRICS)
            delta = stages.paired(group, mode, 'r345c', 'rps')[0]
            lines.append(f'| {n} | {label} | {rate:,.0f} | {delta:+.2f}% | {p50:.1f} | '
                         f'{p95:.1f} | {p99:.1f} | {cpu:.1f} | {rss / 2**20:.2f} |')
    if args.rounds < len(LABELS):
        lines.extend(['', 'This short run is a functional check. Use a full rotation before ranking servers.'])
    return '\n'.join(lines) + '\n'


def execute(args):
    paths = build(args)
    if args.check:
        for case in schedule(args):
            measure(paths, args, case, None)
        print('All HTTP variants passed in memory. PostgreSQL was not started.')
        return
    if os.getenv('TODO_DATABASE_URL'):
        raise RuntimeError('Only a private PostgreSQL cluster is supported')
    directory = create_directory(args.results)
    data = dict(status='running', database='private', postgres=pg_path('--version'),
                native_backend='kqueue', warmup_cycles_per_connection=1,
                host=platform.platform(), transport=args.transport, connections=args.connections,
                pool=args.pool, rounds=args.rounds, cycles=args.cycles, flags=NATIVE,
                compiler=pairs.digest(pairs.COMPILER), variants=LABELS, samples=[],
                executables={name: pairs.digest(p) for name, p in paths.items()})

    def save():
        atomic(directory / 'results.json', json.dumps(data, indent=2) + '\n')

    save()
    try:
        with database(True) as dsn:
            for case in schedule(args):
                print(f"Round {case['round']}/{args.rounds} | {case['connections']} streams | "
                      f"{LABELS[case['mode']]}", flush=True)
                row = measure(paths, args, case, dsn)
                data['samples'].append(row)
                save()
                print(f"  {row['rps']:,} req/s, p99 {row['p99_us']:.1f} us", flush=True)
        summary = summarize(args, data['samples'])
        table = io.StringIO()
        writer = csv.DictWriter(table, fieldnames=['round', 'position', 'connections', 'mode',
                                'requests', 'elapsed_ns', *stages.METRICS], extrasaction='ignore')
        writer.writeheader()
        writer.writerows(data['samples'])
        atomic(directory / 'samples.csv', table.getvalue())
        atomic(directory / 'summary.md', summary)
        data['status'] = 'complete'
    except BaseException:
        data['status'] = 'incomplete'
        raise
    finally:
        save()
    print(summary)
    print('Verified results in', directory)


if __name__ == '__main__':
    try:
        execute(options())
    except KeyboardInterrupt:
        sys.exit(130)
    except (OSError, RuntimeError, ValueError, sp.SubprocessError) as error:
        print(f'PostgreSQL check failed. {error}', file=sys.stderr)
        sys.exit(1)
