#include <errno.h>
#include <stdatomic.h>
#include <sched.h>
#include <unistd.h>
#include <pthread.h>
#include "resume.h"

typedef void *(*Step)(void *);
extern size_t request_layout(int32_t);
extern void *clust_step(void *);
extern Step choose_step(int32_t);
extern int32_t launch(int32_t, void *, void **);
extern void notify(void (*)(int32_t), int32_t);
extern int32_t error_code(void);
extern int32_t read_clock(uint64_t *);

typedef struct {
    pthread_t owner;
    uint32_t calls;
    int32_t result;
} Frame;

static uint32_t resume(void *context, bool *fault, void *result, Request *next) {
    Frame *frame = context;
    if (!pthread_equal(pthread_self(), frame->owner) || result != &frame->result ||
        next->delay || next->child || next->resume || next->result) {
        *fault = true;
        return 0;
    }
    ++frame->calls;
    if (frame->calls == 1) {
        next->delay = UINT64_C(0x100000005);
        next->child = context;
        next->resume = resume;
        next->result = result;
        return 8;
    }
    *(int32_t *)result = 42;
    return 0;
}

void *host_step(void *context) {
    Frame *frame = context;
    if (pthread_equal(pthread_self(), frame->owner)) return NULL;
    ++frame->calls;
    return &frame->result;
}

int32_t host_error(void) {
    errno = EAGAIN;
    return -1;
}

extern int32_t overlap(Step, void *, void (*)(void *), void *, void **);
typedef struct {
    pthread_t owner;
    atomic_int phase;
    int32_t value;
} Transfer;

static void *receive(void *context) {
    Transfer *t = context;
    atomic_store_explicit(&t->phase, 1, memory_order_release);
    while (atomic_load_explicit(&t->phase, memory_order_acquire) == 1) sched_yield();
    if (pthread_equal(pthread_self(), t->owner) || t->value != 41) return NULL;
    ++t->value;
    return &t->value;
}

static void publish(void *context) {
    Transfer *t = context;
    while (!atomic_load_explicit(&t->phase, memory_order_acquire)) sched_yield();
    if (pthread_equal(pthread_self(), t->owner)) t->value = 41;
    atomic_store_explicit(&t->phase, 2, memory_order_release);
}

static int32_t observed;
static void record(int32_t status) { observed = status; }

int main(void) {
    const size_t layout[] = {
        sizeof(Request), _Alignof(Request), offsetof(Request, delay),
        offsetof(Request, child), offsetof(Request, resume), offsetof(Request, result)
    };
    for (int32_t i = 0; i < 6; ++i) {
        if (request_layout(i) != layout[i]) return 1;
    }
    Frame f = {pthread_self(), 0, 0};
    Request r = {99, &f, resume, &f.result};
    bool fault = false;
    if (clust_resume_once_v1(&r, &fault) != 8 || fault || f.calls != 1) return 2;
    if (r.delay != UINT64_C(0x100000005) || r.child != &f ||
        r.resume != resume || r.result != &f.result) return 3;
    if (clust_resume_once_v1(&r, &fault) != 0 || fault || f.calls != 2 || f.result != 42) return 4;
    if (clust_resume_once_v1(&r, &fault) != 0 || !fault || f.calls != 2) return 5;

    if (choose_step(0) || choose_step(1) != host_step || choose_step(2) != clust_step) return 6;
    void *result = &f;
    if (launch(0, &f, &result) != EINVAL || result != &f) return 7;
    for (int32_t i = 1; i <= 2; ++i) {
        result = NULL;
        if (launch(i, &f, &result) || result != &f.result || f.calls != 2u + (uint32_t)i) return 8;
    }
    notify(record, -7);
    notify(NULL, 12);
    if (observed != -7 || error_code() != EAGAIN) return 9;
    uint64_t first = 0, second = 0;
    if (read_clock(&first) || read_clock(&second) || !first || second < first) return 10;
    alarm(20);
    Transfer transfer = {.owner = pthread_self()};
    atomic_init(&transfer.phase, 0);
    result = &f;
    if (overlap(NULL, &transfer, publish, &transfer, &result) != EINVAL ||
        result != &f || atomic_load(&transfer.phase)) return 11;
    if (overlap(receive, &transfer, publish, &transfer, NULL) != EINVAL ||
        atomic_load(&transfer.phase)) return 12;
    if (overlap(receive, &transfer, publish, &transfer, &result) ||
        result != &transfer.value || transfer.value != 42) return 13;
    alarm(0);
    return 0;
}
