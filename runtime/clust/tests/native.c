#define _POSIX_C_SOURCE 200809L
#include "native.h"
#include "sync.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static int released;
static void destroy(void *p) { ++released; free(p); }
static void overflow(ClustBufferFrame *b) {
    b->used[0] = 1;
    b->used[1] = b->second_capacity + 1;
}
static void fill(ClustBufferFrame *b) {
    assert(!b->used[0] && !b->used[1]);
    b->first[0] = b->input[0];
    b->second[0] = b->input[1];
    b->used[0] = b->used[1] = 1;
}

static void service(void) {
    ClustTable *t = clust_table_new(destroy);
    enum { N = 2048 };
    void *slots[N] = {0};
    uint32_t seed = 17;
    size_t count = 0;
    int allocated = 0;
    for (int i = 0; i < 50000; ++i) {
        seed = seed * 1664525u + 1013904223u;
        uint32_t k = seed % N;
        int32_t key = k == 0 ? INT_MIN : k == 1 ? INT_MAX :
                      k < 150 ? (int32_t)k : k < 1024 ? -(int32_t)k : 999999 + (int32_t)k;
        assert(clust_table_get(t, key) == slots[k]);
        if ((seed >> 30) == 0) {
            assert(clust_table_remove(t, key) == slots[k]);
            if (slots[k]) { destroy(slots[k]); --count; }
            slots[k] = NULL;
        } else {
            int *value = malloc(sizeof(*value));
            *value = ++allocated;
            assert(clust_table_put(t, key, value) == slots[k]);
            if (slots[k]) destroy(slots[k]);
            else ++count;
            slots[k] = value;
        }
        assert(clust_table_len(t) == count);
    }
    clust_table_drop(t);
    assert(released == allocated);
    uint8_t input[] = {7, 8}, a = 0, b = 0;
    ClustBufferFrame frame = {input, 2, &a, 1, &b, 1, {0, 0}};
    assert(!clust_buffer_run(&frame, overflow));
    assert(!frame.used[0] && !frame.used[1]);
    assert(clust_buffer_run(&frame, fill) && a == 7 && b == 8);
}

typedef struct {
    int pc, fd, peer, file;
    int64_t result;
    ClustTransfer op;
    uint8_t data[4096];
} State;

static uint32_t submit(State *s, Request *req, int op, int fd, size_t count, uint64_t offset) {
    s->op = (ClustTransfer){(uint32_t)op, fd, offset, s->data, count};
    req->child = &s->op;
    req->result = &s->result;
    return 9;
}

static uint32_t io(void *ptr, bool *fault, void *result, Request *req) {
    State *s = ptr;
    assert(!*fault && !result);
    switch (s->pc++) {
    case 0:
        memcpy(s->data, "Clust", 5);
        return submit(s, req, CLUST_WRITE_AT, s->file, 5, 23);
    case 1:
        assert(s->result == 5);
        memset(s->data, 0, 5);
        return submit(s, req, CLUST_READ_AT, s->file, 4096, 24);
    case 2:
        assert(s->result == 4 && !memcmp(s->data, "lust", 4));
        return submit(s, req, CLUST_READ_AT, s->file, 4096, 28);
    case 3:
        assert(!s->result);
        return submit(s, req, CLUST_READ_AT, s->file, 4097, 0);
    case 4:
        assert(s->result == -EINVAL);
        return submit(s, req, CLUST_SEND, s->fd, 4, 0);
    case 5: {
        char buf[5];
        assert(s->result == 4 && read(s->peer, buf, sizeof(buf)) == 4 && !memcmp(buf, "lust", 4));
        assert(write(s->peer, "abc", 3) == 3);
        return submit(s, req, CLUST_WAIT_READ, s->fd, 0, 0);
    }
    case 6:
        assert(!s->result);
        return submit(s, req, CLUST_RECV, s->fd, 4096, 0);
    case 7:
        assert(s->result == 3 && !memcmp(s->data, "abc", 3));
        return submit(s, req, CLUST_RECV, -1, 1, 0);
    case 8:
        assert(s->result == -EBADF);
        return submit(s, req, CLUST_WAIT_WRITE, s->fd, 0, 0);
    case 9:
        assert(!s->result && shutdown(s->peer, SHUT_WR) == 0);
        return submit(s, req, CLUST_RECV, s->fd, 1, 0);
    default: assert(!s->result); return 0;
    }
}

// Replay the LLVM write tuple and validate snapshotting before suspension.
typedef struct { uint8_t bytes[4096]; size_t start, count; } Write;
typedef struct { int32_t count; uint8_t bytes[4096]; } Read;
typedef struct { int pc, tx, rx; Read reply; int32_t sent; } Stream;
static uint32_t stream(void *p, bool *fault, void *result, Request *req) {
    Stream *s = p;
    assert(!*fault && !result);
    if (s->pc++ == 0) {
        Write write = {.bytes = {11, 12, 13}, .start = 1, .count = 2};
        req->child = clust_io_frame_v3(1, &s->tx, &write);
        memset(&write, 0, sizeof(write));
        req->result = &s->sent;
    } else if (s->pc == 2) {
        assert(s->sent == 2);
        size_t length = 4096;
        req->child = clust_io_frame_v3(0, &s->rx, &length);
        req->result = &s->reply;
    } else if (s->pc == 3) {
        assert(s->reply.count == 2 && s->reply.bytes[0] == 12 && s->reply.bytes[1] == 13);
        for (size_t i = 2; i < 4096; ++i) assert(!s->reply.bytes[i]);
        size_t length = 0;
        req->child = clust_io_frame_v3(0, &s->rx, &length);
        req->result = &s->reply;
    } else {
        assert(!s->reply.count);
        return 0;
    }
    assert(req->child);
    req->resume = clust_io_resume_v3;
    return 3;
}

