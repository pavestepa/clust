#include "provider.h"
#include <zlib.h>

#define SYMBOLS(X) X(deflateInit2_) X(deflate) X(deflateEnd) \
    X(inflateInit2_) X(inflate) X(inflateEnd) X(inflateReset)
#ifdef __APPLE__
PROVIDER(SYMBOLS, "/usr/lib/libz.1.dylib", NULL)
#else
PROVIDER(SYMBOLS, "libz.so.1", NULL)
#endif

// The caller grows its initialized buffer on OVERFLOW. Never allocate in
// proportion to a length claimed by a gzip or zlib header.
int64_t clust_std_codec_v1(int32_t bits, int32_t level, const uint8_t *src, size_t n,
                           uint8_t *dest, size_t capacity) {
    if (!available()) return UNAVAILABLE;
    if ((bits != 31 && bits != 15 && bits != -15) || level < -2 || level > 9 ||
        n > UINT_MAX || !capacity || capacity > UINT_MAX) return INVALID;
    z_stream z = {0};
    int decode = level == -2;
    int rc = decode ? api.inflateInit2_(&z, bits, ZLIB_VERSION, sizeof(z))
                    : api.deflateInit2_(&z, level, Z_DEFLATED, bits, 8, Z_DEFAULT_STRATEGY,
                                        ZLIB_VERSION, sizeof(z));
    if (rc != Z_OK) return rc == Z_MEM_ERROR ? EXHAUSTED : INVALID;
    z.next_in = (Bytef *)src;
    z.avail_in = (uInt)n;
    z.next_out = dest;
    z.avail_out = (uInt)capacity;
    do {
        rc = decode ? api.inflate(&z, Z_FINISH) : api.deflate(&z, Z_FINISH);
        if (!decode || bits != 31 || rc != Z_STREAM_END || !z.avail_in) break;
        // A gzip file may consist of several concatenated members.
        rc = api.inflateReset(&z);
    } while (rc == Z_OK && z.avail_out);
    int64_t result;
    if (rc == Z_STREAM_END && !z.avail_in) result = (int64_t)(capacity - z.avail_out);
    else if (!z.avail_out && (rc == Z_OK || rc == Z_BUF_ERROR)) result = OVERFLOW;
    else result = rc == Z_MEM_ERROR ? EXHAUSTED : -33;
    if (decode) api.inflateEnd(&z);
    else api.deflateEnd(&z);
    return result;
}
