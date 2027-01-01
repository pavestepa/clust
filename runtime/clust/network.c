// Nonblocking POSIX adapter shared by both schedulers. Only the resolver
// thread can outlive a call. It owns a copy of the input and its addrinfo.
#define _POSIX_C_SOURCE 200809L
#ifdef __APPLE__
#define _DARWIN_C_SOURCE
#endif
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <netdb.h>
#include <poll.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <sys/un.h>
#include <unistd.h>

enum {
    INVALID = -1, EXHAUSTED = -6, IO_ERROR = -8, BROKEN = -10, AGAIN = -12,
    TIMEOUT = -16, LOOKUP_FAILED = -19, ADDRESS_IN_USE = -20, REFUSED = -21,
    TRUNCATED = -22, TLS_ERROR = -23, TLS_UNAVAILABLE = -24
};
enum { LISTENER = 1, STREAM, DATAGRAM };

static int failure(void) {
    switch (errno) {
    case EAGAIN: case EINPROGRESS: case EALREADY: return AGAIN;
    case EADDRINUSE: return ADDRESS_IN_USE;
    case ECONNREFUSED: return REFUSED;
    case ETIMEDOUT: return TIMEOUT;
    case EPIPE: case ECONNRESET: return BROKEN;
    case EMFILE: case ENFILE: case ENOMEM: return EXHAUSTED;
    case EMSGSIZE: return TRUNCATED;
    case EINVAL: case EAFNOSUPPORT: return INVALID;
    default: return IO_ERROR;
    }
}

static int terminated(const char *text, size_t n) {
    return n && text[n - 1] == 0 && !memchr(text, 0, n - 1);
}

static socklen_t address(struct sockaddr_storage *storage, int family,
                         const char *host, size_t n, int port) {
    if (!terminated(host, n) || n < 2 || port < 0 || port > 65535) return 0;
    memset(storage, 0, sizeof(*storage));
    if (family == 4) {
        struct sockaddr_in *v4 = (void *)storage;
        v4->sin_family = AF_INET;
        v4->sin_port = htons(port);
        return inet_pton(AF_INET, host, &v4->sin_addr) == 1 ? sizeof(*v4) : 0;
    }
    if (family == 6) {
        struct sockaddr_in6 *v6 = (void *)storage;
        v6->sin6_family = AF_INET6;
        v6->sin6_port = htons(port);
        return inet_pton(AF_INET6, host, &v6->sin6_addr) == 1 ? sizeof(*v6) : 0;
    }
    struct sockaddr_un *un = (void *)storage;
    if (family != 1 || port || n > sizeof(un->sun_path)) return 0;
    un->sun_family = AF_UNIX;
    memcpy(un->sun_path, host, n);
    return (socklen_t)(offsetof(struct sockaddr_un, sun_path) + n);
}

// Output is a family byte, two network-order port bytes and the host text.
static int describe(const struct sockaddr *a, uint8_t *out, size_t size) {
    if (size < 3 + INET6_ADDRSTRLEN) return INVALID;
    const void *ip;
    if (a->sa_family == AF_INET) {
        const struct sockaddr_in *v4 = (const void *)a;
        out[0] = 4;
        memcpy(out + 1, &v4->sin_port, 2);
        ip = &v4->sin_addr;
    } else if (a->sa_family == AF_INET6) {
        const struct sockaddr_in6 *v6 = (const void *)a;
        out[0] = 6;
        memcpy(out + 1, &v6->sin6_port, 2);
        ip = &v6->sin6_addr;
    } else if (a->sa_family == AF_UNIX) {
        const struct sockaddr_un *un = (const void *)a;
        size_t n = strnlen(un->sun_path, sizeof(un->sun_path));
        if (n > size - 3) return INVALID;
        out[0] = 1;
        out[1] = out[2] = 0;
        memcpy(out + 3, un->sun_path, n);
        return (int)n + 3;
    } else return INVALID;
    if (!inet_ntop(a->sa_family, ip, (char *)out + 3, INET6_ADDRSTRLEN)) return IO_ERROR;
    return (int)strlen((char *)out + 3) + 3;
}

int32_t clust_std_net_ip_v1(const char *host, size_t n, uint8_t *out, size_t size) {
    struct sockaddr_storage a;
    if (!address(&a, 4, host, n, 0) && !address(&a, 6, host, n, 0)) return INVALID;
    return describe((void *)&a, out, size);
}

typedef struct {
    atomic_int refs;
    atomic_int ready;
    struct addrinfo *list;
    char name[];
} Lookup;

void clust_std_dns_drop_v1(uint64_t id) {
    Lookup *job = (Lookup *)(uintptr_t)id;
    if (job && atomic_fetch_sub(&job->refs, 1) == 1) {
        if (job->list) freeaddrinfo(job->list);
        free(job);
    }
}

static atomic_int resolving;
static void *resolve(void *arg) {
    Lookup *job = arg;
    struct addrinfo hints = {0}, *list = NULL;
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    if (!getaddrinfo(job->name, NULL, &hints, &list)) job->list = list;
    atomic_store(&job->ready, 1);
    clust_std_dns_drop_v1((uintptr_t)job);
    atomic_fetch_sub(&resolving, 1);
    return NULL;
}

