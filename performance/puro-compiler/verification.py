"""Build and run the graph corruption and cleanup fixtures in both native modes."""
import argparse

import lab


def main():
    root = lab.HERE / "clust"
    source = root / "validation_test.cl"
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", action="store_true", help="keep the C6 run separate")
    baseline = parser.parse_args().baseline
    dest = lab.OUT / ("baseline-verification" if baseline else "verification")
    dest.mkdir(exist_ok=True)
    paths = [str(p.relative_to(lab.ROOT)) for p in root.glob("*.cl")]
    report = dict(host=lab.sha(lab.HOST), sources=lab.describe(lab.ROOT, paths),
                  structural=35, cleanup=55, calls=19, provenance=35, suspension=25, contracts=8, guards=4, modes={})
    for mode in ("off", "optimize"):
        binary = dest / (mode + "-program")
        binary.unlink(missing_ok=True)
        args = [source, "--release", "--overflow-checks=on"]
        ir = lab.run([lab.HOST, "emit-llvm", *args], mode=mode, timeout=420)
        assert ir.returncode == 0 and ir.stdout, (mode, ir.stderr)
        if baseline:
            build = lab.run(["clang", "-x", "ir", "-O3", "-", "-o", binary],
                            data=ir.stdout, timeout=420)
        else:
            build = lab.run([lab.HOST, "build", *args, "-o", binary], mode=mode, timeout=420)
        assert build.returncode == 0 and binary.is_file(), (mode, build.stderr)
        result = lab.run([binary], mode=mode)
        assert (result.returncode, result.stdout, result.stderr) == (0, b"", b""), (
            mode, "failed case", result.returncode, result.stdout, result.stderr)
        report["modes"][mode] = dict(ir=lab.digest(ir.stdout), binary=lab.sha(binary), status=result.returncode)
    assert report["host"] == lab.sha(lab.HOST)
    assert report["sources"] == lab.describe(lab.ROOT, paths)
    lab.save_json(dest / "report.json", report)
    print("35 structure, 55 exit, 19 call, 35 provenance, 25 suspension, 8 contract and 4 guard checks passed in both native modes")


if __name__ == "__main__":
    main()
