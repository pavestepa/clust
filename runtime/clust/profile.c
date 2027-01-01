#include <stdint.h>
#include <sys/resource.h>
#include <unistd.h>

// Export cumulative process counters. Normalize Darwin bytes and Linux KiB.
int64_t clust_std_usage_v1(int32_t metric) {
    if (!metric) return getpid();
    struct rusage usage;
    if (getrusage(RUSAGE_SELF, &usage)) return -8;
    if (metric == 1 || metric == 2) {
        struct timeval t = metric == 1 ? usage.ru_utime : usage.ru_stime;
        return (int64_t)t.tv_sec * 1000000 + t.tv_usec;
    }
    if (metric == 3) {
#ifdef __APPLE__
        return usage.ru_maxrss;
#else
        return (int64_t)usage.ru_maxrss * 1024;
#endif
    }
    if (metric == 4) return usage.ru_nvcsw + usage.ru_nivcsw;
    if (metric == 5) return usage.ru_majflt;
    return -1;
}
