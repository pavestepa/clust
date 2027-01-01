// Synchronous application ABI. All buffers are initialized Clust byte
// arrays. Only the executable's original argv lives beyond a call.
#define _POSIX_C_SOURCE 200809L
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <spawn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <crt_externs.h>
#define ENVIRONMENT (*_NSGetEnviron())
#else
extern char **environ;
#define ENVIRONMENT environ
#endif

// Keep these in sync with core.io. Never return a platform errno.
enum {
    INVALID = -1, MISSING = -2, DENIED = -3, EXISTS = -4, NOT_DIRECTORY = -5,
    EXHAUSTED = -6, OVERFLOW = -7, IO_ERROR = -8, BROKEN_PIPE = -10,
    IS_DIRECTORY = -11, WOULD_BLOCK = -12, NOT_EMPTY = -13
};

static int32_t status(int error) {
    switch (error) {
    case EINVAL: return INVALID;
    case ENOENT: return MISSING;
    case EACCES: case EPERM: case EROFS: return DENIED;
    case EEXIST: return EXISTS;
    case ENOTDIR: return NOT_DIRECTORY;
    case EISDIR: return IS_DIRECTORY;
    case ENOMEM: case EMFILE: case ENFILE: case ENOSPC: return EXHAUSTED;
    case EOVERFLOW: case ENAMETOOLONG: case EFBIG: case E2BIG: return OVERFLOW;
    case EPIPE: return BROKEN_PIPE;
    case EAGAIN: return WOULD_BLOCK;
    case ENOTEMPTY: return NOT_EMPTY;
    default: return IO_ERROR;
    }
}

static int valid(const char *s, size_t n) {
    return n && s[n-1] == 0 && !memchr(s, 0, n-1);
}

static int64_t copy_text(const char *s, void *out, size_t capacity) {
    size_t n = strlen(s);
    if (n > INT64_MAX) return OVERFLOW;
    if (n && n <= capacity) memcpy(out, s, n);
    return (int64_t)n;
}

static int app_count;
static const char *const *app_args;

void clust_std_init_v1(int32_t count, const char *const *args) {
    app_count = count;
    app_args = args;
}

int32_t clust_std_argc_v1(void) { return app_count; }

int64_t clust_std_arg_v1(int32_t index, void *out, size_t capacity) {
    if (index < 0 || index >= app_count) return INVALID;
    return copy_text(app_args[index], out, capacity);
}

int64_t clust_std_env_v1(const char *name, size_t n, void *out, size_t capacity) {
    if (!valid(name, n) || n == 1 || strchr(name, '=')) return INVALID;
    const char *value = getenv(name);
    if (!value) return MISSING;
    return copy_text(value, out, capacity);
}

int64_t clust_std_cwd_v1(char *out, size_t capacity) {
    if (!capacity) return 256;
    if (getcwd(out, capacity)) return (int64_t)strlen(out);
    if (errno != ERANGE) return status(errno);
    if (capacity > INT64_MAX / 2) return OVERFLOW;
    return (int64_t)(capacity * 2);
}

// The caller supplies one NUL-terminated byte sequence per argument,
// including argv[0]. Do not parse shell syntax or inherit private file fds.
int32_t clust_std_run_v1(char *data, size_t n) {
    if (!n || !data[0] || data[n-1]) return INVALID;
    size_t count = 0;
    for (size_t i = 0; i < n; ++i) if (!data[i]) ++count;
    if (count >= SIZE_MAX / sizeof(char *)) return OVERFLOW;
    char **args = calloc(count + 1, sizeof(*args));
    if (!args) return EXHAUSTED;
    args[0] = data;
    size_t next = 1;
    for (size_t i = 1; i < n; ++i) if (!data[i-1]) args[next++] = data + i;
    pid_t pid;
    int error = posix_spawnp(&pid, args[0], NULL, NULL, args, ENVIRONMENT);
    free(args);
    if (error) return status(error);
    int result;
    while (waitpid(pid, &result, 0) < 0) if (errno != EINTR) return status(errno);
    if (WIFEXITED(result)) return WEXITSTATUS(result);
    if (WIFSIGNALED(result)) return 128 + WTERMSIG(result);
    return IO_ERROR;
}

