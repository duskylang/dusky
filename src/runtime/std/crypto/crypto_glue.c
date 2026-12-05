#include <stddef.h>
#include <stdint.h>

#include "mbedtls/pk.h"
#include "psa/crypto.h"

#define DUSKY_CRYPTO_DONE 0
#define DUSKY_CRYPTO_INVALID_KEY -1
#define DUSKY_CRYPTO_BAD_SIGNATURE -2
#define DUSKY_CRYPTO_OUT_OF_MEMORY -3
#define DUSKY_CRYPTO_FAILED -4

#define DUSKY_CRYPTO_KEY_RSA 1
#define DUSKY_CRYPTO_KEY_EC 2

#define DUSKY_CRYPTO_SHA256 0
#define DUSKY_CRYPTO_SHA384 1
#define DUSKY_CRYPTO_SHA512 2

static int ensure_psa_ready(void) {
    static int is_ready = 0;
    if (is_ready) {
        return DUSKY_CRYPTO_DONE;
    }
    if (psa_crypto_init() != PSA_SUCCESS) {
        return DUSKY_CRYPTO_FAILED;
    }
    is_ready = 1;
    return DUSKY_CRYPTO_DONE;
}

static int import_failure(psa_status_t status) {
    return status == PSA_ERROR_INSUFFICIENT_MEMORY ? DUSKY_CRYPTO_OUT_OF_MEMORY : DUSKY_CRYPTO_INVALID_KEY;
}

static int key_kind_of(psa_key_type_t type, size_t bits) {
    if (PSA_KEY_TYPE_IS_RSA(type)) {
        return DUSKY_CRYPTO_KEY_RSA;
    }
    int is_supported_curve = PSA_KEY_TYPE_IS_ECC(type) && PSA_KEY_TYPE_ECC_GET_FAMILY(type) == PSA_ECC_FAMILY_SECP_R1 && (bits == 256 || bits == 384);
    return is_supported_curve ? DUSKY_CRYPTO_KEY_EC : 0;
}

static int export_key_material(psa_key_id_t key_id, int is_private, int *kind, size_t *bits, unsigned char *out, size_t capacity, size_t *out_length) {
    psa_key_attributes_t attributes = PSA_KEY_ATTRIBUTES_INIT;
    if (psa_get_key_attributes(key_id, &attributes) != PSA_SUCCESS) {
        return DUSKY_CRYPTO_FAILED;
    }
    *bits = psa_get_key_bits(&attributes);
    *kind = key_kind_of(psa_get_key_type(&attributes), *bits);
    psa_reset_key_attributes(&attributes);
    if (*kind == 0) {
        return DUSKY_CRYPTO_INVALID_KEY;
    }
    psa_status_t status = is_private ? psa_export_key(key_id, out, capacity, out_length) : psa_export_public_key(key_id, out, capacity, out_length);
    return status == PSA_SUCCESS ? DUSKY_CRYPTO_DONE : import_failure(status);
}

int dusky_crypto_parse_key(const unsigned char *der, size_t der_length, int is_private, int *kind, size_t *bits, unsigned char *out, size_t capacity, size_t *out_length) {
    int status = ensure_psa_ready();
    if (status != DUSKY_CRYPTO_DONE) {
        return status;
    }
    mbedtls_pk_context pk;
    mbedtls_pk_init(&pk);
    int parsed = is_private ? mbedtls_pk_parse_key(&pk, der, der_length, NULL, 0) : mbedtls_pk_parse_public_key(&pk, der, der_length);
    if (parsed != 0) {
        mbedtls_pk_free(&pk);
        return DUSKY_CRYPTO_INVALID_KEY;
    }
    psa_key_attributes_t attributes = PSA_KEY_ATTRIBUTES_INIT;
    psa_key_usage_t usage = is_private ? PSA_KEY_USAGE_SIGN_HASH : PSA_KEY_USAGE_VERIFY_HASH;
    if (mbedtls_pk_get_psa_attributes(&pk, usage, &attributes) != 0) {
        psa_reset_key_attributes(&attributes);
        mbedtls_pk_free(&pk);
        return DUSKY_CRYPTO_INVALID_KEY;
    }
    psa_key_id_t key_id = PSA_KEY_ID_NULL;
    int imported = mbedtls_pk_import_into_psa(&pk, &attributes, &key_id);
    psa_reset_key_attributes(&attributes);
    mbedtls_pk_free(&pk);
    if (imported != 0) {
        return imported == MBEDTLS_ERR_PK_ALLOC_FAILED ? DUSKY_CRYPTO_OUT_OF_MEMORY : DUSKY_CRYPTO_INVALID_KEY;
    }
    status = export_key_material(key_id, is_private, kind, bits, out, capacity, out_length);
    psa_destroy_key(key_id);
    return status;
}

