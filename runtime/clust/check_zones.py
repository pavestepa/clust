"""Compare Clust against Python on the same installed TZif files."""
import argparse
from datetime import datetime
from pathlib import Path
import subprocess as sp
import tempfile
from zoneinfo import ZoneInfo, available_timezones

HERE = Path(__file__).resolve().parent
DATABASE = Path("/usr/share/zoneinfo")


def check(compiler):
    names = sorted(name for name in available_timezones()
                   if not name.startswith(("posix/", "right/")) and name != "localtime"
                   and (DATABASE / name).is_file())
    if not names:
        raise ValueError(f"No time zone files found in {DATABASE}")
    with tempfile.TemporaryDirectory(prefix="clust-zones-") as work:
        exe = Path(work) / "zones"
        sp.run([compiler, "build", HERE / "tests/zones.cl", "-o", exe], check=True)
        (Path(work) / "zones.csv").write_text("\n".join(names) + "\n", encoding="ascii")
        output = sp.check_output([exe], cwd=work, timeout=60, text=True).splitlines()
    if not output or len(output) % (2 * len(names)):
        raise ValueError("Unexpected number of time zone samples")
    count = len(output) // (2 * len(names))
    values = iter(map(int, output))
    for name in names:
        with (DATABASE / name).open("rb") as source:
            zone = ZoneInfo.from_file(source)
        for _ in range(count):
            instant, observed = next(values), next(values)
            expected = int(datetime.fromtimestamp(instant, zone).utcoffset().total_seconds())
            if observed != expected:
                raise ValueError(f"{name} at {instant}: expected {expected}, got {observed}")
    print(f"Verified {count * len(names)} offsets across {len(names)} time zones")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, default=HERE.parents[1] / "target/release/clust")
    check(parser.parse_args().compiler.resolve())
