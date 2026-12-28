// Diagnostic bindings for differential tests. Production objects are never patched.
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#ifdef TRACE
extern uint64_t ENTRY(const uint8_t *, size_t);
static size_t allocation, fail, active;

int32_t visit(int32_t v) {
    printf("visit %" PRId32 "\n", v);
    return 0;
}

void *watch_realloc(void *old, size_t size) {
    ++allocation;
    int fresh = old == NULL;
    printf("request %zu %d %zu\n", allocation, fresh, size);
    if (allocation == fail) return NULL;
    void *p = realloc(old, size);
    if (!p) exit(3);
    active += fresh;
    return p;
}

void watch_free(void *p) {
    printf("free %d\n", p != NULL);
    if (p) --active;
    free(p);
}

_Noreturn void watch_abort(void) {
    printf("fault %zu\n", active);
    exit(101);
}

int main(int argc, char **argv) {
    uint8_t data[65536];
    if (argc != 2) return 2;
    fail = strtoul(argv[1], NULL, 10);
    size_t n = fread(data, 1, sizeof(data), stdin);
    if (ferror(stdin) || n == sizeof(data)) return 2;
    uint64_t value = ENTRY(data, n);
    printf("result %" PRIu64 " %zu\n", value, active);
    return active ? 4 : 0;
}
#else
struct words {
    const uint16_t *data;
    size_t length, capacity;
};

typedef uint64_t (*reader)(void *, const struct words *);
typedef uint64_t (*application)(const uint8_t *, size_t);

// Call across a translation unit boundary. Keep dispatch out of the measured
// reduction and pass the same descriptor for static and dynamic size probes.
uint64_t sample_words(reader reduce, const uint16_t *input, const size_t *lengths,
                      size_t count, size_t repeat) {
    uint8_t fault = 0;
    uint64_t result = 0;
    for (size_t j = 0; j < repeat; ++j) {
        for (size_t i = 0; i < count; ++i) {
            struct words arg = {input, lengths[i], lengths[i]};
            result += reduce(&fault, &arg);
            if (fault) abort();
        }
    }
    return result;
}

uint64_t sample_app(application f, const uint8_t *input, size_t size, size_t repeat) {
    uint64_t result = 0;
    for (size_t i = 0; i < repeat; ++i) result += f(input, size);
    return result;
}
#endif
