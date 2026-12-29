#include <errno.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <unistd.h>

typedef int32_t (*Body)(void *, void *);
extern int32_t queue_scope(Body, void *);
extern int32_t queue_post(void *, uint64_t);
extern int32_t queue_wait(void *, const uint32_t *);
extern void queue_cancel(void *, uint32_t *);
extern void queue_close(void *);
extern uint64_t queue_waiters(void *);
extern int32_t monitor_scope(Body, void *);
extern int32_t exercise_worker(int32_t);

enum { READY, CANCELLED, CLOSED, FULL };
enum { WAITERS = 8, PRODUCERS = 4, BATCHES = 4000, HANDOFFS = 10000 };
typedef struct {
    void *monitor;
    uint32_t full;
    uint64_t value;
} Handoff;
extern void send_value(Handoff *, uint64_t);
extern uint64_t receive_value(Handoff *);

static pthread_t start(void *(*entry)(void *), void *context) {
    pthread_t thread;
    if (pthread_create(&thread, NULL, entry, context)) abort();
    return thread;
}

static void join(pthread_t thread) {
    if (pthread_join(thread, NULL)) abort();
}

static void *send_all(void *context) {
    for (uint64_t i = 1; i <= HANDOFFS; ++i) send_value(context, i);
    return NULL;
}

static int32_t handoff(void *monitor, void *context) {
    Handoff slot = {.monitor = monitor};
    pthread_t sender = start(send_all, &slot);
    for (uint64_t i = 1; i <= HANDOFFS; ++i) {
        if (receive_value(&slot) != i) abort();
    }
    join(sender);
    if (slot.full) abort();
    return *(int32_t *)context;
}

static int32_t early(void *queue, void *context) {
    (void)context;
    uint32_t token = 0;
    if (queue_post(queue, 0) || queue_post(queue, 2)) return 1;
    queue_cancel(queue, &token);
    queue_cancel(queue, &token);
    if (queue_wait(queue, &token) != CANCELLED) return 2;
    queue_close(queue);
    queue_close(queue);
    if (queue_post(queue, 1) != CLOSED || queue_wait(queue, &token) != CANCELLED) return 3;
    if (queue_wait(queue, NULL) != READY || queue_wait(queue, NULL) != READY ||
        queue_wait(queue, NULL) != CLOSED) return 4;
    return 0;
}

static int32_t saturation(void *queue, void *context) {
    (void)context;
    if (queue_post(queue, UINT64_MAX) || queue_post(queue, 1) != FULL) return 1;
    if (queue_wait(queue, NULL) != READY || queue_post(queue, 2) != FULL) return 2;
    if (queue_post(queue, 1) != READY || queue_post(queue, 1) != FULL) return 3;
    return EIO;
}

typedef struct {
    void *queue;
    uint32_t token;
    int32_t status;
    uint64_t received;
} Reader;

static void *once(void *context) {
    Reader *r = context;
    r->status = queue_wait(r->queue, &r->token);
    return NULL;
}

// Observe the protected waiter count instead of making timing assumptions.
static void await_count(void *queue, uint64_t n) {
    while (queue_waiters(queue) != n) sched_yield();
}

static int32_t selective(void *queue, void *context) {
    (void)context;
    pthread_t threads[WAITERS];
    Reader readers[WAITERS] = {0};
    for (int i = 0; i < WAITERS; ++i) {
        readers[i].queue = queue;
        threads[i] = start(once, &readers[i]);
    }
    await_count(queue, WAITERS);
    queue_cancel(queue, &readers[0].token);
    join(threads[0]);
    if (readers[0].status != CANCELLED) abort();
    await_count(queue, WAITERS - 1);
    if (queue_post(queue, 1)) abort();
    await_count(queue, WAITERS - 2);
    if (queue_post(queue, 3)) abort();
    await_count(queue, WAITERS - 5);
    queue_close(queue);
    unsigned ready = 0, closed = 0;
    for (int i = 1; i < WAITERS; ++i) {
        join(threads[i]);
        ready += readers[i].status == READY;
        closed += readers[i].status == CLOSED;
    }
    return ready == 4 && closed == WAITERS - 5 && !queue_waiters(queue) ? 0 : 1;
}

static void *produce(void *queue) {
    for (int i = 0; i < BATCHES; ++i) {
        if (queue_post(queue, 1 + i % 3)) abort();
    }
    return NULL;
}

static void *consume(void *context) {
    Reader *r = context;
    while ((r->status = queue_wait(r->queue, &r->token)) == READY) ++r->received;
    return NULL;
}

static int32_t contention(void *queue, void *context) {
    (void)context;
    Reader readers[WAITERS] = {0};
    pthread_t writers[PRODUCERS], workers[WAITERS];
    for (int i = 0; i < WAITERS; ++i) {
        readers[i].queue = queue;
        workers[i] = start(consume, &readers[i]);
    }
    await_count(queue, WAITERS);
    for (int i = 0; i < PRODUCERS; ++i) writers[i] = start(produce, queue);
    for (int i = 0; i < WAITERS / 2; ++i) queue_cancel(queue, &readers[i].token);
    for (int i = 0; i < PRODUCERS; ++i) join(writers[i]);
    queue_close(queue);
    uint64_t total = 0, expected = 0;
    for (int i = 0; i < WAITERS; ++i) {
        join(workers[i]);
        if (readers[i].status != (i < WAITERS / 2 ? CANCELLED : CLOSED)) abort();
        total += readers[i].received;
    }
    for (int i = 0; i < BATCHES; ++i) expected += 1 + i % 3;
    return total == expected * PRODUCERS && !queue_waiters(queue) ? 0 : 1;
}

// Race closure against publication. Only accepted batches can be drained.
typedef struct {
    void *queue;
    atomic_uint started;
    uint64_t accepted;
} Publisher;

static void *publish_until_closed(void *context) {
    Publisher *p = context;
    if (queue_post(p->queue, 1) != READY) abort();
    p->accepted = 1;
    atomic_store(&p->started, 1);
    for (int i = 0; i < BATCHES; ++i) {
        uint64_t count = 1 + i % 3;
        int32_t result = queue_post(p->queue, count);
        if (result == CLOSED) break;
        if (result != READY) abort();
        p->accepted += count;
    }
    return NULL;
}

static int32_t concurrent_close(void *queue, void *context) {
    (void)context;
    Publisher p = {.queue = queue};
    atomic_init(&p.started, 0);
    pthread_t writer = start(publish_until_closed, &p);
    while (!atomic_load(&p.started)) sched_yield();
    queue_close(queue);
    join(writer);
    for (uint64_t i = 0; i < p.accepted; ++i) {
        if (queue_wait(queue, NULL) != READY) return 1;
    }
    if (queue_wait(queue, NULL) != CLOSED || queue_post(queue, 1) != CLOSED) return 2;
    return 0;
}

int main(void) {
    alarm(60);
    int32_t status = EIO;
    if (monitor_scope(NULL, NULL) != EINVAL || queue_scope(NULL, NULL) != EINVAL) return 1;
    if (monitor_scope(handoff, &status) != EIO) return 2;
    if (queue_scope(early, NULL)) return 3;
    if (queue_scope(saturation, NULL) != EIO) return 4;
    for (int i = 0; i < 32; ++i) {
        if (queue_scope(selective, NULL)) return 5;
        if (queue_scope(concurrent_close, NULL)) return 7;
        for (int mode = READY; mode <= CLOSED; ++mode) {
            if (exercise_worker(mode)) return 8;
        }
    }
    if (queue_scope(contention, NULL)) return 6;
    alarm(0);
    return 0;
}
