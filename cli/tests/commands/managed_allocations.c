// The fixture redirects just the generated module's allocation ABI here.
#include <stdio.h>
#include <stdlib.h>

static void *live[64];
static int calls, fail_at;

static size_t slot(void *pointer) {
    for (size_t i = 0; i < sizeof(live) / sizeof(*live); ++i) {
        if (live[i] == pointer) return i;
    }
    fprintf(stderr, "Untracked pointer or exhausted allocation ledger\n");
    exit(96);
}

void *count_realloc(void *old, size_t size) {
    size_t i = slot(old);
    if (++calls == fail_at) return NULL;
    if (!size) exit(97);
    void *result = realloc(old, size);
    if (result) live[i] = result;
    return result;
}

void count_free(void *pointer) {
    if (!pointer) return;
    live[slot(pointer)] = NULL;
    free(pointer);
}

extern int clust_test_entry(void);

int main(int argc, char **argv) {
    fail_at = argc > 1 ? atoi(argv[1]) : 0;
    int status = clust_test_entry();
    for (size_t i = 0; i < sizeof(live) / sizeof(*live); ++i) {
        if (live[i]) {
            fprintf(stderr, "Leaked allocation in slot %zu after call %d\n", i, calls);
            return 98;
        }
    }
    printf("%d\n", calls);
    return status;
}
