#include <stdint.h>
#include <stddef.h>

typedef uint32_t (*Handler)(void *, const int32_t *, const int32_t *, int32_t *);
typedef struct {
    void *context;
    Handler apply;
} Binding;

extern Handler select_add(int32_t);
extern uint32_t invoke(const Binding *, const int32_t *, const int32_t *, int32_t *);
extern uint32_t add(void *, const int32_t *, const int32_t *, int32_t *);

uint32_t host_add(void *context, const int32_t *a, const int32_t *b, int32_t *out) {
    *out = *a + *b + *(const int32_t *)context;
    return 2;
}

int main(void) {
    int32_t offset = 2, a = 32, b = 8, out = -1;
    Binding binding = {&offset, select_add(0)};
    if (binding.apply != NULL || invoke(&binding, &a, &b, &out) || out != -1) return 1;
    binding.apply = select_add(1);
    if (binding.apply != host_add || invoke(&binding, &a, &b, &out) != 2 || out != 42) return 2;
    offset = 3;
    binding.apply = select_add(2);
    if (binding.apply != add || invoke(&binding, &a, &b, &out) != 1 || out != 43) return 3;
    return 0;
}
