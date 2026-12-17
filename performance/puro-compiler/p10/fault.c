// Diagnostic binary only. Force one existing recovery path on demand.
#include <stdio.h>
#include <stdlib.h>

static int seen[4], forced;
int p10_force(int point) {
    ++seen[point];
    if (forced || atoi(getenv("PURO_P10_FORCE"))!=point) return 0;
    forced=point;
    return 1;
}
__attribute__((destructor)) static void events(void) {
    fprintf(stderr,"events %d %d %d %d\n",forced,seen[1],seen[2],seen[3]);
}
