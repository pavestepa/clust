#ifndef CLUST_SYNC_H
#define CLUST_SYNC_H

#include <stddef.h>
#include <stdint.h>

// Private runtime ABI. Only core.sync supplies type-matched descriptors.
typedef struct {
    void *data;
    size_t len, capacity;
} ClustVector;

enum { SEND = 1, RECEIVE, WRITE, COMMIT, READ, END_READ };
enum { CLOSE = 1, LENGTH, CLOSED, DETACH, RELEASE, ATTACH, CAPACITY };
enum { CLOSED_ERROR = -15, BUSY = -12 };

uint64_t clust_std_state_v1(size_t capacity);
size_t clust_std_control_v1(uint64_t id, int32_t op, int32_t role);
int32_t clust_std_exchange_v1(ClustVector *v, uint64_t id, int32_t op);
uint64_t clust_std_atomic_new_v1(int64_t initial);
int64_t clust_std_atomic_v1(uint64_t id, int32_t op, int64_t value, int64_t next);

#endif
