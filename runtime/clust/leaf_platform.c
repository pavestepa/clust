// Process storage and pthread layout stay on the platform side of the ABI.
#define _POSIX_C_SOURCE 200809L
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>

_Static_assert(sizeof(uintptr_t) == 8, "leaf runtime requires 64-bit addresses");
_Static_assert(8 % _Alignof(pthread_mutex_t) == 0, "mutex must fit the lane alignment");

uintptr_t *clust_leaf_text_head(void) {
    static uintptr_t head;
    return &head;
}

size_t clust_leaf_mutex_size(void) {
    return sizeof(pthread_mutex_t);
}

void clust_leaf_mutex_init(void *lock) {
    if (pthread_mutex_init(lock, NULL)) abort();
}

void clust_leaf_mutex_lock(void *lock) {
    if (pthread_mutex_lock(lock)) abort();
}

void clust_leaf_mutex_unlock(void *lock) {
    if (pthread_mutex_unlock(lock)) abort();
}

void clust_leaf_mutex_destroy(void *lock) {
    if (pthread_mutex_destroy(lock)) abort();
}
