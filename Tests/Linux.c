#include <openssl/evp.h>
int check_pbkdf(const char *pw, int len, const unsigned char *salt, int n, int rounds, unsigned char *out) {
    return PKCS5_PBKDF2_HMAC(pw,len,salt,n,rounds,EVP_sha256(),32,out);
}