uint64_t clust_std_dns_start_v1(const char *host, size_t n) {
    if (!terminated(host, n) || n < 2 || n > 255) return 0;
    if (atomic_fetch_add(&resolving, 1) >= 32) {
        atomic_fetch_sub(&resolving, 1);
        return 0;
    }
    Lookup *job = calloc(1, sizeof(*job) + n);
    if (job) {
        atomic_init(&job->refs, 2);
        atomic_init(&job->ready, 0);
        memcpy(job->name, host, n);
        pthread_t thread;
        if (!pthread_create(&thread, NULL, resolve, job)) {
            pthread_detach(thread);
            return (uintptr_t)job;
        }
        free(job);
    }
    atomic_fetch_sub(&resolving, 1);
    return 0;
}

int32_t clust_std_dns_next_v1(uint64_t id, size_t index, uint8_t *out, size_t size) {
    Lookup *job = (Lookup *)(uintptr_t)id;
    if (!job) return EXHAUSTED;
    if (!atomic_load(&job->ready)) return AGAIN;
    if (!job->list) return LOOKUP_FAILED;
    for (struct addrinfo *a = job->list; a; a = a->ai_next) {
        if (a->ai_family != AF_INET && a->ai_family != AF_INET6) continue;
        if (index-- == 0) return describe(a->ai_addr, out, size);
    }
    return 0;
}

typedef struct {
    size_t refs;
    int fd, kind;
    struct sockaddr_storage sender;
    char path[sizeof(((struct sockaddr_un *)0)->sun_path)];
    dev_t device;
    ino_t inode;
    void *tls;
    int failed, established, writing, pending_write, sent_shutdown;
} Socket;

#include "network_tls.h"

static Socket *handle(uint64_t id) { return (Socket *)(uintptr_t)id; }

uint64_t clust_std_net_new_v1(void) {
    Socket *s = calloc(1, sizeof(*s));
    if (s) {
        s->refs = 1;
        s->fd = -1;
    }
    return (uintptr_t)s;
}

static int configure(int fd) {
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0 ||
        fcntl(fd, F_SETFD, FD_CLOEXEC) < 0) return failure();
#ifdef SO_NOSIGPIPE
    int yes = 1;
    if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes))) return failure();
#endif
    return 0;
}

static void dispose(Socket *s) {
    if (s->tls) {
        if (s->established && !s->failed && !s->pending_write && !s->sent_shutdown)
            tls_io(s, 3, NULL, 0);
        tls_free(s);
    }
    if (s->fd >= 0) close(s->fd);
    s->fd = -1;
    // Never unlink an existing path before binding, or a replacement file.
    if (s->path[0]) {
        struct stat st;
        if (!lstat(s->path, &st) && S_ISSOCK(st.st_mode) &&
            st.st_dev == s->device && st.st_ino == s->inode) unlink(s->path);
        s->path[0] = 0;
    }
}

int32_t clust_std_net_ctl_v1(uint64_t id, int32_t op) {
    Socket *s = handle(id);
    if (!s) return INVALID;
    if (op == 0) {
        if (!--s->refs) { dispose(s); free(s); }
        return 0;
    }
    if (op == 1) { s->refs++; return 0; }
    if (op == 2) { dispose(s); return 0; }
    if (s->fd < 0 || s->failed) return INVALID;
    // One writer owns the OpenSSL retry buffer until completion. Cancellation
    // releases the lease but must never retry SSL_write with a different buffer.
    if (op == 6) {
        if (s->writing) return INVALID;
        s->writing = 1;
        return 0;
    }
    if (op == 7) {
        if (s->pending_write) s->failed = 1;
        s->writing = 0;
        return 0;
    }
    if (op == 3) {
        struct pollfd p = {s->fd, POLLOUT, 0};
        int rc = poll(&p, 1, 0);
        if (!rc || (rc < 0 && errno == EINTR)) return AGAIN;
        if (rc < 0) return failure();
        int error = 0;
        socklen_t size = sizeof(error);
        if (getsockopt(s->fd, SOL_SOCKET, SO_ERROR, &error, &size)) return failure();
        if (!error) return 0;
        errno = error;
        return failure();
    }
    if (op == 4 && s->kind == STREAM) {
        if (s->writing) return INVALID;
        if (s->tls) {
            if (!s->established) return INVALID;
            if (s->sent_shutdown) return 0;
            int rc = tls_io(s, 3, NULL, 0);
            if (!rc) s->sent_shutdown = 1;
            return rc;
        }
        return shutdown(s->fd, SHUT_WR) ? failure() : 0;
    }
    if (op == 5 && s->tls) {
        int rc = tls_io(s, 0, NULL, 0);
        if (!rc) s->established = 1;
        return rc;
    }
    return INVALID;
}

