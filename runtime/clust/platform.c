// OS layout, system calls and environment diagnostics. The owner, task
// lifetime, work queues, timers and transfer state machines live in Clust.
#define _GNU_SOURCE
#define _DARWIN_C_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#ifdef __APPLE__
#include <sys/event.h>
#else
#include <sys/epoll.h>
#endif

size_t clust_worker_count(void) {
    const char *setting = getenv("CLUST_WORKERS");
    if (setting) {
        char *end;
        unsigned long n = strtoul(setting, &end, 10);
        if (!*end && n && n <= 64 && *setting != ' ') return n;
        fprintf(stderr, "Clust I/O driver failed: CLUST_WORKERS must be between 1 and 64\n");
        return 0;
    }
    long n = sysconf(_SC_NPROCESSORS_ONLN);
    return n < 1 ? 1 : n > 16 ? 16 : (size_t)n;
}

void clust_worker_report(size_t submitted, size_t stolen) {
    if (getenv("CLUST_TASK_DIAGNOSTICS"))
        fprintf(stderr, "Clust workers: submitted=%zu, stolen=%zu\n", submitted, stolen);
}

void *clust_thread_start(void *(*entry)(void *), void *context) {
    pthread_t *thread = malloc(sizeof(*thread));
    if (thread && pthread_create(thread, NULL, entry, context) == 0) return thread;
    free(thread);
    return NULL;
}

void clust_thread_join(pthread_t *thread) {
    if (pthread_join(*thread, NULL)) abort();
    free(thread);
}

// Token zero is reserved for the nonblocking worker wake pipe.
extern void *clust_ring_open(int *fd);
extern void clust_ring_close(void *ring);
enum { LIMIT = 257 };
typedef struct {
    void *ring;
    int queue, wake[2];
    struct pollfd poll[LIMIT];
    uint64_t tokens[LIMIT], ready[LIMIT];
    size_t count, used;
} Driver;

static int configure(int fd) {
    int flags = fcntl(fd, F_GETFL);
    return flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0 ||
           fcntl(fd, F_SETFD, FD_CLOEXEC) < 0;
}

int32_t clust_driver_watch(Driver *d, int fd, uint32_t write_interest, uint64_t token) {
    if (d->queue == -1) {
        if (d->count == LIMIT) return -EAGAIN;
        d->tokens[d->count] = token;
        d->poll[d->count++] = (struct pollfd){fd, write_interest ? POLLOUT : POLLIN, 0};
        return 0;
    }
#ifdef __APPLE__
    struct kevent ev;
    EV_SET(&ev, fd, write_interest ? EVFILT_WRITE : EVFILT_READ, EV_ADD, 0, 0, (void *)(uintptr_t)token);
    return kevent(d->queue, &ev, 1, NULL, 0, NULL) < 0 ? -errno : 0;
#else
    struct epoll_event ev = {.events = write_interest ? EPOLLOUT : EPOLLIN, .data.u64 = token};
    return epoll_ctl(d->queue, EPOLL_CTL_ADD, fd, &ev) < 0 ? -errno : 0;
#endif
}

void clust_driver_unwatch(Driver *d, int fd, uint32_t write_interest) {
    if (d->queue == -1) {
        for (size_t i = 0; i < d->count; ++i) {
            if (d->poll[i].fd != fd) continue;
            d->poll[i] = d->poll[--d->count];
            d->tokens[i] = d->tokens[d->count];
            return;
        }
        abort();
    }
#ifdef __APPLE__
    struct kevent ev;
    EV_SET(&ev, fd, write_interest ? EVFILT_WRITE : EVFILT_READ, EV_DELETE, 0, 0, NULL);
    if (kevent(d->queue, &ev, 1, NULL, 0, NULL) < 0 && errno != ENOENT) abort();
#else
    (void)write_interest;
    if (epoll_ctl(d->queue, EPOLL_CTL_DEL, fd, NULL) < 0 && errno != ENOENT) abort();
#endif
}

void *clust_driver_ring(Driver *d) { return d->ring; }

void clust_driver_close(Driver *d) {
    if (d->ring) clust_ring_close(d->ring);
    if (d->queue >= 0) close(d->queue);
    if (d->wake[0] >= 0) close(d->wake[0]);
    if (d->wake[1] >= 0) close(d->wake[1]);
    free(d);
}

Driver *clust_driver_open(void) {
    const char *name = getenv("CLUST_IO_BACKEND");
    int automatic = !name || !strcmp(name, "auto");
#ifdef __APPLE__
    const char *preferred = "kqueue", *actual = "Kqueue";
#else
    const char *preferred = "epoll", *actual = "Epoll";
#endif
    int explicit_ring = !automatic && !strcmp(name, "uring");
    if (!automatic && !explicit_ring && strcmp(name, "poll") && strcmp(name, preferred)) {
        fprintf(stderr, "Clust I/O driver failed: unsupported I/O backend '%s'\n", name);
        return NULL;
    }
    Driver *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    d->wake[0] = d->wake[1] = d->queue = -1;
    // Explicit selection never falls back. Linux auto uses epoll until
    // the real-ring CI gate has run on a host permitting io_uring.
    if (explicit_ring) {
        int fd;
        d->ring = clust_ring_open(&fd);
        if (!d->ring) goto fail;
        d->poll[d->count++] = (struct pollfd){fd, POLLIN, 0};
    } else if (automatic || !strcmp(name, preferred)) {
#ifdef __APPLE__
        d->queue = kqueue();
        if (d->queue >= 0 && fcntl(d->queue, F_SETFD, FD_CLOEXEC) < 0) goto fail;
#else
        d->queue = epoll_create1(EPOLL_CLOEXEC);
#endif
        if (d->queue < 0 && (!automatic || (errno != ENOSYS && errno != EPERM &&
            errno != EACCES && errno != EOPNOTSUPP))) goto fail;
    }
    if (pipe(d->wake) || configure(d->wake[0]) || configure(d->wake[1]) ||
        clust_driver_watch(d, d->wake[0], 0, 0)) goto fail;
    if (getenv("CLUST_IO_DIAGNOSTICS"))
        fprintf(stderr, "Clust I/O backend: %s\n", d->ring ? "Uring" : d->queue < 0 ? "Poll" : actual);
    return d;
fail:
    perror("Clust I/O driver failed");
    clust_driver_close(d);
    return NULL;
}

