"""One outstanding request, persistent stream. Measure client round-trip time."""
import argparse
import json
import math
import os
import socket
import subprocess
import sys
import time
from bench import BUILD, ENV, corpus


WARMUP = 82


def split_requests(data):
    start = 0
    while start < len(data):
        body = data.index(b"\r\n\r\n", start) + 4
        size = int(data[start:body].split(b"Content-Length: ")[1].split(b"\r")[0])
        yield data[start:body + size]
        start = body + size


def measure(name, frames, expected, tcp, *, executable=None, metrics=None, dsn=None):
    if not __debug__ or len(frames) != len(expected) or len(frames) <= WARMUP:
        raise ValueError("enable assertions and supply matching inputs beyond warm-up")
    exe = executable or BUILD / ("rust/release/todo-axum" if name == "axum" else name)
    if name == "rust-replay":
        exe = BUILD / "rust/release/rust-replay"
    env = ENV.copy()
    if dsn:
        env["TODO_DATABASE_URL"] = dsn
    if tcp:
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            address = sock.getsockname()
        env["TODO_PORT"] = str(address[1])
    proc = subprocess.Popen([exe], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
    connection = None
    samples = []
    try:
        if tcp:
            for _ in range(500):
                try:
                    connection = socket.create_connection(address, timeout=15)
                    break
                except ConnectionRefusedError:
                    if proc.poll() is not None:
                        raise
                    time.sleep(.02)
            if connection is None:
                raise TimeoutError("service startup")
            send = connection.sendall
            stream = connection.makefile("rb")
        else:
            stream = proc.stdout
            def send(data):
                proc.stdin.write(data)
                proc.stdin.flush()

        for i, (frame, want) in enumerate(zip(frames, expected)):
            start = time.perf_counter_ns()
            if i == WARMUP:
                first = start
            send(frame)
            line = stream.readline()
            if not line:
                raise EOFError(f"{name} stopped before response {i}")
            status = int(line.split()[1])
            length = None
            is_json = False
            while True:
                line = stream.readline()
                if not line:
                    raise EOFError("incomplete reply")
                if line == b"\r\n":
                    break
                if line.lower().startswith(b"content-type:"):
                    is_json = line.split(b":", 1)[1].strip().lower().startswith(b"application/json")
                if line.lower().startswith(b"content-length:"):
                    length = int(line.split(b":", 1)[1])
            assert is_json and length is not None and 0 <= length <= 1048576, (name, i)
            data = stream.read(length)
            last = time.perf_counter_ns()
            elapsed = last - start
            assert len(data) == length and (status, json.loads(data)) == want, (name, i)
            if i >= WARMUP:
                samples.append(elapsed)
    finally:
        if connection:
            stream.close()
            connection.close()
        if proc.returncode is None:
            proc.kill()
            _, status, usage = os.wait4(proc.pid, 0)
            proc.returncode = os.waitstatus_to_exitcode(status)
            if metrics is not None:
                metrics["server_cpu_ms"] = round((usage.ru_utime + usage.ru_stime) * 1000, 3)
                metrics["peak_rss_bytes"] = usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024)
        proc.stdin.close()
        proc.stdout.close()
    ordered = sorted(samples)
    p50, p95, p99 = [ordered[math.ceil(q * len(ordered)) - 1]/1000 for q in (.5, .95, .99)]
    rate = round(len(samples)*1e9/(last-first))
    if metrics is not None:
        metrics.update(p50_us=p50, p95_us=p95, p99_us=p99, requests_per_second=rate,
                       elapsed_ms=round((last-first)/1e6, 3), requests=len(samples))
    print(name, "p50/p99 us", p50, p99, "requests/s", rate)
    return samples


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--tcp", action="store_true")
    parser.add_argument("--axum", action="store_true")
    parser.add_argument("--rust-replay", action="store_true")
    args = parser.parse_args()
    payload, expected = corpus(2048)
    frames = list(split_requests(payload))
    assert len(frames) == len(expected)
    names = ["coli", "puro"]
    if args.rust_replay and not args.tcp:
        names.append("rust-replay")
    if args.axum:
        names.append("axum")
    if not args.tcp and (BUILD / "direct").exists():
        names.append("direct")
    results = {name: measure(name, frames, expected, args.tcp) for name in names}
    path = BUILD / ("tcp-ns.json" if args.tcp else "pipes-ns.json")
    path.write_text(json.dumps(results))
