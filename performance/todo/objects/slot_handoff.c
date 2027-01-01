// Exercise the generated storage helpers independently of the HTTP transport.
// Each worker releases the previous worker's allocations after a barrier.
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <string.h>

extern int fixture(void);
extern unsigned char *take_bytes(uint64_t);
extern void drop_bytes(unsigned char *);
extern uint64_t free_bits(void);

enum { WORKERS = 4, COUNT = 21, ROUNDS = 256 };
static unsigned char *rows[WORKERS][COUNT];
static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t ready = PTHREAD_COND_INITIALIZER;
static unsigned arrived, generation;

static void barrier(void) {
    assert(pthread_mutex_lock(&mutex) == 0);
    unsigned phase = generation;
    if (++arrived == WORKERS) {
        arrived = 0;
        generation++;
        assert(pthread_cond_broadcast(&ready) == 0);
    } else {
        while (generation == phase) assert(pthread_cond_wait(&ready, &mutex) == 0);
    }
    assert(pthread_mutex_unlock(&mutex) == 0);
}

static void *worker(void *arg) {
    unsigned id = *(unsigned *)arg;
    unsigned other = (id + 1) % WORKERS;
    for (unsigned r = 0; r < ROUNDS; r++) {
        for (unsigned i = 0; i < COUNT; i++) {
            size_t n = i == COUNT - 1 ? 129 : 128;
            rows[id][i] = take_bytes(n);
            assert(rows[id][i]);
            memset(rows[id][i], (unsigned char)(r + id * COUNT + i), n);
        }
        barrier();
        for (unsigned i = 0; i < COUNT; i++) {
            size_t n = i == COUNT - 1 ? 129 : 128;
            unsigned char *data = rows[other][i];
            for (size_t j = 0; j < n; j++)
                assert(data[j] == (unsigned char)(r + other * COUNT + i));
            drop_bytes(data);
        }
        barrier();
    }
    return NULL;
}

int main(void) {
    assert(fixture() == 0 && free_bits() == UINT64_MAX);
    pthread_t threads[WORKERS];
    unsigned ids[WORKERS];
    for (unsigned i = 0; i < WORKERS; i++) {
        ids[i] = i;
        assert(pthread_create(&threads[i], NULL, worker, &ids[i]) == 0);
    }
    for (unsigned i = 0; i < WORKERS; i++) assert(pthread_join(threads[i], NULL) == 0);
    assert(free_bits() == UINT64_MAX);
    return 0;
}
