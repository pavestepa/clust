// Runtime v1 returns a byte. Clust currently exports 32/64-bit integers.
#include <stddef.h>
#include <stdint.h>

extern uint32_t clust_leaf_commit(uint64_t *, const uint64_t *, size_t);

uint8_t clust_shared_commit_v1(uint64_t *cell, const uint64_t *words, size_t count) {
    return (uint8_t)clust_leaf_commit(cell, words, count);
}
