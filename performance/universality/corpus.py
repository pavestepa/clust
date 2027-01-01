"""Reproducible inputs and independent result models. No timed code lives here."""
import gzip
import hashlib
import json
from pathlib import Path
import random
import re
import struct

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / 'target/puro-universal'
NAMES = ['kv', 'mq', 'logs', 'world', 'graph']
BLOCK = 4 << 20


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for part in iter(lambda: f.read(1 << 20), b''):
            h.update(part)
    return h.hexdigest()


def oracle(kernel, data):
    if kernel == 'kv':
        table = {}
        total = 0
        for offset in range(0, len(data) - 3, 4):
            key, op, value = struct.unpack_from('<HBB', data, offset)
            key %= 4096
            total += (1 + offset) * table.get(key, 0)
            if op % 4 == 0:
                table[key] = value
            elif op % 4 == 1:
                table.pop(key, None)
        return total
    if kernel == 'mq':
        total = 0
        pos = 0
        while len(data) - pos >= 2:
            topic, size = data[pos:pos + 2]
            payload = data[pos + 2:pos + 2 + size]
            if len(payload) < size:
                break
            if topic % 4 == 1:
                total += (pos + 1) * (size + 1) + sum(payload)
            pos += 2 + size
        return total
    if kernel == 'logs':
        return sum(b'ERROR' in line for line in data.split(b'\n'))
    if kernel == 'world':
        n = len(data) // 2
        return sum((i + 1) * ((data[i] + 32 * data[n+i]) % 256) for i in range(n))
    if kernel == 'graph':
        n, root, *words = struct.unpack('<' + 'I' * (len(data) // 4), data)
        offsets, edges = words[:n+1], words[n+1:]
        order = [root]
        seen = {root}
        for node in order:
            for dest in edges[offsets[node]:offsets[node+1]]:
                if dest not in seen:
                    seen.add(dest)
                    order.append(dest)
        return sum(i * (v + 1) for i, v in enumerate(order, 1))
    raise ValueError(kernel)


def csr(lists, root=0):
    offsets, edges = [0], []
    for group in lists:
        edges.extend(group)
        offsets.append(len(edges))
    return struct.pack('<' + 'I' * (len(offsets) + len(edges) + 2),
                       len(lists), root, *offsets, *edges)


def compiler_graph():
    # Require the exact bootstrap module audited by the current repository.
    review = (ROOT / 'compiler/bootstrap/specialize.py').read_text()
    expected = re.search(r'^OUTPUT = "([0-9a-f]{64})"', review, re.M)[1]
    files = (ROOT / 'target/release/build/clust-native').glob('*/out/driver.ll')
    path = next((p for p in sorted(files, key=lambda p: -p.stat().st_mtime)
                 if digest(p) == expected), None)
    if path is None:
        raise RuntimeError('Build the release Clust compiler with its verified bootstrap module')
    calls = {}
    function = None
    with path.open('rb') as f:
        for line in f:
            if line.startswith(b'define '):
                match = re.search(rb'@(clust_frontend|clust\.f\d+)\(', line)
                function = match[1] if match else None
                if function:
                    calls[function] = {}
            elif line.startswith(b'}'):
                function = None
            elif function and b'call ' in line and b'@clust.f' in line:
                for target in re.findall(rb'@(clust\.f\d+)\(', line):
                    calls[function][target] = None
    names = {name: i for i, name in enumerate(calls)}
    graph = [[names[t] for t in group] for group in calls.values()]
    root = names[b'clust_frontend']
    seen, pending = {root}, [root]
    while pending:
        for v in graph[pending.pop()]:
            if v not in seen:
                pending.append(v)
                seen.add(v)
    assert len(seen) > 100 and len(calls[b'clust_frontend']) == 1
    return csr(graph, root), dict(module=expected, nodes=len(names), reachable=len(seen),
                                  direct_edges=sum(map(len, graph)),
                                  visited_edges=sum(len(graph[i]) for i in seen))


def cases():
    rng = random.Random(43092)
    for n in [0, 1, 2, 3, 4, 5, 7, 15, 16, 17, 31, 32, 33, 63, 64, 65, 255, 511, 4096]:
        raw = rng.randbytes(n)
        for k in NAMES[:-1]:
            yield k, raw
        yield 'logs', b'a'*n + b'ERRORERROR\nEERROR\nERROR'
        yield 'logs', b'\nERROR\n' + b'E'*n + b'RROR\nERR\nOR'
    for i in range(256):
        body = rng.randbytes(i)
        yield 'mq', bytes([1, i]) + body + bytes([2, i]) + body + b'\x01\xff\x00'
        yield 'logs', body + b'ERROR' + b'_' * (i % 31) + b'\nERROR\nERROR'
    yield 'kv', b'\xff\xff\x00\xff\xff\x0f\x02\x00\xff\x0f\x01\x00\xff\x0f\x03\x00'
    yield 'graph', csr([[]])
    yield 'graph', csr([[0, 1, 1], [2, 1], [0], [3]], 1)
    for n in range(1, 60):
        yield 'graph', csr([[rng.randrange(n) for _ in range(rng.randrange(9))]
                            for _ in range(n)], rng.randrange(n))


def verify_file():
    count = 0
    with (OUT / 'cases.bin').open('wb') as f:
        for name, data in cases():
            f.write(struct.pack('<BIQ', NAMES.index(name), len(data), oracle(name, data)))
            f.write(data)
            count += 1
    return count


def log_block(index):
    # Independent 4 MiB blocks with different record numbers. Keep the final
    # delimiter so that independent block reductions are exactly composable.
    rng = random.Random(8123 + index)
    data = bytearray()
    while len(data) < BLOCK:
        status = b'503' if rng.randrange(8) == 0 else b'200'
        msg = b'ERROR retry' if status == b'503' else b'normal'
        line = (b'api\t' + status + b'\t' + str(rng.randrange(1200)).encode() +
                b'\t1024\t' + msg + b' ' + rng.randbytes(32).hex().encode() + b'\n')
        data.extend(line)
    return bytes(data[:BLOCK-1]) + b'\n'


def archived_graph(directory):
    """Reuse the exact caller order and packed edges of a previous compiler."""
    data = json.loads((directory / 'trial-t1.json').read_text())
    graph = data['build']['fixtures']['graph']
    with gzip.open(directory / 'graph.bin.gz', 'rb') as f:
        blob = f.read(graph['bytes'] + 1)
    if (len(blob) != graph['bytes'] or hashlib.sha256(blob).hexdigest() != graph['sha256']
            or oracle('graph', blob) != graph['expected']):
        raise ValueError('The frozen compiler graph does not match the trial')
    return blob, data['build']['graph']


def prepare(graph_from=None):
    rng = random.Random(7103)
    packets = bytearray()
    for i in range(256):
        n = rng.randrange(1, 128)
        packets.extend(bytes([i, n]) + rng.randbytes(n))
    graph, meta = archived_graph(graph_from) if graph_from else compiler_graph()
    fixtures = {'kv': rng.randbytes(4096), 'mq': bytes(packets), 'logs': log_block(0),
                'world': rng.randbytes(2 * 131072), 'graph': graph}
    result = {}
    for name, data in fixtures.items():
        path = OUT / (name + '.bin')
        path.write_bytes(data)
        result[name] = dict(bytes=len(data), sha256=digest(path), expected=oracle(name, data))
    return result, meta


def stream_fixture(path):
    hits = lines = 0
    h = hashlib.sha256()
    with path.open('wb') as f:
        for i in range(256):
            block = log_block(i + 1)
            assert len(block) == BLOCK and block.endswith(b'\n')
            hits += oracle('logs', block)
            lines += block.count(b'\n')
            h.update(block)
            f.write(block)
    assert path.stat().st_size == 1 << 30
    return dict(bytes=path.stat().st_size, sha256=h.hexdigest(), expected=hits, lines=lines)
