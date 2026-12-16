"""Enumerate every pair of signed and unsigned 8-bit operands in guarded loops."""
import json
import operator
import tempfile
from pathlib import Path

from measure_db import ENV, OUT, ROOT, command, sha

OPS = {"+": operator.add, "-": operator.sub, "*": operator.mul,
       "&": operator.and_, "|": operator.or_, "^": operator.xor}


def generate():
    kernels, calls, expected = [], [], []
    for ty, low in [("u8", 0), ("i8", -128)]:
        for i, (op, apply) in enumerate(OPS.items()):
            name = f"op{ty}{i}"
            high = low + 255
            kernels.append(f"""
fn {name}():u64 {{
    var digest:u64=0;
    var x:i32={low};
    while x <= {high} {{
        var y:i32={low};
        while y <= {high} {{
            let z = x {op} y;
            let safe = z >= {low} && z <= {high};
            var acc = x as {ty};
            let v = y as {ty};
            var n:usize=0;
            while n < 2 {{
                if safe && n==1 {{acc {op}= v;}}
                n+=1;
            }}
            let code = ((acc as i32) + 128) as u64;
            digest = (digest * 65599 + code) % 4294967296;
            y+=1;
        }}
        x+=1;
    }}
    return digest;
}}""")
            calls.append(f"println({name}());")
            digest = 0
            for x in range(low, high+1):
                for y in range(low, high+1):
                    z = apply(x, y)
                    value = z if low <= z <= high else x
                    digest = (digest * 65599 + value + 128) % (1 << 32)
            expected.append(str(digest))
    source = "\n".join(kernels) + "\nfn main():i32 {\n" + "\n".join(calls) + "\nreturn 0;\n}\n"
    return source, ("\n".join(expected) + "\n").encode()


def main():
    source, expected = generate()
    command(["cargo", "build", "--release", "--locked", "-p", "clust"], cwd=ROOT, env=ENV)
    compiler = ROOT / "target/release/clust"
    report = dict(current=sha(compiler), pairs=len(OPS)*2*256**2, digests=expected.decode(), checks={})
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=OUT) as work:
        src = Path(work) / "guards.cl"
        src.write_text(source)
        report["source"] = sha(src)
        for checks in ("on", "off"):
            for mode in ("optimize", "off"):
                env = dict(ENV, CLUST_RUSTC="/missing", CLUST_CARGO="/missing",
                           CLUST_PURO=mode, CLUST_PURO_EXPLAIN="1")
                p = command([compiler, "run", src, "--release", "--overflow-checks=" + checks], env=env)
                lines = [s for s in p.stderr.decode().splitlines() if "guarded scalar update" in s]
                if (p.stdout != expected or len(lines) != (2*len(OPS) if mode == "optimize" else 0)
                        or b"emission fallback" in p.stderr):
                    raise ValueError((mode, checks, lines, p.stdout, expected))
                report["checks"][f"{mode}-{checks}"] = lines
                print(checks, mode, report["pairs"], len(lines), flush=True)
    (OUT / "guards.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
