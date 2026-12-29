#include <pthread.h>
#include "resume.h"

extern size_t binding_layout(int32_t);

typedef struct {
    pthread_t owner;
    ResumeBinding nested;
    uint32_t calls, cleanups, mode;
    int32_t result;
    bool invalid;
} State;

static bool valid(State *s, void *result, const Request *out) {
    if (!pthread_equal(s->owner, pthread_self()) || result != &s->result ||
        out->delay || out->child || out->resume || out->result) {
        s->invalid = true;
        return false;
    }
    return true;
}

static uint32_t child(void *p, bool *fault, void *result, Request *out) {
    State *s = p;
    if (!valid(s, result, out) || *fault) return 0;
    switch (++s->calls) {
        case 2: return 1; // Yield and re-enter the same retained binding.
        case 3: out->delay = 1; return 2;
        case 4:
            if (s->mode == 1) *fault = true;
            else *(int32_t *)result = 41;
            return 0;
        default: s->invalid = true; return 0;
    }
}

static uint32_t parent(void *p, bool *fault, void *result, Request *out) {
    State *s = p;
    if (!valid(s, result, out)) return 0;
    if (++s->calls == 1) {
        out->child = &s->nested;
        out->resume = clust_resume_entry_v1;
        out->result = result;
        return 8;
    }
    if (*fault != (s->mode != 0)) s->invalid = true;
    if (!*fault) ++s->result;
    ++s->cleanups;
    return 0;
}

int main(void) {
    if (binding_layout(0) != sizeof(ResumeBinding) ||
        binding_layout(1) != _Alignof(ResumeBinding) ||
        binding_layout(2) != offsetof(ResumeBinding, context) ||
        binding_layout(3) != offsetof(ResumeBinding, entry)) return 1;
    for (uint32_t mode = 0; mode < 3; ++mode) {
        State state = {.owner = pthread_self(), .mode = mode};
        state.nested = (ResumeBinding){&state, mode == 2 ? NULL : child};
        ResumeBinding root = {&state, parent};
        bool fault = false;
        clust_runtime_root_v2(&root, &fault, &state.result, clust_resume_entry_v1);
        if (state.invalid || state.cleanups != 1 || fault != (mode != 0)) return 2;
        if (state.calls != (mode == 2 ? 2u : 5u) || state.result != (mode ? 0 : 42)) return 3;
    }
    return 0;
}
