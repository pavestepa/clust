// Buffered transport for the two Clust modes. No HTTP or JSON logic.
#include <arpa/inet.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <limits.h>
#include <sys/socket.h>
#include <unistd.h>

static int listener = -1, input = 0, output = 1;
static unsigned char in[16384], out[16384];
static size_t cursor, available, used;
static int failed, batch;
static int flush(void);
static void finish_batch(void) {
    if (flush()) _Exit(2);
}

static void start(void) {
    signal(SIGPIPE, SIG_IGN);
    const char *port = getenv("TODO_PORT");
    if (!port) {
        batch = getenv("TODO_BATCH") != NULL;
        if (batch) atexit(finish_batch);
        return;
    }
    long n = strtol(port, NULL, 10);
    if (n < 1 || n > 65535) exit(2);
    struct sockaddr_in addr = { .sin_family = AF_INET, .sin_port = htons(n),
                                .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    listener = socket(AF_INET, SOCK_STREAM, 0);
    int reuse = 1;
    setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof reuse);
    if (bind(listener, (struct sockaddr *)&addr, sizeof addr) || listen(listener, 64)) {
        perror("listen");
        exit(2);
    }
    input = output = -1;
}

static void disconnect(void) {
    if (input >= 0) close(input);
    input = output = -1;
    cursor = available = used = 0;
}

static int refill(void) {
    static int started;
    if (!started) { start(); started = 1; }
    if (cursor < available) return 0;
    if (input < 0) {
        do { input = output = accept(listener, NULL, NULL); } while (input < 0 && errno == EINTR);
        if (input < 0) return -1;
    }
    ssize_t n;
    do { n = read(input, in, sizeof in); } while (n < 0 && errno == EINTR);
    if (n <= 0) {
        if (listener < 0) return -1;
        disconnect();
        return -2;
    }
    available = n;
    cursor = 0;
    return 0;
}

static int flush(void) {
    size_t i = 0;
    while (i < used) {
        ssize_t n = write(output, out + i, used - i);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { used = 0; return -1; }
        i += n;
    }
    used = 0;
    return 0;
}

// Copy through the first four-byte delimiter, or fill the caller's span.
// A delimiter split across reads is recognized before consuming more input.
int read_through(unsigned char *dst, size_t size, uint32_t delimiter) {
    if (size > INT_MAX) return -1;
    unsigned char key[4] = {delimiter >> 24, delimiter >> 16, delimiter >> 8, delimiter};
    size_t n = 0;
    while (n < size) {
        int status = refill();
        if (status) return n ? (int)n : status;
        size_t take = available - cursor;
        if (take > size - n) take = size - n;
        const unsigned char *src = in + cursor;
        size_t overlap = n < 3 ? n : 3;
        for (size_t k = overlap; k; --k) {
            if (take >= 4-k && !memcmp(dst+n-k, key, k) && !memcmp(src, key+k, 4-k)) {
                memcpy(dst+n, src, 4-k);
                cursor += 4-k;
                return (int)(n+4-k);
            }
        }
        size_t i = 0;
        while (i + 4 <= take) {
            const unsigned char *hit = memchr(src+i, key[0], take-i-3);
            if (!hit) break;
            i = hit - src;
            if (!memcmp(hit, key, 4)) {
                memcpy(dst+n, src, i+4);
                cursor += i+4;
                return (int)(n+i+4);
            }
            i++;
        }
        memcpy(dst+n, src, take);
        cursor += take;
        n += take;
    }
    return (int)n;
}

int read_exact(unsigned char *dst, size_t size) {
    while (size) {
        int status = refill();
        if (status) return status;
        size_t n = available - cursor;
        if (n > size) n = size;
        memcpy(dst, in + cursor, n);
        cursor += n;
        dst += n;
        size -= n;
    }
    return 0;
}

int send_bytes(const unsigned char *src, size_t size) {
    while (size && !failed) {
        size_t n = sizeof out - used;
        if (n > size) n = size;
        memcpy(out + used, src, n);
        used += n;
        src += n;
        size -= n;
        if (used == sizeof out) failed = flush();
    }
    return failed;
}

int finish_reply(int stop) {
    if (batch && !failed && !stop) return 0;
    int end = failed || flush() || stop;
    failed = 0;
    if (listener >= 0 && end) disconnect();
    return listener < 0 && end;
}
