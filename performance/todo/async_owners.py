"""R6. Compare explicit backends on preconnected sockets and isolated owners."""
import argparse
import json
import os
from pathlib import Path
import platform
import resource
from statistics import median

import async_runtime as stages
from async_bench import sql
from compare import database
import socket_bench as pairs


def run(args, folder, backend, dsn):
    pairs.ENV['CLUST_IO_BACKEND'] = backend
    if dsn:
        pairs.ENV.update(TODO_PAIR_DATABASE=dsn, TODO_PAIR_POOL=str(args.pool // args.owners))
    host = folder / 'host'
    executables = {'r2': folder / 'r2', 'r4': folder / 'r4', 'hyper': host}
    if backend == 'kqueue' and not dsn:
        executables['arm64-server'] = folder / 'arm64'
    modes = list(executables)
    cases = [(count, cycles) for count, cycles in (stages.LONG if args.long else stages.SWEEP)
             if count % args.owners == 0]
    report = dict(platform=platform.platform(), backend=backend, owners=args.owners,
                  transport=args.transport, rounds=args.rounds, long=args.long,
                  database='private' if dsn else 'memory', sessions=args.pool if dsn else 0,
                  executables={name: pairs.digest(path) for name, path in executables.items()},
                  samples=[])
    if len(set(report['executables'].values())) != len(modes):
        raise ValueError('Each stage requires an independent executable')
    tag = f"owners-{args.owners}-{backend}-{args.transport}-{report['database']}"
    path = folder / (tag + ('-long' if args.long else '') + '.json')
    for r in range(args.rounds + 1):
        for count, cycles in (cases if r % 2 == 0 else cases[::-1]):
            offset = (r + cases.index((count, cycles))) % len(modes)
            for name in modes[offset:] + modes[:offset]:
                if dsn:
                    sql(dsn, 'TRUNCATE todo')
                variant = 'native-puro' if name in ('r2', 'r4') else name
                result = pairs.sample(host, executables[name], variant, count,
                                      cycles if r else min(8192, cycles), owners=args.owners,
                                      tcp=args.transport == 'tcp', timeout=300 if dsn else 45)
                if dsn and sql(dsn, 'SELECT count(*) FROM todo') != '0':
                    raise RuntimeError('Dirty store after workload')
                if r:
                    report['samples'].append(dict(round=r, mode=name, connections=count,
                                                  requests=7 * cycles, **result))
        if r:
            path.write_text(json.dumps(report, indent=1) + '\n')
            print(tag, r, flush=True)
    for count, cycles in cases:
        for mode in modes:
            rows = [s for s in report['samples'] if s['connections'] == count and s['mode'] == mode]
            assert len(rows) == args.rounds
            assert all(s['rps'] == round(7 * cycles * 1e9 / s['elapsed_ns'])
                       and 0 < s['p50_us'] <= s['p95_us'] <= s['p99_us'] for s in rows)
            print(count, mode, *(median(s[k] for s in rows) for k in ('rps', 'p99_us')))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output-dir', type=Path, default=stages.OUT / 'owners')
    parser.add_argument('--owners', type=int, choices=[1, 2, 4], default=1)
    parser.add_argument('--rounds', type=int, default=12)
    parser.add_argument('--long', action='store_true')
    parser.add_argument('--build', action='store_true')
    parser.add_argument('--transport', choices=['unix', 'tcp'], default='unix')
    parser.add_argument('--postgres', action='store_true')
    parser.add_argument('--pool', type=int, default=16)
    parser.add_argument('--backend', required=True, choices=['kqueue', 'epoll', 'uring'])
    args = parser.parse_args()
    if not __debug__ or args.rounds < 1 or args.pool < 1 or args.pool % args.owners:
        parser.error('Enable assertions, specify positive rounds and divide sessions evenly')
    if args.postgres and os.getenv('TODO_DATABASE_URL'):
        parser.error('Only a private disposable PostgreSQL cluster is supported')
    darwin = platform.system() == 'Darwin' and platform.machine() == 'arm64'
    if not (darwin if args.backend == 'kqueue' else platform.system() == 'Linux'):
        parser.error('kqueue requires Darwin ARM64. epoll and uring require Linux')
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if 0 <= soft < 2300:
        resource.setrlimit(resource.RLIMIT_NOFILE, (2300, hard))
    folder = args.output_dir.resolve()
    folder.mkdir(exist_ok=True, parents=True)
    if args.build:
        for name in ['controls', 'r2', 'r4']:
            stages.build(name, folder)
    with database(args.postgres) as dsn:
        if dsn:
            sql(dsn, 'CREATE TABLE todo (id integer PRIMARY KEY, title text NOT NULL, done boolean NOT NULL)')
        run(args, folder, args.backend, dsn)


if __name__ == '__main__':
    main()
