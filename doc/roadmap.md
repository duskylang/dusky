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
- [x] Small missing helpers (`string::from_byte`, `string::to_bool`, `math::sum`, `buffer?[i]` optional indexing)
- [x] More unboxed map reads (`m[k] == null`, `m[k] == val`, `when m[k]`)
- [x] Schema-level `omit_null` option (`schema Api(omit_null = true)` so nullable fields don't need individual `omit_null` rules)
- [x] Reject using functions with inferred error sets (`-> !T`) as function values (require an explicit error set `E!T` instead of leaking unresolved placeholder error sets)
- [x] Show concrete error set names in function-type mismatch diagnostics instead of printing `!T` (avoids confusing `expected 'func(...) -> !void' found 'func(...) -> !void'` errors)
- [x] Allow `json::decode[T]` and `json::decode[ApiResponse[T]]` inside generic functions by checking serializability when the concrete type is known
- [x] Support `orelse return`, `orelse break`, and `orelse continue` to unwrap nullable values and exit early when they are `null`
- [x] `std/crypto` (SHA-256/384/512, MD5/SHA-1, HMAC, constant-time compare, streaming hashers, argon2id/bcrypt password hashing — built on Zig's `std.crypto`) and `std/encoding` (hex/base64); random bytes stay in `random::secure_bytes`
- [x] Readable printing/interpolation for structs, unions, enums, and errors (field/variant/error names instead of raw pointers, `<union>`, or numbers), plus `std/fmt` (`inspect`, `fixed`, `scientific`, `base`, `grouped`, `size`) and `time::Duration.to_string()`
- [x] Enum ↔ `int` and name conversions in `std/enum` (`enum::to_int`, `enum::name`, `enum::from_int[T]`, `enum::from_name[T]`)

## Version 0.19 - Kageyama
- Bytecode file generation + caching (Each compilation step)
- std::dusky (compiler front-end expose read-only apis)
- Code Formatter
- Package Manager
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
- Improve VM Performance
- Improve memory usage
  - Special look at compiler phase
- Building a single binary
- Test suite platform
- Auto gen docs

## Version 0.22 - Gon Freecs
- `task::all` and `task::race`
- Zero-copy views over byte ranges in strings and buffers (`string::view` and `buffer::view`)
- Source line numbers in runtime errors (instruction-to-line map in bytecode)


## Backlog

- Language Server
- Fuzz testing
- Channels between tasks, cancelling a task, timeouts
- Bitwise operators (`&`, `|`, `^`, `~`, `<<`, `>>`)

