// Diagnostic only. Link the original, unmodified application IR against
// the same buffered transport and bracket the work between input and output.
#include <time.h>
#define readThrough transportHeader
#define readExact transportBody
#define sendBytes transportWrite
#include "../transport.c"
#undef sendBytes
#undef readExact
#undef readThrough

enum Route { CREATE, GET, FLAG, RENAME, DELETE_ROW, LIST, ROUTES };
static uint64_t ticks[ROUTES], samples[ROUTES], begin;
static enum Route route;

int readThrough(unsigned char *dst, size_t size, uint32_t end) {
    int n = transportHeader(dst, size, end);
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

int readExact(unsigned char *dst, size_t size) {
    int result = transportBody(dst, size);
    if (!result) {
        if (route == RENAME && size >= 3 && dst[2] == 'd') route = FLAG;
        begin = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    }
    return result;
}

int sendBytes(const unsigned char *src, size_t size) {
    if (begin) {
        ticks[route] += clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - begin;
        samples[route]++;
        begin = 0;
    }
    return transportWrite(src, size);
}

__attribute__((destructor)) static void reportRoutes(void) {
    for (int i = 0; i < ROUTES; i++) {
        fprintf(stderr, "%llu %llu\n", (unsigned long long)samples[i],
                (unsigned long long)ticks[i]);
    }
}
