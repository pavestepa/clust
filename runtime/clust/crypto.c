#include "provider.h"
#if __has_include(<openssl/evp.h>)
#include <openssl/evp.h>
#include <openssl/rand.h>
#endif

enum { PROVIDER_ERROR = -34, AUTH_FAILED = -35 };

#if defined(OPENSSL_VERSION_MAJOR) && OPENSSL_VERSION_MAJOR == 3
#define SYMBOLS(X) X(EVP_Q_digest) X(EVP_Q_mac) X(CRYPTO_memcmp) X(RAND_bytes) \
    X(EVP_CIPHER_CTX_new) X(EVP_CIPHER_CTX_free) X(EVP_CipherInit_ex) \
    X(EVP_CipherUpdate) X(EVP_CipherFinal_ex) X(EVP_CIPHER_CTX_ctrl) \
    X(EVP_aes_256_gcm) X(OPENSSL_cleanse)
#ifdef __APPLE__
PROVIDER(SYMBOLS, "/opt/homebrew/opt/openssl@3/lib/libcrypto.3.dylib",
         "/usr/local/opt/openssl@3/lib/libcrypto.3.dylib")
#else
PROVIDER(SYMBOLS, "libcrypto.so.3", NULL)
#endif

int32_t clust_std_crypto_v1(int32_t op, const uint8_t *key, size_t k, const uint8_t *data,
                            size_t n, uint8_t *out, size_t size) {
    if (!available()) return UNAVAILABLE;
    if (!key) key = (const uint8_t *)"";
    if (!data) data = (const uint8_t *)"";
    if (op == 0) return size <= INT_MAX && (!size || api.RAND_bytes(out, (int)size) == 1)
                         ? 0 : PROVIDER_ERROR;
    if (op == 1) return k == n && api.CRYPTO_memcmp(key, data, n) == 0;
    if (op < 2 || op > 4 || size != (op == 3 ? 64 : 32)) return INVALID;
    size_t written = 0;
    if (op == 4) {
        if (!api.EVP_Q_mac(NULL, "HMAC", NULL, "SHA256", NULL, key, k, data, n, out,
                           size, &written)) return PROVIDER_ERROR;
    } else if (api.EVP_Q_digest(NULL, op == 3 ? "SHA512" : "SHA256", NULL,
                                data, n, out, &written) != 1) return PROVIDER_ERROR;
    return written == size ? 0 : PROVIDER_ERROR;
}

// Wire format: 12-byte random nonce, ciphertext, 16-byte authentication tag.
// The private working buffer is cleared even on authentication failure.
int32_t clust_std_aead_v1(int32_t seal, const uint8_t *key, size_t k, const uint8_t *data,
                          size_t n, const uint8_t *aad, size_t a, uint8_t *out, size_t size) {
    if (!available()) return UNAVAILABLE;
    if (k != 32 || a > INT_MAX || n > INT_MAX || (!seal && n < 28) ||
        size != (seal ? n + 28 : n - 28)) return INVALID;
    size_t length = seal ? n : size;
    if (seal && api.RAND_bytes(out, 12) != 1) return PROVIDER_ERROR;
    EVP_CIPHER_CTX *ctx = api.EVP_CIPHER_CTX_new();
    if (!ctx) return EXHAUSTED;
    int rc = PROVIDER_ERROR, used = 0, tail = 0;
    uint8_t *work = malloc(length + EVP_MAX_BLOCK_LENGTH);
    if (!work) { rc = EXHAUSTED; goto done; }
    if (api.EVP_CipherInit_ex(ctx, api.EVP_aes_256_gcm(), NULL, key,
                              seal ? out : data, seal) != 1) goto done;
    if (a && api.EVP_CipherUpdate(ctx, NULL, &tail, aad, (int)a) != 1) goto done;
    if (length && api.EVP_CipherUpdate(ctx, work, &used, seal ? data : data + 12,
                                       (int)length) != 1) goto done;
    if (!seal && api.EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_SET_TAG, 16,
                                         (void *)(data + n - 16)) != 1) goto done;
    if (api.EVP_CipherFinal_ex(ctx, work + used, &tail) != 1) {
        if (!seal) rc = AUTH_FAILED;
        goto done;
    }
    if ((size_t)used + (size_t)tail != length) goto done;
    if (seal && api.EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_GET_TAG, 16, out + 12 + n) != 1)
        goto done;
    if (length) memcpy(seal ? out + 12 : out, work, length);
    rc = 0;
done:
    api.EVP_CIPHER_CTX_free(ctx);
    if (work) { api.OPENSSL_cleanse(work, length + EVP_MAX_BLOCK_LENGTH); free(work); }
    return rc;
}
#else
int32_t clust_std_crypto_v1(int32_t op, const uint8_t *key, size_t k, const uint8_t *data,
                            size_t n, uint8_t *out, size_t size) {
    (void)op; (void)key; (void)k; (void)data; (void)n; (void)out; (void)size;
    return UNAVAILABLE;
}
int32_t clust_std_aead_v1(int32_t seal, const uint8_t *key, size_t k, const uint8_t *data,
                          size_t n, const uint8_t *aad, size_t a, uint8_t *out, size_t size) {
    (void)aad; (void)a;
    return clust_std_crypto_v1(seal, key, k, data, n, out, size);
}
#endif
