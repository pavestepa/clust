"""Independent output oracles for the single-byte workload selectors."""
from math import isqrt


def stream(n):
    x = 1234567
    for _ in range(n):
        x = (x * 1664525 + 1013904223) & 0xFFFFFFFF
        yield x


def histogram(n):
    bins = [0] * 256
    for x in stream(n):
        bins[x >> 24] += 1
    return bins


def sieve(n):
    # Include even numbers and cross off multiples with strided slices.
    primes = bytearray([1]) * (n + 1)
    primes[:2] = bytes(2)
    for i in range(2, isqrt(n) + 1):
        if primes[i]:
            primes[i * i::i] = bytes(1 + (n - i * i) // i)
    return [primes.count(1)]


def distance(n):
    # Myers' bit-vector recurrence, with Python integers spanning the pattern.
    m = n + 17
    masks = [0] * 97
    for j in range(m):
        masks[(j * j + 13 * j + 17) % 97] |= 1 << j
    top = 1 << (m - 1)
    pv, mv, score = ~0, 0, m
    for i in range(n):
        equal = masks[(i * i + 5 * i + 2) % 89]
        xv = equal | mv
        xh = (((equal & pv) + pv) ^ pv) | equal
        ph, mh = mv | ~(xh | pv), pv & xh
        score += bool(ph & top) - bool(mh & top)
        ph, mh = (ph << 1) | 1, mh << 1
        pv, mv = mh | ~(xv | ph), ph & xv
    return [score]


def radix(n):
    return [sum(x * (i % 1021 + 1) for i, x in enumerate(sorted(stream(n))))]


CASES = {
    "sieve": (sieve, (1, 1009, 16000000), 16001000),
    "distance": (distance, (0, 113, 4800), 4801),
    "histogram": (histogram, (0, 517, 24000000), 24000001),
    "radix": (radix, (0, 1009, 1048576), 1048577),
}


def oracle(name, index):
    function, sizes, edit = CASES[name]
    values = function(sizes[index] if index < 3 else edit)
    return ("\n".join(map(str, values)) + "\n").encode()
