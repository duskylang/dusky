#include <limits.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "mbedtls/pk.h"
#include "mbedtls/ssl.h"
#include "mbedtls/ssl_ticket.h"
#include "mbedtls/x509_crt.h"
#include "psa/crypto.h"

#define DUSKY_TLS_DONE 0
#define DUSKY_TLS_WANT_MORE 1
#define DUSKY_TLS_FAILED -1
#define DUSKY_TLS_UNTRUSTED -2
#define DUSKY_TLS_EXPIRED -3
#define DUSKY_TLS_WRONG_HOST -4
#define DUSKY_TLS_OUT_OF_MEMORY -5
#define DUSKY_TLS_INVALID -6
#define DUSKY_TLS_END -7

#define DUSKY_TLS_FIRST_QUEUE_CAPACITY 4096
#define DUSKY_TLS_MAX_IDLE_RETRIES 8
#define DUSKY_TLS_TICKET_LIFETIME_SECONDS 86400
#define DUSKY_TLS_RECORD_HEADER_LENGTH 5
#define DUSKY_TLS_HANDSHAKE_RECORD 22
#define DUSKY_TLS_MAX_RECORD_LENGTH (16384 + 2048)

typedef struct {
    unsigned char *bytes;
    size_t length;
    size_t capacity;
    size_t offset;
} ByteQueue;

typedef struct {
    mbedtls_x509_crt chain;
    mbedtls_pk_context key;
} DuskyTlsCertificate;

typedef struct {
    mbedtls_ssl_config ssl;
    mbedtls_x509_crt ca;
    mbedtls_ssl_ticket_context ticket;
    char **alpn_list;
    size_t alpn_count;
} DuskyTlsConfig;

typedef struct {
    unsigned char header[DUSKY_TLS_RECORD_HEADER_LENGTH];
    size_t header_filled;
    size_t body_remaining;
} RecordFraming;

typedef struct {
    mbedtls_ssl_context ssl;
    DuskyTlsConfig *config;
    int is_set_up;
    ByteQueue input;
    ByteQueue output;
    RecordFraming framing;
} DuskyTlsSession;

static int byte_queue_append(ByteQueue *queue, const unsigned char *data, size_t length) {
    if (length == 0) {
        return DUSKY_TLS_DONE;
    }
    if (queue->offset > 0) {
        size_t remaining = queue->length - queue->offset;
        memmove(queue->bytes, queue->bytes + queue->offset, remaining);
        queue->length = remaining;
        queue->offset = 0;
    }
    if (length > SIZE_MAX - queue->length) {
        return DUSKY_TLS_OUT_OF_MEMORY;
    }
    size_t needed = queue->length + length;
    if (needed > queue->capacity) {
        size_t capacity = queue->capacity == 0 ? DUSKY_TLS_FIRST_QUEUE_CAPACITY : queue->capacity;
        while (capacity < needed) {
            if (capacity > SIZE_MAX / 2) {
                capacity = needed;
                break;
            }
            capacity *= 2;
        }
        unsigned char *bytes = realloc(queue->bytes, capacity);
        if (bytes == NULL) {
            return DUSKY_TLS_OUT_OF_MEMORY;
        }
        queue->bytes = bytes;
        queue->capacity = capacity;
    }
    memcpy(queue->bytes + queue->length, data, length);
    queue->length = needed;
    return DUSKY_TLS_DONE;
}

static size_t byte_queue_available(const ByteQueue *queue) {
    return queue->length - queue->offset;
}

static void byte_queue_consume(ByteQueue *queue, size_t count) {
    queue->offset += count;
    if (queue->offset == queue->length) {
        queue->offset = 0;
        queue->length = 0;
    }
}

static unsigned char *copy_with_terminator(const unsigned char *text, size_t length) {
    unsigned char *copy = malloc(length + 1);
    if (copy == NULL) {
        return NULL;
    }
    memcpy(copy, text, length);
    copy[length] = 0;
    return copy;
}

