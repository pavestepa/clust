"""Align native stage durations with the load generator's per-request timings."""
import math
import statistics

STAGES = ("http", "receive_queue", "pool", "handoff_queue", "pg_active", "pg_read",
          "pg_write", "pg_queue", "reply_queue", "send")
GROUPS = ("pool", "pg_wait", "pg_queue", "other_queue", "pg_active", "http", "send", "outside")
FIELDS = ("queued_requests", "over_15ms", "tail_requests", "tail_client_us") + tuple(
    f"{key}_{suffix}_us" for key in GROUPS for suffix in ("p50", "p99", "tail_mean")
)


def attach(result, report, warmup_requests):
    columns, rows = report
    if tuple(columns) != STAGES:
        raise ValueError("Unexpected native profile columns")
    clients = result["ns_by_connection"]
    groups = [[] for _ in clients]
    seen = [0] * len(clients)
    for client, ordinal, ns in rows:
        if type(client) is not int or not 1 <= client <= len(clients):
            raise ValueError("Invalid native profile client")
        i = client - 1
        if type(ordinal) is not int or ordinal != seen[i]:
            raise ValueError("Missing or repeated native profile ordinal")
        if ordinal >= warmup_requests:
            groups[i].append(ns)
        seen[i] += 1
    if any(n != warmup_requests + len(client) for n, client in zip(seen, clients)):
        raise ValueError("Incomplete native profile")
    result["stage_names"] = columns
    result["stages_ns_by_connection"] = groups


def summarize(result):
    clients = result["ns_by_connection"]
    groups = result.get("stages_ns_by_connection", [])
    if tuple(result.get("stage_names", ())) != STAGES or len(groups) != len(clients):
        raise ValueError("Missing native profile data")
    records = []
    for times, stages in zip(clients, groups):
        if len(times) != len(stages):
            raise ValueError("Incomplete native profile")
        for elapsed, ns in zip(times, stages):
            if len(ns) != len(STAGES) or any(type(t) is not int or t < 0 for t in ns) or not sum(ns):
                raise ValueError("Invalid native stage durations")
            http, receive, pool, handoff, active, read, write, ready, reply, send = ns
            records.append((elapsed, pool, read + write, ready, receive + handoff + reply,
                            active, http, send, elapsed - sum(ns)))
    # Keep whole requests together. A sum of independent p99 values has no such meaning.
    records.sort(key=lambda r: r[0], reverse=True)
    count = len(records)
    tail = math.ceil(count / 100)
    metrics = dict(queued_requests=sum(r[1] > 0 for r in records),
                   over_15ms=sum(r[0] > 15_000_000 for r in records),
                   tail_requests=tail, tail_client_us=sum(r[0] for r in records[:tail]) / tail / 1000)
    for i, key in enumerate(GROUPS, 1):
        values = sorted(r[i] for r in records)
        for pct in (50, 99):
            metrics[f"{key}_p{pct}_us"] = values[math.ceil(count * pct / 100) - 1] / 1000
        metrics[f"{key}_tail_mean_us"] = sum(r[i] for r in records[:tail]) / tail / 1000
    return metrics


def tables(data, labels):
    lines = ["", "## Native latency profile", "",
             "Times in µs. Stage p50 and p99 are medians of per-round percentiles. "
             "PG wait includes database execution and the time until the driver observes readiness. "
             "PG queue runs from observed readiness to the libpq callback. "
             "Other queues include receive, session handoff and reply dispatch.", "",
             "| Clients | Mode | Queued % | Pool p50 | Pool p99 | PG wait p50 | PG wait p99 | "
             "PG queue p50 | PG queue p99 | Other queues p99 |",
             "| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"]
    tail = ["", "## Slowest 1% of client requests", "",
            "Mean times for the same requests, weighted equally across rounds. "
            "Outside is the signed difference between client time and the recorded server span. "
            "The last column counts requests over 15 ms across all rounds.", "",
            "| Clients | Mode | Client | Pool | PG wait | PG queue | Other queues | "
            "PG active | HTTP | Send | Outside | >15 ms |",
            "| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"]
    for count in data["connections"]:
        for name in data["variants"]:
            rows = [r for r in data["samples"] if r["connections"] == count and r["variant"] == name]
            if not rows:
                continue
            prefix = f"| {count} | {labels[name]} | "
            queued = statistics.median(100 * r["queued_requests"] / r["requests"] for r in rows)
            keys = ("pool_p50", "pool_p99", "pg_wait_p50", "pg_wait_p99", "pg_queue_p50",
                    "pg_queue_p99", "other_queue_p99")
            values = [statistics.median(r[k + "_us"] for r in rows) for k in keys]
            lines.append(prefix + f"{queued:.1f} | " + "".join(f"{v:.2f} | " for v in values).rstrip())
            keys = ["tail_client_us"] + [k + "_tail_mean_us" for k in GROUPS]
            values = [statistics.mean(r[k] for r in rows) for k in keys]
            tail.append(prefix + "".join(f"{v:.2f} | " for v in values)
                        + f"{sum(r['over_15ms'] for r in rows)} |")
    return lines + tail
