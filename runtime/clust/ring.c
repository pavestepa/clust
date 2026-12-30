// Kernel ABI and mapping lifetime only. Clust owns the submission and
// completion cursors, request tokens, cancellation and retention policy.
#define _GNU_SOURCE
#include <errno.h>
#include <stdint.h>
#include <stdlib.h>
#ifdef __linux__
#include <arpa/inet.h>
#include <fcntl.h>
#include <linux/io_uring.h>
#include <poll.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <unistd.h>

typedef struct {
    uint32_t *sq_head, *sq_tail, *sq_array, *sq_dropped;
    uint32_t *cq_head, *cq_tail, *cq_overflow;
    struct io_uring_cqe *events;
    uint32_t sq_mask, cq_mask;
    struct io_uring_sqe *entries;
    void *sq, *cq;
    size_t sq_size, cq_size, entries_size;
    int fd;
} Ring;
_Static_assert(sizeof(struct io_uring_cqe) == 16 && sizeof(struct sockaddr_in) == 16,
               "expected default CQE and IPv4 layout");

void clust_ring_close(void *ptr) {
    Ring *r = ptr;
    if (r->entries != MAP_FAILED) munmap(r->entries, r->entries_size);
    if (r->cq != MAP_FAILED && r->sq != r->cq) munmap(r->cq, r->cq_size);
    if (r->sq != MAP_FAILED) munmap(r->sq, r->sq_size);
    close(r->fd);
    free(r);
}

static const uint8_t codes[] = {IORING_OP_RECV, IORING_OP_SEND, IORING_OP_READ, IORING_OP_WRITE,
    IORING_OP_POLL_ADD, IORING_OP_POLL_ADD, IORING_OP_ACCEPT, IORING_OP_CONNECT, IORING_OP_ASYNC_CANCEL};

static int supported(int fd) {
    struct io_uring_probe *p = calloc(1, sizeof(*p) + 256 * sizeof(*p->ops));
    if (!p) return 0;
    int ok = syscall(SYS_io_uring_register, fd, IORING_REGISTER_PROBE, p, 256) == 0;
    for (size_t i = 0; ok && i < sizeof(codes); ++i) {
        uint8_t op = codes[i];
        ok = op < p->ops_len && p->ops[op].op == op && (p->ops[op].flags & IO_URING_OP_SUPPORTED);
    }
    free(p);
    return ok;
}

void *clust_ring_open(int *fd) {
    struct io_uring_params p = {0};
    Ring *r = calloc(1, sizeof(*r));
    if (!r) return NULL;
    r->fd = (int)syscall(SYS_io_uring_setup, 512, &p);
    if (r->fd < 0) { free(r); return NULL; }
    r->sq = r->cq = r->entries = MAP_FAILED;
    if (!(p.features & IORING_FEAT_NODROP) || !supported(r->fd)) {
        errno = EOPNOTSUPP;
        goto fail;
    }
    r->sq_size = p.sq_off.array + p.sq_entries * sizeof(uint32_t);
    r->cq_size = p.cq_off.cqes + p.cq_entries * sizeof(struct io_uring_cqe);
    r->entries_size = p.sq_entries * sizeof(*r->entries);
    int single = p.features & IORING_FEAT_SINGLE_MMAP;
    if (single && r->cq_size > r->sq_size) r->sq_size = r->cq_size;
    int prot = PROT_READ | PROT_WRITE;
    r->sq = mmap(NULL, r->sq_size, prot, MAP_SHARED, r->fd, IORING_OFF_SQ_RING);
    if (r->sq == MAP_FAILED) goto fail;
    r->cq = single ? r->sq : mmap(NULL, r->cq_size, prot, MAP_SHARED, r->fd, IORING_OFF_CQ_RING);
    if (r->cq == MAP_FAILED) goto fail;
    r->entries = mmap(NULL, r->entries_size, prot, MAP_SHARED, r->fd, IORING_OFF_SQES);
    if (r->entries == MAP_FAILED) goto fail;
    uint8_t *sq = r->sq, *cq = r->cq;
    r->sq_head = (void *)(sq + p.sq_off.head);
    r->sq_tail = (void *)(sq + p.sq_off.tail);
    r->sq_array = (void *)(sq + p.sq_off.array);
    r->sq_dropped = (void *)(sq + p.sq_off.dropped);
    r->cq_head = (void *)(cq + p.cq_off.head);
    r->cq_tail = (void *)(cq + p.cq_off.tail);
    r->cq_overflow = (void *)(cq + p.cq_off.overflow);
    r->events = (void *)(cq + p.cq_off.cqes);
    r->sq_mask = p.sq_entries - 1;
    r->cq_mask = p.cq_entries - 1;
    *fd = r->fd;
    return r;
fail: {
        int error = errno;
        clust_ring_close(r);
        errno = error;
        return NULL;
    }
}

void clust_ring_encode(void *ptr, uint32_t i, uint32_t op, int fd, uint8_t *data,
                       uint32_t len, uint64_t offset, uint64_t token) {
    Ring *r = ptr;
    struct io_uring_sqe *sqe = &r->entries[i];
    memset(sqe, 0, sizeof(*sqe));
    sqe->opcode = codes[op];
    sqe->fd = fd;
    sqe->user_data = token;
    if (op < 4) {
        sqe->addr = (uintptr_t)data;
        sqe->len = len;
        if (op == 1) sqe->msg_flags = MSG_NOSIGNAL;
        if (op >= 2) sqe->off = offset;
    } else if (op < 6) {
        sqe->poll32_events = op == 4 ? POLLIN : POLLOUT;
    } else if (op == 6) {
        sqe->accept_flags = SOCK_CLOEXEC;
    } else if (op == 7) {
        struct sockaddr_in addr = {.sin_family = AF_INET, .sin_port = htons((uint16_t)offset),
                                   .sin_addr.s_addr = htonl((uint32_t)(offset >> 16))};
        memcpy(data, &addr, sizeof(addr));
        sqe->addr = (uintptr_t)data;
        sqe->off = sizeof(addr);
    } else {
        sqe->addr = offset;
    }
}

int32_t clust_ring_enter(void *ptr, uint32_t count) {
    Ring *r = ptr;
    int n = (int)syscall(SYS_io_uring_enter, r->fd, count, 0, 0, NULL, 0);
    if (n < 0 && errno == EINTR) return 0;
    return n > 0 ? n : -1;
}
#else
// The same Clust archive sources also build on targets without Linux rings.
void *clust_ring_open(int *fd) { (void)fd; errno = ENOSYS; return NULL; }
void clust_ring_close(void *ptr) { (void)ptr; abort(); }
void clust_ring_encode(void *ptr, uint32_t i, uint32_t op, int fd, uint8_t *data,
                       uint32_t len, uint64_t offset, uint64_t token) {
    (void)ptr; (void)i; (void)op; (void)fd; (void)data; (void)len; (void)offset; (void)token;
    abort();
}
int32_t clust_ring_enter(void *ptr, uint32_t count) { (void)ptr; (void)count; abort(); }
#endif
