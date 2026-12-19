// Test-only counter, called from the extra proof in the instrumented module.
#include <stdio.h>
static size_t attempts;
void alias_attempt(void) { ++attempts; }
__attribute__((destructor)) static void report_attempts(void) {
    fprintf(stderr, "alias-attempts=%zu\n", attempts);
}