void clust_driver_notify(Driver *d) {
    ssize_t n;
    do { n = write(d->wake[1], "w", 1); } while (n < 0 && errno == EINTR);
    if (n < 0 && errno != EAGAIN) abort();
}

static void record(Driver *d, uint64_t token) {
    if (token) d->ready[d->used++] = token;
    else {
        char bytes[256];
        while (read(d->wake[0], bytes, sizeof(bytes)) > 0) {}
    }
}

uint64_t clust_driver_event(Driver *d) {
    return d->used ? d->ready[--d->used] : 0;
}

int32_t clust_driver_wait(Driver *d, uint64_t ns) {
    int ms = ns == UINT64_MAX ? -1 : ns / 1000000 >= INT_MAX ?
             INT_MAX : (int)((ns + 999999) / 1000000);
    int n;
    if (d->used) return (int)d->used;
    if (d->queue == -1) {
        n = poll(d->poll, (nfds_t)d->count, ms);
        if (n > 0) for (size_t i = 0; i < d->count; ++i)
            if (d->poll[i].revents && (!d->ring || i != 0)) record(d, d->tokens[i]);
    } else {
#ifdef __APPLE__
        struct kevent events[64];
        struct timespec timeout = {(time_t)(ns / 1000000000), (long)(ns % 1000000000)};
        n = kevent(d->queue, NULL, 0, events, 64, ns == UINT64_MAX ? NULL : &timeout);
        for (int i = 0; i < n; ++i) record(d, (uintptr_t)events[i].udata);
#else
        struct epoll_event events[64];
        n = epoll_wait(d->queue, events, 64, ms);
        for (int i = 0; i < n; ++i) record(d, events[i].data.u64);
#endif
    }
    return n < 0 && errno != EINTR ? -errno : (int)d->used;
}

#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/stat.h>

int32_t clust_lease(int fd) {
    int copy = fcntl(fd, F_DUPFD_CLOEXEC, 0);
    return copy < 0 ? -errno : copy;
}

int32_t clust_would_block(int64_t code) {
    return code == -EAGAIN || code == -EWOULDBLOCK || code == -EINPROGRESS;
}

int64_t clust_transfer(uint32_t op, int fd, void *bytes, size_t count, uint64_t offset) {
    ssize_t n;
    if (op == 2 || op == 3) {
        struct stat st;
        if (fstat(fd, &st)) return -errno;
        if (!S_ISREG(st.st_mode)) return -EOPNOTSUPP;
    }
    do {
        switch (op) {
        case 0: n = recv(fd, bytes, count, MSG_DONTWAIT); break;
        case 1:
#ifdef __APPLE__
            {
                int one = 1;
                if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one))) return -errno;
                n = send(fd, bytes, count, MSG_DONTWAIT);
            }
#else
            n = send(fd, bytes, count, MSG_DONTWAIT | MSG_NOSIGNAL);
#endif
            break;
        case 2: n = pread(fd, bytes, count, (off_t)offset); break;
        case 3: n = pwrite(fd, bytes, count, (off_t)offset); break;
        case 4: case 5: return 0;
        case 6:
            if (configure(fd)) return -errno;
            n = accept(fd, NULL, NULL);
            if (n >= 0 && configure((int)n)) {
                int error = errno;
                close((int)n);
                return -error;
            }
            break;
        case 7: {
            struct sockaddr_in addr = {.sin_family = AF_INET, .sin_port = htons((uint16_t)offset),
                                      .sin_addr.s_addr = htonl((uint32_t)(offset >> 16))};
            if (configure(fd)) return -errno;
            if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0)
                return errno == EINTR ? -EINPROGRESS : -errno;
            return 0;
        }
        case 8: {
            int error = 0;
            socklen_t len = sizeof(error);
            return getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &len) ? -errno : -error;
        }
        default: return -EINVAL;
        }
    } while (n < 0 && errno == EINTR);
    return n < 0 ? -errno : n;
}

int32_t clust_busy(void) { return -EAGAIN; }
int32_t clust_invalid(void) { return -EINVAL; }

// Prepare a private IPv4 socket. The Clust frame owns it until publication.
int32_t clust_tcp_socket(uint32_t listener, uint64_t endpoint, uint16_t *port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -errno;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0) goto fail;
    if (listener) {
        struct sockaddr_in addr = {.sin_family = AF_INET, .sin_port = htons((uint16_t)endpoint),
                                   .sin_addr.s_addr = htonl((uint32_t)(endpoint >> 16))};
        socklen_t len = sizeof(addr);
        if (bind(fd, (struct sockaddr *)&addr, len) || listen(fd, 128) ||
            getsockname(fd, (struct sockaddr *)&addr, &len)) goto fail;
        *port = ntohs(addr.sin_port);
    }
    return fd;
fail: {
        int error = errno;
        close(fd);
        return -error;
    }
}

void clust_tcp_close(int32_t fd) { close(fd); }
int32_t clust_io_invalid(void) { return -EINVAL; }
