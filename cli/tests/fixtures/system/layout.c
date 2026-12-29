#include <stddef.h>
#include <stdint.h>
struct Meta { uint8_t tag; uint32_t count; };
struct Packet { uint16_t id; uint8_t *data; struct Meta header; };
extern int32_t verify(struct Packet *, size_t, size_t, size_t, size_t);
int main(void) {
    uint8_t value = 0;
    struct Packet p[2] = {{0}, {8, &value, {11, 12345}}};
    int result = verify(p, sizeof *p, _Alignof(struct Packet),
                        offsetof(struct Packet, data), offsetof(struct Packet, header));
    if (result) return result;
    return value != 9 || p[1].header.count != 42 || p[0].header.tag != 11 ||
           p[0].header.count != 42 || p[0].data != &value || p[0].id != 8;
}
