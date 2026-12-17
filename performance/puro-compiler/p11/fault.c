// Diagnostic binary only. Insert a single fault after a successful append
// once the array owns both a borrowed descriptor and a freshly built graph.
#include <stdio.h>
#include <stdlib.h>

static int mode, forced, abi, driver, built, borrowed, declined;

__attribute__((constructor)) static void init(void) {
    const char *value = getenv("PURO_P11_FORCE");
    mode = value ? atoi(value) : 0;
}

int p11_force(int point) {
    if (point == 1) ++abi;
    if (point == 2) ++driver;
    if (forced || mode != point) return 0;
    forced = point;
    return 1;
}

int p11_push(int loan) {
    if (loan) ++borrowed;
    else ++built;
    return borrowed && built && p11_force(3);
}

int p11_decline(void) {
    if (mode == 4 || (mode == 5 && !declined)) {
        ++declined;
        forced = mode;
        return 1;
    }
    return 0;
}

__attribute__((destructor)) static void events(void) {
    fprintf(stderr, "events %d %d %d %d %d %d\n", forced, abi, driver, built, borrowed, declined);
}
