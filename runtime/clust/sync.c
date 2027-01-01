// The scheduler owns all waits. These short critical sections never call
// application code, wait on a worker, or hold a lock across suspension.
#include "sync.h"
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>

typedef struct {
    pthread_mutex_t gate;
    size_t refs, senders, receivers, readers;
    size_t capacity, head, count;
    int closed, writing;
    ClustVector queue[];
} State;

uint64_t clust_std_state_v1(size_t capacity) {
    if (!capacity || capacity > (SIZE_MAX - sizeof(State)) / sizeof(ClustVector)) return 0;
    State *s = calloc(1, sizeof(State) + capacity * sizeof(ClustVector));
    if (!s) return 0;
    if (pthread_mutex_init(&s->gate, NULL)) {
        free(s);
        return 0;
    }
    s->refs = s->senders = s->receivers = 1;
    s->capacity = capacity;
    return (uintptr_t)s;
}

// Each endpoint owns a reference until its drop hook has finished draining.
// A closed producer side still permits the consumer to drain buffered items.
size_t clust_std_control_v1(uint64_t id, int32_t op, int32_t role) {
    State *s = (State *)(uintptr_t)id;
    size_t result = 0;
    pthread_mutex_lock(&s->gate);
    switch (op) {
    case CLOSE: s->closed = 1; break;
    case CAPACITY: result = s->capacity; break;
    case LENGTH: result = s->count; break;
    case CLOSED: result = s->closed; break;
    case ATTACH:
        s->refs++;
        if (role & 1) s->senders++;
        if (role & 2) s->receivers++;
        break;
    case DETACH:
        if ((role & 1) && !--s->senders) s->closed = 1;
        if ((role & 2) && !--s->receivers) {
            s->closed = 1;
            result = s->count;
        }
        break;
    case RELEASE:
        if (!--s->refs) {
            pthread_mutex_unlock(&s->gate);
            pthread_mutex_destroy(&s->gate);
            free(s);
            return 0;
        }
        break;
    default: abort();
    }
    pthread_mutex_unlock(&s->gate);
    return result;
}

static void swap(ClustVector *a, ClustVector *b) {
    ClustVector tmp = *a;
    *a = *b;
    *b = tmp;
}

// Only core.sync can request a descriptor exchange. The element type is
// invariant for the lifetime of a State. C never allocates or frees elements.
// A read lease aliases the descriptor until END_READ in the guard's drop.
int32_t clust_std_exchange_v1(ClustVector *v, uint64_t id, int32_t op) {
    State *s = (State *)(uintptr_t)id;
    int32_t result = 0;
    pthread_mutex_lock(&s->gate);
    switch (op) {
    case SEND:
        if (s->closed) result = CLOSED_ERROR;
        else if (s->count == s->capacity) result = BUSY;
        else {
            swap(v, &s->queue[(s->head + s->count) % s->capacity]);
            s->count++;
        }
        break;
    case RECEIVE:
        if (!s->count) result = s->closed ? CLOSED_ERROR : BUSY;
        else {
            swap(v, &s->queue[s->head]);
            s->head = (s->head + 1) % s->capacity;
            s->count--;
        }
        break;
    case WRITE:
        if (s->writing || s->readers) result = BUSY;
        else {
            s->writing = 1;
            swap(v, s->queue);
        }
        break;
    case COMMIT:
        swap(v, s->queue);
        s->writing = 0;
        break;
    case READ:
        if (s->writing) result = BUSY;
        else {
            s->readers++;
            *v = s->queue[0];
        }
        break;
    case END_READ:
        *v = (ClustVector){0};
        s->readers--;
        break;
    default: abort();
    }
    pthread_mutex_unlock(&s->gate);
    return result;
}

typedef _Atomic(int64_t) Atomic;

uint64_t clust_std_atomic_new_v1(int64_t initial) {
    Atomic *cell = malloc(sizeof(Atomic));
    if (cell) atomic_init(cell, initial);
    return (uintptr_t)cell;
}

// Sequential consistency for all operations. CAS returns the observed value
// so a caller can distinguish success without a second, racing load.
int64_t clust_std_atomic_v1(uint64_t id, int32_t op, int64_t value, int64_t next) {
    Atomic *cell = (Atomic *)(uintptr_t)id;
    switch (op) {
    case 0: free(cell); return 0;
    case 1: return atomic_load(cell);
    case 2: atomic_store(cell, value); return 0;
    case 3: return atomic_exchange(cell, value);
    case 4: atomic_compare_exchange_strong(cell, &value, next); return value;
    case 5: return atomic_fetch_add(cell, value);
    case 6: return atomic_fetch_sub(cell, value);
    case 7: return atomic_fetch_and(cell, value);
    case 8: return atomic_fetch_or(cell, value);
    case 9: return atomic_fetch_xor(cell, value);
    default: abort();
    }
}
