// Synthetic phase 1 returns a buffer. Phase 2 grows that buffer, allocates
// through the guarded seed, then hits the same peak twice. Only the first
// set of live versions can enter the attribution table.
#include <stdint.h>
#include <stddef.h>

void p9_enter(uint32_t);
void p9_leave(uint32_t);
void *p9_realloc(void *,size_t);
void *p9_seed(uint32_t,size_t);
void p9_free(void *);

int main(void) {
    p9_enter(1);
    p9_enter(3);
    void *a = p9_realloc(NULL,10);
    p9_leave(3);
    p9_leave(1);
    p9_enter(2);
    void *b = p9_seed(5,20);
    p9_enter(4);
    a = p9_realloc(a,30);
    a = p9_realloc(a,10);
    p9_free(b);
    a = p9_realloc(a,50);
    p9_free(a);
    p9_free(NULL);
    p9_leave(4);
    p9_leave(2);
    return 0;
}
