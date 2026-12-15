"""Persist paired rounds without publishing a partial run as a final ranking."""
import csv
from datetime import datetime, timezone
import io
import json
from pathlib import Path
import statistics

LABELS = {
    "coli": "Clust COLI",
    "puro": "Clust PURO",
    "axum": "Rust Axum",
    "hyper": "Rust Hyper",
    "arm64": "Assembly ARM64",
}
METRICS = ("requests_per_second", "p50_us", "p95_us", "p99_us", "peak_rss_bytes", "server_cpu_ms")


def create_directory(parent):
    now = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
    directory = Path(parent).expanduser().resolve() / now
    directory.mkdir(parents=True, exist_ok=False)
    print("Results:", directory, flush=True)
    return directory


def atomic(path, content):
    pending = path.with_suffix(path.suffix + ".tmp")
    pending.write_text(content, encoding="utf-8")
    pending.replace(path)


def save(directory, report):
    variants = report["variants"]
    complete = report["status"] == "complete"
    lines = [
        "# Todo HTTP comparison",
        "",
        f'Status **{report["status"]}**. Transport {report["transport"]}. '
        f'Storage {"PostgreSQL" if report["postgres"] else "in memory"}.',
        "",
        f'One outstanding request, {report["warmup"]} warm-up requests, '
        f'{report["requests"]} measured requests per sample. Medians across completed samples.',
        "",
        "| Implementation | Samples | Req/s | p50 µs | p95 µs | p99 µs | Peak RSS MiB | CPU ms | Binary KiB | Build ms |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    table = io.StringIO()
    writer = csv.writer(table)
    writer.writerow(["variant", "round", "position", "requests", "elapsed_ms", *METRICS,
                     "binary_bytes", "build_ms"])
    for name, variant in variants.items():
        samples = variant["samples"]
        if complete and len(samples) != report["rounds"]:
            raise ValueError(f"missing samples for {name}")
        for sample in samples:
            writer.writerow([name, sample["round"], sample["position"], sample["requests"],
                             sample["elapsed_ms"], *(sample[key] for key in METRICS),
                             variant["binary_bytes"], variant["build_ms"]])
        if not samples:
            continue
        med = {key: statistics.median(sample[key] for sample in samples) for key in METRICS}
        variant["median"] = med
        lines.append(
            f'| {LABELS[name]} | {len(samples)} | {med["requests_per_second"]:.0f} | '
            f'{med["p50_us"]:.3f} | {med["p95_us"]:.3f} | {med["p99_us"]:.3f} | '
            f'{med["peak_rss_bytes"]/1048576:.2f} | {med["server_cpu_ms"]:.2f} | '
            f'{variant["binary_bytes"]/1024:.1f} | {variant["build_ms"]:.1f} |'
        )
    lines += [
        "",
        "CPU time and peak RSS cover the service process including startup and warm-up. "
        "They exclude PostgreSQL and the load generator. Throughput includes client validation. "
        "Request latency ends before validation. Build times are individual local invocations "
        "and depend on the build cache.",
    ]
    if report["postgres"]:
        lines += ["", "Each service uses one blocking libpq session and a temporary table. "
                  "PostgreSQL generates response JSON. The run does not measure durable writes."]
    if "arm64" in variants:
        lines += ["", "The assembly control accepts only trusted canonical input and does less validation."]
    if not complete:
        lines += ["", "Incomplete run. Do not rank implementations from these samples."]
    atomic(directory / "results.json", json.dumps(report, indent=2) + "\n")
    atomic(directory / "samples.csv", table.getvalue())
    atomic(directory / "summary.md", "\n".join(lines) + "\n")
