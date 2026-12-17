// In-memory read/write replacements for the existing C and ARM64 transports.
// Load both streams before starting the timer. Verify the full reply after stopping it.
#include <assert.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static unsigned char *requests, *responses, *expected;
static size_t input_size, output_size, consumed, produced;
static uint64_t start_ns;
static clock_t start_cpu;

static unsigned char *load(FILE *stream, size_t *size) {
    assert(stream && fseek(stream, 0, SEEK_END) == 0);
    long n = ftell(stream);
    assert(n > 0 && fseek(stream, 0, SEEK_SET) == 0);
    *size = (size_t)n;
    unsigned char *bytes = malloc(*size);
    assert(bytes && fread(bytes, 1, *size, stream) == *size);
    return bytes;
}

ssize_t memory_read(int fd, void *dest, size_t n) {
    assert(fd == 0);
    if (!requests) {
        requests = load(stdin, &input_size);
        FILE *reference = fopen(getenv("TODO_REFERENCE"), "rb");
        expected = load(reference, &output_size);
        fclose(reference);
        responses = malloc(output_size);
        assert(responses);
        memset(responses, 0xff, output_size);
        start_cpu = clock();
        start_ns = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    }
    if (n > input_size - consumed) n = input_size - consumed;
    memcpy(dest, requests + consumed, n);
    consumed += n;
    return (ssize_t)n;
}

ssize_t memory_write(int fd, const void *src, size_t n) {
    assert(fd == 1 && n <= output_size - produced);
    memcpy(responses + produced, src, n);
    produced += n;
    if (produced == output_size) {
        uint64_t wall = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start_ns;
        clock_t cpu = clock() - start_cpu;
        assert(consumed == input_size && !memcmp(responses, expected, output_size));
        printf("%" PRIu64 " %.0f\n", wall, (double)cpu * 1e9 / CLOCKS_PER_SEC);
    }
    return (ssize_t)n;
}
