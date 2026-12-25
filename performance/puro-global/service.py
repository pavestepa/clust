"""Checked Todo CRUD over private socket pairs, with an explicit compiler."""
import argparse
import json
import resource
import sys
from compare import OUT, PERF, digest, schedule
sys.path.insert(0, str(PERF / 'todo'))
import socket_bench as pairs


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('stage')
    parser.add_argument('--reference')
    parser.add_argument('--reuse-reference', action='store_true')
    parser.add_argument('--reads', action='store_true', help='Time only GETs on seeded rows')
    parser.add_argument('--label')
    parser.add_argument('--levels', type=int, nargs='+', default=[1, 16, 64, 256, 1024])
    parser.add_argument('--rounds', type=int, default=12)
    args = parser.parse_args()
    if not __debug__ or args.rounds < 1:
        parser.error('Enable assertions and request positive rounds')
    pairs.OUT = OUT
    pairs.ENV.update(CARGO_NET_OFFLINE='true', CARGO_BUILD_JOBS='4')
    if args.reads:
        pairs.ENV['TODO_PAIR_READS'] = '1'
    tool = OUT / args.stage / 'clust'
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if 0 <= soft < 2200:
        resource.setrlimit(resource.RLIMIT_NOFILE, (2200, hard))
    host = pairs.build('host', tool, args.stage+'-host')
    native = pairs.build('native', tool, args.stage+'-native')
    modes = ['native-coli', 'native-puro', 'hyper', 'arm64']
    result = dict(compiler=digest(tool.read_bytes()), host=digest(host.read_bytes()),
                  native=digest(native.read_bytes()), cycles=1024, samples=[],
                  requests_per_round=7168, trace='reads' if args.reads else 'crud')
    if args.reference:
        baseline = OUT / args.reference / 'clust'
        prior = (OUT/(args.reference+'-native') if args.reuse_reference
                 else pairs.build('native', baseline, args.reference+'-native'))
        result.update(reference=digest(baseline.read_bytes()), prior=digest(prior.read_bytes()))
        modes += ['before-native-coli', 'before-native-puro']
    for count in args.levels:
        for r, mode in schedule(modes, args.rounds):
            exe = native if mode.startswith('native') else host
            if mode.startswith('before-'):
                exe = prior
            stats = pairs.sample(host, exe, mode.removeprefix('before-'), count, 1024,
                                 per_step=not args.reads)
            if r:
                result['samples'].append(dict(round=r, mode=mode, connections=count, **stats))
        print('Completed', count, flush=True)
        label = args.label or args.stage + ('reads' if args.reads else '')
        (OUT / (label + '-todo.json')).write_text(json.dumps(result) + '\n')


if __name__ == '__main__':
    main()
