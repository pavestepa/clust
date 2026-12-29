#include <stdint.h>
#include <pthread.h>
#include <unistd.h>

extern void add_many(uint64_t *, uint32_t);
extern void retry_many(uint64_t *, uint32_t);
extern void publish_many(uint32_t *, uint64_t *, uint64_t);
extern int32_t receive_many(uint32_t *, const uint64_t *, uint64_t);

enum { WORKERS = 4, ITERATIONS = 20000 };
static uint64_t counter, payload;
static uint32_t flag;

static void *increment(void *arg) {
    add_many(arg, ITERATIONS);
    retry_many(arg, ITERATIONS);
    return arg;
}

static void *publish(void *arg) {
    publish_many(&flag, arg, ITERATIONS);
    return arg;
}

int main(void) {
    alarm(45);
    pthread_t workers[WORKERS];
    for (unsigned i = 0; i < WORKERS; ++i) {
        if (pthread_create(&workers[i], NULL, increment, &counter)) return 1;
    }
    void *result = NULL;
    for (unsigned i = 0; i < WORKERS; ++i) {
        if (pthread_join(workers[i], &result) || result != &counter) return 2;
    }
    if (counter != 2 * WORKERS * ITERATIONS) return 3;
    if (pthread_create(&workers[0], NULL, publish, &payload)) return 4;
    if (receive_many(&flag, &payload, ITERATIONS)) return 5;
    if (pthread_join(workers[0], &result) || result != &payload) return 6;
    if (flag || payload != ITERATIONS) return 7;
    alarm(0);
    return 0;
}
