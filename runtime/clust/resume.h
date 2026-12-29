#ifndef CLUST_RESUME_H
#define CLUST_RESUME_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct Request Request;
typedef uint32_t (*Resume)(void *, bool *, void *, Request *);
struct Request {
    uint64_t delay;
    void *child;
    Resume resume;
    void *result;
};

// Borrow both the registration and context until the last resume returns.
// The scheduler never releases a root or a status-8 child.
typedef struct {
    void *context;
    Resume entry;
} ResumeBinding;

_Static_assert(sizeof(Resume) == 8 && sizeof(Request) == 32 && _Alignof(Request) == 8,
               "64-bit Request layout");
_Static_assert(offsetof(Request, delay) == 0 && offsetof(Request, child) == 8 &&
               offsetof(Request, resume) == 16 && offsetof(Request, result) == 24,
               "Request field offsets");
_Static_assert(sizeof(ResumeBinding) == 16 && _Alignof(ResumeBinding) == 8 &&
               offsetof(ResumeBinding, context) == 0 && offsetof(ResumeBinding, entry) == 8,
               "borrowed registration ABI");

uint32_t clust_resume_once_v1(Request *, bool *);
uint32_t clust_resume_entry_v1(void *, bool *, void *, Request *);
void clust_runtime_root_v2(void *, bool *, void *, Resume);

#endif
