# Crypto test keys

Test-only keys and signatures for `test/success/crypto-asymmetric.dsk`. Never use them for anything else: the private keys are public.

| File | What it is |
|---|---|
| `rsa-2048-private.pem`, `rsa-2048-private-pkcs1.pem` | An RSA-2048 key as PKCS#8 (`PRIVATE KEY`) and PKCS#1 (`RSA PRIVATE KEY`) |
| `rsa-2048-public.pem`, `rsa-2048-public-pkcs1.pem` | Its public key as SubjectPublicKeyInfo (`PUBLIC KEY`) and PKCS#1 (`RSA PUBLIC KEY`) |
| `rsa-2048-modulus.bin`, `rsa-2048-exponent.bin` | Its modulus (256 bytes) and public exponent (3 bytes), big-endian, like a JSON Web Key's `n` and `e` |
| `rsa-pkcs1-sha256.sig`, `rsa-pss-sha512.sig` | Signatures of `message.txt` with that key: PKCS#1 v1.5 with SHA-256, and PSS with SHA-512 and a 64-byte salt |
| `p256-private-sec1.pem`, `p256-public.pem` | A P-256 key as SEC1 (`EC PRIVATE KEY`, after an `EC PARAMETERS` block) and its public key |
| `p256-x.bin`, `p256-y.bin` | Its public point's coordinates (32 bytes each), like a JSON Web Key's `x` and `y` |
| `p256-sha256.sig` | An ECDSA P-256 / SHA-256 signature of `message.txt`, as `r \|\| s` (64 bytes) |
| `p384-private.pem`, `p384-public.pem` | A P-384 key as PKCS#8 and its public key |
| `p384-sha384.sig` | An ECDSA P-384 / SHA-384 signature of `message.txt`, as `r \|\| s` (96 bytes) |
| `ed25519-private.pem`, `ed25519-public.pem`, `ed25519-public.bin` | An Ed25519 key as PKCS#8, its public key, and its 32 raw public key bytes |
| `ed25519.sig` | The Ed25519 signature of `message.txt` |
| `message.txt` | `signed by openssl` (no newline) |
| `rsa-1024-private.pem` | An RSA-1024 key (too small, refused) |
| `secp256k1-private.pem` | A secp256k1 key (unsupported curve, refused) |
| `rsa-2048-encrypted.pem` | An RSA-2048 key encrypted with the password `secret` (refused) |

Made with OpenSSL 3.5:

```sh
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out rsa-2048-private.pem
openssl rsa -in rsa-2048-private.pem -traditional -out rsa-2048-private-pkcs1.pem
openssl pkey -in rsa-2048-private.pem -pubout -out rsa-2048-public.pem
openssl rsa -in rsa-2048-private.pem -RSAPublicKey_out -out rsa-2048-public-pkcs1.pem
openssl ecparam -name prime256v1 -genkey -out p256-private-sec1.pem
openssl pkey -in p256-private-sec1.pem -pubout -out p256-public.pem
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-384 -out p384-private.pem
openssl pkey -in p384-private.pem -pubout -out p384-public.pem
openssl genpkey -algorithm ED25519 -out ed25519-private.pem
openssl pkey -in ed25519-private.pem -pubout -out ed25519-public.pem
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:1024 -out rsa-1024-private.pem
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:secp256k1 -out secp256k1-private.pem
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -aes256 -pass pass:secret -out rsa-2048-encrypted.pem

printf 'signed by openssl' > message.txt
openssl dgst -sha256 -sign rsa-2048-private.pem -out rsa-pkcs1-sha256.sig message.txt
openssl dgst -sha512 -sigopt rsa_padding_mode:pss -sigopt rsa_pss_saltlen:digest -sign rsa-2048-private.pem -out rsa-pss-sha512.sig message.txt
openssl pkeyutl -sign -rawin -inkey ed25519-private.pem -in message.txt -out ed25519.sig
openssl dgst -sha256 -sign p256-private-sec1.pem -out p256-sha256.der.sig message.txt
openssl dgst -sha384 -sign p384-private.pem -out p384-sha384.der.sig message.txt
```

OpenSSL writes ECDSA signatures as DER. The raw `r || s` files, the RSA `n` / `e` files, the P-256 coordinates and the raw Ed25519 public key were then extracted with Python's `cryptography` package (`decode_dss_signature`, `public_numbers()`, `public_bytes(Raw, Raw)`), and the `.der.sig` files deleted.
