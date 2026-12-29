#include <errno.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <unistd.h>

extern int32_t exercise_key(void *, int32_t);
extern int32_t bind_value(void *, void *);
extern void *get_value(void *);
extern void *take_value(void *);
extern void mark_exit(uint32_t *);

enum { WORKERS = 8, ROUNDS = 32 };
typedef struct {
    void *key;
    pthread_t owner;
    uint32_t cleanups;
    int remove;
} Slot;
static atomic_int ready;
static uint32_t exits;

void verify_teardown(void *p) {
    Slot *s = p;
    if (!pthread_equal(s->owner, pthread_self()) || get_value(s->key) || s->cleanups++) abort();
    mark_exit(&exits);
}

static void install(Slot *slot) {
    slot->owner = pthread_self();
    if (get_value(slot->key) || bind_value(slot->key, NULL) != EINVAL ||
        bind_value(slot->key, slot) || bind_value(slot->key, &exits) != EBUSY ||
        get_value(slot->key) != slot) abort();
}

static void *worker(void *p) {
    Slot *slot = p;
    install(slot);
    atomic_fetch_add(&ready, 1);
    while (atomic_load(&ready) < WORKERS) sched_yield();
    if (get_value(slot->key) != slot) abort();
    if (slot->remove && (take_value(slot->key) != slot || take_value(slot->key))) abort();
    return p;
}

int32_t host_key_body(void *key, void *context) {
    Slot *owner = context;
    owner->key = key;
    install(owner);
    Slot slots[WORKERS] = {0};
    pthread_t threads[WORKERS];
    atomic_store(&ready, 0);
    for (unsigned i = 0; i < WORKERS; ++i) {
        slots[i].key = key;
        slots[i].remove = i % 2;
        if (pthread_create(&threads[i], NULL, worker, &slots[i])) abort();
    }
    for (unsigned i = 0; i < WORKERS; ++i) {
        void *result = NULL;
        if (pthread_join(threads[i], &result) || result != &slots[i] ||
            slots[i].cleanups != 1u - (unsigned)slots[i].remove) abort();
    }
    if (get_value(key) != context) abort();
    return owner->remove ? 0 : EIO;
}

int main(void) {
    alarm(45);
    if (exercise_key(NULL, 1) != EINVAL || exercise_key(NULL, 2) != EINVAL) return 1;
    for (unsigned i = 0; i < ROUNDS; ++i) {
        Slot owner = {.remove = i % 2};
        int32_t status = exercise_key(&owner, 0);
        if (status != (owner.remove ? 0 : EIO) || owner.cleanups != 1) return 2;
    }
    if (exits != ROUNDS * (WORKERS / 2 + 1)) return 3;
    alarm(0);
    return 0;
}
