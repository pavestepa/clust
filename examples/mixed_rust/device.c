#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>

typedef struct {
    size_t size;
} Device;

static size_t released = 0;

uint8_t *device_make(void) {
    Device *device = malloc(sizeof(*device));
    if (device != NULL) {
        device->size = 5;
    }
    return (uint8_t *)device;
}

void device_append(uint8_t *handle) {
    ((Device *)handle)->size += 1;
}

size_t device_size(const uint8_t *handle) {
    return ((const Device *)handle)->size;
}

void device_close(uint8_t *handle) {
    free(handle);
    released += 1;
}

size_t device_released(void) {
    return released;
}

// Own the device for the entire operation across the scalar ABI boundary.
int32_t device_run(void) {
    uint8_t *handle = device_make();
    if (handle == NULL) return 1;
    device_append(handle);
    size_t size = device_size(handle);
    device_close(handle);
    return (int32_t)(size + device_released());
}
