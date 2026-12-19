// Separate from events.c. No header or change to the requested allocation size.
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static size_t requests, bytes, live, peak, frees, attempts, blocks;

static void sample(int key) {
    task_vm_info_data_t vm = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count) != KERN_SUCCESS)
        abort();
    malloc_statistics_t stats = {0};
    malloc_zone_statistics(NULL, &stats);
    fprintf(stderr, "%d,%zu,%zu,%zu,%zu,%zu,%zu,%zu,%zu,%zu,%zu,%zu,%zu,%zu,%zu,%zu\n",
            key, requests, bytes, live, peak, blocks, stats.size_in_use, stats.size_allocated,
            (size_t)vm.resident_size, (size_t)vm.resident_size_peak, (size_t)vm.phys_footprint,
            (size_t)vm.compressed, (size_t)vm.internal, (size_t)vm.reusable, frees, attempts);
}

__attribute__((constructor)) static void start(void) {
    fprintf(stderr, "key,requests,bytes,live,peak,blocks,inuse,allocated,rss,maxrss,"
                    "footprint,compressed,internal,reusable,frees,attempts\n");
    sample(0);
}

void alias_attempt(void) { ++attempts; }
void rss_site(int key) { (void)key; }
void rss_phase(int key) { sample(key); }

void *probe_realloc(void *ptr, size_t n) {
    if (ptr) live -= malloc_size(ptr);
    else ++blocks;
    void *p = realloc(ptr, n);
    if (!p) abort();
    live += malloc_size(p);
    if (peak < live) peak = live;
    ++requests;
    bytes += n;
    if (!(requests % 131072)) sample(-1);
    return p;
}

void probe_free(void *ptr) {
    if (!ptr) return;
    ++frees;
    --blocks;
    live -= malloc_size(ptr);
    free(ptr);
}

__attribute__((destructor)) static void finish(void) { sample(-3); }
