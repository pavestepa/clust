"""Bounded model of a two-field shared edit with checked arithmetic."""
from itertools import product

LIMIT = 3


def transition(state, failed):
    requests, errors = state
    if requests == LIMIT or (failed and errors == LIMIT):
        return state, 'fault'
    return (requests + 1, errors + int(failed)), 'ok'


def packed(state, failed):
    word = state[0] * 4 + state[1]
    if word >= 12 or (failed and word % 4 == LIMIT):
        return state, 'fault'
    return divmod(word + 4 + int(failed), 4), 'ok'


def locked(state, failed, rollback):
    candidate = list(state)
    for index in range(1 + int(failed)):
        if candidate[index] == LIMIT:
            return state if rollback else tuple(candidate), 'fault'
        candidate[index] += 1
    return tuple(candidate), 'ok'


if __name__ == '__main__':
    cases = list(product(product(range(4), repeat=2), (False, True)))
    partial = torn = 0
    for before, failed in cases:
        expected = transition(before, failed)
        assert packed(before, failed) == locked(before, failed, True) == expected
        partial += locked(before, failed, False) != expected
        after, status = expected
        if status == 'ok':
            intermediate = (after[0], before[1])
            torn += intermediate not in (before, after)
    assert (partial, torn) == (3, 9)
    print(len(cases), 'transitions,', partial, 'partial failures,', torn,
          'torn snapshots with split writes')
