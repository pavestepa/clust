// Inject failures at each step of monitor construction. Destruction uses
// the platform functions so that an invalid cleanup is observable.
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>

static int mutex_error, cond_error;
static unsigned mutex_calls, cond_calls, mutex_drops, cond_drops, body_calls;

static int test_mutex_init(pthread_mutex_t *mutex, const pthread_mutexattr_t *attr) {
    ++mutex_calls;
    return mutex_error ? mutex_error : pthread_mutex_init(mutex, attr);
}

static int test_cond_init(pthread_cond_t *cond, const pthread_condattr_t *attr) {
    ++cond_calls;
    return cond_error ? cond_error : pthread_cond_init(cond, attr);
}

static int test_mutex_destroy(pthread_mutex_t *mutex) {
    ++mutex_drops;
    return pthread_mutex_destroy(mutex);
}

static int test_cond_destroy(pthread_cond_t *cond) {
    ++cond_drops;
    return pthread_cond_destroy(cond);
}

#define pthread_mutex_init test_mutex_init
#define pthread_cond_init test_cond_init
#define pthread_mutex_destroy test_mutex_destroy
#define pthread_cond_destroy test_cond_destroy
#include "posix.c"

typedef int32_t (*Body)(void *, void *);
extern int32_t monitor_scope(Body, void *);
extern int32_t queue_scope(Body, void *);

static int32_t fail_body(void *handle, void *context) {
    if (!handle || context != &body_calls) abort();
    ++body_calls;
    return EIO;
}

static int check_scope(int32_t (*scope)(Body, void *)) {
    mutex_calls = cond_calls = mutex_drops = cond_drops = body_calls = 0;
    mutex_error = EAGAIN;
    if (scope(fail_body, &body_calls) != EAGAIN) return 1;
    if (mutex_calls != 1 || cond_calls || mutex_drops || cond_drops || body_calls) return 2;
    mutex_error = 0;
    cond_error = ENOMEM;
    if (scope(fail_body, &body_calls) != ENOMEM) return 3;
    if (mutex_calls != 2 || cond_calls != 1 || mutex_drops != 1 || cond_drops || body_calls) return 4;
    cond_error = 0;
    if (scope(fail_body, &body_calls) != EIO) return 5;
    if (mutex_calls != 3 || cond_calls != 2 || mutex_drops != 2 || cond_drops != 1 ||
        body_calls != 1) return 6;
    return 0;
}

int main(void) {
    int status = check_scope(monitor_scope);
    if (status) return status;
    return check_scope(queue_scope);
}
