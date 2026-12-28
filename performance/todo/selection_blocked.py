"""Measure active clients while the same owner has eight blocked replies."""
import csv
from hashlib import sha256
import json
from pathlib import Path
import socket
from statistics import median
import time

from selection_probe import WORK, PRIOR, limit, order, pairs, runtime, save

MODES = ['f3', 'f2', 'f1']
ACTIVE, BLOCKED, CYCLES, ROUNDS = 256, 8, 16384, 12
CASES = ['records', 'crud']


def fill(server):
    # Fill the outgoing socket before passing it to the benchmark. This
    # works even for the binary service whose entire reply is eight bytes.
    server.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 4096)
    server.setblocking(False)
    total = 0
    for size in (65536, 1):
        block = bytes([0xa5])*size
        while True:
            try:
                sent = server.send(block)
                assert sent > 0
                total += sent
            except BlockingIOError:
                break
    assert total > 0
    return total


def request(binary, i):
    if not binary:
        return f'GET /todos/{999999999-i} HTTP/1.1\r\nHost: localhost\r\n\r\n'.encode(), None
    n = [96, 383, 384, 800][i % 4]
    data = bytes((x+i) % 251 for x in range(n))
    checksum = sum((x+1)*v for x, v in enumerate(data))
    return data+bytes([255, 254, 253, 252]), checksum.to_bytes(8, 'little')


def sample(host, exe, binary):
    clients, servers = pairs.endpoints(ACTIVE+BLOCKED, False)
    server = client = None
    try:
        extra = clients[ACTIVE:]
        sizes = [fill(s) for s in servers[ACTIVE:]]
        for i, peer in enumerate(extra):
            peer.settimeout(4)
            peer.sendall(request(binary, i)[0])
        server = pairs.child(exe, 'tests::socket_server', servers, 'native-puro', CYCLES)
        # Wait for the service to read each complete request. The duplicated
        # descriptors let us observe the receive queue without consuming it.
        deadline = time.monotonic()+5
        for sock in servers[ACTIVE:]:
            while True:
                assert time.monotonic() < deadline and server.poll() is None
                try:
                    assert sock.recv(1, socket.MSG_PEEK)
                except BlockingIOError:
                    break
                time.sleep(.001)
        for sock in servers:
            sock.close()
        client = pairs.child(host, 'load::tests::socket_client', clients[:ACTIVE], 'native-puro', CYCLES)
        for peer in clients[:ACTIVE]:
            peer.close()
        time.sleep(.03)
        assert client.poll() is None and server.poll() is None
        for peer in extra[:BLOCKED//2]:
            peer.close()
        output = client.communicate(timeout=20)[0]
        assert client.returncode == 0, output
        value = json.loads(output.split(b'SOCKET_SAMPLE ', 1)[1].splitlines()[0])
        times = pairs.checked_times(value['ns_by_connection'], ACTIVE, CYCLES)
        # No client reads a delayed reply until the active load has finished.
        hashes = []
        for i in range(BLOCKED//2, BLOCKED):
            peer = extra[i]
            peer.shutdown(socket.SHUT_WR)
            wire = b''.join(iter(lambda: peer.recv(65536), b''))
            assert wire[:sizes[i]] == bytes([0xa5])*sizes[i]
            reply = wire[sizes[i]:]
            if binary:
                assert reply == request(True, i)[1]
            else:
                head, body = reply.split(b'\r\n\r\n')
                assert b'404 Not Found' in head and json.loads(body) == {'error': True}
            hashes.append(sha256(reply).hexdigest())
        status = server.communicate(timeout=5)[0]
        assert server.returncode == 0 and b'1 passed' in status, status
        ns = value['elapsed_ns']
        return dict(elapsed_ns=ns, rps=round(len(times)*1e9/ns), prefill=sizes,
                    cancelled=BLOCKED//2, checked=hashes, **pairs.percentiles(times))
    finally:
        for sock in (*clients, *servers):
            sock.close()
        for proc in (client, server):
            if proc:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()
                proc.stdout.close()


def summarize(path):
    data = json.loads(path.read_text())
    assert len(data['samples']) == ROUNDS*len(CASES)*len(MODES)
    with path.with_suffix('.csv').open('w', newline='') as dest:
        writer = csv.writer(dest, lineterminator='\n')
        writer.writerow(['case', 'mode', 'rounds', 'rps', 'p99_us', 'f3_pct', 'low95', 'high95'])
        for case in CASES:
            group = [s for s in data['samples'] if s['case'] == case]
            assert len({tuple(s['checked']) for s in group}) == 1
            for mode in MODES:
                samples = [s for s in group if s['mode'] == mode]
                assert [s['round'] for s in samples] == list(range(1, ROUNDS+1))
                assert sorted(s['position'] for s in samples) == sorted(list(range(3))*4)
                for s in samples:
                    assert s['rps'] == round(CYCLES*7*1e9/s['elapsed_ns'])
                    assert len(s['prefill']) == BLOCKED and min(s['prefill']) > 0
                    assert len(s['checked']) == s['cancelled'] == BLOCKED//2
                change = runtime.paired(group, 'f3', mode, 'rps')
                writer.writerow([case, mode, ROUNDS,
                                 *[round(median(s[k] for s in samples), 4) for k in ('rps', 'p99_us')],
                                 *(round(v, 4) for v in change)])
    print(path.with_suffix('.csv').read_text())


def measure():
    limit()
    ref = json.loads((WORK/'http.json').read_text())
    host = PRIOR/'host'
    assert pairs.digest(host) == ref['binaries']['hyper']
    data = dict(script=pairs.digest(Path(__file__)), compiler=ref['compiler'], host=pairs.digest(host),
                binaries={}, samples=[])
    path = WORK/'blocked.json'
    for r in range(ROUNDS+1):
        for case in order(r, 2, CASES):
            binary = case == 'records'
            pairs.ENV.pop('TODO_PAIR_RECORDS', None)
            if binary:
                pairs.ENV['TODO_PAIR_RECORDS'] = '1'
            for pos, mode in enumerate(order(max(r-1, 0)+CASES.index(case), 3, MODES)):
                name = ('records-' if binary else '')+mode+('' if mode == 'f3' else '-current')
                exe = WORK/'servers'/name
                data['binaries'][name] = pairs.digest(exe)
                assert data['binaries'][name] == ref['binaries'][name]
                stats = sample(host, exe, binary)
                if r:
                    data['samples'].append(dict(mode=mode, round=r, case=case, position=pos, **stats))
        save(path, data)
        print('Blocked', r, flush=True)
    summarize(path)


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    measure()
