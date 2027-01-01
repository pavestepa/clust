#ifndef CLUST_NATIVE_H
#define CLUST_NATIVE_H
#include "resume.h"

void clust_runtime_root_v1(void *, bool *, void *, Resume);
int32_t clust_task_ready_v1(const void *);
void clust_task_drop_v1(void **);
void *clust_worker_packet_v1(size_t);

// v3 adds status 9. Request.child points to a transfer until submission.
// Request.result points to a pinned int64_t count, fd or negative errno.
// Reads borrow a pinned destination. Writes snapshot the source on submit.
// The owner controls the socket flags for the entire lease. A connect
// operates on an existing socket, using offset = (host IPv4 << 16) | port.
void clust_runtime_root_v3(void *, bool *, void *, Resume);
// Only the LLVM emitter uses these owned child constructors. A child
// borrows the final result from the parent and is released on status 0.
void *clust_io_frame_v3(uint32_t, const void *, const void *);
uint32_t clust_io_resume_v3(void *, bool *, void *, Request *);
enum { CLUST_RECV, CLUST_SEND, CLUST_READ_AT, CLUST_WRITE_AT,
       CLUST_WAIT_READ, CLUST_WAIT_WRITE, CLUST_ACCEPT, CLUST_CONNECT };
typedef struct {
    uint32_t op;
    int32_t fd;
    uint64_t offset;
    uint8_t *data;
    size_t length;
} ClustTransfer;
_Static_assert(sizeof(ClustTransfer) == 32 && offsetof(ClustTransfer, data) == 16,
               "64-bit transfer layout");

// Single-owner opaque values. Put and remove transfer the previous owner.
// A borrowed lookup ends at the next mutation. Drop callbacks cannot reenter.
typedef struct ClustTable ClustTable;
ClustTable *clust_table_new(void (*destroy)(void *));
void *clust_table_put(ClustTable *, int32_t, void *);
void *clust_table_get(ClustTable *, int32_t);
void *clust_table_remove(ClustTable *, int32_t);
size_t clust_table_len(ClustTable *);
void clust_table_drop(ClustTable *);

typedef struct {
    const uint8_t *input;
    size_t length;
    uint8_t *first;
    size_t first_capacity;
    uint8_t *second;
    size_t second_capacity;
    size_t used[2];
} ClustBufferFrame;
uint32_t clust_buffer_run(ClustBufferFrame *, void (*invoke)(ClustBufferFrame *));
#endif
