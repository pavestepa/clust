"""Amortize process startup and keep live state across repeated reads and edits."""
from pathlib import Path
import hashlib
import json
import statistics
import tempfile
from bench import BUILD, ENV, frame, timed, validate


def steady():
    requests, expected = [], []

    def add(method, path, status, result, data=None):
        body = b"" if data is None else json.dumps(data, separators=(",", ":")).encode()
        requests.append(frame(method, path, body))
        expected.append((status, result))

    rows = []
    for i in range(1, 17):
        title = 'Read "item" ' + str(i) + 'x' * (i * 6)
        rows.append(dict(id=i, title=title, done=False))
        add("POST", "/todos", 201, rows[-1], dict(title=title))
    for cycle in range(2048):
        for j in range(16):
            path = f"/todos/{j+1}"
            add("GET", path, 200, rows[j])
            value = not rows[j]["done"]
            rows[j] = dict(rows[j], done=value)
            add("PATCH", path, 200, rows[j], dict(done=value))
            add("GET", path, 200, rows[j])
        if cycle % 4 == 0:
            add("GET", "/todos", 200, rows.copy())
    return b"".join(requests), expected


def main():
    data, expected = steady()
    names = ["coli", "puro", "direct"]
    samples = {name: [] for name in names}
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        src, dst = Path(tmp)/"input", Path(tmp)/"output"
        src.write_bytes(data)
        digest = None
        for i in range(16):
            offset = i % len(names)
            for name in names[offset:] + names[:offset]:
                with src.open("rb") as reader, dst.open("wb") as writer:
                    elapsed, rss = timed([BUILD/name], dict(ENV, TODO_BATCH="1"), reader, writer)
                response = dst.read_bytes()
                if digest is None:
                    validate(response, expected)
                    digest = hashlib.sha256(response).hexdigest()
                assert hashlib.sha256(response).hexdigest() == digest, name
                if i:
                    samples[name].append([round(elapsed, 3), rss])
    results = dict(requests=len(expected), input_bytes=len(data), output_bytes=len(response),
                   sha256=hashlib.sha256(data).hexdigest(), response_sha256=digest, variants=samples)
    (BUILD/"sustained.json").write_text(json.dumps(results, indent=2)+"\n")
    for name in names:
        print(name, statistics.median(pair[0] for pair in samples[name]), "ms")


if __name__ == "__main__":
    main()
