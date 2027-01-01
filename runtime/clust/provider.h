// Private adapters use their installed C headers for function types. Each
// provider lives in its own archive member and loads once, on first use.
#ifndef CLUST_PROVIDER_H
#define CLUST_PROVIDER_H
#include <dlfcn.h>
#include <limits.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define FIELD(name) __typeof__(&name) name;
#define RESOLVE(name) \
    api.name = (__typeof__(&name))dlsym(lib, #name); \
    if (!api.name) { dlclose(lib); return; }

#define PROVIDER(symbols, path, alternate) \
    static struct { symbols(FIELD) int ready; } api; \
    static pthread_once_t once = PTHREAD_ONCE_INIT; \
    static void load(void) { \
        void *lib = dlopen(path, RTLD_LOCAL | RTLD_NOW); \
        if (!lib && (alternate)) lib = dlopen(alternate, RTLD_LOCAL | RTLD_NOW); \
        if (!lib) return; \
        symbols(RESOLVE) \
        api.ready = 1; \
    } \
    static int available(void) { pthread_once(&once, load); return api.ready; }

enum { INVALID = -1, EXHAUSTED = -6, OVERFLOW = -7, UNAVAILABLE = -32 };
#endif