int32_t clust_std_net_open_v1(uint64_t id, int32_t kind, int32_t family,
                              const char *host, size_t n, int32_t port) {
    Socket *s = handle(id);
    struct sockaddr_storage a;
    socklen_t length = address(&a, family, host, n, port);
    if (!s || s->fd >= 0 || !length || kind < LISTENER || kind > DATAGRAM) return INVALID;
    int fd = socket(a.ss_family, kind == DATAGRAM ? SOCK_DGRAM : SOCK_STREAM, 0);
    if (fd < 0) return failure();
    s->fd = fd;
    s->kind = kind;
    int rc = configure(fd);
    if (rc) return rc;
    if (kind == STREAM) {
        if (!connect(fd, (void *)&a, length)) return 0;
        if (a.ss_family == AF_UNIX && errno == EAGAIN) return REFUSED;
        return errno == EINTR ? AGAIN : failure();
    }
    if (kind == LISTENER && a.ss_family != AF_UNIX) {
        int yes = 1;
        if (setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes))) return failure();
    }
    if (bind(fd, (void *)&a, length)) return failure();
    if (a.ss_family == AF_UNIX) {
        struct stat st;
        if (lstat(host, &st) || !S_ISSOCK(st.st_mode)) return IO_ERROR;
        memcpy(s->path, host, n);
        s->device = st.st_dev;
        s->inode = st.st_ino;
    }
    if (kind == LISTENER && listen(fd, 128)) return failure();
    return 0;
}

int32_t clust_std_net_accept_v1(uint64_t id, uint64_t dest) {
    Socket *s = handle(id), *out = handle(dest);
    if (!s || s->fd < 0 || s->kind != LISTENER || !out || out->fd >= 0) return INVALID;
    int fd;
    do { fd = accept(s->fd, NULL, NULL); } while (fd < 0 && errno == EINTR);
    if (fd < 0) return errno == ECONNABORTED ? AGAIN : failure();
    out->fd = fd;
    out->kind = STREAM;
    return configure(fd);
}

int32_t clust_std_net_addr_v1(uint64_t id, int32_t peer, uint8_t *out, size_t size) {
    Socket *s = handle(id);
    if (!s || s->fd < 0) return INVALID;
    if (peer && s->kind == DATAGRAM) return describe((void *)&s->sender, out, size);
    struct sockaddr_storage a = {0};
    socklen_t len = sizeof(a);
    int rc = peer ? getpeername(s->fd, (void *)&a, &len) : getsockname(s->fd, (void *)&a, &len);
    return rc ? failure() : describe((void *)&a, out, size);
}

int64_t clust_std_net_read_v1(uint64_t id, void *data, size_t n) {
    Socket *s = handle(id);
    if (!s || s->fd < 0 || s->failed || s->kind == LISTENER || n > INT_MAX) return INVALID;
    if (s->kind == STREAM && !n) return 0;
    if (s->tls) {
        if (!s->established || s->pending_write) return INVALID;
        return tls_io(s, 1, data, (int)n);
    }
    struct iovec part = {data, n};
    struct msghdr m = {0};
    m.msg_iov = &part;
    m.msg_iovlen = 1;
    if (s->kind == DATAGRAM) {
        memset(&s->sender, 0, sizeof(s->sender));
        m.msg_name = &s->sender;
        m.msg_namelen = sizeof(s->sender);
    }
    ssize_t rc;
    do { rc = recvmsg(s->fd, &m, 0); } while (rc < 0 && errno == EINTR);
    if (rc < 0) return failure();
    return (m.msg_flags & MSG_TRUNC) ? TRUNCATED : rc;
}

#ifndef MSG_NOSIGNAL
#define MSG_NOSIGNAL 0
#endif
int64_t clust_std_net_write_v1(uint64_t id, const uint8_t *data, size_t n, size_t pos, size_t count) {
    Socket *s = handle(id);
    if (!s || s->fd < 0 || s->failed || s->kind != STREAM ||
        pos > n || count > n - pos || count > INT_MAX) return INVALID;
    if (!count) return 0;
    if (s->tls) {
        if (!s->established || s->sent_shutdown || !s->writing) return INVALID;
        int rc = tls_io(s, 2, (void *)(data + pos), (int)count);
        s->pending_write = rc == AGAIN;
        return rc;
    }
    ssize_t rc;
    do { rc = send(s->fd, data + pos, count, MSG_NOSIGNAL); } while (rc < 0 && errno == EINTR);
    return rc < 0 ? failure() : rc;
}

int64_t clust_std_net_sendto_v1(uint64_t id, const void *data, size_t n, int32_t family,
                                const char *host, size_t length, int32_t port) {
    Socket *s = handle(id);
    struct sockaddr_storage a;
    socklen_t len = address(&a, family, host, length, port);
    if (!s || s->fd < 0 || s->kind != DATAGRAM || !len) return INVALID;
    ssize_t rc;
    do { rc = sendto(s->fd, data, n, MSG_NOSIGNAL, (void *)&a, len); } while (rc < 0 && errno == EINTR);
    return rc < 0 ? failure() : rc;
}
