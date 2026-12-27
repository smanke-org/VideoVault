#include "CMedia.h"
#include <openssl/kdf.h>
#include <openssl/core_names.h>
#include <openssl/params.h>
int cm_argon2id(const uint8_t *pw, size_t pwlen, const uint8_t *salt, size_t saltlen, uint32_t mem, uint32_t passes, uint8_t *out, size_t outlen) {
  EVP_KDF *k = EVP_KDF_fetch(NULL, "ARGON2ID", NULL); if (!k) return 0;
  EVP_KDF_CTX *c = EVP_KDF_CTX_new(k); EVP_KDF_free(k); if (!c) return 0;
  uint32_t lanes = 1;
  OSSL_PARAM p[] = {
    OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_PASSWORD, (void *)pw, pwlen),
    OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_SALT, (void *)salt, saltlen),
    OSSL_PARAM_construct_uint32(OSSL_KDF_PARAM_ITER, &passes),
    OSSL_PARAM_construct_uint32(OSSL_KDF_PARAM_ARGON2_MEMCOST, &mem),
    OSSL_PARAM_construct_uint32(OSSL_KDF_PARAM_ARGON2_LANES, &lanes),
    OSSL_PARAM_construct_end() };
  int r = EVP_KDF_derive(c, out, outlen, p); EVP_KDF_CTX_free(c); return r == 1;
}
