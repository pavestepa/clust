#define _GNU_SOURCE
#include <limits.h>
#include <locale.h>
#include <regex.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#ifdef __APPLE__
#include <xlocale.h>
#endif

enum { MAX_GROUPS = 32, REGEX_ERROR = -36 };

typedef struct {
    regex_t compiled;
    size_t refs;
    locale_t locale;
} Pattern;

// The calling thread's locale is restored before returning to Clust.
uint64_t clust_std_regex_new_v1(const char *text, size_t n, int32_t ignore_case) {
    if (!n || text[n - 1] || memchr(text, 0, n - 1)) return 0;
    Pattern *p = calloc(1, sizeof(*p));
    if (!p) return 0;
    p->locale = newlocale(LC_ALL_MASK, "C.UTF-8", NULL);
    if (!p->locale) p->locale = newlocale(LC_ALL_MASK, "en_US.UTF-8", NULL);
    if (!p->locale) { free(p); return 0; }
    locale_t saved = uselocale(p->locale);
    int rc = regcomp(&p->compiled, text, REG_EXTENDED | (ignore_case ? REG_ICASE : 0));
    uselocale(saved);
    if (rc || p->compiled.re_nsub > MAX_GROUPS) {
        if (!rc) regfree(&p->compiled);
        freelocale(p->locale);
        free(p);
        return 0;
    }
    p->refs = 1;
    return (uintptr_t)p;
}

void clust_std_regex_ref_v1(uint64_t id, int32_t retain) {
    Pattern *p = (Pattern *)(uintptr_t)id;
    if (!p) return;
    if (retain) p->refs++;
    else if (!--p->refs) {
        regfree(&p->compiled);
        freelocale(p->locale);
        free(p);
    }
}

int32_t clust_std_regex_find_v1(uint64_t id, const char *input, size_t n, size_t start,
                                uint8_t *out, size_t capacity) {
    Pattern *p = (Pattern *)(uintptr_t)id;
    if (!p || start > n || n > INT_MAX || capacity < 8 * (p->compiled.re_nsub + 1)) return -1;
    if (!input) input = "";
    if (start < n && (input[start] & 0xc0) == 0x80) return -1;
    regmatch_t groups[MAX_GROUPS + 1];
    size_t count = p->compiled.re_nsub + 1;
    groups[0].rm_so = (regoff_t)start;
    groups[0].rm_eo = (regoff_t)n;
    locale_t saved = uselocale(p->locale);
    int rc = regexec(&p->compiled, input, count, groups, REG_STARTEND | (start ? REG_NOTBOL : 0));
    uselocale(saved);
    if (rc) return rc == REG_NOMATCH ? 0 : REGEX_ERROR;
    for (size_t i = 0; i < count; i++) {
        uint32_t first = (uint32_t)groups[i].rm_so, last = (uint32_t)groups[i].rm_eo;
        for (size_t j = 0; j < 4; j++) {
            out[8 * i + j] = (uint8_t)(first >> (8 * j));
            out[8 * i + 4 + j] = (uint8_t)(last >> (8 * j));
        }
    }
    return (int32_t)count;
}
