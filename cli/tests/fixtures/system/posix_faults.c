// Compile the production adapter in this translation unit with three
// platform calls replaced. No failure depends on host load.
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <time.h>
#include <signal.h>
#include <stdbool.h>

static int created, joined;
static volatile sig_atomic_t owner_calls;
static bool fail_create = true;
static int fake_clock(clockid_t clock, struct timespec *out) {
    (void)clock;
    (void)out;
    errno = EIO;
    return -1;
}

static int fake_create(pthread_t *thread, const pthread_attr_t *attr,
                       void *(*entry)(void *), void *context) {
    (void)attr;
    (void)context;
    if (!entry) abort();
    ++created;
    if (fail_create) return EAGAIN;
    *thread = pthread_self();
    return 0;
}

static int fake_join(pthread_t thread, void **out) {
    (void)thread;
    (void)out;
    ++joined;
    return EINVAL;
}

#define clock_gettime fake_clock
#define pthread_create fake_create
#define pthread_join fake_join
#include "posix.c"

extern int32_t simulate_clock(uint64_t *);
extern int32_t simulate_start(void *(*)(void *), void (*)(void *), void **);
static void *entry(void *arg) { return arg; }
static void owner(void *arg) { (void)arg; ++owner_calls; }
static void stopped(int sig) {
    _Exit(sig == SIGABRT && owner_calls == 1 ? 0 : 7);
}

int main(void) {
    uint64_t now = 42;
    void *result = &now;
    if (simulate_clock(&now) != EIO || now != 42) return 1;
    if (simulate_start(entry, owner, &result) != EAGAIN || result != &now) return 2;
    if (created != 1 || joined || owner_calls) return 3;
    fail_create = false;
    if (signal(SIGABRT, stopped) == SIG_ERR) return 4;
    // Once creation succeeded the caller cannot safely recover from a
    // failed join. Returning to the owner would end the context borrow.
    simulate_start(entry, owner, &result);
    return 5;
}
