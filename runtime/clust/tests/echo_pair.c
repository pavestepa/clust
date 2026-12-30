// Exercise the complete core.net example without binding a TCP listener.
// Only the initial connection setup is simulated. The descriptor leases,
// readiness events, transfers, timer, task and resource drops are real.
#define _POSIX_C_SOURCE 200809L
#include <assert.h>
#include <stdint.h>
#include <sys/socket.h>
#include <unistd.h>

static int pair[2] = {-1, -1};
static const uint64_t host = UINT64_C(0x7f000001) << 16;
enum { PORT = 35091 };

int32_t clust_tcp_socket(uint32_t listener, uint64_t endpoint, uint16_t *port) {
    if (listener) {
        assert(endpoint == host && pair[0] < 0);
        assert(!socketpair(AF_UNIX, SOCK_STREAM, 0, pair));
        *port = PORT;
        return pair[0];
    }
    assert(endpoint == (host | PORT) && pair[1] >= 0);
    return pair[1];
}

extern int64_t real_transfer(uint32_t, int, void *, size_t, uint64_t);
int64_t clust_transfer(uint32_t op, int fd, void *bytes, size_t count, uint64_t offset) {
    if (op == 6) return dup(fd);
    if (op == 7) {
        assert(offset == (host | PORT));
        return 0;
    }
    return real_transfer(op, fd, bytes, count, offset);
}
