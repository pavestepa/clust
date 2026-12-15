"""One outstanding request, persistent stream. Measure client round-trip time."""
import argparse
import json
import math
import socket
import subprocess
import time
from bench import BUILD, ENV, corpus


def split_requests(data):
    start = 0
    while start < len(data):
        body = data.index(b"\r\n\r\n", start) + 4
        size = int(data[start:body].split(b"Content-Length: ")[1].split(b"\r")[0])
        yield data[start:body + size]
        start = body + size


def measure(name, frames, expected, tcp):
    exe = BUILD / ("rust/release/todo-axum" if name == "axum" else name)
    if name == "rust-replay":
        exe = BUILD / "rust/release/rust-replay"
    env = ENV.copy()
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
            for _ in range(100):
                try:
                    connection = socket.create_connection(address, timeout=5)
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
            send(frame)
            status = int(stream.readline().split()[1])
            length = None
            while True:
                line = stream.readline()
                if not line:
                    raise EOFError("incomplete reply")
                if line == b"\r\n":
                    break
                if line.lower().startswith(b"content-length:"):
                    length = int(line.split(b":", 1)[1])
            assert length is not None
            data = stream.read(length)
            elapsed = time.perf_counter_ns() - start
            assert (status, json.loads(data)) == want, (name, i)
            if i >= 82:
                samples.append(elapsed)
    finally:
        if connection:
            stream.close()
            connection.close()
        proc.terminate()
        proc.wait(timeout=5)
    ordered = sorted(samples)
    print(name, "p50/p99 us", [ordered[math.ceil(q * len(ordered)) - 1]/1000 for q in (.5,.99)])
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
