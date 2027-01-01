// Diagnostic only. Link the original, unmodified application IR against
// the same buffered transport and bracket the work between input and output.
#include <time.h>
#define read_through transport_header
#define read_exact transport_body
#define send_bytes transport_write
#include "../transport.c"
#undef send_bytes
#undef read_exact
#undef read_through

enum Route { CREATE, GET, FLAG, RENAME, DELETE_ROW, LIST, ROUTES };
static uint64_t ticks[ROUTES], samples[ROUTES], begin;
static enum Route route;

int read_through(unsigned char *dst, size_t size, uint32_t end) {
    int n = transport_header(dst, size, end);
    if (n > 12) {
        switch (dst[0]) {
        case 'G': route = dst[10] == ' ' ? LIST : GET; break;
        case 'P': route = dst[1] == 'O' ? CREATE : RENAME; break;
        case 'D': route = DELETE_ROW; break;
        default: abort();
        }
    }
    return n;
}

int read_exact(unsigned char *dst, size_t size) {
    int result = transport_body(dst, size);
    if (!result) {
        if (route == RENAME && size >= 3 && dst[2] == 'd') route = FLAG;
        begin = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    }
    return result;
}

int send_bytes(const unsigned char *src, size_t size) {
    if (begin) {
        ticks[route] += clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - begin;
        samples[route]++;
        begin = 0;
    }
    return transport_write(src, size);
}

__attribute__((destructor)) static void report_routes(void) {
    for (int i = 0; i < ROUTES; i++) {
        fprintf(stderr, "%llu %llu\n", (unsigned long long)samples[i],
                (unsigned long long)ticks[i]);
    }
}
