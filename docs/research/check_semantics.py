"""Small exhaustive counterexamples and equivalence checks for the proposal."""
from itertools import product


def eager(rows):
    for i, row in enumerate(rows):
        if row == "invalid":
            return "error", i
    adults = [row for row in rows if row[0] >= 18]
    return sum(active for _, active in adults)


def streaming(rows):
    count = 0
    for i, row in enumerate(rows):
        if row == "invalid":
            return "error", i
        count += row[0] >= 18 and row[1]
    return count


def histories():
    # Two clients, each with invoke, commit, reply and an optional cancel.
    for left in ("ICR", "IXCR", "ICXR", "ICRX"):
        for right in ("ICR", "IXCR", "ICXR", "ICRX"):
            yield from merge(left, right)


def merge(left, right):
    if not left and not right:
        yield []
    if left:
        for tail in merge(left[1:], right):
            yield [(0, left[0])] + tail
    if right:
        for tail in merge(left, right[1:]):
            yield [(1, right[0])] + tail


def execute(events, acknowledge_early=False):
    state = 0
    cancelled, committed, replies = set(), {}, {}
    for client, event in events:
        if event == "X":
            cancelled.add(client)
        if event == "I" and acknowledge_early:
            replies[client] = state + 1
        if event == "C" and client not in cancelled:
            state += 1
            committed[client] = state
        if event == "R" and not acknowledge_early:
            replies[client] = committed.get(client)
    return state, replies


def reference(events):
    # A commit wins exactly when it precedes the cancellation request.
    winners = [i for k, (i, event) in enumerate(events)
               if event == "C" and (i, "X") not in events[:k]]
    return len(winners), {i: winners.index(i) + 1 if i in winners else None
                          for i in range(2)}


if __name__ == "__main__":
    domain = list(product((17, 18, 255, 256), (False, True))) + ["invalid"]
    cases = [rows for n in range(5) for rows in product(domain, repeat=n)]
    assert all(eager(rows) == streaming(rows) for rows in cases)
    traces = list(histories())
    assert all(execute(t) == reference(t) for t in traces)
    failures = sum(execute(t, True) != reference(t) for t in traces)
    assert failures
    print(len(cases), "row sequences,", len(traces), "histories,",
          failures, "early acknowledgement mismatches")
