#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

extern uint64_t kernel(uint64_t seed, uint64_t rounds);

static uint64_t now_ns(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC_RAW, &t)) abort();
    return (uint64_t)t.tv_sec * UINT64_C(1000000000) + (uint64_t)t.tv_nsec;
}

int main(int argc, char **argv) {
    if (argc == 1) {
        uint64_t seed, rounds;
        while (scanf("%" SCNu64 " %" SCNu64, &seed, &rounds) == 2)
            printf("%" PRIu64 "\n", kernel(seed, rounds));
        return ferror(stdin) ? 1 : 0;
    }
    if (argc != 3) return 2;
    uint64_t seed = strtoull(argv[1], NULL, 0);
    uint64_t rounds = strtoull(argv[2], NULL, 0);
    uint64_t start = now_ns();
    uint64_t result = kernel(seed, rounds);
    uint64_t elapsed = now_ns() - start;
    printf("%" PRIu64 " %" PRIu64 "\n", result, elapsed);
    return 0;
}
