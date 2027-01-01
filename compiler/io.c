// POSIX argument and file adapter. All language decisions stay in Clust.
#ifdef __APPLE__
#define _DARWIN_C_SOURCE
#endif
#define _XOPEN_SOURCE 700
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

extern int32_t clust_frontend(void);

static int count;
static const char *const *args;
static int coli_only;
static int last_error;

int clust_native_main(int argc, const char *const *argv, int off) {
    count = argc;
    args = argv;
    coli_only = off;
    last_error = 0;
    int code = clust_frontend();
    args = NULL;
    count = 0;
    return code;
}

#ifndef CLUST_EMBEDDED
int main(int argc, char **argv) {
    return clust_native_main(argc, (const char *const *)argv, 0);
}
#endif

int32_t frontend_argc(void) { return count; }

static int64_t copy_bytes(const char *text, uint8_t *out, size_t capacity) {
    size_t n = strlen(text);
    if (capacity >= n && n) memcpy(out, text, n);
    return (int64_t)n;
}

int64_t frontend_arg(int32_t index, uint8_t *out, size_t capacity) {
    if (index < 0 || index >= count) return -1;
    return copy_bytes(args[index], out, capacity);
}

static char *filename(const uint8_t *bytes, size_t len) {
    if (!len || memchr(bytes, 0, len)) {
        last_error = EINVAL;
        return NULL;
    }
    char *path = malloc(len + 1);
    if (!path) {
        last_error = ENOMEM;
        return NULL;
    }
    memcpy(path, bytes, len);
    path[len] = 0;
    return path;
}

int32_t frontend_regular(const uint8_t *bytes, size_t len) {
    char *path = filename(bytes, len);
    if (!path) return 0;
    struct stat s;
    int32_t yes = stat(path, &s) == 0 && S_ISREG(s.st_mode);
    free(path);
    return yes;
}

int64_t frontend_realpath(const uint8_t *bytes, size_t len, uint8_t *out, size_t capacity) {
    char *path = filename(bytes, len);
    if (!path) return -1;
    char *resolved = realpath(path, NULL);
    last_error = errno;
    free(path);
    if (!resolved) return -1;
    int64_t n = copy_bytes(resolved, out, capacity);
    free(resolved);
    return n;
}

int64_t frontend_read(const uint8_t *bytes, size_t len, uint8_t *out, size_t capacity) {
    char *path = filename(bytes, len);
    if (!path) return -1;
    FILE *stream = fopen(path, "rb");
    last_error = errno;
    free(path);
    if (!stream) return -1;
    size_t size = capacity ? fread(out, 1, capacity, stream) : 0;
    int next = fgetc(stream);
    int failed = ferror(stream);
    last_error = errno;
    fclose(stream);
    if (failed) return -1;
    return next == EOF ? (int64_t)size : (int64_t)capacity + 1;
}

int64_t frontend_error(uint8_t *out, size_t capacity) {
    char message[1024];
    snprintf(message, sizeof(message), "%s (os error %d)", strerror(last_error), last_error);
    return copy_bytes(message, out, capacity);
}

