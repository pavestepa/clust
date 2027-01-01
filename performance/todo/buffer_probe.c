// Diagnostic executable only. Count Clust vector allocations and the bytes
// crossing the old callbacks, independently of server throughput.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    const uint8_t *input;
    size_t len;
    uint8_t *first;
    size_t first_capacity;
    uint8_t *second;
    size_t second_capacity;
    size_t used[2];
} Frame;
typedef struct {
    const uint8_t *input;
    size_t len, used;
    int32_t id, size;
    uint8_t output[4096];
} Context;
typedef struct {
    size_t alloc, live, reads, writes, input, output;
} Counts;
static Counts counts;

void *count_alloc(void *old, size_t n) {
    ++counts.alloc;
    if (old == NULL) ++counts.live;
    void *p = realloc(old, n);
    assert(p != NULL);
    return p;
}
void count_free(void *p) {
    if (p) {
        assert(counts.live);
        --counts.live;
    }
    free(p);
}
int32_t read_input(int64_t ctx, uint8_t *p, size_t n) {
    Context *c = (Context *)(intptr_t)ctx;
    assert(c->len == n);
    ++counts.reads;
    counts.input += n;
    if (n) memcpy(p, c->input, n);
    return 0;
}
int32_t write_output(int64_t ctx, const uint8_t *p, size_t n) {
    Context *c = (Context *)(intptr_t)ctx;
    assert(n <= sizeof(c->output) - c->used);
    ++counts.writes;
    counts.output += n;
    if (n) memcpy(c->output + c->used, p, n);
    c->used += n;
    return 0;
}
int32_t set_request(int64_t ctx, int32_t id, int32_t size) {
    Context *c = (Context *)(intptr_t)ctx;
    c->id = id;
    c->size = size;
    return 0;
}
int32_t acquire(int64_t ctx, uint8_t *p, size_t n) {
    return read_input(ctx, p, n);
}
int32_t publish(int64_t ctx, const uint8_t *p, size_t n) {
    return write_output(ctx, p, n);
}
extern int32_t relay(int64_t, size_t);
extern int32_t relay_direct(int64_t, size_t, Frame *) __asm__("_relay.clust.f2");
typedef int32_t Plain(int64_t, int32_t, int32_t, int32_t, int32_t);
typedef int32_t Direct(int64_t, int32_t, int32_t, int32_t, int32_t, Frame *);
extern Plain native_puro_http, native_puro_codec;
extern Direct http_direct __asm__("_native_puro_http.clust.f2");
extern Direct codec_direct __asm__("_native_puro_codec.clust.f2");
extern uint64_t copied_record(int64_t, size_t);
extern uint64_t record_direct(int64_t, size_t, Frame *) __asm__("_copied_record.clust.f2");

static void report(const char *test, const char *path) {
    assert(!counts.live);
    printf("%s,%s,%zu,%zu,%zu,%zu,%zu\n", test, path, counts.alloc, counts.reads,
           counts.writes, counts.input, counts.output);
    counts = (Counts){0};
}

