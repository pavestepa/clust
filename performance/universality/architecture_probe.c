// Diagnostic only. Call a separately compiled Clust reduction on prepared
// input to separate accumulator work from array construction and cleanup.
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>

struct words {
    const uint16_t *data;
    size_t length, capacity;
};

extern uint64_t reduce_words(void **fault, const struct words *items);

uint64_t repeat_words(const uint16_t *data, size_t length, size_t repetitions) {
    const struct words input = {data, length, length};
    void *fault = NULL;
    uint64_t result = 0;
    for (size_t i = 0; i < repetitions; ++i) {
        result += reduce_words(&fault, &input);
        if (fault) abort();
    }
    return result;
}
