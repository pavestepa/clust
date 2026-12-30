// Keep errno, clock IDs, struct timespec and pthread_t in platform headers.
// This adapter has no scheduler state and never retains a caller's context.
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <time.h>

int32_t clust_posix_errno_v1(void) {
    return errno;
}

// Return a positive error code. Do not modify the output on failure.
int32_t clust_posix_monotonic_ns_v1(uint64_t *out) {
    if (!out) return EINVAL;
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) != 0) return errno;
    const uint64_t scale = UINT64_C(1000000000);
    if (now.tv_sec < 0 || (uint64_t)now.tv_sec > (UINT64_MAX - (uint64_t)now.tv_nsec) / scale)
        return EOVERFLOW;
    *out = (uint64_t)now.tv_sec * scale + (uint64_t)now.tv_nsec;
    return 0;
}

// A successful create must be joined before releasing the caller's borrow.
// Cancellation and detached entry points are outside this synchronous ABI.
int32_t clust_posix_with_worker_v1(void *(*entry)(void *), void *context,
                                   void (*during)(void *), void *owner, void **result) {
    if (!entry || !result) return EINVAL;
    pthread_t thread;
    int status = pthread_create(&thread, NULL, entry, context);
    if (status != 0) return status;
    // A successful start retains the entry and context during this callback.
    // The owner can publish input or wait for a worker notification.
    if (during) during(owner);
    void *value = NULL;
    if (pthread_join(thread, &value) != 0) abort();
    *result = value;
    return 0;
}

int32_t clust_posix_scoped_thread_v1(void *(*entry)(void *), void *context, void **result) {
    return clust_posix_with_worker_v1(entry, context, NULL, NULL, result);
}

// Do not expose the size or representation of pthread_key_t to Clust.
int32_t clust_posix_key_create_v1(void (*cleanup)(void *), int32_t (*body)(void *, void *), void **out) {
    if (!cleanup || !body || !out) return EINVAL;
    pthread_key_t *key = malloc(sizeof(*key));
    if (!key) return ENOMEM;
    int status = pthread_key_create(key, cleanup);
    if (status) {
        free(key);
        return status;
    }
    *out = key;
    return 0;
}

void *clust_posix_key_get_v1(void *key) {
    return pthread_getspecific(*(pthread_key_t *)key);
}

int32_t clust_posix_key_bind_v1(void *key, void *value) {
    if (!value) return EINVAL;
    if (clust_posix_key_get_v1(key)) return EBUSY;
    return pthread_setspecific(*(pthread_key_t *)key, value);
}

void *clust_posix_key_take_v1(void *key) {
    void *value = clust_posix_key_get_v1(key);
    // Never return an owner if the OS could still run its destructor.
    if (value && pthread_setspecific(*(pthread_key_t *)key, NULL)) abort();
    return value;
}

void clust_posix_key_delete_v1(void *key) {
    if (clust_posix_key_get_v1(key) || pthread_key_delete(*(pthread_key_t *)key)) abort();
    free(key);
}

// A condition always waits on its own mutex. Keep both opaque pthread
// objects at stable addresses until all users have joined.
typedef struct {
    pthread_mutex_t lock;
    pthread_cond_t changed;
} ClustMonitor;

static int32_t monitor_create(void **out) {
    ClustMonitor *m = malloc(sizeof(*m));
    if (!m) return ENOMEM;
    int status = pthread_mutex_init(&m->lock, NULL);
    if (!status) {
        status = pthread_cond_init(&m->changed, NULL);
        if (status && pthread_mutex_destroy(&m->lock)) abort();
    }
    if (status) {
        free(m);
        return status;
    }
    *out = m;
    return 0;
}

int32_t clust_posix_monitor_create_v1(int32_t (*body)(void *, void *), void **out) {
    if (!body || !out) return EINVAL;
    return monitor_create(out);
}

void *clust_gate_new(void) {
    void *gate = NULL;
    return monitor_create(&gate) ? NULL : gate;
}

// A synchronization failure invalidates the ownership contract. Never
// continue past a failed lock, a lost notification or an incomplete drain.
void clust_posix_monitor_destroy_v1(void *monitor) {
    ClustMonitor *m = monitor;
    if (pthread_cond_destroy(&m->changed) || pthread_mutex_destroy(&m->lock)) abort();
    free(m);
}

void clust_posix_lock_v1(void *monitor) {
    ClustMonitor *m = monitor;
    if (pthread_mutex_lock(&m->lock)) abort();
}

void clust_posix_unlock_v1(void *monitor) {
    ClustMonitor *m = monitor;
    if (pthread_mutex_unlock(&m->lock)) abort();
}

void clust_posix_wait_v1(void *monitor) {
    ClustMonitor *m = monitor;
    if (pthread_cond_wait(&m->changed, &m->lock)) abort();
}

void clust_posix_signal_v1(void *monitor) {
    ClustMonitor *m = monitor;
    if (pthread_cond_signal(&m->changed)) abort();
}

void clust_posix_broadcast_v1(void *monitor) {
    ClustMonitor *m = monitor;
    if (pthread_cond_broadcast(&m->changed)) abort();
}