static void check(const char *name, Plain *plain, Direct *direct, int32_t mode,
                  const uint8_t *data, size_t n) {
    Context c = {.input = data, .len = n};
    int32_t expected = plain((intptr_t)&c, mode, 32, 0, (int32_t)n);
    assert(!counts.live);
    if (name) report(name, "ordinary");
    else counts = (Counts){0};
    Context local = {0};
    uint8_t prefix[1026], tail[1026];
    memset(prefix, 0xac, sizeof(prefix));
    memset(tail, 0xac, sizeof(tail));
    Frame f = {data,n,prefix+1,1024,tail+1,1024,{0,0}};
    int32_t actual = direct((intptr_t)&local, mode, 32, 0, (int32_t)n, &f);
    assert(expected == actual && local.id == c.id && local.size == c.size);
    assert(f.used[0] <= 1024 && f.used[1] <= 1024 && f.used[0]+f.used[1] == c.used);
    assert(!memcmp(prefix+1, c.output, f.used[0]));
    assert(!memcmp(tail+1, c.output+f.used[0], f.used[1]));
    assert(prefix[0]==0xac && prefix[1025]==0xac && tail[0]==0xac && tail[1025]==0xac);
    assert(!counts.alloc && !counts.reads && !counts.writes);
    if (name) report(name, "direct");
    // Make each nonempty output one byte too small. Neither attempt can
    // publish a partial result or write beyond the supplied slice.
    const size_t a = f.used[0], b = f.used[1];
    for (int i = 0; i < 2; ++i) {
        if (!(i ? b : a)) continue;
        f.first_capacity = i ? a : a-1;
        f.second_capacity = i ? b-1 : b;
        prefix[f.first_capacity+1] = 0xac;
        tail[f.second_capacity+1] = 0xac;
        f.used[0] = f.used[1] = 0;
        direct((intptr_t)&local, mode, 32, 0, (int32_t)n, &f);
        assert(f.used[0] == SIZE_MAX);
        assert(prefix[f.first_capacity+1]==0xac && tail[f.second_capacity+1]==0xac);
        assert(!counts.alloc && !counts.reads && !counts.writes);
    }
}

// Exercise an unrelated emitter, including the bulk append slow path and
// the scalar push at the very last byte of a destination.
static void check_packet(const uint8_t *data, size_t n) {
    Context c = {.input=data, .len=n};
    assert(relay((intptr_t)&c, n)==1 && c.used==n+1 && !counts.live);
    assert(!memcmp(data,c.output,n) && !c.output[n]);
    if (n==1024) report("relay", "ordinary");
    else counts = (Counts){0};
    uint8_t bytes[1027];
    for (size_t cap=n+1;;--cap) {
        memset(bytes, 0x7d, sizeof(bytes));
        Frame f = {data,n,bytes+1,cap,NULL,0,{0,0}};
        int32_t value = relay_direct((intptr_t)&c,n,&f);
        assert(!counts.alloc && !counts.live && !counts.reads && !counts.writes);
        assert(bytes[0]==0x7d && bytes[cap+1]==0x7d && !f.used[1]);
        if (cap==n+1) {
            assert(value==1 && f.used[0]==c.used && !memcmp(c.output,bytes+1,c.used));
            if (n==1024) report("relay", "direct");
        } else {
            assert(f.used[0]==SIZE_MAX);
        }
        if (!cap || cap+1==n) break;
    }
}

int main(void) {
    const uint8_t header[] = "GET /todos/17 HTTP/1.1\r\nHost: local\r\n\r\n";
    const uint8_t query[] = "{\"title\":\"a\\\\b\\nc\"}";
    const uint8_t title[] = "a\\b\nc";
    puts("case,abi,vector_allocations,read_calls,write_calls,input_bytes,output_bytes");
    check("header", native_puro_http, http_direct, 0, header, sizeof(header)-1);
    check("decode", native_puro_codec, codec_direct, 0, query, sizeof(query)-1);
    check("response", native_puro_http, http_direct, 201, title, sizeof(title)-1);
    uint8_t data[1025];
    for (size_t i=0;i<sizeof(data);i++) data[i] = (uint8_t)(i*17);
    for (size_t n=0;n<=1024;n++) {
        check_packet(data+1, n);
        Context c = {.input=data+1, .len=n};
        uint64_t expected = copied_record((intptr_t)&c, n);
        assert(!counts.live);
        if (n==1024) report("record", "ordinary");
        else counts = (Counts){0};
        Frame f = {data+1,n,NULL,0,NULL,0,{0,0}};
        assert(expected==record_direct((intptr_t)&c,n,&f));
        assert(!f.used[0] && !counts.alloc && !counts.reads && !counts.writes);
        if (n==1024) report("record", "direct");
    }
    for (size_t n=0;n<=256;n++) {
        for (size_t i=0;i<n;i++) data[i] = (uint8_t)"a\"\\\n"[i%4];
        check(NULL,native_puro_http,http_direct,200,data,n);
        check(NULL,native_puro_codec,codec_direct,1,data,n);
    }
    return 0;
}