// Process adapter. Clust supplies the exact argument vector, including
// the stdin marker, optimization level, runtime and library arguments.
static int run_tool(char **argv, FILE *input) {
    FILE *errors = tmpfile();
    if (!errors) return -1;
    const char *tool = input ? "LLVM compiler driver" : "archiver";
    posix_spawn_file_actions_t actions;
    int error = posix_spawn_file_actions_init(&actions);
    if (error) {
        fclose(errors);
        errno = error;
        return -1;
    }
    error = posix_spawn_file_actions_adddup2(&actions, fileno(errors), STDERR_FILENO);
    if (!error && input)
        error = posix_spawn_file_actions_adddup2(&actions, fileno(input), STDIN_FILENO);
    if (!error)
        error = posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    extern char **environ;
    pid_t pid;
    if (!error) error = posix_spawnp(&pid, argv[0], &actions, NULL, argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    if (error) {
        fclose(errors);
        fprintf(stderr, "cannot start %s: %s (os error %d)\n", tool, strerror(error), error);
        return 1;
    }
    int status;
    pid_t done;
    do { done = waitpid(pid, &status, 0); } while (done < 0 && errno == EINTR);
    int result = 0;
    if (done < 0) result = -1;
    else if (!WIFEXITED(status) || WEXITSTATUS(status)) {
        if (input) fprintf(stderr, "%s failed: ", tool);
        rewind(errors);
        int ch;
        while ((ch = fgetc(errors)) != EOF) fputc(ch, stderr);
        fputc('\n', stderr);
        result = 1;
    }
    fclose(errors);
    return result;
}

int32_t frontend_directory(const uint8_t *bytes, size_t len) {
    char *path = filename(bytes, len);
    if (!path) return 0;
    struct stat s;
    int32_t yes = stat(path, &s) == 0 && S_ISDIR(s.st_mode);
    free(path);
    return yes;
}

int32_t frontend_mkdirs(const uint8_t *bytes, size_t len) {
    char *path = filename(bytes, len);
    if (!path) return -1;
    int result = 0;
    for (size_t i = 1; i <= len; ++i) {
        if (path[i] && path[i] != '/') continue;
        char c = path[i];
        path[i] = 0;
        if (mkdir(path, 0777)) {
            struct stat s;
            if (errno != EEXIST || stat(path, &s) || !S_ISDIR(s.st_mode)) {
                last_error = errno;
                result = -1;
                break;
            }
        }
        path[i] = c;
    }
    free(path);
    return result;
}

// Keep argv boundaries, standard streams and the child's exit status.
static int execute(const char *path, int first) {
    extern char **environ;
    if (first < 1 || first > count) return 1;
    char **argv = calloc((size_t)(count - first) + 2, sizeof(*argv));
    if (!argv) return 1;
    argv[0] = (char *)path;
    for (int i = first; i < count; ++i) argv[i - first + 1] = (char *)args[i];
    pid_t pid;
    int error = posix_spawn(&pid, path, NULL, NULL, argv, environ);
    free(argv);
    if (error) {
        fprintf(stderr, "cannot execute program: %s (os error %d)\n", strerror(error), error);
        return 1;
    }
    int status;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) return 1;
    }
    return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}

int32_t frontend_execute(const uint8_t *bytes, size_t len, int32_t first) {
    char *path = filename(bytes, len);
    if (!path) return 1;
    int code = execute(path, first);
    free(path);
    return code;
}

// Stage a requested project copy in its destination directory. Never
// truncate the target of an existing symlink or hard link.
int32_t frontend_copy(const uint8_t *from, size_t n, const uint8_t *to, size_t m) {
    char *source = filename(from, n);
    char *dest = filename(to, m);
    if (!source || !dest) { free(source); free(dest); return -1; }
    int input = open(source, O_RDONLY);
    int output = -1;
    char *stage = NULL;
    int result = -1;
    struct stat info;
    if (input < 0 || fstat(input, &info)) goto done;
    stage = malloc(m + 16);
    if (!stage) goto done;
    sprintf(stage, "%s.XXXXXX", dest);
    output = mkstemp(stage);
    if (output < 0) goto done;
    char buffer[32768];
    for (;;) {
        ssize_t size = read(input, buffer, sizeof(buffer));
        if (size < 0 && errno == EINTR) continue;
        if (size < 0) goto done;
        if (!size) break;
        for (ssize_t i = 0; i < size;) {
            ssize_t written = write(output, buffer + i, (size_t)(size - i));
            if (written < 0 && errno == EINTR) continue;
            if (written <= 0) goto done;
            i += written;
        }
    }
    if (!fchmod(output, info.st_mode & 0777)) result = rename(stage, dest);
done:
    last_error = errno;
    if (input >= 0) close(input);
    if (output >= 0) {
        close(output);
        if (result) unlink(stage);
    }
    free(stage);
    free(dest);
    free(source);
    return result;
}

