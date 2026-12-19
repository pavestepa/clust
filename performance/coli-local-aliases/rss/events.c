// Untimed diagnostic. The header changes size classes, so never use this run for RSS.
#include <CommonCrypto/CommonDigest.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef union {
    max_align_t alignment;
    struct { uint32_t id, size, stage, site; } info;
} Header;

static uint32_t requests, frees, attempts, stage, peak_request;
static size_t bytes, live, peak, owners[128], at_peak[128];
static uint32_t site;
static size_t slots[4], peak_slots[4], counts[4], peak_counts[4];
static CC_SHA256_CTX digest;
static uint32_t events[16384][2];
static size_t used;

__attribute__((constructor)) static void start(void) {
    CC_SHA256_Init(&digest);
    fprintf(stderr, "stage,key,requests,live,peak\n");
}

static void flush(void) {
    CC_SHA256_Update(&digest, events, (CC_LONG)(used * sizeof(events[0])));
    used = 0;
}

// A fresh request references 0. Resizes and frees reference the last request
// that produced that buffer. Addresses and allocator rounding never enter the hash.
static void record(Header *h, uint32_t size) {
    if (h) {
        live -= h->info.size;
        owners[h->info.stage] -= h->info.size;
        slots[h->info.site] -= h->info.size;
        --counts[h->info.site];
    }
    events[used][0] = h ? h->info.id : 0;
    events[used++][1] = size;
    if (used == sizeof(events) / sizeof(events[0])) flush();
}

void alias_attempt(void) { ++attempts; }
void rss_site(uint32_t key) { site = key; }

void rss_phase(int key) {
    if (++stage >= sizeof(owners) / sizeof(owners[0])) abort();
    fprintf(stderr, "%u,%d,%u,%zu,%zu\n", stage, key, requests, live, peak);
}

void *probe_realloc(void *ptr, size_t n) {
    if (n >= UINT32_MAX || requests == UINT32_MAX) abort();
    Header *h = ptr ? (Header *)ptr - 1 : NULL;
    record(h, (uint32_t)n);
    h = realloc(h, sizeof(*h) + n);
    if (!h) abort();
    h->info.id = ++requests;
    h->info.size = (uint32_t)n;
    h->info.stage = stage;
    h->info.site = site;
    bytes += n;
    live += n;
    owners[stage] += n;
    slots[site] += n;
    ++counts[site];
    if (live > peak) {
        peak = live;
        peak_request = requests;
        memcpy(at_peak, owners, (stage + 1) * sizeof(size_t));
        memcpy(peak_slots, slots, sizeof(slots));
        memcpy(peak_counts, counts, sizeof(counts));
    }
    return h + 1;
}

void probe_free(void *ptr) {
    if (!ptr) return;
    Header *h = (Header *)ptr - 1;
    record(h, UINT32_MAX);
    ++frees;
    free(h);
}

__attribute__((destructor)) static void finish(void) {
    uint8_t hash[CC_SHA256_DIGEST_LENGTH];
    flush();
    CC_SHA256_Final(hash, &digest);
    for (unsigned i = 1; i < 4; ++i)
        fprintf(stderr, "site,%u,%zu,%zu\n", i, peak_counts[i], peak_slots[i]);
    fprintf(stderr, "end,%u,%u,%zu,%zu,%u,%zu,%u,", requests, frees, bytes,
            peak, peak_request, live, attempts);
    for (size_t i = 0; i < sizeof(hash); ++i) fprintf(stderr, "%02x", hash[i]);
    fprintf(stderr, "\npeak");
    for (uint32_t i = 0; i <= stage; ++i) fprintf(stderr, ",%zu", at_peak[i]);
    fprintf(stderr, "\n");
}