static int parse_pem_certificates(mbedtls_x509_crt *chain, const unsigned char *pem, size_t length) {
    unsigned char *text = copy_with_terminator(pem, length);
    if (text == NULL) {
        return DUSKY_TLS_OUT_OF_MEMORY;
    }
    int status = mbedtls_x509_crt_parse(chain, text, length + 1);
    free(text);
    return status == 0 ? DUSKY_TLS_DONE : DUSKY_TLS_INVALID;
}

static int parse_pem_key(mbedtls_pk_context *key, const unsigned char *pem, size_t length) {
    unsigned char *text = copy_with_terminator(pem, length);
    if (text == NULL) {
        return DUSKY_TLS_OUT_OF_MEMORY;
    }
    int status = mbedtls_pk_parse_key(key, text, length + 1, NULL, 0);
    free(text);
    return status == 0 ? DUSKY_TLS_DONE : DUSKY_TLS_INVALID;
}

int dusky_tls_global_init(void) {
    static int is_ready = 0;
    if (is_ready) {
        return DUSKY_TLS_DONE;
    }
    if (psa_crypto_init() != PSA_SUCCESS) {
        return DUSKY_TLS_FAILED;
    }
    is_ready = 1;
    return DUSKY_TLS_DONE;
}

void dusky_tls_certificate_free(DuskyTlsCertificate *certificate) {
    mbedtls_x509_crt_free(&certificate->chain);
    mbedtls_pk_free(&certificate->key);
    free(certificate);
}

DuskyTlsCertificate *dusky_tls_certificate_new(const unsigned char *cert_pem, size_t cert_length, const unsigned char *key_pem, size_t key_length, int *status) {
    DuskyTlsCertificate *certificate = calloc(1, sizeof *certificate);
    if (certificate == NULL) {
        *status = DUSKY_TLS_OUT_OF_MEMORY;
        return NULL;
    }
    mbedtls_x509_crt_init(&certificate->chain);
    mbedtls_pk_init(&certificate->key);
    *status = parse_pem_certificates(&certificate->chain, cert_pem, cert_length);
    if (*status == DUSKY_TLS_DONE) {
        *status = parse_pem_key(&certificate->key, key_pem, key_length);
    }
    if (*status != DUSKY_TLS_DONE) {
        dusky_tls_certificate_free(certificate);
        return NULL;
    }
    if (mbedtls_pk_check_pair(&certificate->chain.pk, &certificate->key) != 0) {
        *status = DUSKY_TLS_INVALID;
        dusky_tls_certificate_free(certificate);
        return NULL;
    }
    return certificate;
}

static void free_alpn_list(DuskyTlsConfig *config) {
    if (config->alpn_list == NULL) {
        return;
    }
    for (size_t i = 0; i < config->alpn_count; i++) {
        free(config->alpn_list[i]);
    }
    free(config->alpn_list);
    config->alpn_list = NULL;
    config->alpn_count = 0;
}

void dusky_tls_config_free(DuskyTlsConfig *config) {
    mbedtls_ssl_config_free(&config->ssl);
    mbedtls_x509_crt_free(&config->ca);
    mbedtls_ssl_ticket_free(&config->ticket);
    free_alpn_list(config);
    free(config);
}

static DuskyTlsConfig *new_config(int endpoint) {
    DuskyTlsConfig *config = calloc(1, sizeof *config);
    if (config == NULL) {
        return NULL;
    }
    mbedtls_ssl_config_init(&config->ssl);
    mbedtls_x509_crt_init(&config->ca);
    mbedtls_ssl_ticket_init(&config->ticket);
    if (mbedtls_ssl_config_defaults(&config->ssl, endpoint, MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT) != 0) {
        dusky_tls_config_free(config);
        return NULL;
    }
    return config;
}

DuskyTlsConfig *dusky_tls_client_config_new(int should_verify) {
    DuskyTlsConfig *config = new_config(MBEDTLS_SSL_IS_CLIENT);
    if (config == NULL) {
        return NULL;
    }
    mbedtls_ssl_conf_authmode(&config->ssl, should_verify ? MBEDTLS_SSL_VERIFY_REQUIRED : MBEDTLS_SSL_VERIFY_NONE);
    mbedtls_ssl_conf_ca_chain(&config->ssl, &config->ca, NULL);
    return config;
}