enum { WIDTH = 257 };
typedef struct {
    int count, completed, cancelled, busy, fd, peer, mode;
    uint8_t joined;
    void *tasks[WIDTH];
} Group;
typedef struct {
    Group *group;
    int pc;
    int64_t n;
    uint8_t byte;
    ClustTransfer op;
} Client;

static uint32_t receive(void *ptr, bool *fault, void *result, Request *req) {
    Client *c = ptr;
    Group *g = c->group;
    (void)result;
    if (!c->pc++) {
        c->op = (ClustTransfer){CLUST_RECV, g->fd, 0, &c->byte, 1};
        req->child = &c->op;
        req->result = &c->n;
        return 9;
    }
    if (*fault) { assert(!c->byte); ++g->cancelled; }
    else if (c->n == -EAGAIN) ++g->busy;
    else { assert(c->n == 1 && c->byte == 'X'); ++g->completed; }
    return 0;
}

static uint32_t group(void *ptr, bool *fault, void *result, Request *req) {
    Group *g = ptr;
    assert(!*fault && !result);
    int count = g->mode ? WIDTH : 2;
    if (g->count < count) {
        Client *c = calloc(1, sizeof(*c));
        c->group = g;
        *req = (Request){1, c, receive, &g->tasks[g->count++]};
        return 4;
    }
    if (g->count == count) {
        // Replace the caller's descriptor. Pending reads must retain the
        // original socket, even for an unrelated operation on the same fd.
        int other = open("/dev/null", O_RDONLY);
        assert(other >= 0 && dup2(other, g->fd) == g->fd);
        close(other);
        for (int i = 1; i < count; ++i) clust_task_drop_v1(&g->tasks[i]);
        ++g->count;
        req->delay = 1;
        return 2;
    }
    if (g->count == count + 1) {
        assert(write(g->peer, "X", 1) == 1);
        req->child = g->tasks[0];
        req->result = &g->joined;
        ++g->count;
        return 5;
    }
    return 0;
}

static void drive(void *p, Resume entry) {
    bool fault = false;
    clust_runtime_root_v3(p, &fault, NULL, entry);
    assert(!fault);
}

// Exercise overlapping leases directly. A synchronous Clust callback
// cannot suspend to allow another callback to run on the same scheduler.
static void leases(void) {
    int value = 42;
    ClustVector slot = {&value, 1, 1}, a = {0}, b = {0};
    assert(!clust_std_state_v1(0));
    assert(!clust_std_state_v1(SIZE_MAX));
    uint64_t id = clust_std_state_v1(1);
    assert(id && !clust_std_exchange_v1(&slot, id, SEND) && !slot.data);
    assert(!clust_std_exchange_v1(&a, id, READ));
    assert(!clust_std_exchange_v1(&b, id, READ));
    assert(a.data == &value && b.data == a.data);
    assert(clust_std_exchange_v1(&slot, id, WRITE) == BUSY);
    assert(!clust_std_exchange_v1(&a, id, END_READ) && !a.data);
    assert(clust_std_exchange_v1(&slot, id, WRITE) == BUSY);
    assert(!clust_std_exchange_v1(&b, id, END_READ) && !b.data);
    assert(!clust_std_exchange_v1(&slot, id, WRITE) && slot.data == &value);
    assert(clust_std_exchange_v1(&a, id, READ) == BUSY);
    assert(clust_std_exchange_v1(&b, id, WRITE) == BUSY);
    assert(!clust_std_exchange_v1(&slot, id, COMMIT));
    assert(clust_std_control_v1(id, DETACH, 3) == 1);
    assert(!clust_std_exchange_v1(&slot, id, RECEIVE) && slot.data == &value);
    clust_std_control_v1(id, RELEASE, 0);
}

int main(void) {
    leases();
    service();
    int pair[2];
    assert(!socketpair(AF_UNIX, SOCK_STREAM, 0, pair));
    Stream socket = {.tx = pair[0], .rx = pair[1]};
    drive(&socket, stream);
    assert(socket.pc == 4);
    FILE *file = tmpfile();
    assert(file);
    State state = {.fd = pair[0], .peer = pair[1], .file = fileno(file)};
    drive(&state, io);
    assert(state.pc == 11);
    fclose(file);
    close(pair[0]);
    close(pair[1]);
    for (int i = 0; i <= 1; ++i) {
        assert(!socketpair(AF_UNIX, SOCK_STREAM, 0, pair));
        Group g = {.fd = pair[0], .peer = pair[1], .mode = i};
        drive(&g, group);
        assert(g.completed == 1 && g.cancelled == (i ? 255 : 1) && g.busy == i);
        close(pair[0]);
        close(pair[1]);
    }
    puts("service, files, socket pairs, cancellation and admission passed");
}
