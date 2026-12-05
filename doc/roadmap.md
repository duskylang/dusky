# Roadmap

> This is a moving target and can change anytime

## Version 0.18 - Toji
- [x] Type lists take any type (`[T: int | Color]`, structs, arrays, unions; unlocks `array::index_of` / `array::contains` on enums)
- [x] Payload-less union variants (`union Token eof; number: int end`)
- [x] Auxiliary number notations
- [x] Infinite loops (`for true` without `break`) count as returning
- [x] Generic functions in `via` (so generic containers like `Set[T]` can be serialized)
- [x] Enforce the member-order rule in structs, enums, and unions
- [x] Dead code check after `return`
- [x] Small missing helpers (`str::from_byte`, `str::to_bool`, `math::sum`, `buffer?[i]` optional indexing)
- [x] More unboxed map reads (`m[k] == null`, `m[k] == val`, `when m[k]`)
- [x] Schema-level `omit_null` option (`schema Api(omit_null = true)` so nullable fields don't need individual `omit_null` rules)
- [x] Reject using functions with inferred error sets (`-> !T`) as function values (require an explicit error set `E!T` instead of leaking unresolved placeholder error sets)
- [x] Show concrete error set names in function-type mismatch diagnostics instead of printing `!T` (avoids confusing `expected 'func(...) -> !void' found 'func(...) -> !void'` errors)
- [x] Allow `json::decode[T]` and `json::decode[ApiResponse[T]]` inside generic functions by checking serializability when the concrete type is known
- [x] Support `orelse` and `catch` with `return`, `break`, and `continue` fallbacks to unwrap values or exit early on `null` / errors
- [x] Function-type error-set covariance (a function or lambda with a smaller or empty error set fits a function type expecting a larger error set)
- [x] `std/crypto` (SHA-256/384/512, MD5/SHA-1, HMAC, constant-time compare, streaming hashers, argon2id/bcrypt password hashing, AES-256-GCM / ChaCha20-Poly1305 AEAD, HKDF / PBKDF2 / scrypt KDFs, and Ed25519 / ECDSA P-256/P-384 / RSA asymmetric keys, PEM/JWK import & export, sign & verify) and `std/encoding` (hex/base64); random bytes stay in `random::secure_bytes`
- [x] `std/uuid` (`v4`, `v7`, strict `is_valid`, `to_bytes`, `from_bytes`)
- [x] Readable printing/interpolation for structs, unions, enums, and errors (field/variant/error names instead of raw pointers, `<union>`, or numbers), plus `std/fmt` (`inspect`, `fixed`, `scientific`, `base`, `grouped`, `size`) and `time::Duration.to_string()`
- [x] Enum ↔ `int` and name conversions in `std/enum` (`enum::to_int`, `enum::name`, `enum::from_int[T]`, `enum::from_name[T]`)
- [x] HTTP & TLS hardening: `max_body` cap on `http::open` / `Client.open` response streams, lazy TLS server buffers + shared ciphertext read buffer for low idle `https` memory, and `http::test_request` for in-memory handler tests
- [x] Optional failure message on `assert(cond, message)`
- [x] First-class `void` unit type and value (`let u = void`, `map[string, void]`, `_` params), plus generic slot ergonomics (unfilled type-list slots default to their first type, unconstrained `E: error` slots default to `none`)
- [x] Module-level globals (`[pub] let [mut] name[: Type] = value`) and mutable/runtime static variables on `struct`, `enum`, and `union` (with private-unless-`pub` static fields, shared generic static slots, and strict no-calls initializers)
- [x] `std/regex` over PCRE2 (`compile`, `find`/`find_all`, captures and named groups, `replace` templates, `replace_with`, `split`, `escape`, match limits), with raw strings (`r"..."`) and in-place merged error sets in return types (`(RegexError | E)!T`)

## Version 0.19 - Kageyama
- Zero-copy views over byte ranges in strings and buffers (`str::view` and `buffer::view`)
- Bytecode file generation + caching (Each compilation step)
- std::dusky (compiler front-end expose read-only apis)
- Code Formatter
- Package Manager
- Module re-exports (so modules and libraries can centralize their public API across multiple files)
- Watch mode

## Version 0.20 - Shouyou
- Native SQL Support:
  - Plan: Postgres, Mysql, Mariadb
- `buffer` support in `std/serialization` (unlocks BLOB columns and `buffer` parameters in `std/sqlite`)
- `std/time` calendar fields (year/month/day/hour/minute/second/weekday, date-only ISO parsing, building timestamps from fields)
- Worker Threads
- HTTP/2
- Websockets

## Version 0.21 - Killua
- Building a single binary
- Test suite platform
- Auto gen docs

## Version 0.22 - Gon Freecs
- Improve VM Performance
- Improve memory usage
  - Special look at compiler phase
- `task::all` and `task::race`
- Source line numbers in runtime errors (instruction-to-line map in bytecode)


## Backlog

- Language Server
- Fuzz testing
- Channels between tasks, cancelling a task, timeouts
- Bitwise operators (`&`, `|`, `^`, `~`, `<<`, `>>`)