int32_t frontend_artifact(const uint8_t *ir, size_t size, const uint8_t *name, size_t len,
                          uint8_t *options, size_t count, int32_t archive, int32_t run_from) {
    if (!count || options[count - 1] != 0) return 1;
    const char *tmp = getenv("TMPDIR");
    if (!tmp || !*tmp) tmp = "/tmp";
    char *output;
    if (run_from) {
        output = malloc(strlen(tmp) + 10);
        if (output) sprintf(output, "%s/program", tmp);
    } else output = filename(name, len);
    if (!output) return 1;
    const char *slash = strrchr(output, '/');
    size_t prefix = slash ? (size_t)(slash - output + 1) : 0;
    char *folder = malloc(prefix + 32);
    char *object = malloc(prefix + 48);
    char *product = malloc(prefix + 48);
    size_t argc = 0;
    for (size_t i = 0; i < count; ++i) argc += options[i] == 0;
    char **argv = calloc(argc + 4, sizeof(*argv));
    FILE *input = tmpfile();
    int result = -1;
    int code = 0;
    if (!folder || !object || !product || !argv || !input) goto cleanup;
    if (fwrite(ir, 1, size, input) != size || fseek(input, 0, SEEK_SET)) goto cleanup;
    memcpy(folder, output, prefix);
    strcpy(folder + prefix, ".clust-XXXXXX");
    if (!mkdtemp(folder)) goto cleanup;
    sprintf(object, "%s/module.o", folder);
    sprintf(product, "%s/output", folder);
    size_t n = 0;
    char *clang = getenv("CLUST_CLANG");
    argv[n++] = clang ? clang : "clang";
    for (size_t i = 0; i < count; ++i) {
        if (!i || !options[i - 1]) argv[n++] = (char *)options + i;
    }
    argv[n++] = "-o";
    argv[n] = archive ? object : product;
    result = run_tool(argv, input);
    if (!result && archive) {
        char *ar = getenv("CLUST_AR");
        char *args[] = {ar ? ar : "ar", "rcs", product, object, NULL};
        result = run_tool(args, NULL);
    }
    if (!result && run_from) code = execute(product, run_from);
    else if (!result) result = rename(product, output);
    int saved = errno;
    unlink(object);
    unlink(product);
    rmdir(folder);
    errno = saved;
cleanup:
    if (result < 0) {
        int error = errno;
        fprintf(stderr, "%s (os error %d)\n", strerror(error), error);
    }
    if (input) fclose(input);
    free(argv);
    free(product);
    free(object);
    free(folder);
    free(output);
    return result ? 1 : code;
}

int32_t frontend_runtime_mode(void) {
    const char *name = getenv("CLUST_RUNTIME");
    if (!name || !strcmp(name, "rust")) return 0;
    return !strcmp(name, "clust") ? 1 : -1;
}

int64_t frontend_runtime(uint8_t *out, size_t capacity) {
    const char *path = getenv("CLUST_RUNTIME_LIB");
    return path ? copy_bytes(path, out, capacity) : -1;
}

int32_t frontend_darwin(void) {
#ifdef __APPLE__
    return 1;
#else
    return 0;
#endif
}

int32_t frontend_arm64(void) {
#if defined(__aarch64__) || defined(__arm64__)
    return 1;
#else
    return 0;
#endif
}

int32_t frontend_puro(void) {
    if (coli_only) return 0;
    const char *mode = getenv("CLUST_PURO");
    if (!mode || !strcmp(mode, "optimize")) return 2;
    if (!strcmp(mode, "analyze")) return 1;
    if (!strcmp(mode, "off")) return 0;
    return 3;
}

int32_t frontend_explain(void) {
    return getenv("CLUST_PURO_EXPLAIN") != NULL;
}

// An explicit list replaces the defaults. An empty list replays pre-T1 PURO.
int32_t frontend_puro_trials(void) {
    const char *p = getenv("CLUST_PURO_TRIALS");
    if (!p) p = "t1,t2,t3,t4";
    int32_t mask = 0;
    while (*p) {
        if (p[0] != 't' || p[1] < '1' || p[1] > '5') return 0;
        mask |= 1 << (p[1] - '1');
        p += 2;
        if (!*p) break;
        if (*p++ != ',' || !*p) return 0;
    }
#if !defined(__BYTE_ORDER__) || __BYTE_ORDER__ != __ORDER_LITTLE_ENDIAN__
    mask &= ~8;  // A native packed load must decode little-endian lanes.
#endif
    return mask;
}

// Native PURO uses A8.4 unless a comparison stage is selected. COLI-only
// bypasses this pipeline in the driver regardless of the selector.
int32_t frontend_semantic(void) {
    const char *s = getenv("CLUST_SEMANTIC");
    if (!s || !*s || !strcmp(s, "a8.4")) return 31;
    if (!strcmp(s, "off")) return 0;
    if (!strcmp(s, "f0")) return 20;
    if (!strcmp(s, "f1")) return 21;
    if (!strcmp(s, "f2")) return 22;
    if (!strcmp(s, "f3")) return 23;
    if (!strcmp(s, "a4")) return 24;
    if (!strcmp(s, "a5")) return 25;
    if (!strcmp(s, "a6")) return 26;
    if (!strcmp(s, "a7")) return 27;
    if (!strcmp(s, "a8")) return 28;
    if (!strcmp(s, "a8.2")) return 29;
    if (!strcmp(s, "a8.3")) return 30;
    if (s[0] == 'a' && s[1] >= '0' && s[1] <= '3' && !s[2]) return 16 + s[1] - '0';
    if (s[0] == 'v' && s[1] >= '0' && s[1] <= '3' && !s[2]) return 12 + s[1] - '0';
    if (s[0] == 'u' && s[1] >= '0' && s[1] <= '3' && !s[2]) return 8 + s[1] - '0';
    if (s[0] == 's' && s[1] >= '0' && s[1] <= '6' && !s[2]) return 1 + s[1] - '0';
    return -1;
}