int32_t clust_std_open_v1(const char *path, size_t n, int32_t mode) {
    if (!valid(path, n) || n == 1 || mode < 0 || mode > 3) return INVALID;
    int flags = O_CLOEXEC;
    if (mode == 0) flags |= O_RDONLY;
    else if (mode == 3) flags |= O_RDWR;
    else flags |= O_WRONLY | O_CREAT | (mode == 1 ? O_TRUNC : O_APPEND);
    int fd;
    do { fd = open(path, flags, 0666); } while (fd < 0 && errno == EINTR);
    return fd < 0 ? status(errno) : fd;
}

int32_t clust_std_close_v1(int32_t fd) {
    // close may release the fd even on failure. Never retry a reused number.
    return close(fd) == 0 ? 0 : status(errno);
}

int64_t clust_std_read_v1(int32_t fd, void *out, size_t n) {
    if (n > SSIZE_MAX) return OVERFLOW;
    ssize_t count;
    do { count = read(fd, out, n); } while (count < 0 && errno == EINTR);
    return count < 0 ? status(errno) : count;
}

int64_t clust_std_write_v1(int32_t fd, const unsigned char *data, size_t n,
                           size_t start, size_t length) {
    if (start > n || length > n - start || length > SSIZE_MAX) return INVALID;
    if (!length) return 0;
    ssize_t count;
    do { count = write(fd, data + start, length); } while (count < 0 && errno == EINTR);
    return count < 0 ? status(errno) : count;
}

int64_t clust_std_stat_v1(const char *path, size_t n, unsigned char *kind, size_t size) {
    if (!valid(path, n) || n == 1 || size != 1) return INVALID;
    struct stat s;
    if (stat(path, &s) < 0) return status(errno);
    kind[0] = S_ISREG(s.st_mode) ? 1 : S_ISDIR(s.st_mode) ? 2 : 0;
    return s.st_size < 0 ? 0 : s.st_size;
}

int32_t clust_std_mkdir_v1(const char *path, size_t n) {
    if (!valid(path, n) || n == 1) return INVALID;
    return mkdir(path, 0777) == 0 ? 0 : status(errno);
}

int32_t clust_std_remove_v1(const char *path, size_t n, int32_t directory) {
    if (!valid(path, n) || n == 1) return INVALID;
    int rc = directory ? rmdir(path) : unlink(path);
    return rc == 0 ? 0 : status(errno);
}

// Report the required length, including one terminator per entry. A retry
// takes a fresh snapshot. No DIR pointer crosses a Clust allocation.
int64_t clust_std_list_v1(const char *path, size_t n, char *out, size_t capacity) {
    if (!valid(path, n) || n == 1) return INVALID;
    DIR *dir = opendir(path);
    if (!dir) return status(errno);
    int64_t used = 0;
    for (;;) {
        errno = 0;
        struct dirent *entry = readdir(dir);
        if (!entry) {
            if (errno) used = status(errno);
            break;
        }
        const char *name = entry->d_name;
        if (!strcmp(name, ".") || !strcmp(name, "..")) continue;
        size_t length = strlen(name) + 1;
        if (length > (size_t)(INT64_MAX - used)) { used = OVERFLOW; break; }
        if ((size_t)used + length <= capacity) memcpy(out + used, name, length);
        used += (int64_t)length;
    }
    if (closedir(dir) < 0 && used >= 0) return status(errno);
    return used;
}

int64_t clust_std_clock_v1(int32_t wall) {
    struct timespec t;
    if (clock_gettime(wall ? CLOCK_REALTIME : CLOCK_MONOTONIC, &t) != 0) return status(errno);
    if (t.tv_sec < 0 || t.tv_sec > (INT64_MAX - t.tv_nsec) / 1000000000) return OVERFLOW;
    return t.tv_sec * INT64_C(1000000000) + t.tv_nsec;
}