DuskyTlsConfig *dusky_tls_server_config_new(DuskyTlsCertificate *certificate) {
    DuskyTlsConfig *config = new_config(MBEDTLS_SSL_IS_SERVER);
    if (config == NULL) {
        return NULL;
    }
    mbedtls_ssl_conf_authmode(&config->ssl, MBEDTLS_SSL_VERIFY_NONE);
    if (mbedtls_ssl_conf_own_cert(&config->ssl, &certificate->chain, &certificate->key) != 0) {
        dusky_tls_config_free(config);
        return NULL;
    }
    if (mbedtls_ssl_ticket_setup(&config->ticket, PSA_ALG_GCM, PSA_KEY_TYPE_AES, 256, DUSKY_TLS_TICKET_LIFETIME_SECONDS) != 0) {
        dusky_tls_config_free(config);
        return NULL;
    }
    mbedtls_ssl_conf_session_tickets_cb(&config->ssl, mbedtls_ssl_ticket_write, mbedtls_ssl_ticket_parse, &config->ticket);
    return config;
}

int dusky_tls_config_add_ca_pem(DuskyTlsConfig *config, const unsigned char *pem, size_t length) {
    return parse_pem_certificates(&config->ca, pem, length);
}

int dusky_tls_config_add_ca_der(DuskyTlsConfig *config, const unsigned char *der, size_t length) {
    return mbedtls_x509_crt_parse_der(&config->ca, der, length) == 0 ? DUSKY_TLS_DONE : DUSKY_TLS_INVALID;
}

int dusky_tls_config_set_alpn(DuskyTlsConfig *config, const unsigned char *const *protos, const size_t *lengths, size_t count) {
    if (count == 0) {
        return DUSKY_TLS_DONE;
    }
    for (size_t i = 0; i < count; i++) {
        int is_invalid = lengths[i] == 0 || lengths[i] > 255 || memchr(protos[i], 0, lengths[i]) != NULL;
        if (is_invalid) {
            return DUSKY_TLS_INVALID;
        }
    }
    char **list = calloc(count + 1, sizeof(char *));
    if (list == NULL) {
        return DUSKY_TLS_OUT_OF_MEMORY;
    }
    for (size_t i = 0; i < count; i++) {
        list[i] = (char *)copy_with_terminator(protos[i], lengths[i]);
        if (list[i] == NULL) {
            for (size_t j = 0; j < i; j++) {
                free(list[j]);
            }
            free(list);
            return DUSKY_TLS_OUT_OF_MEMORY;
        }
    }
    if (mbedtls_ssl_conf_alpn_protocols(&config->ssl, (const char **)list) != 0) {
        for (size_t i = 0; i < count; i++) {
            free(list[i]);
        }
        free(list);
        return DUSKY_TLS_INVALID;
    }
    free_alpn_list(config);
    config->alpn_list = list;
    config->alpn_count = count;
    return DUSKY_TLS_DONE;
}

static int send_to_output(void *context, const unsigned char *data, size_t length) {
    DuskyTlsSession *session = context;
    size_t chunk = length > (size_t)INT_MAX ? (size_t)INT_MAX : length;
    if (byte_queue_append(&session->output, data, chunk) != DUSKY_TLS_DONE) {
        return MBEDTLS_ERR_SSL_ALLOC_FAILED;
    }
    return (int)chunk;
}

static int receive_from_input(void *context, unsigned char *buffer, size_t capacity) {
    DuskyTlsSession *session = context;
    size_t available = byte_queue_available(&session->input);
    if (available == 0) {
        return MBEDTLS_ERR_SSL_WANT_READ;
    }
    size_t count = available < capacity ? available : capacity;
    if (count > (size_t)INT_MAX) {
        count = (size_t)INT_MAX;
    }
    memcpy(buffer, session->input.bytes + session->input.offset, count);
    byte_queue_consume(&session->input, count);
    return (int)count;
}

