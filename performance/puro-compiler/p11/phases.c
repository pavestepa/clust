// Extend the P9 peak counter with disjoint windows inside Checked.emit.
// Preserve its original phase attribution and allocator semantics.
#define p9_enter track_enter
#define p9_leave track_leave
#define p9_realloc track_resize
#define p9_seed track_seed
#include "../p9/peak.c"
#undef p9_enter
#undef p9_leave
#undef p9_realloc
#undef p9_seed

static size_t stage, first_request, initial, cumulative, maximum, builders, lowers, prunes;

static void start(size_t id) {
    assert(!stage);
    stage = id;
    first_request = requests;
    initial = maximum = live;
    cumulative = total;
    builders = lowers = prunes = 0;
}

static void end(size_t id) {
    assert(stage == id);
    fprintf(stderr, "W %zu %zu %zu %zu %zu %zu %zu %zu %zu %zu\n", id,
            first_request, requests, total - cumulative, initial, maximum, live,
            builders, lowers, prunes);
    stage = 0;
}

void p9_enter(uint32_t id) {
    if (id == 3943) end(977);
    if (id == 977 || id == 3943 || id == 980 || id == 982) start(id);
    if (id == 3939) ++builders;
    if (id == 3940) ++lowers;
    if (id == 3941) ++prunes;
    track_enter(id);
}

void p9_leave(uint32_t id) {
    track_leave(id);
    if (id == 3943 || id == 980 || id == 982) end(id);
    if (id == 3943) start(0x10000 + 977);
    if (id == 977) end(0x10000 + 977);
}

static void *sample(void *p) {
    if (stage && maximum < live) maximum = live;
    return p;
}

void *p9_realloc(void *ptr, size_t n) { return sample(track_resize(ptr, n)); }
void *p9_seed(uint32_t id, size_t n) { return sample(track_seed(id, n)); }