int dusky_crypto_generate_rsa_key(size_t bits, unsigned char *out, size_t capacity, size_t *out_length) {
    int status = ensure_psa_ready();
    if (status != DUSKY_CRYPTO_DONE) {
        return status;
    }
    psa_key_attributes_t attributes = PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_type(&attributes, PSA_KEY_TYPE_RSA_KEY_PAIR);
    psa_set_key_bits(&attributes, bits);
    psa_set_key_usage_flags(&attributes, PSA_KEY_USAGE_EXPORT);
    psa_key_id_t key_id = PSA_KEY_ID_NULL;
    psa_status_t generated = psa_generate_key(&attributes, &key_id);
    psa_reset_key_attributes(&attributes);
    if (generated != PSA_SUCCESS) {
        return generated == PSA_ERROR_INSUFFICIENT_MEMORY ? DUSKY_CRYPTO_OUT_OF_MEMORY : DUSKY_CRYPTO_FAILED;
    }
    psa_status_t exported = psa_export_key(key_id, out, capacity, out_length);
    psa_destroy_key(key_id);
    return exported == PSA_SUCCESS ? DUSKY_CRYPTO_DONE : DUSKY_CRYPTO_FAILED;
}

int dusky_crypto_rsa_public_key(const unsigned char *private_der, size_t private_length, unsigned char *out, size_t capacity, size_t *out_length) {
    int status = ensure_psa_ready();
    if (status != DUSKY_CRYPTO_DONE) {
        return status;
    }
    psa_key_attributes_t attributes = PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_type(&attributes, PSA_KEY_TYPE_RSA_KEY_PAIR);
    psa_key_id_t key_id = PSA_KEY_ID_NULL;
    psa_status_t imported = psa_import_key(&attributes, private_der, private_length, &key_id);
    psa_reset_key_attributes(&attributes);
    if (imported != PSA_SUCCESS) {
        return import_failure(imported);
    }
    psa_status_t exported = psa_export_public_key(key_id, out, capacity, out_length);
    psa_destroy_key(key_id);
    return exported == PSA_SUCCESS ? DUSKY_CRYPTO_DONE : DUSKY_CRYPTO_FAILED;
}

static psa_algorithm_t rsa_signature_algorithm(int is_pss, int hash) {
    psa_algorithm_t hash_algorithm = PSA_ALG_SHA_256;
    if (hash == DUSKY_CRYPTO_SHA384) {
        hash_algorithm = PSA_ALG_SHA_384;
    }
    if (hash == DUSKY_CRYPTO_SHA512) {
        hash_algorithm = PSA_ALG_SHA_512;
    }
    return is_pss ? PSA_ALG_RSA_PSS(hash_algorithm) : PSA_ALG_RSA_PKCS1V15_SIGN(hash_algorithm);
}

int dusky_crypto_import_rsa_key(const unsigned char *der, size_t der_length, int is_private, int is_pss, uint32_t *key_id) {
    int status = ensure_psa_ready();
    if (status != DUSKY_CRYPTO_DONE) {
        return status;
    }
    psa_key_attributes_t attributes = PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_type(&attributes, is_private ? PSA_KEY_TYPE_RSA_KEY_PAIR : PSA_KEY_TYPE_RSA_PUBLIC_KEY);
    psa_set_key_usage_flags(&attributes, is_private ? PSA_KEY_USAGE_SIGN_MESSAGE | PSA_KEY_USAGE_VERIFY_MESSAGE : PSA_KEY_USAGE_VERIFY_MESSAGE);
    psa_set_key_algorithm(&attributes, is_pss ? PSA_ALG_RSA_PSS(PSA_ALG_ANY_HASH) : PSA_ALG_RSA_PKCS1V15_SIGN(PSA_ALG_ANY_HASH));
    psa_key_id_t imported_id = PSA_KEY_ID_NULL;
    psa_status_t imported = psa_import_key(&attributes, der, der_length, &imported_id);
    psa_reset_key_attributes(&attributes);
    if (imported != PSA_SUCCESS) {
        return import_failure(imported);
    }
    *key_id = imported_id;
    return DUSKY_CRYPTO_DONE;
}

int dusky_crypto_rsa_sign(uint32_t key_id, int is_pss, int hash, const unsigned char *message, size_t message_length, unsigned char *signature, size_t capacity, size_t *signature_length) {
    psa_status_t status = psa_sign_message(key_id, rsa_signature_algorithm(is_pss, hash), message, message_length, signature, capacity, signature_length);
    if (status == PSA_SUCCESS) {
        return DUSKY_CRYPTO_DONE;
    }
    return status == PSA_ERROR_INSUFFICIENT_MEMORY ? DUSKY_CRYPTO_OUT_OF_MEMORY : DUSKY_CRYPTO_FAILED;
}

int dusky_crypto_rsa_verify(uint32_t key_id, int is_pss, int hash, const unsigned char *message, size_t message_length, const unsigned char *signature, size_t signature_length) {
    psa_status_t status = psa_verify_message(key_id, rsa_signature_algorithm(is_pss, hash), message, message_length, signature, signature_length);
    if (status == PSA_SUCCESS) {
        return DUSKY_CRYPTO_DONE;
    }
    return status == PSA_ERROR_INSUFFICIENT_MEMORY ? DUSKY_CRYPTO_OUT_OF_MEMORY : DUSKY_CRYPTO_BAD_SIGNATURE;
}

void dusky_crypto_destroy_key(uint32_t key_id) {
    psa_destroy_key(key_id);
}