void dusky_tls_session_free(DuskyTlsSession *session) {
    mbedtls_ssl_free(&session->ssl);
    free(session->input.bytes);
    free(session->output.bytes);
    free(session);
}

static int set_up_session(DuskyTlsSession *session) {
    if (mbedtls_ssl_setup(&session->ssl, &session->config->ssl) != 0) {
        return DUSKY_TLS_OUT_OF_MEMORY;
    }
    mbedtls_ssl_set_bio(&session->ssl, session, send_to_output, receive_from_input, NULL);
    session->is_set_up = 1;
    return DUSKY_TLS_DONE;
}

DuskyTlsSession *dusky_tls_session_new(DuskyTlsConfig *config, const char *host, size_t host_length) {
    DuskyTlsSession *session = calloc(1, sizeof *session);
    if (session == NULL) {
        return NULL;
    }
    mbedtls_ssl_init(&session->ssl);
    session->config = config;
    if (host == NULL) {
        return session;
    }
    if (host_length == 0 || memchr(host, 0, host_length) != NULL) {
        dusky_tls_session_free(session);
        return NULL;
    }
    if (set_up_session(session) != DUSKY_TLS_DONE) {
        dusky_tls_session_free(session);
        return NULL;
    }
    char *host_name = (char *)copy_with_terminator((const unsigned char *)host, host_length);
    int status = host_name == NULL ? -1 : mbedtls_ssl_set_hostname(&session->ssl, host_name);
    free(host_name);
    if (status != 0) {
        dusky_tls_session_free(session);
        return NULL;
    }
    return session;
}

static void track_record_framing(RecordFraming *framing, const unsigned char *data, size_t length) {
    size_t index = 0;
    while (index < length) {
        if (framing->body_remaining > 0) {
            size_t available = length - index;
            size_t taken = available < framing->body_remaining ? available : framing->body_remaining;
            framing->body_remaining -= taken;
            index += taken;
            continue;
        }
        framing->header[framing->header_filled] = data[index];
        framing->header_filled += 1;
        index += 1;
        if (framing->header_filled < DUSKY_TLS_RECORD_HEADER_LENGTH) {
            continue;
        }
        framing->body_remaining = ((size_t)framing->header[3] << 8) | framing->header[4];
        framing->header_filled = 0;
    }
}

int dusky_tls_feed(DuskyTlsSession *session, const unsigned char *data, size_t length) {
    int status = byte_queue_append(&session->input, data, length);
    if (status != DUSKY_TLS_DONE) {
        return status;
    }
    track_record_framing(&session->framing, data, length);
    return DUSKY_TLS_DONE;
}

int dusky_tls_has_partial_record(const DuskyTlsSession *session) {
    return session->framing.header_filled > 0 || session->framing.body_remaining > 0;
}

size_t dusky_tls_output_length(const DuskyTlsSession *session) {
    return byte_queue_available(&session->output);
}

const unsigned char *dusky_tls_output_bytes(const DuskyTlsSession *session) {
    return session->output.bytes + session->output.offset;
}

void dusky_tls_consume_output(DuskyTlsSession *session, size_t count) {
    byte_queue_consume(&session->output, count);
}

static int is_waiting(int status) {
    return status == MBEDTLS_ERR_SSL_WANT_READ || status == MBEDTLS_ERR_SSL_WANT_WRITE;
}

static int has_unread_input(DuskyTlsSession *session) {
    return byte_queue_available(&session->input) > 0 || mbedtls_ssl_check_pending(&session->ssl);
}

static int should_retry(DuskyTlsSession *session, int status, size_t input_before, int *idle_retries) {
    if (!is_waiting(status) || !has_unread_input(session)) {
        return 0;
    }
    if (byte_queue_available(&session->input) != input_before) {
        *idle_retries = 0;
        return 1;
    }
    *idle_retries += 1;
    return *idle_retries <= DUSKY_TLS_MAX_IDLE_RETRIES;
}

