// OpenSSL 3 is loaded only for TLS connections. Resolve the public symbols
// against the installed headers and keep the provider loaded for its lifetime.
#if __has_include(<openssl/ssl.h>)
#include <openssl/ssl.h>
#endif
#if defined(OPENSSL_VERSION_MAJOR) && OPENSSL_VERSION_MAJOR == 3
#include <dlfcn.h>
#include <openssl/err.h>
#include <openssl/x509v3.h>
#include <signal.h>
#include <time.h>

#define TLS_FUNCTIONS(X) \
    X(TLS_client_method) X(TLS_server_method) X(SSL_CTX_new) X(SSL_CTX_free) \
    X(SSL_CTX_ctrl) X(SSL_CTX_set_verify) X(SSL_CTX_set_default_verify_paths) \
    X(SSL_CTX_load_verify_locations) X(SSL_CTX_use_certificate_chain_file) \
    X(SSL_CTX_use_PrivateKey_file) X(SSL_CTX_check_private_key) X(SSL_CTX_set_default_passwd_cb) \
    X(SSL_new) X(SSL_free) X(SSL_set_fd) X(SSL_ctrl) X(SSL_set1_host) X(SSL_set_hostflags) \
    X(SSL_get0_param) X(X509_VERIFY_PARAM_set1_ip_asc) X(SSL_set_connect_state) \
    X(SSL_set_accept_state) X(SSL_do_handshake) X(SSL_get_error) X(ERR_clear_error) \
    X(SSL_read) X(SSL_write) X(SSL_shutdown)

#define DECLARE(name) __typeof__(&name) name;
static struct { TLS_FUNCTIONS(DECLARE) int ready; } api;
#undef DECLARE
static pthread_once_t provider = PTHREAD_ONCE_INIT;
static void load_provider(void) {
#ifdef __APPLE__
    void *lib = dlopen("/opt/homebrew/opt/openssl@3/lib/libssl.3.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!lib) lib = dlopen("/usr/local/opt/openssl@3/lib/libssl.3.dylib", RTLD_NOW | RTLD_LOCAL);
#else
    void *lib = dlopen("libssl.so.3", RTLD_NOW | RTLD_LOCAL);
#endif
    if (!lib) return;
#define LOAD(name) api.name = (__typeof__(&name))dlsym(lib, #name); if (!api.name) { dlclose(lib); return; }
    TLS_FUNCTIONS(LOAD)
#undef LOAD
    api.ready = 1;
}

// Do not prompt on the application's standard input for a key passphrase.
static int no_password(char *buf, int size, int rw, void *u) {
    (void)buf; (void)size; (void)rw; (void)u;
    return 0;
}

static int tls_configure(Socket *s, int server, const char *name, const char *path) {
    pthread_once(&provider, load_provider);
    if (!api.ready) return TLS_UNAVAILABLE;
    SSL_CTX *ctx = api.SSL_CTX_new(server ? api.TLS_server_method() : api.TLS_client_method());
    if (!ctx) return TLS_ERROR;
    SSL *ssl = NULL;
    if (!api.SSL_CTX_ctrl(ctx, SSL_CTRL_SET_MIN_PROTO_VERSION, TLS1_2_VERSION, NULL)) goto done;
    if (server) {
        api.SSL_CTX_set_default_passwd_cb(ctx, no_password);
        if (!api.SSL_CTX_use_certificate_chain_file(ctx, name) ||
            !api.SSL_CTX_use_PrivateKey_file(ctx, path, SSL_FILETYPE_PEM) ||
            !api.SSL_CTX_check_private_key(ctx)) goto done;
    } else {
        api.SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
        if (*path ? !api.SSL_CTX_load_verify_locations(ctx, path, NULL)
                  : !api.SSL_CTX_set_default_verify_paths(ctx)) goto done;
    }
    ssl = api.SSL_new(ctx);
    if (!ssl || !api.SSL_set_fd(ssl, s->fd)) goto done;
    if (server) api.SSL_set_accept_state(ssl);
    else {
        unsigned char ip[16];
        api.SSL_set_connect_state(ssl);
        if (inet_pton(AF_INET, name, ip) == 1 || inet_pton(AF_INET6, name, ip) == 1) {
            if (!api.X509_VERIFY_PARAM_set1_ip_asc(api.SSL_get0_param(ssl), name)) goto done;
        } else {
            api.SSL_set_hostflags(ssl, X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS);
            if (!api.SSL_set1_host(ssl, name) ||
                !api.SSL_ctrl(ssl, SSL_CTRL_SET_TLSEXT_HOSTNAME, TLSEXT_NAMETYPE_host_name, (void *)name)) goto done;
        }
    }
    s->tls = ssl;
done:
    api.SSL_CTX_free(ctx);
    if (ssl && !s->tls) api.SSL_free(ssl);
    return s->tls ? 0 : TLS_ERROR;
}

static void tls_free(Socket *s) {
    api.SSL_free(s->tls);
    s->tls = NULL;
}

static int tls_io(Socket *s, int op, void *data, int count) {
    // SO_NOSIGPIPE covers Darwin. On Linux, block SIGPIPE around the
    // OpenSSL socket BIO call and consume only a newly generated signal.
#ifdef __linux__
    sigset_t mask, previous, pending;
    sigemptyset(&mask);
    sigaddset(&mask, SIGPIPE);
    if (pthread_sigmask(SIG_BLOCK, &mask, &previous)) return IO_ERROR;
    sigpending(&pending);
#endif
    api.ERR_clear_error();
    int rc;
    if (!op) rc = api.SSL_do_handshake(s->tls);
    else if (op == 1) rc = api.SSL_read(s->tls, data, count);
    else if (op == 2) rc = api.SSL_write(s->tls, data, count);
    else rc = api.SSL_shutdown(s->tls);
    int status;
    if (rc > 0) status = (!op || op == 3) ? 0 : rc;
    else if (rc == 0 && op == 3) status = 0;
    else {
        int error = api.SSL_get_error(s->tls, rc);
        if (error == SSL_ERROR_WANT_READ || error == SSL_ERROR_WANT_WRITE) status = AGAIN;
        else if (op == 1 && error == SSL_ERROR_ZERO_RETURN) status = 0;
        else { s->failed = 1; status = TLS_ERROR; }
    }
#ifdef __linux__
    if (!sigismember(&pending, SIGPIPE)) {
        struct timespec zero = {0, 0};
        while (sigtimedwait(&mask, NULL, &zero) < 0 && errno == EINTR) {}
    }
    pthread_sigmask(SIG_SETMASK, &previous, NULL);
#endif
    return status;
}
#else
static int tls_configure(Socket *s, int server, const char *name, const char *path) {
    (void)s; (void)server; (void)name; (void)path;
    return TLS_UNAVAILABLE;
}
static void tls_free(Socket *s) { (void)s; }
static int tls_io(Socket *s, int op, void *data, int count) {
    (void)s; (void)op; (void)data; (void)count;
    return TLS_UNAVAILABLE;
}
#endif

int32_t clust_std_net_tls_v1(uint64_t id, int32_t server, const char *name, size_t n,
                             const char *path, size_t length) {
    Socket *s = (Socket *)(uintptr_t)id;
    if (!s || s->fd < 0 || s->kind != STREAM || s->tls || s->writing || s->failed) return INVALID;
    s->failed = 1;
    if (!terminated(name, n) || n < 2 || !terminated(path, length)) return INVALID;
    int rc = tls_configure(s, server, name, path);
    if (!rc) s->failed = 0;
    return rc;
}
