// Included in a temporary copy of the C9 counter. Compare requests by
// ordinal and both requested sizes, independent of allocator addresses.
#include <assert.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct {
    size_t previous, requested, live;
} Point;

static FILE *trace;
static int comparing;
static size_t observed, smaller, first, last;
typedef struct { size_t request, before, after; } Sample;
static Sample left_peak, right_peak, largest_gap;

__attribute__((constructor)) static void start_trace(void) {
    comparing=getenv("P10_COMPARE")!=NULL;
    trace=fopen(getenv("P10_TRACE"),comparing ? "rb" : "wb");
    assert(trace);
}

static void record(size_t previous,size_t requested,size_t live) {
    Point p={previous,requested,live};
    observed++;
    if (!comparing) {
        assert(fwrite(&p,sizeof(p),1,trace)==1);
        return;
    }
    Point old;
    assert(fread(&old,sizeof(old),1,trace)==1);
    assert(old.requested==requested && old.previous==previous && old.live>=live);
    Sample now={observed,old.live,live};
    if (old.live>left_peak.before) left_peak=now;
    if (live>right_peak.after) right_peak=now;
    if (old.live>live) {
        if (!first) first=observed;
        last=observed;
        smaller++;
        if (old.live-live>largest_gap.before-largest_gap.after) largest_gap=now;
    }
}

static void print_sample(const char *name, Sample s) {
    fprintf(stderr,"%s %zu %zu %zu\n",name,s.request,s.before,s.after);
}

__attribute__((destructor)) static void end_trace(void) {
    if (comparing) {
        assert(fgetc(trace)==EOF && feof(trace) && !ferror(trace));
        fprintf(stderr,"compared %zu %zu %zu %zu\n",observed,smaller,first,last);
        print_sample("baseline",left_peak);
        print_sample("candidate",right_peak);
        print_sample("gap",largest_gap);
    }
    assert(fclose(trace)==0);
}
