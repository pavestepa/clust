// Test only the linked Clust object. Substitute allocator hooks at IR level.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

extern uint64_t world(const uint8_t *, size_t);
extern uint64_t kv(const uint8_t *, size_t);
extern uint64_t updates(const uint8_t *, size_t);
static size_t attempts, releases;
static int mode;

void *lab_alloc(void *old, size_t n) {
    ++attempts;
    int fail = (mode == 1 && attempts == 1) || (mode == 2) ||
               (mode == 3 && (attempts == 1 || attempts >= 4));
    printf("alloc %zu %d\n", n, fail);
    return fail ? NULL : realloc(old, n);
}

void lab_free(void *p) {
    if (p) {
        ++releases;
        printf("free\n");
    }
    free(p);
}

_Noreturn void lab_abort(void) {
    printf("abort %zu %zu\n", attempts, releases);
    exit(97);
}

int main(int argc, char **argv) {
    if (argc != 2) return 98;
    mode = atoi(argv[1]);
    uint8_t input[2 * 4097 + 1];
    for (size_t i = 0; i < sizeof input; ++i) input[i] = (uint8_t)(i * 11 + 57);
    uint64_t result = KERNEL(input, sizeof input);
    printf("ok %llu %zu %zu\n", (unsigned long long)result, attempts, releases);
    return 0;
}