// Native PURO includes M1-M10 and U11-U13. M14 and M15 are opt-in. Zero replays the
// pre-model pipeline. Empty or malformed overrides keep the rules disabled.
int32_t frontend_puro_models(void) {
    const char *s = getenv("CLUST_PURO_MODELS");
    // A named historical semantic stage must still reproduce its own IR.
    if (!s) return frontend_semantic() >= 31 ? 13 : 0;
    if (s[0] == '1' && s[1] >= '0' && s[1] <= '5' && !s[2]) return 10 + s[1] - '0';
    return s[0] >= '1' && s[0] <= '9' && !s[1] ? s[0] - '0' : 0;
}

int32_t frontend_semantic_trace(void) {
    const char *s = getenv("CLUST_SEMANTIC_TRACE");
    return s && !strcmp(s, "1");
}

// The native CLI and its native code generator use the same local target.
// Restrict UDOT to Apple arm64 builds that guarantee the instruction.
int32_t frontend_semantic_dotprod(void) {
#if defined(__APPLE__) && defined(__aarch64__) && defined(__ARM_FEATURE_DOTPROD)
    const char *portable = getenv("CLUST_SEMANTIC_PORTABLE");
    return !portable || strcmp(portable, "1") != 0;
#else
    return 0;
#endif
}

// The cache is optional. Only the Clust frontend interprets its payload.
// The directory is supplied explicitly and the format has a reserved name.
static const char cache_file[] = "lira-a84-v1.bin";

int32_t frontend_lira_target(void) {
    const char *path = getenv("CLUST_SEMANTIC_CACHE");
    if (!path || !*path) return -1;
    const uint16_t endian = 1;
    return frontend_arm64() | (frontend_darwin() << 1) |
           (frontend_semantic_dotprod() << 2) | (*(const uint8_t *)&endian << 3) |
           ((int32_t)sizeof(void *) << 4) | (frontend_puro_trials() << 8) | (frontend_puro_models() << 16);
}

static int cache_directory(void) {
    const char *path = getenv("CLUST_SEMANTIC_CACHE");
    return path && *path ? open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) : -1;
}

// Detect torn or accidentally damaged snapshots. A checksum never serves as
// evidence about the source or the legality of a compiler transformation.
static uint64_t cache_checksum(const uint8_t *bytes, size_t size) {
    uint64_t value = UINT64_C(0x314152494c);
    for (size_t i = 0; i < size; i++)
        value = (value ^ bytes[i]) * UINT64_C(1099511628211);
    return value;
}

int32_t frontend_lira_read(uint8_t *bytes, size_t capacity) {
    int dir = cache_directory();
    if (dir < 0) return -1;
    int fd = openat(dir, cache_file, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    int absent = fd < 0 && errno == ENOENT;
    close(dir);
    if (fd < 0) return absent ? 0 : -1;
    struct stat s;
    int32_t result = -1;
    uint64_t header;
    if (!fstat(fd, &s) && S_ISREG(s.st_mode)) {
        result = 0;
        if (s.st_size > (off_t)sizeof(header) && (uint64_t)s.st_size <= capacity + sizeof(header)) {
            size_t len = (size_t)s.st_size - sizeof(header);
            if (read(fd, &header, sizeof(header)) == (ssize_t)sizeof(header) &&
                read(fd, bytes, len) == (ssize_t)len && header == cache_checksum(bytes, len))
                result = (int32_t)len;
        }
    }
    close(fd);
    return result;
}

int32_t frontend_lira_write(const uint8_t *bytes, size_t len) {
    int dir = cache_directory();
    if (dir < 0) return 0;
    char temp[64];
    snprintf(temp, sizeof(temp), ".lira-a84-%ld.tmp", (long)getpid());
    int fd = openat(dir, temp, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0600);
    int saved = 0;
    if (fd >= 0) {
        uint64_t header = cache_checksum(bytes, len);
        int ok = write(fd, &header, sizeof(header)) == (ssize_t)sizeof(header) &&
                 write(fd, bytes, len) == (ssize_t)len;
        if (!close(fd) && ok && !renameat(dir, temp, dir, cache_file)) saved = 1;
        else unlinkat(dir, temp, 0);
    }
    close(dir);
    return saved;
}
