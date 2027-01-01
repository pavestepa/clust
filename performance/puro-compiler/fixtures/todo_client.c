// Deterministic peers for the two assembled Todo programs. All HTTP
// parsing, routing, JSON processing and reply construction run in Clust.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#ifdef HTTP_CLIENT
extern int32_t native_puro_http(int64_t, int32_t, int32_t, int32_t, int32_t);
extern int32_t native_puro_codec(int64_t, int32_t, int32_t, int32_t, int32_t);

static const char *input;
static int32_t request, size;

int32_t read_input(int64_t ctx, unsigned char *dst, size_t n) {
    assert(ctx == 11 && n == strlen(input));
    memcpy(dst, input, n);
    return 0;
}

int32_t write_output(int64_t ctx, const unsigned char *src, size_t n) {
    assert(ctx == 11);
    assert(fwrite(src, 1, n, stdout) == n);
    return 0;
}

int32_t set_request(int64_t ctx, int32_t id, int32_t length) {
    assert(ctx == 11);
    request = id;
    size = length;
    return 0;
}

int main(void) {
    input = "GET /todos/17 HTTP/1.1\r\nHost: test\r\n\r\n";
    assert(native_puro_http(11, 0, 0, 0, (int)strlen(input)) == 1);
    assert(request == 17 && size == 0);
    input = "GET /todos/0 HTTP/1.1\r\nHost: test\r\n\r\n";
    assert(native_puro_http(11, 0, 0, 0, (int)strlen(input)) == 0);
    input = "{\"done\":true}";
    assert(native_puro_codec(11, 0, 0, 0, (int)strlen(input)) == 2);
    input = "{\"title\":\"line\\none\"}";
    assert(native_puro_codec(11, 0, 0, 0, (int)strlen(input)) == 1);
    input = "abc\n\"d";
    assert(native_puro_http(11, 200, 17, 1, (int)strlen(input)) == 1);
    return 0;
}
#else
static int current;
static const char *headers[] = {
    "GET /todos/17 HTTP/1.1\r\nHost: test\r\n\r\n",
    "POST /todos HTTP/1.1\r\nHost: test\r\nContent-Length: 13\r\n\r\n",
    "GET /missing HTTP/1.1\r\nHost: test\r\n\r\n",
    "GET /todos HTTP/1.1\r\nHost: test\r\nContent-Length: 4096\r\n\r\n",
};

int32_t read_through(unsigned char *dst, size_t n, uint32_t delimiter) {
    assert(delimiter == 0x0d0a0d0a);
    if (current == 4) return 0;
    size_t len = strlen(headers[current]);
    assert(len <= n);
    memcpy(dst, headers[current], len);
    return (int32_t)len;
}

int32_t read_exact(unsigned char *dst, size_t n) {
    assert(n == (current == 1 ? 13 : 0));
    if (n) memcpy(dst, "{\"title\":\"x\"}", n);
    return 0;
}

int32_t query_todo(int32_t action, int32_t id, const unsigned char *body, size_t n,
                  unsigned char *output, size_t capacity) {
    assert(capacity >= 9);
    if (!current) assert(action == 3 && id == 17 && !n);
    else assert(current == 1 && action == 2 && !id && n == 13 && !memcmp(body, "{\"title\":\"x\"}", n));
    memcpy(output, "{\"id\":17}", 9);
    return 9;
}

int32_t send_bytes(const unsigned char *src, size_t n) {
    assert(fwrite(src, 1, n, stdout) == n);
    return 0;
}

int32_t finish_reply(int32_t close) {
    assert(close == (current == 3));
    ++current;
    return 0;
}
#endif
