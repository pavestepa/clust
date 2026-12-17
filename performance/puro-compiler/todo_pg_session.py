"""Start a disposable loopback-only PostgreSQL instance for the Todo P14 run."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess as sp
import tempfile
import time

import lab

LIVE = lab.OUT / "todo-p14" / "session"
READY = LIVE / "ready.json"


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith(("PG", "TODO_", "CLUST_"))}


@contextmanager
def temporary_cluster():
    env = clean_env()
    config = os.environ.get("PG_CONFIG", "pg_config")
    bindir = Path(sp.check_output([config, "--bindir"], env=env, text=True).strip())
    with tempfile.TemporaryDirectory(prefix="clust-p14-", dir="/tmp") as work:
        data = Path(work) / "data"
        pw = Path(work) / "pw"
        token = secrets.token_hex(24)
        pw.write_text(token + "\n")
        pw.chmod(0o600)
        sp.run([bindir / "initdb", "-D", data, "-U", "todo", "--no-locale", "-E", "UTF8",
                "--pwfile", pw, "--auth-local=trust", "--auth-host=scram-sha-256"],
               env=env, check=True, stdout=sp.DEVNULL)
        pw.unlink()
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        ctl = [bindir / "pg_ctl", "-D", data, "-w"]
        sp.run([*ctl, "-l", Path(work) / "pg.log", "-o",
                f"-h 127.0.0.1 -k {work} -p {port}", "start"], check=True, env=env)
        try:
            yield dict(port=port, secret=token, nonce=secrets.token_hex(16))
        finally:
            sp.run([*ctl, "-m", "fast", "stop"], check=True, env=env)


def main():
    LIVE.mkdir(parents=True, exist_ok=True, mode=0o700)
    if READY.exists():
        raise RuntimeError("A benchmark session is already present")
    with temporary_cluster() as info:
        stop = LIVE / ("done-" + info["nonce"])
        try:
            with tempfile.NamedTemporaryFile(mode="w", dir=LIVE, delete=False) as tmp:
                json.dump(info, tmp)
            Path(tmp.name).replace(READY)
            print("Private PostgreSQL ready. Leave this terminal open until the test finishes.", flush=True)
            deadline = time.monotonic() + 2700
            while not stop.exists() and time.monotonic() < deadline:
                time.sleep(1)
        finally:
            READY.unlink(missing_ok=True)
            stop.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