static int verify_failure(const DuskyTlsSession *session) {
    uint32_t flags = mbedtls_ssl_get_verify_result(&session->ssl);
    if (flags & MBEDTLS_X509_BADCERT_EXPIRED) {
        return DUSKY_TLS_EXPIRED;
    }
    if (flags & MBEDTLS_X509_BADCERT_CN_MISMATCH) {
        return DUSKY_TLS_WRONG_HOST;
    }
    return DUSKY_TLS_UNTRUSTED;
}

static int has_enough_input_to_start(const DuskyTlsSession *session) {
    size_t available = byte_queue_available(&session->input);
    if (available < DUSKY_TLS_RECORD_HEADER_LENGTH) {
        return 0;
    }
    const unsigned char *header = session->input.bytes + session->input.offset;
    size_t record_length = ((size_t)header[3] << 8) | header[4];
    int is_invalid_first_record = header[0] != DUSKY_TLS_HANDSHAKE_RECORD || record_length > DUSKY_TLS_MAX_RECORD_LENGTH;
    if (is_invalid_first_record) {
        return 1;
    }
    return available >= DUSKY_TLS_RECORD_HEADER_LENGTH + record_length;
}

int dusky_tls_handshake(DuskyTlsSession *session) {
    if (!session->is_set_up) {
        if (!has_enough_input_to_start(session)) {
            return DUSKY_TLS_WANT_MORE;
        }
        if (set_up_session(session) != DUSKY_TLS_DONE) {
            return DUSKY_TLS_OUT_OF_MEMORY;
        }
    }
    int idle_retries = 0;
    int status;
    size_t input_before;
    do {
        input_before = byte_queue_available(&session->input);
        status = mbedtls_ssl_handshake(&session->ssl);
    } while (should_retry(session, status, input_before, &idle_retries));
    if (status == 0) {
        return DUSKY_TLS_DONE;
    }
    if (is_waiting(status)) {
        return DUSKY_TLS_WANT_MORE;
    }
    if (status == MBEDTLS_ERR_X509_CERT_VERIFY_FAILED) {
        return verify_failure(session);
    }
    return DUSKY_TLS_FAILED;
}

ptrdiff_t dusky_tls_read(DuskyTlsSession *session, unsigned char *buffer, size_t capacity) {
    if (!session->is_set_up) {
        return 0;
    }
    int idle_retries = 0;
    for (;;) {
        size_t input_before = byte_queue_available(&session->input);
        int status = mbedtls_ssl_read(&session->ssl, buffer, capacity);
        if (status > 0) {
            return status;
        }
        if (status == MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET) {
            continue;
        }
        if (should_retry(session, status, input_before, &idle_retries)) {
            continue;
        }
        if (is_waiting(status)) {
            return 0;
        }
        if (status == 0 || status == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY) {
            return DUSKY_TLS_END;
        }
        return DUSKY_TLS_FAILED;
    }
}

ptrdiff_t dusky_tls_write(DuskyTlsSession *session, const unsigned char *data, size_t length) {
    if (!session->is_set_up) {
        return DUSKY_TLS_FAILED;
    }
    size_t written = 0;
    while (written < length) {
        int status = mbedtls_ssl_write(&session->ssl, data + written, length - written);
        if (status <= 0) {
            return DUSKY_TLS_FAILED;
        }
        written += (size_t)status;
    }
    return (ptrdiff_t)written;
}

int dusky_tls_close_notify(DuskyTlsSession *session) {
    if (!session->is_set_up) {
        return DUSKY_TLS_FAILED;
    }
    return mbedtls_ssl_close_notify(&session->ssl) == 0 ? DUSKY_TLS_DONE : DUSKY_TLS_FAILED;
}

const char *dusky_tls_get_alpn(const DuskyTlsSession *session, size_t *out_length) {
    if (!session->is_set_up) {
        *out_length = 0;
        return NULL;
    }
    const char *protocol = mbedtls_ssl_get_alpn_protocol(&session->ssl);
    if (protocol == NULL) {
        *out_length = 0;
        return NULL;
    }
    *out_length = strlen(protocol);
    return protocol;
}
