# Standard Library Reference

This is the reference for the standard library of **v0.19 - Kageyama** (in development). The language itself, including the prelude (the builtins every program has without an import), is in [language-ref.md](language-ref.md).

Each module is imported with `import "std/<name>"` and used through its name (`io::println`, `fs::read`), or with the names it exports listed in the import (`import "std/array": append, len`). See [Modules](language-ref.md#14-modules).

## Contents

- [std/array](#stdarray)
- [std/map](#stdmap)
- [std/str](#stdstr)
- [std/ascii](#stdascii)
- [std/buffer](#stdbuffer)
- [std/compression](#stdcompression)
- [std/crypto](#stdcrypto)
- [std/jwt](#stdjwt)
- [std/encoding](#stdencoding)
- [std/enum](#stdenum)
- [std/fmt](#stdfmt)
- [std/process](#stdprocess)
- [std/random](#stdrandom)
- [std/path](#stdpath)
- [std/os](#stdos)
- [std/time](#stdtime)
- [std/math](#stdmath)
- [std/task](#stdtask)
- [std/io](#stdio)
- [std/fs](#stdfs)
- [std/net](#stdnet)
- [std/url](#stdurl)
- [std/uuid](#stduuid)
- [std/http](#stdhttp)
- [std/serialization](#stdserialization)
- [std/json](#stdjson)
- [std/toml](#stdtoml)
- [std/sqlite](#stdsqlite)
- [std/ws](#stdws)
- [Shared error sets](#shared-error-sets)
- [Known limitations](#known-limitations)

## std/array

Functions that change an array take it as `mut`, and the ones that can fail return an error union, handled with `try` or `catch`. The module declares the error set `ArrayError` (`Empty`, `OutOfRange`). `pop`, `insert` and `remove` are native builtins: to pass one as a function value, wrap its call in a lambda or a Dusky function.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `len(list: []T)` | `int` | The number of items. |
| `append(mut list: []T, mut item: T)` | `[]T` | Adds an item to the end. |
| `extend(mut list: []T, items: []T)` | `[]T` | Appends all items, retaining references to nested values. Extending an array with itself appends its original contents once. |
| `sort(mut list: []T)` | `[]T` | Sorts numbers or strings in ascending order and returns the same array reference. |
| `sort_by(mut list: []T, is_before: func(T, T) -> bool)` | `[]T` | Sorts in place using `func(T, T) -> bool`, and returns the same array reference. The callback returns whether its first item comes before its second. |
| `map(list: []T, transform: func(T) -> E!U)` | `E![]U` | A new array containing each callback result, in input order. `transform` is `func(T) -> E!U`. |
| `filter(list: []T, is_kept: func(T) -> E!bool)` | `E![]T` | A new array containing the items for which `func(T) -> E!bool` returns true, preserving order and references to nested values. |
| `pop(mut list: []T)` | `ArrayError!T` | Removes the last item and returns it. Fails with `ArrayError.Empty` on an empty array. |
| `pop_or_null(mut list: []T)` | `?T` | Removes the last item and returns it, or `null` on an empty array. |
| `insert(mut list: []T, index: int, mut item: T)` | `ArrayError![]T` | Puts `item` at `index`, moving the later items up. `index` can be `len(list)` (the end). Fails with `ArrayError.OutOfRange` outside `0..len(list)`. |
| `remove(mut list: []T, index: int)` | `ArrayError!T` | Removes the item at `index`, moving the later items down, and returns it. Fails with `ArrayError.OutOfRange` outside the array. |
| `clear(mut list: []T)` | `[]T` | Removes every item. |
| `reverse(mut list: []T)` | `[]T` | Reverses the items in place. |
| `slice(list: []T, start: int, stop: int)` | `ArrayError![]T` | A new array with the items from `start` up to, not including, `stop`. The items are copies, so changing the slice never changes `list`. Fails with `ArrayError.OutOfRange` for a negative bound, `start > stop` or `stop > len(list)`. |
| `index_of(list: []T, item: T)` | `?int` | The position of the first item equal to `item`, or `null`. |
| `contains(list: []T, item: T)` | `bool` | Whether some item equals `item`. |

`append`, `extend`, `clear`, `insert`, `reverse`, `sort` and `sort_by` mutate the input and return the same array reference. Pass a copy to preserve the original: `let extended = array::extend(copy(numbers), [4, 5])`, `let reversed = array::reverse(copy(numbers))` or `let cleared = array::clear(copy(numbers))`. Results can be chained, for example `array::sort(array::extend(copy(numbers), [4, 5]))`. `insert` still requires `try` or `catch`. `pop`, `pop_or_null` and `remove` return the removed item instead.

`sort` accepts `int`, `float`, `byte` and `string` arrays. Strings use lexicographic UTF-8 byte order. Floats put NaNs after all other values; signed zeros compare as equal. Both sorts use O(n log n) comparisons and constant auxiliary space; equal items may change relative order. The `sort_by` callback must give a consistent ordering, return false for equal items, and leave the array and its ordering fields unchanged. Use `array::sort(copy(numbers))` to preserve the original array.

`map` and `filter` infer the callback's error set. A non-failing callback gives a plain array result with no `try`; a failing callback stops at the first error and propagates it. `extend`, `map` and `filter` do not deep-copy items; use `copy` when independent nested values are needed. For `map` and `filter`, callbacks must leave the source array unchanged.

`index_of` and `contains` take arrays of any type that supports `==` (primitives, enums, strings, structs, arrays, maps, buffers and nullables of them — not unions, functions or tasks). Strings compare by content, heap containers by identity, and floats like `==` (so `nan` is never found and `-0.0` matches `0.0`).

```nim
import "std/array": pop
import "std/io"

func main() -> void
    let mut stack = [1, 2, 3]
    for true do
        let item = pop(stack) catch _ then break end
        io::println("$item")   # 3, 2, 1
    end
end
```

## std/map

Reading and writing entries uses indexing (`m[k]`, `m[k] = v`, see [Maps](language-ref.md#maps)). Functions that change a map take it as `mut`.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `len(m: map[K, V])` | `int` | The number of entries. |
| `has(m: map[K, V], key: K)` | `bool` | Whether `key` has an entry, also when its value is `null`. |
| `remove(mut m: map[K, V], key: K)` | `bool` | Removes the entry for `key`. Returns whether there was one. |
| `keys(m: map[K, V])` | `[]K` | A new array with the keys, in insertion order. |
| `values(m: map[K, V])` | `[]V` | A new array with the values, in insertion order. |
| `clear(mut m: map[K, V])` | `void` | Removes every entry. |

```nim
import "std/map"
import "std/io"

func count_words(words: []string) -> map[string, int]
    let mut counts: map[string, int] = {}
    for words: word do
        counts[word] = (counts[word] orelse 0) + 1
    end
    return counts
end

func main() -> void
    let mut counts = count_words(["a", "b", "a"])
    io::println("${counts["a"]}")                 # 2
    map::remove(counts, "b")
    io::println("${map::keys(counts)}")           # [a]
    io::println("${map::len(counts)}")            # 1
end
```

## std/str

String functions never change their argument: a function that produces text returns a new string (`str::slice` returns a view of the original bytes instead; see [Slices are views](#slices-are-views)). They work with pipes: `line |> str::trim()`. The module declares the error set `StringError` (`OutOfRange`, `NegativeCount`, `InvalidUtf8`). Strings compare with `==` (see [Comparison and logic](language-ref.md#comparison-and-logic)).

Positions are **byte offsets**, the same unit as `str::len(s)` and `str::byte_at`, so a position from `str::find` can be passed straight to `str::slice`. `char_count` and `char_at` are the only functions that count characters. The `start` argument of `find` is inclusive; a byte offset inside a multi-byte character searches forward from that byte. `find_reverse` searches backward from an inclusive starting byte offset and returns a match start usable with `slice`. A match may extend beyond the starting offset: `find_reverse("abcdef", "bcd", 1)` returns `1`.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `len(text: string)` | `int` | Number of bytes (UTF-8). |
| `char_count(text: string)` | `int` | Number of characters (Unicode code points). |
| `concat(a: string, b: string)` | `string` | `b` after `a`. |
| `join(parts: []string, sep: string = "")` | `string` | The `[]string` parts with `sep` between them (nothing by default); `""` for an empty array. |
| `byte_at(text: string, index: int)` | `?byte` | The byte at byte offset `index`, or `null` if the index is out of range. |
| `char_at(text: string, index: int)` | `?string` | The `index`-th character as a one-character string (`str::char_at("olá", 2)` gives `"á"`), or `null` if the index is out of range. Scans from the start. |
| `find(text: string, needle: string, start: int = 0)` | `?int` | Byte offset of the first match at or after `start`, or `null` for no match, an empty needle, or a start outside the string. Negative starts return `null`. |
| `find_reverse(text: string, needle: string, start: ?int = null)` | `?int` | Byte offset of the rightmost match starting at or before `start`. Omitted/null starts search from the end; past-end starts search from the end too. Negative starts, no match, or an empty needle return `null`. Overlapping matches count. |
| `compare(a: string, b: string)` | `int` | Lexicographic UTF-8 byte ordering: exactly `-1` if `a` comes before `b`, `0` if equal, or `1` if it comes after. Case-sensitive, matching `array::sort` on strings. |
| `contains(text: string, needle: string)` | `bool` | Whether `needle` appears in `text`; `false` for an empty `needle`. |
| `starts_with(text: string, prefix: string)` | `bool` | Whether `text` starts with `prefix`; `false` for an empty `prefix`. |
| `ends_with(text: string, suffix: string)` | `bool` | Whether `text` ends with `suffix`; `false` for an empty `suffix`. |
| `count(text: string, needle: string)` | `int` | Number of non-overlapping matches (`"aaaa"`, `"aa"` is 2); `0` for an empty `needle`. |
| `trim(text: string)` | `string` | Removes spaces, tabs and line breaks (`\t`, `\n`, `\r`, `\v`, `\f`) from both ends. |
| `trim_start(text: string)` | `string` | Removes the same whitespace as `trim`, from the start only. |
| `trim_end(text: string)` | `string` | Removes the same whitespace as `trim`, from the end only. |
| `upper(text: string)` / `lower(text: string)` | `string` | Changes the case of ASCII and Latin-1 letters (`"ação"` ↔ `"AÇÃO"`). Other characters are unchanged. |
| `split(text: string, separator: string, limit: int = -1)` | `[]string` | The pieces between separators, keeping empty ones: `"a,,b"` gives `["a", "", "b"]`. An empty `separator` splits into characters: `"olá"` gives `["o", "l", "á"]`. A positive `limit` caps the number of parts, preserving the remainder in the last part: `split("a=b=c", "=", 2)` gives `["a", "b=c"]`. A negative limit means unlimited; `0` returns an empty array. |
| `replace(text: string, old: string, new: string)` | `string` | Replaces every non-overlapping `old`, left to right. An empty `new` deletes; an empty `old` returns `text` unchanged. |
| `repeat(text: string, count: int)` | `StringError!string` | `text` repeated `count` times; `0` gives `""`. |
| `slice(text: string, start: int, stop: int)` | `StringError!string` | The bytes from `start` up to, not including, `stop`: `str::slice(s, 0, str::len(s))` is all of `s`. The result is a zero-copy view of `text`'s bytes (see [Slices are views](#slices-are-views)). |
| `to_int(text: string)` | `ConversionError!int` | Reads an int written like a Dusky literal. |
| `to_float(text: string)` | `ConversionError!float` | Reads a float (or int) written like a Dusky literal. |
| `to_bool(text: string)` | `ConversionError!bool` | `true` for `"true"`, `false` for `"false"`; anything else (`"True"`, `"1"`, `" true"`) fails with `ConversionError.Invalid`. |
| `from_bytes(data: buffer)` | `StringError!string` | Copies a buffer into a new string; fails with `StringError.InvalidUtf8` if it isn't valid UTF-8. |
| `from_byte(value: byte)` | `StringError!string` | A one-byte string holding `value`: `str::from_byte('A')` is `"A"`. Fails with `StringError.InvalidUtf8` for `128` and above, which aren't text on their own; use `from_codepoint` for those characters. |
| `from_codepoint(codepoint: int)` | `StringError!string` | Encodes a Unicode scalar value (`0`..`0x10FFFF`, excluding surrogates `0xD800`..`0xDFFF`) as a 1-to-4-byte UTF-8 string; fails with `StringError.InvalidUtf8` otherwise. |

Use `str::compare` for string fields in custom sorting: `array::sort_by(players, func(a, b) -> return str::compare(a.name, b.name) < 0)`. It compares bytes without case folding or locale rules.

`to_int` and `to_float` share their names with the prelude's conversions, so `import "std/str": to_int` is an `AlreadyDefined` error: call them as `str::to_int`, or rename them (`import "std/str": to_int as parse_int`).

```nim
import "std/str"
import "std/io"

func describe_age(text: string) -> string
    let age = str::to_int(text) catch e then
        return when e do
            ConversionError.Invalid then "not a number" end
            ConversionError.Overflow then "too big" end
        end
    end
    return "age $age"
end

func main() -> void
    let line = "  name = Dusky, age = 13  "
    for str::split(str::trim(line), ","): field do
        let pair = str::split(field, "=")
        io::println("${str::upper(str::trim(pair[0]))}: ${str::trim(pair[1])}")
    end
    io::println(describe_age("13"))     # age 13
    io::println(describe_age("abc"))    # not a number
end
```

## std/ascii

Checks and case changes for one `byte`, by its ASCII meaning. Bytes from 128 to 255 (parts of multi-byte UTF-8 characters) are never letters, digits, whitespace or control bytes, and the case functions return them unchanged.

```dusky
import "std/ascii"
import "std/str"

func is_identifier(text: string) -> bool
    let mut i = 0
    for i < str::len(text) do
        let b = str::byte_at(text, i) orelse return false
        let can_start = ascii::is_alphabetic(b) or b == '_'
        let can_continue = ascii::is_alphanumeric(b) or b == '_'
        if i == 0 and !can_start then
            return false
        end
        if !can_continue then
            return false
        end
        i = i + 1
    end
    return str::len(text) > 0
end
```

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `is_alphanumeric(b: byte)` | `bool` | `a`-`z`, `A`-`Z` or `0`-`9`. |
| `is_alphabetic(b: byte)` | `bool` | `a`-`z` or `A`-`Z`. |
| `is_lower(b: byte)` | `bool` | `a`-`z`. |
| `is_upper(b: byte)` | `bool` | `A`-`Z`. |
| `is_digit(b: byte)` | `bool` | `0`-`9`. |
| `is_hex(b: byte)` | `bool` | `0`-`9`, `a`-`f` or `A`-`F`. |
| `is_whitespace(b: byte)` | `bool` | Space, `\t`, `\n`, `\r`, vertical tab (11) or form feed (12). |
| `is_control(b: byte)` | `bool` | Below 32, or 127 (delete). |
| `to_lower(b: byte)` | `byte` | The lowercase letter for `A`-`Z`; any other byte unchanged. |
| `to_upper(b: byte)` | `byte` | The uppercase letter for `a`-`z`; any other byte unchanged. |

## std/buffer

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `len(data: buffer)` | `int` | Number of bytes. |
| `new(size: int)` | `BufferError!buffer` | A new buffer of `size` zero bytes; fails with `BufferError.NegativeSize` for a negative size. |
| `from_string(text: string)` | `buffer` | Copies a string's bytes into a new buffer. |
| `put(mut data: buffer, at: int, text: string)` | `BufferError!int` | Writes the text's bytes into `data` starting at `at` and returns the position after them. |
| `put_bytes(mut data: buffer, at: int, source: buffer)` | `BufferError!int` | Same, copying another buffer. |
| `slice(data: buffer, start: int, stop: int)` | `BufferError!buffer` | A view of bytes `start` to `stop` (not included) that shares them with `data`: writing through either one changes both. `copy(buffer::slice(...))` gives an independent buffer (see [Slices are views](#slices-are-views)). |
| `equal(a: buffer, b: buffer)` | `bool` | Whether both buffers hold the same bytes. |
| `starts_with(data: buffer, prefix: buffer)` | `bool` | Whether `data` begins with the bytes of `prefix`. |
| `index_of(data: buffer, needle: buffer, from: int = 0)` | `?int` | Position of the first copy of `needle` at or after `from`, or `null` for no match, an empty needle, or a `from` outside the buffer. |
| `fill(mut data: buffer, value: byte, start: int, stop: int)` | `BufferError!void` | Sets bytes `start` to `stop` (not included) to `value`. |
| `copy_within(mut data: buffer, from: int, to: int, count: int)` | `BufferError!void` | Copies `count` bytes from position `from` to position `to` of the same buffer; the two parts may overlap. |
| `parse_int(data: buffer, start: int, stop: int)` | `BufferError!int` | Reads the decimal number written in bytes `start` to `stop`, without making a string. |

`put`, `put_bytes`, `fill` and `copy_within` take `data` as `mut` and change it in place. When what they write doesn't fit between `at` and the end of the buffer, or a position is outside it, they fail with `BufferError.OutOfRange` and write nothing; `slice` and `parse_int` fail the same way for bounds outside the buffer or `start > stop`. A buffer never grows: size it with `buffer::new(n)` and reuse it, writing frames, lines or messages into it and sending the part used with `slice`. Numbers go in as text through interpolation:

```nim
let mut frame = try buffer::new(4096)
let mut used = try buffer::put(frame, 0, "progress: ")
used = try buffer::put(frame, used, "$done%\n")
try out.write_bytes(try buffer::slice(frame, 0, used))
```

The slice sent above is a view, so nothing is copied; once `write_bytes` returns, `frame` can be reused.

`==` on buffers checks whether both sides are the same buffer; `buffer::equal` compares their bytes. `copy_within` moves bytes inside one buffer, for example to drop the part of a reused buffer that was already handled:

```nim
try buffer::copy_within(pending, handled, 0, used - handled)
used = used - handled
```

`parse_int` takes an optional `-` followed by digits, nothing else (no `+`, spaces or `_`). Other text fails with `InvalidNumber`, and a number outside the `int` range with `ValueOutOfRange`.

### Slices are views

`str::slice` and `buffer::slice` don't copy: the result is a view that points into the original string or buffer, so slicing a large text or buffer costs the same whatever the size of the part. A slice of a slice points into the original too. Views work everywhere a `string` or `buffer` does: indexing, `for`, `len`, interpolation, `==`, map keys, and every standard library function.

- **Buffer slices share their bytes.** A write through the slice (`part[0] = 'x'`, `buffer::put`, `buffer::fill`, `buffer::write_u32`, ...) changes the original buffer, and a write into the original shows up in the slice. Indexing and writes are bounded by the slice: `part[i]` past `buffer::len(part)` fails with an index error even when the original buffer is longer.
- **String slices** can't be changed, so a view behaves exactly like a copy. Short slices (under 32 bytes) are copied anyway, which is cheaper than a view.
- **A slice keeps its original alive.** A 40-byte slice of a 10 MB text holds on to the whole 10 MB for as long as the slice is reachable.

**When you need an independent copy, use `copy(slice)`**, for example `copy(str::slice(text, a, b))` or `copy(buffer::slice(data, a, b))`. `copy` of a slice returns a new string or buffer holding only that range. Use it to:

- keep a buffer slice that must not change when the original buffer is reused or written to later,
- change a buffer slice without touching the original,
- keep a small slice of a large text or buffer without keeping the whole original in memory.

```nim
let mut frame = try buffer::new(4096)
let used = try buffer::put(frame, 0, "first message")
let view = try buffer::slice(frame, 0, used)          # shares frame's bytes
let saved = copy(try buffer::slice(frame, 0, used))   # independent copy
try buffer::put(frame, 0, "second")
# view now starts with "second"; saved still holds "first message"
```

`copy` of a struct, array or map also turns the slices inside it into independent copies.

### Binary numbers

File formats and network protocols store numbers in a fixed number of bytes rather than as text. `read_*` reads one at a position, and `write_*` writes one and returns the position after it, so writes chain:

| Type | Bytes | Values | Read | Write |
| :--- | :---- | :----- | :--- | :---- |
| `u8` / `i8` | 1 | `0..255` / `-128..127` | `read_u8(data: buffer, at: int)`, `read_i8` | `write_u8(mut data: buffer, at: int, value: int)`, `write_i8` |
| `u16` / `i16` | 2 | `0..65535` / `-32768..32767` | `read_u16(data: buffer, at: int, order: Order)`, `read_i16` | `write_u16(mut data: buffer, at: int, value: int, order: Order)`, `write_i16` |
| `u32` / `i32` | 4 | `0..4294967295` / `-2147483648..2147483647` | `read_u32`, `read_i32` | `write_u32`, `write_i32` |
| `i64` | 8 | any `int` | `read_i64` | `write_i64` |
| `f32` / `f64` | 4 / 8 | `float` | `read_f32`, `read_f64` (return `float`) | `write_f32`, `write_f64` (take `float`) |

Every number wider than one byte takes a `buffer::Order`, the order of its bytes: `Little` puts the smallest byte first (most file formats, like WAV and ZIP), and `Big` puts the largest first (network protocols, PNG). 513 as a `u16` is the bytes `1, 2` in `Little` and `2, 1` in `Big`.

```nim
let data = try fs::read_bytes("photo.png")
let width = try buffer::read_u32(data, 16, buffer::Order.Big)
let height = try buffer::read_u32(data, 20, buffer::Order.Big)

let body = buffer::from_string("hello")
let mut message = try buffer::new(4 + buffer::len(body))
let at = try buffer::write_u32(message, 0, buffer::len(body), buffer::Order.Big)
try buffer::put_bytes(message, at, body)
```

- A read or write that doesn't fit between `at` and the end of the buffer fails with `OutOfRange`.
- A value outside its type's range (`300` as a `u8`, `-1` as a `u16`) fails with `ValueOutOfRange` and writes nothing. So does a `float` too large for an `f32`; other values are rounded to the nearest `f32`, and infinities and NaN are kept.
- There is no `u64`, since an `int` can't hold values above `9223372036854775807`; read 8 unsigned bytes with `read_i64` when the value is known to be smaller.

The module declares the error set `BufferError` (`NegativeSize`, `OutOfRange`, `ValueOutOfRange`, `InvalidNumber`). See [Buffers](language-ref.md#buffers).

## std/compression

Compressing and decompressing bytes. Import with `import "std/compression"`.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `compress(data: buffer, format: Format, level: int = 6)` | `CompressionError!buffer` | Compresses `data` in the given format. |
| `decompress(data: buffer, format: Format, max: int = -1)` | `CompressionError!buffer` | Decompresses `data`; fails with `TooLarge` past `max` bytes (`-1`: no limit). |

`format` is a `compression::Format`: `Gzip` (what `.gz` files and HTTP's `gzip` use), `Zlib` (HTTP's `deflate`) or `Deflate` (raw deflate data, no header). `level` goes from `0` (stored, no compression) to `9` (smallest output, slowest); `6` is a good default, and `1` is much faster for a slightly bigger result. A level outside `0..9` fails with `InvalidLevel`.

```nim
let packed = try compression::compress(buffer::from_string(report), compression::Format.Gzip)
try fs::write_bytes("report.txt.gz", packed)

let text = try str::from_bytes(try compression::decompress(try fs::read_bytes("report.txt.gz"), compression::Format.Gzip))
```

`decompress` checks the data's checksum and fails with `InvalidData` for corrupted or cut-short data, data in another format, or bytes left after the end. A gzip file made of several members back to back (as `cat a.gz b.gz` makes) decodes to their contents joined. Pass `max` whenever the data comes from outside: a few kilobytes of compressed data can expand to gigabytes.

Inputs over 256 KiB are compressed or decompressed on a background thread: only the calling task waits, and other tasks keep running. Smaller ones are done right away.

**Streams.** For data that arrives or leaves in pieces (a file read in chunks, a response sent as it's produced), `compression::Compressor(format: Format, level: int = 6)` and `compression::Decompressor(format: Format, max: int = -1)` take bytes in and give bytes out, keeping their state between calls. They do no I/O themselves, so their output can go anywhere: a file, a connection, a buffer.

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `Compressor.write_bytes(data: buffer)` | `CompressionError!buffer` | Compresses more input; returns the compressed bytes ready so far, often none for small inputs. |
| `Compressor.flush()` | `CompressionError!buffer` | Returns everything still held back, so what was sent so far can be decompressed on the other side. |
| `Compressor.finish()` | `CompressionError!buffer` | Ends the stream (the rest plus the format's trailer). |
| `Decompressor.write_bytes(data: buffer)` | `CompressionError!buffer` | Decompresses more input; returns the bytes ready so far. |
| `Decompressor.finish()` | `CompressionError!void` | Ends the stream; fails with `InvalidData` if it was cut short. |
| `Decompressor.is_done()` | `bool` | Whether the input seen so far is a whole stream. |
| `close()` (both) | `void` | Drops a stream without finishing it. |

```nim
let mut compressor = compression::Compressor(compression::Format.Gzip, level = 1)
let mut out = try fs::open("log.gz", fs::Mode.Write)
for lines: line do
    try out.write_bytes(try compressor.write_bytes(buffer::from_string(line)))
end
try out.write_bytes(try compressor.finish())
try out.close()
```

A level outside `0..9` fails with `InvalidLevel` on the first call. Once `finish()` or `close()` ran, every call fails with `Finished`. `flush()` costs a few bytes of output each time, so call it when the other side needs what was sent (a message, an event), not after every write. A `Decompressor` follows the same rules as `decompress`: a gzip stream may hold several members, other bytes after the end fail with `InvalidData`, and `max` counts all its output across calls. After a failure, `close()` the stream. A stream that's neither finished nor closed keeps its memory (about 300 KB for a compressor) until the garbage collector finds it unreachable, or the program ends.

**Wrapping readers and writers.** `compression::writer(mut inner: W, format: Format, level: int = 6)` returns a `compression::Writer` that compresses what's written to it into `inner`, any [`io::Writer`](#stdio) (a file, a connection, your own struct), and `compression::reader(mut inner: R, format: Format, max: int = -1)` returns a `compression::Reader` that decompresses what it reads from `inner`, any `io::Reader`. Both fit the same traits, so they work with `io::copy` and anywhere else a reader or writer goes. `writer` fails with `InvalidLevel` right away for a bad level.

```nim
let mut file = try fs::open("data.json.gz", fs::Mode.Write)
let mut gz = try compression::writer(file, compression::Format.Gzip)
try gz.write(json_text)
try gz.finish()
try file.close()

let mut source = try fs::open("data.json.gz")
let mut plain = try compression::reader(source, compression::Format.Gzip, max = 100000000)
let copied = try io::copy(plain, io::stdout())
```

**Limits.** `decompress`, `Decompressor` and `compression::reader` have no output limit by default (`max = -1`). A few KB of compressed data can expand to gigabytes, so pass a `max` whenever the data comes from outside the program (an upload, a download, a file you didn't write). `http::request` and `http::open` already limit what they decompress with `max_body`.

A `Writer` has `write(text: string)`, `write_bytes(data: buffer)`, `flush()` (also flushes `inner`) and `finish()`, which ends the compressed stream and must be called last; it doesn't close `inner`. A `Reader` has `read_bytes(max: int)`, returning `null` after the end of the compressed stream, and `close()`. Errors are `io::IoError`: input that ends before the compressed stream does is `UnexpectedEnd`, bad data or going past `max` is `Other`, and writing after `finish` is `Closed`.

The module declares the error set `CompressionError` (`InvalidData`, `TooLarge`, `InvalidLevel`, `Finished`, `Other`). It uses a bundled zlib-ng.

## std/crypto

Hashes, message authentication codes, comparing secrets, encryption, key derivation, password hashing and signatures. Import with `import "std/crypto"`.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `hash(data: T, algorithm: Hash)` | `buffer` | The digest of `data`. |
| `hmac(data: T, key: K, algorithm: Hash)` | `buffer` | The HMAC of `data` with `key`, which proves who wrote `data` to anyone who has the key. |
| `equal(a: A, b: B)` | `bool` | Whether `a` and `b` hold the same bytes, taking the same time wherever they differ. |

`data`, `key`, `a` and `b` are each a `string` or a `buffer`. `algorithm` is a `crypto::Hash`: `Sha256` (32 bytes), `Sha384` (48), `Sha512` (64), or `Md5` (16) and `Sha1` (20). Use `Md5` and `Sha1` only to match existing formats (checksums, old protocols): collisions for both can be made on purpose, so they don't protect against tampering. Results are raw bytes; [`encoding::to_hex`](#stdencoding) or `encoding::to_base64` turn them into text.

```nim
let digest = encoding::to_hex(crypto::hash("hello", crypto::Hash.Sha256))

let signature = crypto::hmac(body, secret, crypto::Hash.Sha256)
let received = try encoding::from_hex(header)
if !crypto::equal(signature, received) then
    return http::text("bad signature", status = 401)
end
```

Check a received MAC, token or password digest with `crypto::equal`, not `==` or `buffer::equal`: those stop at the first byte that differs, so how long they take tells an attacker how much of a guess is right. `equal` returns `false` right away when the lengths differ, since lengths aren't secret.

Hashing runs on the calling task without waiting on the event loop: a few hundred megabytes take a noticeable fraction of a second, and other tasks wait for it.

**Hashing in pieces.** For data that arrives in parts (a file read in chunks, a body as it streams), `crypto::hasher(algorithm: Hash)` and `crypto::hmac_hasher(key: K, algorithm: Hash)` return a `crypto::Hasher` that takes the data piece by piece and gives the same result as hashing it all at once.

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `Hasher.update(data: T)` | `void` | Adds `data` (a `string` or a `buffer`). |
| `Hasher.digest()` | `buffer` | The digest (or HMAC) of everything added so far. |

```nim
let mut hasher = crypto::hasher(crypto::Hash.Sha256)
let mut file = try fs::open("backup.tar")
for true do
    let chunk = try file.read_bytes(65536) orelse break
    hasher.update(chunk)
end
try file.close()
io::println(encoding::to_hex(hasher.digest()))
```

`digest()` doesn't end the hasher: it can keep taking data, and a later `digest()` covers everything added. A `Hasher` is an ordinary value: `copy(hasher)` gives an independent hasher with the same data so far (useful for digests of several messages that share a prefix), while `let other = hasher` refers to the same one.

**Encryption.** `encrypt` hides data from anyone without the key and seals it, so `decrypt` notices any change made to it.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `encrypt(plaintext: T, key: K, nonce: N, algorithm: Aead = Aead.Aes256Gcm, aad: ?A = null)` | `CryptoError!buffer` | The encrypted data followed by a 16-byte tag. |
| `decrypt(ciphertext: buffer, key: K, nonce: N, algorithm: Aead = Aead.Aes256Gcm, aad: ?A = null)` | `CryptoError!buffer` | The original data, after checking the tag. |

`plaintext`, `key`, `nonce` and `aad` are each a `string` or a `buffer`. `algorithm` is a `crypto::Aead`: `Aes256Gcm` (the default, fast where the processor has AES instructions) or `ChaCha20Poly1305` (fast everywhere). Both take a 32-byte key and a 12-byte nonce; other lengths fail with `InvalidKey` or `InvalidNonce`. The result is `plaintext.len + 16` bytes: the encrypted bytes, then the tag that `decrypt` checks.

```nim
let key = try random::secure_bytes(32)
let nonce = try random::secure_bytes(12)
let sealed = try crypto::encrypt(session_json, key, nonce)
let cookie = "${encoding::to_base64(nonce, url_safe = true, padding = false)}.${encoding::to_base64(sealed, url_safe = true, padding = false)}"

let opened = crypto::decrypt(sealed, key, nonce) catch e then
    return http::text("bad cookie", status = 400)
end
```

A nonce must never be used twice with the same key: two messages sealed with the same pair give away how they differ, and with `Aes256Gcm` let anyone forge new ones. Take a fresh `random::secure_bytes(12)` for each message and store or send it next to the result, as above (it isn't secret). With random nonces, change the key before it has sealed a few billion messages.

`aad` (additional authenticated data) is data the tag covers without being encrypted, such as a header, a user id or a version: `decrypt` must be given the same `aad`, so a sealed value can't be moved to another context. `decrypt` fails with `AuthenticationFailed` when the tag doesn't match: the data, the tag, the key, the nonce or the `aad` differ from the ones `encrypt` used, or `ciphertext` is shorter than 16 bytes. It never returns data that didn't pass the check.

**Deriving keys.** `hkdf` turns a secret that is already strong (a random key, a key exchange result) into one or more keys for different uses. `pbkdf2` and `scrypt` turn a password into a key; prefer `hash_password` below for storing passwords, and use these to match formats that need them or to encrypt with a key made from a password.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `hkdf(ikm: I, length: int, algorithm: Hash = Hash.Sha256, salt: ?S = null, info: ?F = null)` | `CryptoError!buffer` | `length` bytes derived from `ikm`. |
| `pbkdf2(password: P, salt: S, iterations: int, length: int, algorithm: Hash = Hash.Sha256)` | `CryptoError!buffer` | `length` bytes derived from `password` with `iterations` rounds of HMAC. |
| `scrypt(password: P, salt: S, length: int, n: int = 16384, r: int = 8, p: int = 1)` | `CryptoError!buffer` | `length` bytes derived from `password` with scrypt. |

Every input is a `string` or a `buffer`. For `hkdf`, `info` tells keys apart: the same secret with `info = "cookies"` and `info = "tokens"` gives two unrelated keys. `salt` is optional (leaving it out is the same as an empty one). `length` goes from 1 to 255 digests (8160 bytes with `Sha256`), and `Md5` isn't allowed; anything else fails with `InvalidOptions`.

```nim
let cookie_key = try crypto::hkdf(master, 32, info = "cookies")
let file_key = try crypto::scrypt(password, salt, 32)
let legacy = try crypto::pbkdf2(password, salt, 600000, 32)
```

`pbkdf2` takes `iterations` from 1 to 4294967295 (OWASP suggests 600000 with `Sha256`) and any `Hash`. `scrypt`'s `n` is the cost (a power of two, at least 2), `r` the block size and `p` how many times the work is repeated, each at least 1; the defaults use 16 MiB (`128 * n * r` bytes). Both need a `length` from 1 to 64 MiB. Settings outside these ranges, or that need more memory than the system can give, fail with `InvalidOptions`. Use a random salt per password (`random::secure_bytes(16)`) and store it with the result. `pbkdf2` and `scrypt` run on the same background threads as password hashing (below), so only the calling task waits, and fail with `Busy` like it; `hkdf` is fast and runs on the calling task.

**Passwords.** Never store a password, or a plain hash of one: `hash_password` turns it into a slow, salted hash, and `verify_password` checks a password against it.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `hash_password(password: T, algorithm: Password = Password.Argon2id, memory_cost: int = 19456, time_cost: int = 2, cost: int = 10)` | `CryptoError!string` | A new hash of `password`, with a random salt. |
| `verify_password(password: T, hash: string)` | `CryptoError!bool` | Whether `password` is the one `hash` was made from. |

```nim
let stored = try crypto::hash_password(form.password)
try db.execute_with("insert into users (name, password) values (:name, :password)", @(name = form.name, password = stored))

if !try crypto::verify_password(form.password, user.password) then
    return http::text("wrong name or password", status = 401)
end
```

`algorithm` is a `crypto::Password`: `Argon2id` (the default, and the better choice for new programs) or `Bcrypt` (to match systems that already use it). The result is text that holds the algorithm, its settings, the salt and the hash (`$argon2id$v=19$m=19456,t=2,p=1$...` or `$2b$10$...`), so store it whole: `verify_password` reads everything it needs from it, and hashes made with other settings, or by other programs (argon2id, argon2i, argon2d, and bcrypt's `$2a$`, `$2b$`, `$2y$`), keep working. Hashing the same password twice gives different text, because the salt is new each time. A wrong password returns `false`; text that isn't a hash these algorithms can read fails with `InvalidHash`.

The settings decide how long each hash takes, which is what makes guessing slow. For `Argon2id`, `memory_cost` is the memory each hash uses, in KiB (at least 8), and `time_cost` how many passes it makes over it (at least 1); the defaults are the minimum OWASP recommends, a few tens of milliseconds. For `Bcrypt`, `cost` goes from `4` to `31`, and each step doubles the time; `10` is the usual default. Settings outside these ranges, or that need more memory than the system can give, fail with `InvalidOptions`. The options of the algorithm not chosen are ignored. Bcrypt only reads the first 72 bytes of a password, so `hash_password` fails with `PasswordTooLong` for longer ones instead of silently ignoring the rest; `verify_password` reads the first 72 bytes, like other bcrypt programs.

Hashing and verifying run on background threads (up to four): only the calling task waits, and other tasks keep running. Up to 1024 calls and 64 MiB of queued input and output buffers can wait for a thread; past that they fail with `Busy` (a single call whose own buffers exceed 64 MiB fails with `InvalidOptions`). `verify_password` uses the settings written in the hash (bcrypt costs must be 4 to 31), so the hashes it checks must come from storage the program controls: a hash written by someone else can ask for any amount of time and memory.

**Signing.** A signature proves who wrote some data to anyone holding the matching public key, without letting them sign anything themselves: the private key signs, the public key checks. Keys are `crypto::PrivateKey` and `crypto::PublicKey` values, made once and used for many calls.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `generate_key_pair(algorithm: KeyAlgorithm)` | `CryptoError!KeyPair` | A new random key pair. |
| `import_public_key_pem(pem: T)` | `CryptoError!PublicKey` | A public key read from PEM text. |
| `import_private_key_pem(pem: T)` | `CryptoError!PrivateKey` | A private key read from PEM text. |
| `public_key_from_ed25519(bytes: buffer)` | `CryptoError!PublicKey` | An Ed25519 public key from its 32 bytes. |
| `public_key_from_ec(curve: Curve, x: buffer, y: buffer)` | `CryptoError!PublicKey` | A P-256 or P-384 public key from its coordinates. |
| `public_key_from_rsa(modulus: buffer, exponent: buffer)` | `CryptoError!PublicKey` | An RSA public key from its modulus and public exponent. |
| `sign(data: T, key: PrivateKey, algorithm: SignatureAlgorithm)` | `CryptoError!buffer` | The signature of `data`. |
| `verify(data: T, signature: buffer, key: PublicKey, algorithm: SignatureAlgorithm)` | `CryptoError!bool` | Whether `signature` is a signature of `data` by the owner of `key`. |

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `PublicKey.to_pem()` | `string` | The key as PEM text (`PUBLIC KEY`). |
| `PrivateKey.to_pem()` | `string` | The key as PEM text (`PRIVATE KEY`). Treat it like a password. |
| `PrivateKey.public_key()` | `PublicKey` | The public key that checks this key's signatures. |

`data` and `pem` are each a `string` or a `buffer`. A `crypto::KeyPair` has the fields `public` and `private`. `crypto::KeyAlgorithm` picks the kind of key to generate: `Ed25519`, `P256`, `P384`, `Rsa2048`, `Rsa3072` or `Rsa4096`. `crypto::SignatureAlgorithm` picks how to sign, and must fit the key:

| `SignatureAlgorithm` | Key | Signature |
| :------------------- | :-- | :-------- |
| `Ed25519` | Ed25519 | 64 bytes |
| `EcdsaP256Sha256` | P-256 | 64 bytes (`r` then `s`) |
| `EcdsaP384Sha384` | P-384 | 96 bytes (`r` then `s`) |
| `RsaPkcs1Sha256`, `RsaPkcs1Sha384`, `RsaPkcs1Sha512` | RSA | the key's size (256 bytes for 2048 bits) |
| `RsaPssSha256`, `RsaPssSha384`, `RsaPssSha512` | RSA | the key's size, with a salt as long as the hash |

A key that doesn't fit the algorithm fails with `KeyMismatch`. `verify` returns `false` for any signature that doesn't check out, whatever its length or content. These are the formats JSON Web Tokens use (`EdDSA`, `ES256`, `ES384`, `RS256`..`RS512`, `PS256`..`PS512`).

```nim
let pair = try crypto::generate_key_pair(crypto::KeyAlgorithm.Ed25519)
let key_file = try fs::open("/var/lib/myapp/signing-key.pem", fs::Mode.CreateNew, permissions = 384, follow_symlinks = false)
defer key_file.close()
try key_file.write(pair.private.to_pem())
try key_file.flush()

let key = try crypto::import_private_key_pem(try fs::read_bytes("/var/lib/myapp/signing-key.pem"))
let signature = try crypto::sign(release, key, crypto::SignatureAlgorithm.Ed25519)

let public_key = try crypto::import_public_key_pem(published_pem)
if !try crypto::verify(release, signature, public_key, crypto::SignatureAlgorithm.Ed25519) then
    return http::text("bad signature", status = 401)
end
```

`import_public_key_pem` reads `PUBLIC KEY` and `RSA PUBLIC KEY` blocks; `import_private_key_pem` reads `PRIVATE KEY`, `RSA PRIVATE KEY` and `EC PRIVATE KEY` blocks. Other blocks in the text (such as `EC PARAMETERS`) are skipped, and the first block of a kind it reads is used. Password-protected keys (`ENCRYPTED PRIVATE KEY`), RSA keys under 2048 or over 4096 bits, curves other than P-256 and P-384, and text that isn't a key fail with `InvalidKey`. `to_pem` always writes `PUBLIC KEY` and `PRIVATE KEY` blocks, which other programs read for every kind of key.

The `public_key_from_*` functions build keys from the parts published in a JSON Web Key set (`x` for Ed25519; `crv`, `x` and `y` for EC; `n` and `e` for RSA), after base64url decoding with `encoding::from_base64(text, url_safe = true)`. Coordinates are 32 bytes for P-256 and 48 for P-384, and RSA numbers are big-endian (leading zero bytes are fine). Wrong lengths, a point that isn't on the curve, or an RSA key outside 2048 to 4096 bits fail with `InvalidKey`.

A key lives as long as some value refers to it: `copy` of a key, or of a struct holding one, refers to the same key, and memory is freed once nothing does.

Signing and checking run on the calling task. Ed25519 and ECDSA take well under a millisecond. RSA signing takes a few milliseconds (about 20 for 4096 bits), and generating an RSA key takes from a fraction of a second (2048 bits) to several seconds (4096 bits), while other tasks wait. Prefer Ed25519 or P-256 for new keys, and generate RSA keys ahead of time rather than while serving requests.

The module declares the error set `CryptoError` (`InvalidHash`, `InvalidOptions`, `PasswordTooLong`, `Busy`, `InvalidKey`, `InvalidNonce`, `KeyMismatch`, `AuthenticationFailed`, `EntropyUnavailable`). `generate_key_pair` and ECDSA `sign` fail with `EntropyUnavailable` if the system's secure random source can't be read.

## std/jwt

Signing, verifying, and inspecting JSON Web Tokens (JWS) with symmetric secrets, asymmetric keys, and local or remote JSON Web Key Sets (JWKS). Import with `import "std/jwt"`.

| Function / Method | Returns | Description |
| :---------------- | :------ | :---------- |
| `sign[T, S: schema](claims: T, key: SigningKey, options: SignOptions)` | `JwtError!string` | Signs `claims` (a struct, string-keyed map, or `@()`) with the registered claims in `options` and returns the compact JWS string. |
| `verify[T, S: schema](token: string, key: VerifyKey, options: VerifyOptions)` | `JwtError!Token[T]` | Verifies the signature and registered claims, then decodes custom claims into `T`. |
| `decode_header(token: string)` | `JwtError!Header` | Parses the token header without verifying the signature. |
| `decode_unverified[T, S: schema](token: string)` | `JwtError!Token[T]` | Parses header, registered claims, and custom claims `T` without verifying the signature or validating claims. |
| `parse_jwk(json_text: string)` | `JwtError!Jwk` | Parses a public JSON Web Key (`OKP` Ed25519, `EC` P-256/P-384, or `RSA`) into a `Jwk` (`public_key`, `kty`, `kid: ?string`, `alg: ?Algorithm`, `use: ?string`, `key_ops: ?[]string`). |
| `parse_key_set(json_text: string)` | `JwtError!KeySet` | Parses a JWKS document (`{"keys": [...]}`), skipping non-signing and unsupported entries. A document with more than 128 entries fails with `InvalidKey`. |
| `key_set(keys: []Jwk)` | `KeySet` | Builds a `KeySet` from an array of `Jwk` values. |
| `KeySet.len()` | `int` | Number of keys in the set. |
| `KeySet.find(kid: string)` | `?Jwk` | First key in the set with the given `kid`, or `null`. |
| `remote_key_set(url: string, options: RemoteKeySetOptions = @())` | `JwtError!RemoteKeySet` | Creates a cached remote JWKS verifier for an `https://` URL (`http://` only with `should_allow_http`, otherwise `InvalidOptions`). |
| `RemoteKeySet.verify[T, S: schema](token: string, options: VerifyOptions)` | `JwtError!Token[T]` | Verifies `token` against the cached keys, refreshing them when they are older than `cache_max_age` or when no key matches the token (see Remote key sets). |
| `RemoteKeySet.refresh()` | `JwtError!void` | Fetches and parses the remote JWKS document immediately. |
| `RemoteKeySet.keys()` | `?KeySet` | Returns the currently cached `KeySet`, or `null` before the first fetch. |

Supported algorithms (`Algorithm`): `HS256`, `HS384`, `HS512`, `RS256`, `RS384`, `RS512`, `PS256`, `PS384`, `PS512`, `ES256`, `ES384`, and `EdDSA`. Unsecured tokens (`alg: "none"`) and unknown algorithms are always rejected with `UnsupportedAlgorithm`.

Keys are passed as `SigningKey` (`secret: string`, `secret_bytes: buffer`, or `private_key: crypto::PrivateKey`) and `VerifyKey` (`secret: string`, `secret_bytes: buffer`, `public_key: crypto::PublicKey`, or `key_set: KeySet`). Symmetric algorithms reject empty keys with `InvalidKey` (RFC 7518 recommends at least 32, 48, and 64 bytes for `HS256`, `HS384`, and `HS512` respectively). Using a key whose kind or curve doesn't fit the algorithm fails with `KeyMismatch`.

With a `KeySet`, each token is checked against one key at most. A key is a candidate when its `use` (if set) is `sig`, its `key_ops` (if set, even empty) contain `verify`, its `alg` (if set) is the token's algorithm, and its kind and curve fit that algorithm. With a `kid` in the header, the first candidate with that `kid` is used. Without one, the token is accepted only when exactly one candidate exists, and fails with `InvalidToken` when several do. No candidate fails with `KeyNotFound`.

`SignOptions` takes `algorithm: Algorithm`, `issuer: ?string = null`, `subject: ?string = null`, `audience: []string = []`, `expires_in: ?time::Duration = null`, `expires_at: ?time::Timestamp = null`, `not_before: ?time::Timestamp = null`, `issued_at: bool = true`, `id: ?string = null`, `kid: ?string = null`, `typ: ?string = "JWT"`, `cty: ?string = null`, and `now: ?time::Timestamp = null`. Setting both `expires_in` and `expires_at` fails with `InvalidOptions`. If `claims` already contains a registered claim key that `SignOptions` also sets, `sign` fails with `InvalidClaims` (pass `issued_at = false` when supplying `iat` in `claims`). When a token has no custom claims, sign `@()` (or `jwt::NoClaims()`) and verify or decode it as `jwt::NoClaims`, an empty struct: the registered claims are still read into `Token[T]`.

`VerifyOptions` requires a non-empty `algorithms: []Algorithm` allowlist, and accepts `issuer: ?string = null`, `issuers: []string = []`, `subject: ?string = null`, `audience: ?string = null`, `audiences: []string = []`, `leeway: time::Duration = time::seconds(0)`, `max_age: ?time::Duration = null`, `typ: ?string = null`, `required_claims: []string = []`, and `now: ?time::Timestamp = null`. Signatures are verified before payload claims are decoded or checked. `exp` and `nbf` are enforced automatically whenever present; `aud` accepts either a single JSON string or an array of strings and is returned as `[]string` on `Token[T]`.

`Token[T]` holds `header: Header` (`algorithm`, `typ`, `kid`, `cty`), `claims: T`, `issuer: ?string`, `subject: ?string`, `audience: []string`, `expires_at: ?time::Timestamp`, `not_before: ?time::Timestamp`, `issued_at: ?time::Timestamp`, and `id: ?string`.

**Remote key sets.** `RemoteKeySetOptions` takes `cache_max_age: time::Duration = time::minutes(10)`, `cooldown: time::Duration = time::seconds(30)`, `timeout: ?time::Duration = time::seconds(5)`, `max_body: int = 1048576`, `client: ?http::Client = null`, and `should_allow_http: bool = false`. Keys are fetched over `https` only: a fetch redirected to an `http` URL fails with `FetchFailed`, unless `should_allow_http` is set (for local servers). `verify` fetches the keys when none are cached, when they are older than `cache_max_age`, and again when no cached key matches the token. Fetches start at most once per `cooldown`, and tasks that need keys while a fetch is running wait for that one. When a fetch fails, `verify` keeps using the keys it has, so it fails with `FetchFailed` only when it has none yet; a token whose key is missing stays `KeyNotFound`. `refresh()` fetches right away, ignoring `cooldown`.

```nim
import "std/jwt"
import "std/time"

struct Session
    role: string
end

let token = try jwt::sign(
    Session(role = "editor"),
    @(secret = secret_key),
    @(algorithm = jwt::Algorithm.HS256, subject = "user-1", expires_in = time::hours(1)),
)
let verified = try jwt::verify[Session](
    token,
    @(secret = secret_key),
    @(algorithms = [jwt::Algorithm.HS256], subject = "user-1"),
)
```

The module declares the error set `JwtError` (`InvalidToken`, `InvalidClaims`, `UnsupportedAlgorithm`, `InvalidSignature`, `InvalidKey`, `KeyMismatch`, `KeyNotFound`, `Expired`, `NotYetValid`, `IssuedInFuture`, `InvalidIssuer`, `InvalidSubject`, `InvalidAudience`, `InvalidType`, `MissingClaim`, `InvalidOptions`, `FetchFailed`).

## std/encoding

Writing bytes as text and reading them back, in hex or base64. Import with `import "std/encoding"`.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `to_hex(data: T)` | `string` | Two lowercase hex digits per byte (`"Hi!"` gives `"486921"`). |
| `from_hex(text: string)` | `EncodingError!buffer` | Reads hex digits in either case back into bytes. |
| `to_base64(data: T, url_safe: bool = false, padding: bool = true)` | `string` | Base64 text (`"foo"` gives `"Zm9v"`). |
| `from_base64(text: string, url_safe: bool = false)` | `EncodingError!buffer` | Reads base64 text back into bytes. |

`data` is a `string` or a `buffer` (`T: string | buffer`). Decoding gives a `buffer`; use `str::from_bytes` when it holds text.

The default base64 alphabet uses `+` and `/` and pads the text with `=` to a multiple of four characters. `url_safe = true` uses `-` and `_` instead, so the text fits in URLs and file names; `padding = false` leaves out the `=` (tokens and URLs usually have neither). `from_base64` takes the text with or without padding, but only in the alphabet `url_safe` picks.

```nim
let token = encoding::to_base64(try random::secure_bytes(32), url_safe = true, padding = false)
let header = "Basic ${encoding::to_base64("${user}:${password}")}"
let data = try encoding::from_base64(text)
```

Decoding is strict: anything outside the alphabet, whitespace and line breaks included, fails with `InvalidCharacter`. Odd-length hex fails with `InvalidLength`. Base64 with the wrong number of `=`, text after `=`, a length that can't come from encoding, or unused bits that aren't zero fails with `InvalidPadding`, so each value has one accepted text apart from the padding.

The module declares the error set `EncodingError` (`InvalidCharacter`, `InvalidLength`, `InvalidPadding`).

## std/enum

Converting enums to and from their numbers and names. Import with `import "std/enum"`.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `to_int(value: T)` | `int` | The variant's number: its position from `0`, or its explicit value. |
| `name(value: T)` | `string` | The variant's name, as declared. |
| `from_int[T](value: int)` | `ConversionError!T` | The variant with that number. |
| `from_name[T](text: string)` | `ConversionError!T` | The variant with that name. |

`T` is an enum. A number or name no variant has fails with `ConversionError.Invalid`.

```nim
enum HttpStatus
    Ok = 200
    NotFound = 404
end

let code = enum::to_int(HttpStatus.NotFound)                 # 404
io::println(enum::name(HttpStatus.Ok))                       # Ok
let status = enum::from_int[HttpStatus](code) catch HttpStatus.Ok
let parsed = try enum::from_name[HttpStatus]("NotFound")
```

Names match exactly: `from_name` is case-sensitive and doesn't trim spaces. When two variants share a number (`Low = 1`, `Minimal = 1`), they are the same value, so `name` gives the first one declared and `from_name` accepts both. Anything other than an enum, including a nullable enum or an error, is a compile error (`NotAnEnum`); unwrap a nullable first.

The functions work inside generic functions too: `enum::name(value)` with `value: T` is checked when `T` is known. `to_int` costs nothing at run time, and `name` returns a string that is never allocated.

## std/fmt

Turns values into text for people to read. Every function returns a `string`, to print, log or put in an interpolation. Import with `import "std/fmt"`. Functions whose arguments can be out of range fail with `FmtError.OutOfRange`.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `inspect(value: T, depth: int = 4, max_items: int = 100, max_string: int = 10000)` | `string` | `value` laid out for reading, shortened past the limits (below). |
| `fixed(value: T, decimals: int)` | `FmtError!string` | The number with exactly `decimals` digits after the point (`0..20`): `fixed(19.5, 2)` is `19.50`. |
| `scientific(value: T, decimals: int)` | `FmtError!string` | The number as a digit, `decimals` more digits (`0..20`) and a power of ten: `scientific(1234.5, 2)` is `1.23e3`. |
| `base(value: int, radix: int)` | `FmtError!string` | The integer in base `radix` (`2..36`), lowercase, without a prefix: `base(255, 16)` is `ff`, `base(-5, 2)` is `-101`. |
| `grouped(value: T, separator: string = ",")` | `string` | The number with its whole part in groups of three: `grouped(1234567)` is `1,234,567`, `grouped(1000000, separator = ".")` is `1.000.000`. |
| `size(bytes: int, binary: bool = true)` | `string` | A byte count for people: `512 B`, `1.5 KiB`, `79 MiB`. `binary = false` counts in thousands: `1.5 kB`. |

**Numbers.** `T` is `int` or `float`. `fixed` and `scientific` round the number as it prints (`fixed(2.675, 2)` is `2.68`, halves away from zero); an `int` keeps every digit (`fixed(7, 2)` is `7.00`). `scientific` writes the exponent like a float literal, so the result reads back with `str::to_float`. NaN and infinities stay `nan`, `inf` and `-inf`. `size` shows one decimal below 10 units and none from 10 up, up to `EiB` / `EB`.

```nim
io::println("total: ${try fmt::fixed(total, 2)}")    # total: 19.50
io::println("${fmt::grouped(downloads)} downloads")  # 1,234,567 downloads
io::println("cache: ${fmt::size(cache_bytes)}")      # cache: 79 MiB
let color = try fmt::base(0xff8800, 16)               # ff8800
```

**Inspecting values.** `inspect` writes values like [interpolation](#stdio) does (`User(id = 1, name = "alice")`, `Token(eof)`, `Green`), with three differences:

- **It's shortened.** Arrays, buffers and maps show at most `max_items` items (`[0, 1, 2, ... 997 more items]`, `{"a": 1, ... 2 more entries}`), strings at most `max_string` characters (`"abcde"... 5 more characters`), and values nested deeper than `depth` show as `User(...)`, `[...]` or `{...}`. `-1` means no limit; `depth` stops at 32 either way.
- **It's laid out.** A value that fits in 80 columns stays on one line. A longer one puts each field or entry on its own line, indented by four spaces, and an array of numbers, strings or enums fills each line before starting the next.
- **A string is quoted**, even on its own: `fmt::inspect("hi")` is `"hi"`.

```nim
import "std/fmt"
import "std/io"

io::println(fmt::inspect(user))
# User(
#     id = 1,
#     name = "alice",
#     roles = ["admin", "dev"],
#     address = Address(street = "Rua A", city = "Recife"),
# )

io::println("ids: ${fmt::inspect(ids, max_items = 3)}")   # ids: [1, 2, 3, ... 997 more items]
```

Interpolation is the exact form and is never shortened: `"$ids"` has every item. Use `inspect` for logs and debugging output, where a huge value shouldn't flood the screen.

## std/process

Runs other programs. `run` starts one, collects its output and waits for it to finish; `start` gives back a `Child` to talk to while it runs. Waiting parks only the running task: other tasks, timers and I/O keep going (see [Tasks](language-ref.md#13-tasks)).

```nim
import "std/process"
import "std/io"

func main() -> !void
    let result = try process::run(["git", "--version"])
    io::print(try result.stdout_text())
    assert(result.is_success())
end
```

Functions that can fail return an error union with the module's error set `ProcessError`:

| Variant | When |
| :------ | :--- |
| `InvalidArgument` | An empty argument list or program name, a zero byte in an argument, path or variable, a bad variable name, or a negative `max_output` |
| `NotFound` | The program isn't on `PATH`, the path doesn't exist, or `cwd` doesn't exist |
| `PermissionDenied` | The program exists but can't be run |
| `InvalidExecutable` | The file can't be run as a program (on Windows, a `.bat` or `.cmd` file, also when its name ends in dots or spaces: run it through its interpreter) |
| `ResourceLimit` | The system won't start another process |
| `TimedOut` | `timeout` ran out |
| `OutputTooLarge` | `run` received more than `max_output` bytes |
| `InvalidUtf8` | An argument, path or variable isn't valid UTF-8, or `stdout_text` / `stderr_text` on output that isn't text |
| `Unsupported` | Not available here (a program embedding Dusky without a host, or inheriting an output that the embedding program redirected) |
| `Busy` | Another task is already waiting for the child, or `close` while it's still running |
| `Closed` | The child was closed |
| `NotPiped` | `stdin()`, `stdout()` or `stderr()` on a stream that wasn't set to `Stdio.Pipe` |
| `RelativePath` | A bare program name was found through an empty or relative `PATH` entry (such as `.`) |
| `Other` | Any other failure |

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `run(args: []string, cwd: ?string = null, env: ?map[string, string] = null, timeout: ?time::Duration = null, max_output: int = 16777216)` | `ProcessError!Result` | Runs a program and waits for it, collecting its stdout and stderr. |
| `start(args: []string, cwd: ?string = null, env: ?map[string, string] = null, stdin_mode: Stdio = Stdio.Ignore, stdout_mode: Stdio = Stdio.Inherit, stderr_mode: Stdio = Stdio.Inherit, timeout: ?time::Duration = null)` | `ProcessError!Child` | Starts a program and returns right away. |

**Arguments.** `args[0]` is the program and the rest are passed exactly as written: spaces, quotes and empty strings stay as they are. Nothing goes through a shell, so `*`, `>` and `|` are plain characters. A program name with a `/` (or on Windows a `\` or `:`) is a path, relative to the child's folder; a bare name is looked up in the folders of `PATH`, from the program's own environment even when `env` gives the child a different one. Empty or relative `PATH` entries (such as `.`) would point into the child's folder, so a name found through one fails with `RelativePath` instead of running: a file placed in that folder can't take the place of a system program. The search still goes on past such entries when they don't hold the name, and a path such as `./tool` runs a program from the child's folder on purpose. On Windows the lookup also tries the `.exe` and `.com` endings.

**Folder and environment.** `cwd` is the child's folder; a relative one is relative to the program's current folder. `env = null` gives the child the program's environment (the same one `os::env` reads); a map replaces it entirely (on Windows the system may add a few variables it needs). Names can't be empty or contain `=`. The child's stdin is empty: it reads the end of input right away.

**Results.** `Result` holds `stdout: buffer`, `stderr: buffer` and `termination: Termination`, a union of `Exited: int` (the exit code) and `Signaled: int` (the signal number, which differs between systems). A program that exits with a code other than 0 isn't an error: check `is_success()`, true only for `Exited = 0`. `stdout_text()` and `stderr_text()` give the output as a string, failing with `InvalidUtf8` when it isn't text; the buffers stay available either way.

**Limits.** `max_output` caps the bytes of stdout and stderr together (16 MiB by default; `0` allows no output at all). Going over kills the child and fails with `OutputTooLarge`: the output is never cut short quietly. `timeout = null` waits forever, zero or negative durations fail at once, and positive sub-millisecond durations round up to 1 ms. The time covers starting the program, reading its output and its exit, so it still runs while a child that closed its output keeps going, or while a program it started keeps the output open. When it runs out, the child is killed and `run` fails with `TimedOut` once the child is really gone, which can take a moment past the deadline. Programs the child started itself aren't killed.

### Children

`start` takes the same arguments, folder and environment as `run`. Each standard stream is `Stdio.Inherit` (shared with the program), `Stdio.Ignore` or `Stdio.Pipe` (read or written through the `Child`). Before a child that inherits stdout or stderr starts, the program's own pending output is written, so the two don't mix out of order. When a child inherits stdin, the program stops reading stdin ahead (unless a task is reading it right then), so input that arrives while the child runs goes to the child. Input the program already received stays with the program, and its next read of stdin picks up again.

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `wait(timeout: ?time::Duration = null)` | `ProcessError!Termination` | Waits for the child to exit. Calling it again gives the same answer. Running out of time fails with `TimedOut` and leaves the child running; call `kill()` and `wait()` to stop it. |
| `kill()` | `ProcessError!void` | Asks the system to stop the child, without waiting; `wait` tells when it's gone. Does nothing once it has exited. |
| `stdin()` | `ProcessError!PipeWriter` | Writes to the child's stdin. |
| `stdout()` / `stderr()` | `ProcessError!PipeReader` | Reads the child's output. |
| `close()` | `ProcessError!void` | Frees the child once it has exited, closing its pipes and dropping unread output. Fails with `Busy` while it runs; closing again does nothing. |

**Timeouts.** `start` and `wait` both take `timeout: ?time::Duration = null`, and they do different things:
- `start`'s `timeout` (`null` for no limit, zero or negative fails at once with `TimedOut`) caps the child's whole lifetime, starting from the `start` call. When time runs out, the child is killed automatically; `wait` then returns its `Termination` (not `TimedOut`). Use this when you want a hard deadline so a child can't outlive its budget.
- `wait`'s `timeout` (`null` waits forever, zero or negative checks without waiting) only limits how long that `wait` call waits. When time runs out, `wait` fails with `TimedOut` and leaves the child running, so you can decide what to do next—for example, close its stdin, wait again, or call `kill()` followed by `wait()` to stop and reap it.

Only one task at a time can wait for a child. Copies of a `Child` (including `copy`) all refer to the same process, so closing one closes them all.

`PipeReader` has `read_line(max: int = -1, timeout: ?time::Duration = null)`, `read_bytes(max: int)`, `read_exact(count: int, timeout: ?time::Duration = null)`, `read_all(max_bytes: int = -1, timeout: ?time::Duration = null)`, `read_all_bytes(max_bytes: int = -1, timeout: ?time::Duration = null)`, `set_read_timeout(timeout: ?time::Duration)` and `close()`; `PipeWriter` has `write(text: string)`, `write_bytes(data: buffer)`, `flush()` and `close()`. They fail with `io::IoError`, read and write like the other streams (see [std/io](#stdio)), and fit the `io::Reader` and `io::Writer` traits, so `io::copy` works with them.

Closing the stdin writer sends the end of input; closing a pipe doesn't stop the child, and output the child wrote before exiting can still be read. Read stdout and stderr in their own tasks while waiting (a child blocks once a pipe it writes to is full), or let `run` collect them.

**Lifetime.** The program doesn't end while a child it started is still running, even if nothing waits for it: like a task, a child runs to the end. Once all of the program's tasks have finished, nothing can use the children's pipes anymore, so they're closed: a child waiting for input sees the end of it, and one writing gets a broken pipe. When the program stops on an error instead, its remaining children are killed. Close children when done with them. A `Child` the program no longer reaches (no variable, field or copy holds it or one of its pipes) is cleaned up after a garbage collection finds it: one that has exited is freed, and one still running has its pipes closed, so it sees the end of its input, and is freed when it exits.

## std/random

Random numbers and bytes, plus seeded generators that repeat the same sequence. Functions that can fail return an error union with the module's error set `RandomError`:

| Variant | When |
| :------ | :--- |
| `InvalidBounds` | `integer` with `min > max` |
| `NegativeSize` | `bytes` or `secure_bytes` with a negative size |
| `EntropyUnavailable` | The system's secure random source failed |
| `Unsupported` | No random source here (a program embedding Dusky without a host) |

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `integer(min: int, max: int)` | `RandomError!int` | A random `int` from `min` to `max`, both included. Any range works, up to the whole `int` range. |
| `decimal()` | `RandomError!float` | A random `float` from `0.0` (included) to `1.0` (not included). |
| `bytes(size: int)` | `RandomError!buffer` | A new buffer of `size` random bytes. |
| `secure_bytes(size: int)` | `RandomError!buffer` | A new buffer of `size` bytes from the system's secure random source. Use it for keys, tokens and anything secret. |
| `seeded(seed: int)` | `Generator` | A generator that gives the same sequence for the same seed. |

`integer`, `decimal` and `bytes` share one sequence per program, started from the system's random source on first use; tasks draw from it in the order they run. They're fast but not secure: for secrets, use `secure_bytes`, which reads the system source on every call, never falls back to anything weaker, and fails with `EntropyUnavailable` instead of returning a partial buffer. Equal bounds (`integer(5, 5)`) and zero sizes don't use the sequence at all, and neither do calls that fail.

A `Generator` holds its own state, so it needs `let mut`, and draws from it don't touch the shared sequence:

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `integer(min: int, max: int)` | `RandomError!int` | Like `random::integer`. |
| `decimal()` | `float` | Like `random::decimal`, but can't fail. |
| `bytes(size: int)` | `RandomError!buffer` | Like `random::bytes`. |

Any `int` is a valid seed. The same seed and the same calls (with the same arguments, in the same order) give the same results; a different Dusky version may give different ones. Two `bytes(4)` calls don't have to match one `bytes(8)`. Generators are structs: two variables holding the same generator share its state, and `copy(rng)` makes one that continues on its own from the same point.

```nim
let die = try random::integer(1, 6)
let mut rng = random::seeded(42)
let mut replay = copy(rng)
assert(try rng.integer(-10, 10) == try replay.integer(-10, 10))
let token = try random::secure_bytes(32)
```

## std/path

Works with paths as text: joining, splitting and cleaning them up. Nothing here touches the disk: these functions don't check that a path exists, don't follow symbolic links and don't read the current folder. Paths use the system's rules: `/` on Linux and macOS; on Windows, drive letters and network shares with `\` or `/`.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `join(parts: []string)` | `string` | Joins the parts with the system's separator, without doubling one where two parts meet. `join([])` is `""`. |
| `normalize(text: string)` | `string` | Removes repeated separators, `.` parts, and `..` parts with a folder before them. An empty result is `"."`. |
| `basename(text: string)` | `string` | The last part (`"logo.png"` for `"assets/logo.png"`), ignoring a separator at the end. `""` for an empty path or a root. |
| `dirname(text: string)` | `?string` | Everything before the last part, or `null` for an empty path, a bare name or a root. |
| `extension(text: string)` | `string` | The last part's extension with its dot (`".gz"` for `"a.tar.gz"`), or `""`. |
| `stem(text: string)` | `string` | The last part without its extension (`"a.tar"`). |
| `is_absolute(text: string)` | `bool` | Whether the path starts from a root. |
| `resolve(base: string, text: string)` | `PathError!string` | `text` taken from the absolute folder `base`, normalized. An absolute `text` stays as it is (normalized). |
| `relative(from: string, to: string)` | `PathError!string` | The path that leads from the absolute folder `from` to the absolute path `to`; `"."` when they're the same. |

`resolve` and `relative` fail with `PathError.NotAbsolute` when a path that must be absolute isn't; there's no implicit current folder, so pass `os::cwd()` when that's what you mean.

- `join` doesn't clean up: `join(["a", "/b"])` is `"a/b"` and `.` or `..` parts stay. `normalize` and `resolve` clean up.
- `normalize` keeps the `..` parts a relative path starts with (`"a/../../b"` is `"../b"`), stops `..` at the root of an absolute path (`"/../etc"` is `"/etc"`), and drops a separator at the end unless the path is a root.
- A name that only starts with a dot has no extension: `extension(".env")` is `""` and its stem is `".env"`. `extension(".env.local")` is `".local"` and `extension("name.")` is `"."`. `.` and `..` have none.
- `basename`, `dirname`, `extension` and `stem` return the text as written, without normalizing it.

On Windows, `is_absolute` is true for a drive with a root (`C:\x`), a network share or a device path; `\x` (no drive) and `C:x` (no root) aren't absolute. `resolve` can complete `\x` from a base with a drive, and fails with `NotAbsolute` when the result still has no root. Normalized paths use `\` and uppercase drive letters. `relative` between different drives or shares returns the destination itself. Names compare by the system's path rules, not by asking the disk.

These functions don't check that a name is allowed on the disk, and don't expand `~`, variables, wildcards or URL escapes. `..` is handled as text, so through a symbolic link it can lead somewhere else than on the disk, and resolving against a folder doesn't guarantee the result stays inside it. To keep a path from outside (a request, a user) inside a folder, use `fs::resolve_under`, which checks on the disk.

```nim
let base = try os::cwd()
let file = try path::resolve(base, "assets/./images/../logo.png")
assert(path::basename(file) == "logo.png")
assert(path::stem(file) == "logo")
assert(path::extension(file) == ".png")
assert(try path::relative(base, file) == path::join(["assets", "logo.png"]))
```

## std/os

The program's surroundings: its arguments, environment, current folder and exit code, and signals asking it to stop. Functions that can fail return an error union with the module's error set `OsError`:

| Variant | When |
| :------ | :--- |
| `InvalidArgument` | `env` with an empty name or one containing `=`, or `set_exit_code` outside `0..255` |
| `InvalidUtf8` | An argument, environment value or the current folder isn't valid UTF-8 |
| `NotFound` | The current folder no longer exists |
| `Unsupported` | Not available on this system (`Signal.Terminate` on Windows, or a program embedding Dusky without a host) |
| `Busy` | Another task is already waiting on the signal stream |
| `Closed` | The signal stream was closed |
| `Other` | Any other failure |

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `platform()` | `Platform` | The system the program runs on: `Linux`, `MacOS`, `Windows` or `Other`. |
| `args()` | `OsError![]string` | The program's arguments. |
| `env(name: string)` | `OsError!?string` | An environment variable's value, or `null` when it isn't set (a variable set to nothing is `""`). |
| `environ()` | `OsError!map[string, string]` | Every environment variable, by name. Handy for running a program with one variable added: `let mut vars = try os::environ()` then `vars["NAME"] = "value"` and `process::run(args, env = vars)`. |
| `cwd()` | `OsError!string` | The current folder, as an absolute path. |
| `set_exit_code(code: int)` | `OsError!void` | The code the program exits with when it ends normally. The program keeps running. |
| `watch_signal(signal: Signal)` | `OsError!SignalStream` | Starts listening for a signal. |

**Arguments and environment.** For `dusky app.dsk first --flag`, `args()` is `["first", "--flag"]`: everything after the script belongs to the program, `--version` included. The environment is the one the program started with; names follow the system's rules for case. This module doesn't change variables or the current folder. The current folder is the one the program was started from, not necessarily the script's folder.

**Exit code.** The exit code starts at `0`. `set_exit_code` takes `0` to `255`; a bad code fails and keeps the previous one. The last successful call wins, from any task. Setting it doesn't end anything: the program still ends when all its tasks are done, and output is written out first. A runtime error or a task error nobody handled still exits with a failure, whatever the code.

When a program embeds Dusky, it passes the arguments and environment in (both empty by default) and reads the code from `Dusky.exit_code` afterwards.

### Signals

`Signal` is `Interrupt` (usually Ctrl+C), `Terminate` (a request to stop, like the one a service manager sends) or `WindowChange` (the terminal window was resized; see [Terminal programs](#terminal-programs)). All three work on Linux and macOS; on Windows, `Interrupt` and `WindowChange` come from the console and `Terminate` fails with `Unsupported`. Ctrl+C doesn't send `Interrupt` while the terminal is in raw mode. `WindowChange` never stops a program, whether it listens or not.

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `wait()` | `OsError!void` | Waits for the signal (or returns at once if it already arrived). Other tasks keep running. |
| `close()` | `void` | Stops listening. Closing again does nothing. |

While a program listens for a signal, the signal no longer stops it: it's delivered to the stream instead, and the program decides what to do (finish its work, close connections) and ends on its own. Closing the last stream for a signal brings back the default, so the next one stops the program.

- Listen before starting the work, so a signal that arrives early isn't missed.
- A stream remembers at most one signal that arrived while nobody was waiting; several in a row count as one. Each stream gets its own copy.
- Only one task at a time can wait on a stream. Closing it wakes that task with `Closed`, and waiting on a closed stream fails with `Closed`.
- A stream nobody waits on doesn't keep the program running; a task waiting on one does. Streams still open when the program ends are closed. A `SignalStream` the program no longer reaches is closed after a garbage collection finds it.
- Signals don't cancel tasks or run cleanup on their own: the task that waits does the cleanup.

```nim
let shutdown = try os::watch_signal(os::Signal.Interrupt)
io::println("Press Ctrl+C to stop.")
try shutdown.wait()
shutdown.close()
io::println("Shutting down...")
```

## std/time

Clocks, timestamps, durations and time zones. Functions that can fail return an error union with the module's error set `TimeError`:

| Variant | When |
| :------ | :--- |
| `InvalidTimestamp` | `from_iso_string` with text that isn't a valid timestamp |
| `Overflow` | A result outside the range a `Timestamp` or `Duration` can hold |
| `PrecisionLoss` | Adding a duration with a fraction of a millisecond to a timestamp, or writing an offset with seconds in it as ISO text or with the `Z` token |
| `UnknownTimeZone` | `load_timezone` with a name the bundled database doesn't have |
| `InvalidOffset` | `fixed_timezone` with an offset of a day or more |
| `LocalTimeUnavailable` | `local_timezone` can't find or read the system's zone |
| `InvalidFormat` | `format` with a pattern it doesn't understand |

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `now()` | `Timestamp` | The current date and time. |
| `from_unix_ms(milliseconds: int)` | `Timestamp` | The timestamp `milliseconds` after 1970-01-01T00:00:00Z (negative for earlier). Any `int` works. |
| `to_unix_ms(timestamp: Timestamp)` | `int` | The other way around. |
| `from_iso_string(text: string)` | `TimeError!Timestamp` | Reads ISO text such as `2024-07-15T09:30:00Z` (below). |
| `to_iso_string(timestamp: Timestamp, zone: TimeZone = utc_timezone())` | `TimeError!string` | Writes ISO text in a time zone, UTC by default. |
| `to_utc_iso_string(timestamp: Timestamp)` | `string` | Writes ISO text in UTC. Never fails. |
| `nanoseconds(value: int)` | `Duration` | A duration of `value` nanoseconds (negative is fine). |
| `microseconds(value: int)`, `milliseconds(value: int)`, `seconds(value: int)`, `minutes(value: int)`, `hours(value: int)` | `Duration` | A duration of `value` of that unit. |
| `instant()` | `Instant` | A reading of the monotonic clock, for measuring how long something takes. |
| `utc_timezone()` | `TimeZone` | UTC. |
| `fixed_timezone(offset_seconds: int)` | `TimeError!TimeZone` | A zone always `offset_seconds` ahead of UTC (behind when negative), less than a day either way. |
| `load_timezone(name: string)` | `TimeError!TimeZone` | A named zone such as `"America/Sao_Paulo"`. |
| `local_timezone()` | `TimeError!TimeZone` | The system's zone. |
| `now_ms()` | `int` | The current time as Unix milliseconds, without making a `Timestamp`. |
| `monotonic_ns()` | `int` | The monotonic clock as nanoseconds, without making an `Instant`. |

### Timestamps

A `Timestamp` is a moment, stored as milliseconds since 1970-01-01T00:00:00Z. It doesn't change: its methods return new values. `==` on two timestamps compares identity, like any struct, so compare moments with these methods:

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `is_equal(other: Timestamp)` / `is_before(other: Timestamp)` / `is_after(other: Timestamp)` | `bool` | Compares two moments. |
| `add(duration: Duration)` / `subtract(duration: Duration)` | `TimeError!Timestamp` | The moment `duration` later or earlier. The duration must be whole milliseconds (`PrecisionLoss` otherwise). |
| `since(other: Timestamp)` | `TimeError!Duration` | How long after `other` this moment is (negative when before). `Overflow` when that's more than a `Duration` holds. |
| `format(pattern: string, zone: TimeZone = utc_timezone())` | `TimeError!string` | Writes the date and time with a pattern (see [Custom formats](#custom-formats)). |

Durations measure elapsed time, so there's no adding "a month": months and years aren't a fixed length.

**ISO text.** `to_iso_string` writes `2024-07-15T09:30:00.000Z`: always three digits of milliseconds, and `Z` for UTC or the offset (`-03:00`) in another zone. The date and time are the ones on the clock in that zone, so the same moment reads `2024-07-14T20:00:00.000-04:00` in New York. Years 0000 to 9999 have four digits; later years start with `+` (`+10000-01-01T00:00:00.000Z`) and years before 1 with `-`. The calendar is the Gregorian one, extended back past year 1 through year 0, and there are no leap seconds. Every `int` timestamp can be written, and what `to_iso_string` writes always reads back as the same moment. An offset that isn't a whole number of minutes can't be written as ISO text: `to_iso_string` fails with `PrecisionLoss` instead of rounding (`to_utc_iso_string` always works).

`from_iso_string` reads the same form: a date, an uppercase `T`, a time, and then `Z` or an offset like `+05:30`, with nothing before or after. Seconds can have a fraction of one or more digits; past milliseconds, digits are checked and dropped. It rejects leap seconds, `24:00`, a date or time on its own, week and ordinal dates, and ranges. The offset only places the moment and isn't kept: `1970-01-01T05:30:00+05:30` is the same timestamp as `from_unix_ms(0)`.

`to_utc_iso_string` with `from_iso_string`, and `to_unix_ms` with `from_unix_ms`, are pairs of one-argument functions, so a schema's `via` can store timestamps as text or as numbers: `via(time::to_utc_iso_string, time::from_iso_string)` (see [std/serialization](#stdserialization)). `to_iso_string` doesn't fit directly since it takes an optional zone argument.

```nim
let epoch = time::from_unix_ms(0)
io::println(try time::to_iso_string(epoch))                       # 1970-01-01T00:00:00.000Z
io::println(try time::to_iso_string(time::from_unix_ms(-1)))      # 1969-12-31T23:59:59.999Z
let later = try epoch.add(time::seconds(2))
assert(later.is_after(epoch))
assert((try later.since(epoch)).milliseconds() == 2000)
```

### Durations

A `Duration` is a length of time in nanoseconds, positive or negative, up to about 292 years either way. A factory given more (`time::hours(2562048)`) stops the program with a runtime error, since no correct program asks for that; adding durations is checked and fails with `Overflow` instead.

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `nanoseconds()` | `int` | The exact length. |
| `microseconds()` / `milliseconds()` | `int` | Whole units, dropping the rest (toward zero: `-1.5` ms is `-1`). |
| `seconds()` | `float` | Seconds with a fraction (very long durations lose some precision). |
| `add(other: Duration)` / `subtract(other: Duration)` | `TimeError!Duration` | The sum or difference. |
| `is_equal(other: Duration)` / `is_less_than(other: Duration)` / `is_greater_than(other: Duration)` | `bool` | Compares two lengths. |
| `to_string()` | `string` | The length for people: `1h2m3.5s`, `1m1s`, `1.5s`, `300ms`, `250us`, `40ns`, `0s`, `-1.5s`. |

`task::sleep` takes a `Duration`: `task::sleep(time::milliseconds(250))`. Interpolating a `Duration` shows its field (`Duration(~nanosecond_count = 1500000000)`); call `to_string()` for the readable form: `"took ${elapsed.to_string()}"`.

### Measuring elapsed time

`now()` follows the system clock, which can jump when someone sets it or it syncs. To measure how long something takes, use an `Instant`, a reading of the monotonic clock, which only moves forward:

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `elapsed()` | `TimeError!Duration` | How long ago the instant was taken. |
| `since(other: Instant)` | `TimeError!Duration` | How long after `other` this instant was taken (negative when before). |

```nim
let started = time::instant()
work()
io::println("took ${(try started.elapsed()).seconds()} s")
```

Two readings in a row can be equal, and nanosecond units don't promise nanosecond precision. Elapsed time includes time spent waiting (for other tasks or I/O); whether it includes time the computer sleeps depends on the system. An instant only means something within one run of the program: don't store it or compare it across runs or machines. `now_ms()` and `monotonic_ns()` read the same two clocks as plain `int`s. Reading a clock never fails or waits; if the system clock itself fails, that's a runtime error.

### Time zones

A `TimeZone` turns a moment into the date and time on a clock somewhere. Dusky carries its own copy of the IANA time zone database (release 2026f, 597 names and aliases), so named zones work the same everywhere, with nothing to install and no network.

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `name()` | `string` | The zone's name: the name it was loaded with (an alias keeps its own name), `UTC`, `UTC+05:30` for a fixed offset, or `Local` for system rules without a name. |
| `offset_seconds(timestamp: Timestamp)` | `int` | How far ahead of UTC the zone's clocks are at that moment, in seconds (negative when behind). |

- `load_timezone` takes the exact, case-sensitive name (`America/New_York`, `Asia/Kathmandu`). It doesn't take file paths or offsets like `+03:00`; use `fixed_timezone` for an offset.
- A named zone follows its full history of changes (summer time, governments moving the offset) and its current rules into the future. Rules can change after this release of the database. Two zones with the same offset today can differ on other dates.
- A fixed zone never changes. `fixed_timezone(0)` is UTC; others are named like `UTC+05:30` and `UTC-00:00:30`.
- Summer time can skip or repeat an hour on the clock; ISO text tells repeated times apart by their offset.

```nim
let new_york = try time::load_timezone("America/New_York")
let summer = try time::from_iso_string("2024-07-15T00:00:00Z")
assert(new_york.offset_seconds(summer) == -14400)
assert((try time::to_iso_string(summer, new_york)) == "2024-07-14T20:00:00.000-04:00")
assert((try time::fixed_timezone(19800)).name() == "UTC+05:30")
```

**The system's zone.** `local_timezone()` finds the zone the system is set to. The first time, it reads the settings in the background while other tasks run; after it succeeds, later calls return the same zone at once, even if the settings change. If it fails, it returns `LocalTimeUnavailable` (never UTC as a guess), and a later call tries again. Nothing else in the module uses the system's zone: without a zone argument, everything is UTC.

When the `TZ` environment variable is set, it decides, on every system:

- empty: UTC;
- a zone name (`America/New_York`, or `:America/New_York`): that zone from the bundled database;
- an absolute path to a zone file (optionally after `:`): the rules in that file, named `Local`;
- a rule string such as `STD-5:30` or one with summer time rules: those rules, named `Local`. In these strings the sign is reversed: `-5:30` means 5 hours 30 minutes ahead of UTC;
- anything else, or anything after `:` that isn't a name or a path: `LocalTimeUnavailable`, without trying other sources.

Without `TZ`, Linux and macOS read `/etc/localtime`: when it links to a known zone, that zone is used from the bundled database; otherwise its rules are read and named `Local`. Windows reads the system's zone setting and maps it to a named zone. A zone file must be a regular file of at most 4 MiB holding complete, supported rules; files with leap seconds, version 4 files and broken data aren't accepted. On Windows, customized settings (such as automatic summer time turned off) aren't supported.

### Custom formats

`timestamp.format(pattern: string, zone: TimeZone = utc_timezone())` writes the date and time in a zone, following a pattern:

| Token | Writes | Example |
| :---- | :----- | :------ |
| `YYYY` | Year, at least four digits (signs like ISO text) | `2026` |
| `MM` | Month | `11` |
| `DD` | Day | `18` |
| `HH` | Hour, `00` to `23` | `14` |
| `mm` | Minute | `30` |
| `ss` | Second | `45` |
| `SSS` | Millisecond | `123` |
| `Z` | Offset: `Z` for UTC, otherwise `+HH:MM` or `-HH:MM` | `-03:00` |

Tokens are case-sensitive and can touch (`YYYYMMDD`). Every run of the same letter must be a whole token, so `MMMM`, `YYYYY`, `SS` and `ZZ` are errors, and so is any other letter outside brackets; digits, punctuation, spaces and other characters are written as they are. Text in brackets is written as is (`[at]`, `[Z]` for a literal Z); `[[` and `]]` write `[` and `]`. An unclosed bracket or a lone `]` is `InvalidFormat`. `Z` fails with `PrecisionLoss` for an offset with seconds, which old local times have: midnight UTC on 1800-01-01 is `00:09:21` in `Europe/Paris`. Without `Z`, those times are written exactly.

```nim
let timestamp = try time::from_iso_string("2026-11-18T14:30:45.123Z")
assert((try timestamp.format("DD/MM/YYYY")) == "18/11/2026")
assert((try timestamp.format("[Created on] DD/MM/YYYY [at] HH:mm")) == "Created on 18/11/2026 at 14:30")
assert((try timestamp.format("[[YYYY]]")) == "[2026]")
assert((try timestamp.format("YYYY-MM-DD[T]HH:mm:ss.SSSZ")) == (try time::to_iso_string(timestamp)))
```

## std/math

Numbers. Import with `import "std/math"`.

| Name | Returns | Description |
| :--- | :------ | :---------- |
| `pi`, `tau`, `e` | `float` | The constants π, 2π and e. |
| `inf`, `nan` | `float` | Positive infinity and not-a-number. |
| `max_int`, `min_int` | `int` | The largest and smallest `int`: `9223372036854775807` and `-9223372036854775808`. |
| `max_float`, `smallest_float` | `float` | The largest finite `float` (about `1.8e308`) and the smallest positive one (`5e-324`). The most negative finite `float` is `-max_float`. |
| `min(values: []T)`, `max(values: []T)` | `MathError!T` | The smallest or largest item of an `[]int` or `[]float`; fails with `MathError.Empty` for an empty array. |
| `sum(values: []T)` | `MathError!T` | Adds an `[]int` or `[]float` from left to right. An empty array sums to zero. Returns `MathError.Overflow` if any running integer total falls outside the `int` range. Float sums can produce infinity or `nan`. |
| `abs(value: int)` | `int` | Absolute value of an `int`. `abs` of the smallest `int` doesn't fit and stops the program, like any integer overflow. |
| `f_abs(value: float)` | `float` | Absolute value of a `float`. |
| `clamp(value: int, lower: int, upper: int)`, `f_clamp(value: float, lower: float, upper: float)` | `MathError!int` / `MathError!float` | `value` limited to `lower..upper`; fails with `MathError.InvalidBounds` when `lower > upper` (or a bound is `nan`). `f_clamp` keeps a `nan` value as it is. |
| `floor(value: float)`, `ceil(value: float)`, `round(value: float)`, `trunc(value: float)` | `int` | A `float` rounded down, up, to the nearest (halves away from zero: `round(2.5)` is `3`, `round(-2.5)` is `-3`) or toward zero, as an `int`. |
| `sqrt(value: float)`, `pow(base: float, exponent: float)`, `exp(value: float)`, `log(value: float)`, `log2(value: float)`, `log10(value: float)` | `float` | Roots, powers and logarithms. Out-of-domain inputs give `nan` (`sqrt(-1.0)`, `log(-1.0)`), not an error. |
| `sin(value: float)`, `cos(value: float)`, `tan(value: float)`, `asin(value: float)`, `acos(value: float)`, `atan(value: float)`, `atan2(y: float, x: float)` | `float` | Trigonometry, in radians. |
| `is_nan(value: float)`, `is_inf(value: float)`, `is_finite(value: float)` | `bool` | Checks for `nan`, infinities, and neither. |
| `is_close(a: float, b: float, relative_tolerance = 1e-9, absolute_tolerance = 0.0)` | `bool` | Whether `a` and `b` are equal up to rounding error: they differ by at most `relative_tolerance` times the larger of the two in size, or by at most `absolute_tolerance`. Equal values are always close (`inf` and `inf` too); `nan` is never close to anything, and an infinity only to itself. A negative tolerance counts as no tolerance. |

`floor`, `ceil`, `round` and `trunc` return an `int`, so a `float` that isn't a finite number in the `int` range (`nan`, an infinity, `1e300`) stops the program. When the value comes from outside (parsed text, a computation that can overflow), check it with `math::is_finite` first, or use the prelude's `to_int`, which truncates toward zero and fails with `ConversionError.Overflow` instead of stopping.

Floats carry rounding error (`0.1 + 0.2 == 0.3` is `false`), so compare computed floats with `is_close` instead of `==`. The default tolerance is relative, which scales with the numbers but can't work against `0.0`: no value other than `0.0` is within a fraction of zero. When one side can be zero, give an `absolute_tolerance` that fits your values:

```nim
math::is_close(0.1 + 0.2, 0.3)                          # true
math::is_close(1e-12, 0.0)                              # false
math::is_close(1e-12, 0.0, absolute_tolerance = 1e-9)   # true
```

The module declares the error set `MathError` (`InvalidBounds`, `Empty`, `Overflow`).

## std/task

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `sleep(duration: time::Duration)` | `void` | Pauses the running task for `duration`, rounded up to whole milliseconds; zero or a negative duration (a deadline already passed) just gives other ready tasks a turn (see [Tasks](language-ref.md#13-tasks)). |

## std/io

Writes text and values to the standard output (stdout) and the standard error output (stderr). Strings (and present `?string` values) print as is; any other value formats with `fmt::inspect`'s defaults (multi-line past 80 columns, `depth = 4`, `max_items = 100`, `max_string = 10000`, quoted nested strings, `<cycle>`).

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `print[T](value: T)` | `void` | Writes `value` to stdout. |
| `println[T](value: T)` | `void` | Writes `value` and a newline to stdout. |
| `eprint[T](value: T)` | `void` | Writes `value` to stderr. |
| `eprintln[T](value: T)` | `void` | Writes `value` and a newline to stderr. |

```nim
import "std/io"

func main() -> void
    let scores = [10, 20]
    io::println("hello")
    io::println(scores)               # [10, 20]
    io::println("scores: $scores")    # scores: [10, 20]
    io::print("no newline, ")
    io::println("then one")
    io::eprintln("warning: disk almost full")
end
```

Output is buffered. On a terminal, stdout shows at the end of each line. When stdout is a pipe or a file, it's written in large blocks and flushed when the program ends, before the program waits on timers or other tasks, and before a runtime error message. stderr is written right away.

Printing never needs `try`. If the program reading the output stops early (`dusky app.dsk | head -1`), the program ends quietly, like other command-line tools; any other failure to write is a runtime error (`can't write to stdout: NoSpaceLeft`).

Interpolation formats every value completely, on one line:

| Value | Text |
| :---- | :--- |
| numbers, `bool`, `null` | as written: `42`, `1.5`, `true`, `null` |
| `string` | as is; inside another value, quoted with escapes: `["a", "b\n"]` |
| arrays, buffers | `[1, 2, 3]` |
| maps | `{"ana": 31, "bob": 27}`, in the order entries were added |
| structs | `User(id = 1, name = "alice")`, every field including private (`~`) ones; anonymous: `(x = 1)` |
| unions | `Token(number = 42)`, `Token(eof)` |
| enums | the variant's name: `Green` |
| errors | `ParseError.Empty`, `fs::FsError.NotFound` |
| nullables | the value, or `null` |
| functions, tasks | `<func name>` (`<func>` for a lambda), `<task>` or `<task done>` |

A value that contains itself prints `<cycle>` where it repeats (`Node(value = 1, next = <cycle>)`), and values nested more than 32 levels deep are cut at that depth: `Node(...)`, `[...]`, `{...}`.

Passing a value directly (`io::println(user)`) differs from interpolating it (`io::println("$user")`):

- `io::println(user)` wraps across lines past 80 columns and caps output with `fmt::inspect`'s defaults (`depth = 4`, `max_items = 100`, `max_string = 10000`), writing straight to the output without allocating a string.
- `io::println("$user")` evaluates the interpolation first: it keeps everything on one line with no item or string length cap (only `<cycle>` and the 32-level depth cap) and builds the full string in memory first. Use `io::println("user: ${fmt::inspect(user)}")` when you want a label with `inspect`'s layout and limits.

#### Reading stdin

`io::stdin()` returns the program's standard input as an `io::Stdin`. Every call gives the same input, whether it's a terminal, a pipe (`cat data.txt | dusky app.dsk`) or a file (`dusky app.dsk < data.txt`). Reading waits without blocking the program: only the reading task waits, and other tasks keep running.

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `read_line(max: int = -1, timeout: ?time::Duration = null)` | `IoError!?string` | The next line, without its `\n` or `\r\n`; the last line is returned even without a newline. `null` at the end of the input. |
| `read_bytes(max: int)` | `IoError!?buffer` | Up to `max` bytes (at least 1), as soon as some are there: it doesn't wait for `max` of them. `null` at the end of the input. Uses the timeout from `set_read_timeout`. |
| `read_exact(count: int, timeout: ?time::Duration = null)` | `IoError!?buffer` | Exactly `count` bytes (at least 1), waiting until they're all there. `null` at the end of the input; `UnexpectedEnd` when the input ends partway, and the bytes that did arrive stay for the next read. |
| `read_all(max_bytes: int = -1, timeout: ?time::Duration = null)` | `IoError!string` | Everything until the end of the input, as text (fails with `TooLarge` past `max_bytes`). |
| `read_all_bytes(max_bytes: int = -1, timeout: ?time::Duration = null)` | `IoError!buffer` | Everything until the end of the input, as bytes (fails with `TooLarge` past `max_bytes`). |
| `set_read_timeout(timeout: ?time::Duration)` | `void` | Sets the default timeout for `read_bytes` (`null`, the default: wait forever). |
| `is_terminal()` | `bool` | Whether the input is a terminal (a person typing) rather than a pipe or a file. |
| `set_raw(is_raw: bool)` | `IoError!void` | Turns the terminal's raw mode on or off (see [Terminal programs](#terminal-programs)). |
| `close()` | `void` | Stops reading. Reading afterwards fails with `Closed`; closing twice does nothing. |

```nim
import "std/io"

func main() -> !void
    let input = io::stdin()
    if input.is_terminal() then
        io::print("Name: ")
    end
    let name = try input.read_line() orelse "anonymous"
    io::println("Hello, $name")

    for true do
        let next = try input.read_line()
        if next: line then
            io::println("> $line")
        else
            break
        end
    end
end
```

- An empty line is `""`; only `null` means the input ended. The end of input is read with a capture (`if next: line then ... else break end`), since `orelse break` isn't allowed.
- Reading from stdin first sends what's waiting in stdout's buffer when the read has to wait, so a prompt printed with `io::print` shows before the user types.
- `read_line(max = n)` fails with `LineTooLong` when a line is longer than `n` bytes. The line stays unread: drain it with `read_bytes` or stop reading. Without `max`, lines can be of any length.
- `read_line` and `read_all` fail with `InvalidUtf8` on text that isn't valid UTF-8 (`read_line` skips that line). Use `read_bytes` or `read_all_bytes` for binary data.
- `timeout` makes a read fail with `TimedOut` when nothing complete arrives in time (`null` waits forever, zero or negative expires at once, positive sub-millisecond durations round up to 1 ms). Nothing is lost: what arrived stays for the next read, and the input stays usable.
- Two tasks reading stdin at the same time: the second one fails with `Busy`. A task waiting for input when another task calls `close()` fails with `Closed`.
- When the program has no input at all (started with stdin closed), reads return the end of the input.

#### Writing through stdout and stderr

`io::stdout()` and `io::stderr()` return writers for the same output `io::print` and `io::eprint` use, in the same order. Unlike `io::print`, their methods return errors, for programs that want to handle them:

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `write(text: string)` | `IoError!void` | Writes `text`. |
| `write_bytes(data: buffer)` | `IoError!void` | Writes the bytes of a `buffer`. |
| `flush()` | `IoError!void` | Sends what's buffered now. |
| `is_terminal()` | `bool` | Whether the output is a terminal. |
| `size()` | `?io::TerminalSize` | The terminal's size in characters (`columns`, `rows`), or `null` when the output isn't a terminal or its size is unknown. |

When the program reading the output stopped (`dusky app.dsk | head -1`), they fail with `BrokenPipe` and the program keeps running; the output that couldn't be sent is dropped. Writes follow the same buffering rules as `io::print`, so a failure can show up at the next `write` or `flush` rather than at the write that caused it.

#### Terminal programs

Programs that take over the terminal, like a text editor or a game, read every key as it's pressed and draw the whole screen themselves. `std/io` gives them what only the runtime can do; the rest (escape sequences for colors and the cursor, decoding keys) is ordinary Dusky code that writes and reads bytes.

**Raw mode.** `io::stdin().set_raw(true)` puts the terminal in raw mode: each key arrives as soon as it's pressed, without waiting for Enter, and nothing typed shows on the screen. Ctrl+C, Ctrl+Z and Ctrl+S arrive as bytes (`3`, `26`, `19`) instead of stopping or pausing the program, and Enter arrives as `\r`. Output still turns `\n` into a new line at the start of the row. `set_raw(false)` brings back the normal mode. On a pipe or a file `set_raw` fails with `NotTerminal`, and after `close()` with `Closed`.

The terminal goes back to how it was when the program ends, even if it ends with a runtime error or a task error nobody handled, and the error message shows in the normal mode. A program killed from outside (by `kill` or a crash of the runtime) can leave the terminal in raw mode; the `reset` command fixes it.

**Keys.** In raw mode, read keys with `read_bytes`: a letter is one byte, and keys like the arrows or Home come as escape sequences that start with byte `27` (Esc), such as `27 91 65` for the up arrow. To tell the Esc key from the start of a sequence, read the rest with a short timeout: when nothing follows within a few milliseconds, it was Esc (`is_escape_key` below returns `false` when more bytes came; a real key decoder keeps them).

```nim
func is_escape_key(input: io::Stdin) -> io::IoError!bool
    input.set_read_timeout(time::milliseconds(50))
    defer input.set_read_timeout(null)
    input.read_bytes(8) catch e then
        if e == io::IoError.TimedOut then
            return true
        end
        return e
    end
    return false
end
```

**Size.** `io::stdout().size()` gives the terminal's size, and the `os::Signal.WindowChange` signal (see [Signals](#signals)) tells the program when the window was resized, so it can read the size again and redraw.

**Output.** Terminal output shows at the end of each line, so call `io::stdout().flush()` after drawing a screen. On Windows, escape sequences in the output are turned on when the program starts.

```nim
import "std/io"
import "std/os"

func main() -> !void
    let input = io::stdin()
    let mut out = io::stdout()
    let resize = try os::watch_signal(os::Signal.WindowChange)
    let size = out.size() orelse io::TerminalSize(columns = 80, rows = 24)
    try input.set_raw(true)
    try out.write("\u{1b}[2J\u{1b}[H${size.columns}x${size.rows}, press q to quit\r\n")
    try out.flush()
    for true do
        let next = try input.read_bytes(16)
        if next: key then
            if key[0] == 'q' then
                break
            end
            try out.write("byte ${key[0]}\r\n")
            try out.flush()
        else
            break
        end
    end
    try input.set_raw(false)
    resize.close()
end
```

#### Errors

| `io::IoError` | When |
| :------------ | :--- |
| `Closed` | Reading after `close()`, or while another task closes the input |
| `Busy` | Another task is already reading the same input |
| `BrokenPipe` | Writing to an output whose reader is gone |
| `ConnectionReset` | The other side dropped the connection |
| `LineTooLong` | A line longer than `read_line`'s `max` |
| `InvalidUtf8` | `read_line` or `read_all` on text that isn't valid UTF-8 |
| `TimedOut` | A read with `timeout` didn't complete in time |
| `UnexpectedEnd` | `read_exact` reached the end of the input before `count` bytes |
| `HandshakeFailed` | Reading or writing a TLS connection whose handshake failed |
| `TooLarge` | `read_all` / `read_all_bytes` exceeded `max_bytes` |
| `NotTerminal` | `set_raw` on an input that isn't a terminal |
| `Other` | Any other failure |

#### Readers, writers and `io::copy`

Two traits describe what reads and what writes, so generic code works with any of them:

```nim
trait Reader
    func read_bytes(mut self: @, max: int) -> IoError!?buffer
end

trait Writer
    func write(mut self: @, text: string) -> IoError!void
    func write_bytes(mut self: @, data: buffer) -> IoError!void
    func flush(mut self: @) -> IoError!void
end
```

`io::copy(mut from: R, mut to: W)` reads from a `Reader` until its end and writes everything to a `Writer`, then flushes it, and returns the number of bytes copied. `io::Stdin`, `io::Stdout`, `io::Stderr`, files (`fs::File`, see [std/fs](#files)) and network connections (`net::TcpConn`, see [std/net](#stdnet)) fit these traits, and so does any struct with the same methods marked `pub`, so your own types work with `io::copy` too:

```nim
import "std/io"
import "std/buffer"
import "std/array": len

struct Greetings
    names: []string
    position: int = 0

    pub func read_bytes(mut self: @, max: int) -> io::IoError!?buffer
        if self.position >= len(self.names) then
            return null
        end
        self.position = self.position + 1
        return buffer::from_string("hello ${self.names[self.position - 1]}\n")
    end
end

func main() -> !void
    let mut source = Greetings(names = ["ana", "bob"])
    let mut out = io::stdout()
    let copied = try io::copy(source, out)   # hello ana, hello bob
    try io::copy(io::stdin(), io::stdout())  # copies stdin to stdout
end
```

The trait methods take `mut self` because reading or writing may change the stream, so a type that keeps its position in a field fits. Methods that change nothing, like the ones of `io::Stdin`, fit too. Generic code that uses them takes the stream as `mut` (`io::copy(mut from: R, mut to: W)`), so a stream kept in a variable is passed as `let mut`; temporaries like `io::stdin()` can be passed directly. Calling a stream's own methods (`input.read_line()`) doesn't need `mut`.

## std/fs

Reads and writes files and folders. Every call waits for the disk without blocking the program: it parks only the running task, and other tasks keep running meanwhile (see [Tasks](language-ref.md#13-tasks)). Paths are relative to the current directory. Functions that can fail return an error union with the module's error set `FsError`:

| Variant | When |
| :------ | :--- |
| `NotFound` | The path, or a folder on the way to it, doesn't exist |
| `PermissionDenied` | The program isn't allowed to read, write or list it |
| `AlreadyExists` | `make_dir` or `open(..., fs::Mode.CreateNew)` on a path that already exists |
| `IsDirectory` | A file operation on a folder |
| `NotDirectory` | A folder operation on a file, or a file in the middle of a path |
| `NotEmpty` | `delete` on a folder that has contents |
| `InvalidUtf8` | `read`, `read_dir`, `real_path` or `resolve_under` on non-UTF-8 data |
| `TooLarge` | `read` or `read_bytes` exceeded `max_bytes` |
| `InvalidPath` | A path with NUL bytes, an invalid permission mode, or `resolve_under` escaping `root` |
| `Other` | Any other failure (a full disk, too many open files...) |

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `read(path: string, max_bytes: int = -1)` | `FsError!string` | The whole file as text. With `max_bytes >= 0`, fails with `TooLarge` past that limit. |
| `read_bytes(path: string, max_bytes: int = -1)` | `FsError!buffer` | The whole file as bytes, for anything that isn't text. |
| `write(path: string, text: string, permissions: int = 438, follow_symlinks: bool = true)` | `FsError!void` | Creates the file, or replaces its contents. |
| `write_bytes(path: string, data: buffer, permissions: int = 438, follow_symlinks: bool = true)` | `FsError!void` | Same, from a `buffer`. |
| `write_atomic(path: string, text: string, permissions: int = 438)` | `FsError!void` | Writes to a sibling temporary file, syncs it, and renames it into place. |
| `write_bytes_atomic(path: string, data: buffer, permissions: int = 438)` | `FsError!void` | Same, from a `buffer`. |
| `append(path: string, text: string, permissions: int = 438, follow_symlinks: bool = true)` | `FsError!void` | Adds `text` to the end of the file, creating it if needed. |
| `read_dir(path: string)` | `FsError![]string` | The names of the entries in a folder (not `.` and `..`), in the order the system gives them. |
| `exists(path: string)` | `bool` | Whether the path exists. Never fails: any problem gives `false`. |
| `stat(path: string)` | `FsError!FileInfo` | Information about a file or folder (below). |
| `make_dir(path: string, recursive: bool = false, permissions: int = 511)` | `FsError!void` | Creates a folder. With `recursive = true`, also creates missing parent folders, and a folder that already exists is fine. |
| `delete(path: string, recursive: bool = false)` | `FsError!void` | Deletes a file or an empty folder. With `recursive = true`, deletes a folder with everything inside. |
| `rename(from: string, to: string)` | `FsError!void` | Renames or moves a file or folder. |
| `chmod(path: string, permissions: int)` | `FsError!void` | Changes a file or folder's permission bits (`0`..`4095`). |
| `real_path(path: string)` | `FsError!string` | Canonicalizes a path, resolving symbolic links. |
| `resolve_under(root: string, rel: string)` | `FsError!string` | Resolves `rel` under `root` and fails with `InvalidPath` if it escapes `root` (including through symbolic links). |

```nim
struct FileInfo
    size: int           # bytes; 0 for a folder
    is_dir: bool
    is_file: bool
    is_symlink: bool
    modified_ms: int    # milliseconds since 1970-01-01 (UTC)
    created_ms: ?int    # null when the file system doesn't record it
    permissions: int    # the permission bits: 420 is rw-r--r--
end
```

- `stat` follows symbolic links: `is_symlink` says the path itself is a link, and the other fields describe the file it points to (or the link itself, when what it points to is gone).
- `delete(path, recursive = true)` never follows symbolic links: a link inside the folder is deleted, not what it points to.
- `write`, `write_bytes` and `append` create new files with the permissions `rw-rw-rw-`, minus what the system's default mask removes (usually `rw-r--r--`).
- Each call reads or writes the whole file at once. `read_bytes` returns a new `buffer`: changing it doesn't change the file until it's written back. To read or write a file piece by piece, open it (below).

```nim
import "std/io"
import "std/fs"

func main() -> !void
    try fs::make_dir("out/logs", recursive = true)
    try fs::write("out/logs/today.txt", "started\n")
    try fs::append("out/logs/today.txt", "done\n")
    io::print(try fs::read("out/logs/today.txt"))   # started, done

    let info = try fs::stat("out/logs/today.txt")
    io::println("${info.size} bytes")                     # 13 bytes
    try fs::delete("out", recursive = true)

    let config = fs::read("config.json") catch e then
        when e do
            fs::FsError.NotFound then io::println("no config, using defaults") end
            else then io::eprintln("can't read config.json") end
        end
        return
    end
    io::println(config)
end
```

#### Files

`fs::open(path: string, mode: Mode = fs::Mode.Read, permissions: int = 438, follow_symlinks: bool = true)` opens a file once and returns an `fs::File` to read or write it piece by piece: big files, a log written line by line, a file read line by line, or a file sent to a connection with `io::copy`. Opening fails with `FsError` (`NotFound`, `AlreadyExists`, `IsDirectory` for a folder, `PermissionDenied`...); using a `File` fails with `io::IoError`, like any stream.

| Mode | Opens for | |
| :--- | :-------- | :- |
| `fs::Mode.Read` | reading | The file must exist. |
| `fs::Mode.Write` | writing | Creates the file, or empties it. |
| `fs::Mode.Append` | writing at the end | Creates the file if needed; every write goes to the end. |
| `fs::Mode.CreateNew` | writing (exclusive) | Creates a new file; fails with `AlreadyExists` if the path (or a symlink) already exists. |

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `read_line(max: int = -1)` | `IoError!?string` | The next line, without `\n` or `\r\n`; `null` at the end of the file. With `max`, a longer line fails with `LineTooLong`. |
| `read_bytes(max: int)` | `IoError!?buffer` | Up to `max` bytes; `null` at the end. |
| `read_exact(count: int)` | `IoError!?buffer` | Exactly `count` bytes, `null` at the end of the file (`UnexpectedEnd` if fewer than `count` bytes remain). |
| `read_all(max_bytes: int = -1)` | `IoError!string` | The rest of the file as text (`InvalidUtf8` if it isn't, `TooLarge` past `max_bytes`). |
| `read_all_bytes(max_bytes: int = -1)` | `IoError!buffer` | The rest of the file as bytes (`TooLarge` past `max_bytes`). |
| `write(text: string)` / `write_bytes(data: buffer)` | `IoError!void` | Adds text or bytes at the current position. |
| `flush()` | `IoError!void` | Sends buffered writes to the file now and waits for them. |
| `seek(offset: int, from: SeekFrom = fs::SeekFrom.Start)` | `IoError!int` | Moves to `offset` bytes from `Start`, `Current` or `End` and returns the new position. |
| `position()` | `int` | The current position, counting buffered writes. |
| `size()` | `IoError!int` | The file's size, counting buffered writes. |
| `close()` | `IoError!void` | Sends buffered writes, then closes (always closing even if flushing fails). Closing twice does nothing. |

- **Writes are buffered.** They collect in memory and go to the file when 64 KiB have built up, on `flush()`, on `close()` and when the program ends, so writing many small pieces is cheap. Until then another reader (`fs::read`, another process) doesn't see them. A failed write shows up at the next `write`, `flush`, `seek` or `close`.
- **Reads** read ahead in pieces, without blocking other tasks. A second task reading the same file while one is waiting fails with `Busy`.
- **Seeking** sends buffered writes first and forgets what was read ahead. It fails with `Busy` while another task is reading, with `Other` for a negative position, and with `Other` on a file opened with `Append` (its writes always go to the end). Seeking past the end of a file opened for writing and writing there leaves a gap of zero bytes.
- Reading a file opened for writing, or writing one opened for reading, fails with `Other`. A `File` the program no longer reaches is closed after a garbage collection finds it, after its buffered writes are sent; one still reachable at the end is closed when the program ends the same way. Close files explicitly (`try file.close()`, or `defer file.close() catch ...` when ignoring close errors) when the moment matters: a collection only runs when the program allocates enough. Several tasks writing to one `File` each get their writes in whole, in call order.
- `File` fits `io::Reader` and `io::Writer`, so `io::copy(file, conn)` sends a file to a connection and `io::copy(conn, file)` saves one.

```nim
import "std/fs"
import "std/io"

func main() -> !void
    let log = try fs::open("app.log", fs::Mode.Append)
    for 1..3: i do
        try log.write("step ${i}\n")
    end
    try log.close()

    let file = try fs::open("app.log")
    for true do
        let next = try file.read_line()
        if next: line then
            io::println(line)
        else
            break
        end
    end
    try file.seek(-7, fs::SeekFrom.End)
    io::print(try file.read_all())      # step 3
    try file.close()
end
```

## std/net

TCP connections over the network, plain or encrypted with TLS (see [TLS](#tls) below). A server listens on an address and accepts connections; a client connects to one. Connecting, accepting, reading and writing wait without blocking the program: only the calling task waits, and other tasks keep running (see [Tasks](language-ref.md#13-tasks)).

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `tcp_connect(host: string, port: int, timeout: ?time::Duration = null)` | `NetError!TcpConn` | Connects to `host` (a name like `"example.com"` or `"localhost"`, or an IP address like `"127.0.0.1"` or `"::1"`) on `port`. |
| `tcp_listen(host: string, port: int, backlog: int = 128, reuse_port: bool = false)` | `NetError!TcpListener` | Listens on a local address: `"0.0.0.0"` for every IPv4 interface, `"::"` for IPv6, `"127.0.0.1"` or `"localhost"` for this machine only. Port `0` picks a free port. `backlog` is how many connections can wait for `accept`. With `reuse_port = true`, several listeners or processes can bind the same address and port (supported on Linux and FreeBSD; fails with `Other` on unsupported systems). |
| `tls_connect(host: string, port: int, timeout: ?time::Duration = null, ca: ?string = null, verify: bool = true)` | `NetError!TcpConn` | Like `tcp_connect`, then a TLS handshake that checks the server's certificate against `host`. `timeout` covers both. |
| `tls_listen(host: string, port: int, cert: Certificate, backlog: int = 128, reuse_port: bool = false)` | `NetError!TcpListener` | Like `tcp_listen`, but every accepted connection uses TLS with the `Certificate` `cert`. |
| `certificate(cert_pem: string, key_pem: string)` | `NetError!Certificate` | A server certificate and its private key, from PEM text. |

A name is looked up first, and each of its addresses is tried in order until one works (`"localhost"` is usually `::1` and then `127.0.0.1`); IP addresses skip the lookup. `timeout` on `tcp_connect` covers the lookup and every attempt.

**`TcpListener`**

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `accept(timeout: ?time::Duration = null)` | `io::IoError!TcpConn` | Waits for the next connection. |
| `port()` | `int` | The port it listens on, useful after listening on port `0`. Still returns it after `close()`. |
| `close()` | `void` | Stops listening. A task waiting in `accept` fails with `Closed`; closing twice does nothing. |

**`TcpConn`** reads like `io::Stdin` and writes like `io::stdout()`:

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `read_line(max: int = -1, timeout: ?time::Duration = null)` | `io::IoError!?string` | The next line, without its `\n` or `\r\n`. `null` when the other side closed the connection. |
| `read_bytes(max: int)` | `io::IoError!?buffer` | Up to `max` bytes, as soon as some are there. Uses the timeout from `set_read_timeout`. |
| `read_exact(count: int, timeout: ?time::Duration = null)` | `io::IoError!?buffer` | Exactly `count` bytes. |
| `read_all(max_bytes: int = -1, timeout: ?time::Duration = null)` | `io::IoError!string` | Everything until the other side closes the connection, as text (fails with `TooLarge` past `max_bytes`). |
| `read_all_bytes(max_bytes: int = -1, timeout: ?time::Duration = null)` | `io::IoError!buffer` | Same, as bytes. |
| `set_read_timeout(timeout: ?time::Duration)` | `void` | Sets the default timeout for `read_bytes` (`null`, the default: wait forever). |
| `write(text: string)` | `io::IoError!void` | Sends `text`. |
| `write_bytes(data: buffer)` | `io::IoError!void` | Sends the bytes of a `buffer`. |
| `flush()` | `io::IoError!void` | Writes on a connection are never buffered, so there's nothing to send: it only fails with `Closed` after `close()`, like `write`. It's there so a connection fits `io::Writer`. |
| `set_write_timeout(timeout: ?time::Duration)` | `void` | How long a write may wait for the other side to take its bytes (`null`, the default: forever). A write only waits when the other side reads slower than it's written to; when it waits past `timeout`, it fails with `TimedOut`, every other waiting write too, and the connection closes, since part of the bytes may have been sent. Each write that finishes restarts the clock, so a slow but steady reader never hits it. |
| `remote_address()` | `Address` | The other side's address, saved when the connection opened. |
| `start_tls(host: string, timeout: ?time::Duration = null, ca: ?string = null, verify: bool = true)` | `NetError!void` | Switches a plain connection to TLS as a client, for protocols that start in plain text. Calling it on a connection that already uses TLS is a runtime error. The first one in a program may wait for the system's certificate authorities to load; until they have, reads and writes from other tasks on the connection fail with `Busy` and their `handshake()` with `HandshakeFailed`, so nothing goes out unencrypted. |
| `accept_tls(cert: Certificate, timeout: ?time::Duration = null)` | `NetError!void` | The server side of the same switch: turns an accepted plain connection into a TLS connection with `cert` (a `net::Certificate`) and waits for the handshake, for protocols with a `STARTTLS` command. Bytes the client already sent for the handshake aren't lost. Fails like a TLS listener's handshake (`HandshakeFailed`, `TimedOut`); on a connection that already uses TLS it's a runtime error. |
| `handshake(timeout: ?time::Duration = null)` | `NetError!void` | Waits for the TLS handshake to finish. Does nothing on a plain connection or one whose handshake is done. |
| `is_tls()` | `bool` | Whether the connection uses TLS. |
| `close()` | `void` | Closes the connection. On a TLS connection, it first tells the other side it's closing. |

```nim
struct Address
    host: string    # an IP address: "127.0.0.1", "::1"
    port: int
end
```

A server accepts connections in a loop and serves each one in its own task:

```nim
import "std/io"
import "std/net"

func serve(conn: net::TcpConn) -> io::IoError!void
    for true do
        let next = try conn.read_line()
        if next: line then
            try conn.write("you said: ${line}\n")
        else
            break
        end
    end
    conn.close()
end

func main() -> !void
    let listener = try net::tcp_listen("0.0.0.0", 8080)
    io::println("listening on ${listener.port()}")
    for true do
        let conn = try listener.accept()
        spawn(func() -> void
            serve(conn) catch _ then conn.close() end
        end)
    end
end
```

```nim
import "std/io"
import "std/net"
import "std/time"

func main() -> !void
    let conn = try net::tcp_connect("localhost", 8080, timeout = time::seconds(5))
    try conn.write("hello\n")
    io::println(try conn.read_line() orelse "closed")   # you said: hello
    conn.close()
end
```

- A write returns once the system has taken all the bytes. When the other side reads slowly, the writing task waits, so a fast writer can't fill memory.
- Writes from several tasks to the same connection are sent whole, one after the other, in the order they were called: they never mix.
- Reads follow the stdin rules: `null` means the other side closed the connection, `timeout` loses nothing, and a second task reading the same connection at the same time fails with `Busy`. The same goes for two tasks in `accept` on one listener.
- Writing to a connection the other side has closed fails with `BrokenPipe` or `ConnectionReset`. The first write after that may still succeed, since the system only finds out on a later one.
- Closing a connection with writes still waiting (from other tasks) makes them fail with `Closed`. A connection or listener the program no longer reaches (no variable, field or copy holds it) is closed after a garbage collection finds it; one still reachable stays open until `close()` or the end of the program. Collections only run when the program allocates enough, so close connections explicitly (`defer conn.close()`); the collector is a safety net.
- `remote_address()` never fails: it keeps working after the other side leaves and after `close()`, so a server can log who it served. Each call returns a new `Address`.

#### TLS

A TLS connection is a `TcpConn` like any other: it has the same methods and rules, fits `io::Reader` and `io::Writer`, and a function that takes a `net::TcpConn` serves plain and encrypted connections alike. Encryption and decryption happen inside the runtime. TLS 1.3 is used when the other side supports it, TLS 1.2 otherwise.

```nim
import "std/io"
import "std/net"
import "std/time"

func main() -> !void
    let conn = try net::tls_connect("example.com", 443, timeout = time::seconds(10))
    try conn.write("GET / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n")
    io::println(try conn.read_line() orelse "no answer")   # HTTP/1.1 200 OK
    conn.close()
end
```

**Checking the server.** `tls_connect` and `start_tls` check that the server's certificate is valid now, matches `host` (a name, or an IP address when connecting by address), and was issued by a trusted certificate authority:

- By default, the trusted authorities are the system's, loaded once, the first time a connection needs them. The environment variables `SSL_CERT_FILE` (a PEM file) and `SSL_CERT_DIR` (folders of PEM files, separated by `:`, or `;` on Windows) replace the system's list when set.
- A container image without the system's certificate package (`ca-certificates` on most Linux distributions) has no trusted authorities, so every connection fails with `UntrustedCertificate`. Install the package, or point `SSL_CERT_FILE` at a bundle.
- `ca = pem` trusts only the authorities in that PEM text, for a private service or a development certificate.
- `verify = false` skips the check entirely: the connection is encrypted, but anyone in the middle can pretend to be the server. Use it only for tests and local labs.
- Revoked certificates aren't detected.

**Serving TLS.** `net::certificate(cert_pem, key_pem)` reads a certificate and its private key once, failing with `InvalidCertificate` when either isn't valid PEM or the key doesn't belong to the certificate. `cert_pem` can hold the whole chain (the server's certificate followed by the intermediate ones, like a `fullchain.pem`), and all of it is sent to clients. Keys can be RSA or ECDSA (P-256, P-384); password-protected keys and Ed25519 certificates aren't supported. One `Certificate` can serve several listeners.

```nim
import "std/fs"
import "std/net"

func main() -> !void
    let cert = try net::certificate(try fs::read("fullchain.pem"), try fs::read("privkey.pem"))
    let listener = try net::tls_listen("0.0.0.0", 8443, cert)
    for true do
        let conn = try listener.accept()
        spawn(func() -> void
            serve(conn) catch _ then conn.close() end
        end)
    end
end
```

`serve` is the same function as in the plain server above.

**When the handshake happens.** `tls_connect` and `start_tls` return once it's done. On the server, `accept` returns right away, and the handshake runs in the connection's own task on its first read or write, so a slow or hostile client can't hold up the others. A server that writes first (a greeting) waits for the handshake before its bytes go out. Reads and writes on a connection whose handshake failed fail with `io::IoError.HandshakeFailed`. `conn.handshake()` waits for it explicitly and reports why it failed as a `NetError`; with `timeout`, a handshake that takes too long fails with `TimedOut`, and the connection can't be used anymore.

**The end of a connection.** `close()` on a TLS connection sends a closing message first, so the other side can tell a finished connection from a cut one. A connection that stops in the middle of a TLS record fails the read with `UnexpectedEnd`. One that stops between records without that message still counts as the end, since many servers don't send it: someone on the network who cuts the connection there can make `read_all` return a shorter text that looks complete. A protocol that matters should say how long its data is (a length prefix, HTTP's `Content-Length` or chunked bodies) instead of reading until the connection closes.

#### Errors

Opening (`tcp_connect`, `tcp_listen`, `tls_connect`, `tls_listen`, `certificate`) and the handshake calls (`start_tls`, `accept_tls`, `handshake`) fail with `NetError`; using a listener or a connection fails with `io::IoError` (see [std/io](#stdio)), so generic code like `io::copy` has one error type.

| `net::NetError` | When |
| :-------------- | :--- |
| `HostNotFound` | The name doesn't exist, or it can't be looked up (no network) |
| `ConnectionRefused` | Nothing listens on that port |
| `AddressInUse` | `tcp_listen` on an address and port something already listens on |
| `NetworkUnreachable` | No route to the address |
| `PermissionDenied` | The system doesn't allow it (a port below 1024 without the rights, for example) |
| `InvalidAddress` | An empty host, a port outside `0..65535`, or an address that isn't on this machine (`tcp_listen`) |
| `TimedOut` | `tcp_connect`, `tls_connect`, `start_tls`, `accept_tls` or `handshake` didn't finish within `timeout` |
| `HandshakeFailed` | The TLS handshake failed for another reason (the other side doesn't speak TLS, has no protocol in common, or closed the connection) |
| `UntrustedCertificate` | The server's certificate wasn't issued by a trusted authority (self-signed, an unknown authority, or no trusted authorities at all) |
| `ExpiredCertificate` | The server's certificate is expired, or not valid yet |
| `WrongHostCertificate` | The server's certificate is for another name |
| `InvalidCertificate` | `certificate` got text that isn't a valid PEM certificate or key, or a key that doesn't match; or `ca` isn't valid PEM |
| `Other` | Any other failure |

## std/url

Reads and builds URLs.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `parse(text: string)` | `UrlError!Url` | Reads an absolute URL like `https://example.com:8443/docs?page=2#intro`. |
| `resolve(base: Url, reference: string)` | `UrlError!Url` | The URL that `reference` points to when read from `base`: a full URL, `//host/path`, `/path`, `path`, `../path`, `?query` or `#fragment`. `.` and `..` segments are removed, also when written with `%2e` (`%2e%2e`, `.%2E`). |
| `encode(text: string)` | `string` | Percent-encodes every byte except letters, digits and `- . _ ~`, for one path segment or one query value: `url::encode("a b/c")` is `a%20b%2Fc`. |
| `decode(text: string)` | `UrlError!string` | Reverses `encode`. `+` stays `+`. |
| `query(params: map[string, string])` | `string` | Builds a query string from a `map[string, string]`, in the map's order, encoding keys and values: `url::query({"q": "dusky lang", "page": "2"})` is `q=dusky%20lang&page=2`. |
| `parse_query(text: string)` | `UrlError!map[string, []string]` | Reads a query string or a form body (`a=1&tag=x&tag=y`): every value of each key, in order, decoded, with `+` read as a space. |

```nim
struct Url
    scheme: string      # "https", lowercase
    host: string        # "example.com", lowercase; "::1" for http://[::1]/
    port: ?int          # null when the URL has none
    path: string        # "/docs", or "/" when the URL has no path
    query: ?string      # "page=2", without the "?"; "" for a "?" with nothing after it
    fragment: ?string   # "intro", without the "#"

    func to_string(self: @) -> string
end
```

```nim
import "std/io"
import "std/url"

func main() -> !void
    let page = try url::parse("https://example.com/docs/guide/intro?lang=en")
    io::println(page.host)                                      # example.com
    let next = try url::resolve(page, "../api/list?page=2")
    io::println(next.to_string())                               # https://example.com/docs/api/list?page=2
    io::println("/search?${url::query({"q": "dusky lang"})}")    # /search?q=dusky%20lang
end
```

- `parse` only takes absolute URLs with `scheme://`. The path, query and fragment are kept as written, already encoded: they may hold printable ASCII characters other than space, `"`, `<`, `>`, `\`, `^`, the backquote, `{`, `|` and `}`, and `%` must be followed by two hex digits. Text with spaces or non-ASCII characters has to be encoded first (`url::encode`).
- A user name and password in the URL (`https://user:secret@host/`) aren't supported: `parse` fails with `Invalid`.
- A host written as an IP address is rewritten to its usual form, the address a connection to it reaches: `127.1`, `0177.0.0.1`, `0x7f.0.0.1` and `2130706433` all give `host == "127.0.0.1"`, and `[0:0:0:0:0:0:0:1]` gives `"::1"`. A host that ends in a number but isn't a valid address (`1.2.3.4.5`, `256.0.0.1`, `1.2.3.09`) fails with `Invalid`, and an IPv6 address can only hold an IPv4 part in the `::ffff:` form (`::ffff:127.0.0.1`, which is the IPv4 address `127.0.0.1`). Names stay as written: `host` doesn't tell which address a name (`localhost.`, `internal.example.com`) leads to, so a check on `host` can only block addresses written as addresses.
- Ports go from `1` to `65535`.

When a URL or a part of one comes from outside the program, these are the checks `std/url` leaves to you:

- `parse` takes any scheme, not only `http` and `https`: `javascript://x/` and `file://localhost/etc/passwd` both parse. Check `scheme` before you follow or fetch a URL you were given.
- `parse` keeps the path as written, `.` and `..` segments included (`/a/../b`, `/%2e%2e/c`). Only `resolve` removes them. Don't compare a parsed path against an allowed prefix; resolve it first, or use `fs::resolve_under` for files.
- A path can start with `//` (`http://a.com//evil.com/x` has the path `//evil.com/x`). Sent back as a `Location` or a link, a path like that is read as a different host. Check that a path you echo back starts with a single `/`.
- `resolve` with a full URL (`ftp://evil.com/x`) or a `//host/path` reference leaves the base's host and scheme. When the reference comes from outside, check `host` and `scheme` on the result.
- `decode` turns `%00` into a zero byte and `%0d%0a` into a line break, since both are valid UTF-8. Check decoded text before you put it in a header, a file path, a log line or an SQL statement built by hand.

| `url::UrlError` | When |
| :-------------- | :--- |
| `Invalid` | Not an absolute URL, an empty or invalid host, a user name and password, or a character that must be encoded |
| `InvalidPort` | A port that isn't a number from `1` to `65535` |
| `InvalidEncoding` | `decode` got a `%` without two hex digits after it, or bytes that aren't valid UTF-8 |

## std/uuid

Unique ids in the standard 36-character text form (`"0192f4a3-6c1e-7b52-9d3f-2a8e4c6b1f07"`), random (version 4) or ordered by creation time (version 7). Import with `import "std/uuid"`.

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `v4()` | `UuidError!string` | A random id: 122 bits from the system's secure random source. |
| `v7()` | `UuidError!string` | An id that starts with the current Unix time in milliseconds, followed by 74 secure random bits. |
| `is_valid(text: string)` | `bool` | Whether `text` is an id in the standard form. |
| `to_bytes(text: string)` | `UuidError!buffer` | The id's 16 bytes. |
| `from_bytes(data: buffer)` | `UuidError!string` | The text form of 16 bytes. |

Ids are written in lowercase, as `8-4-4-4-12` hex digits separated by `-`. Ids from `v7` sort in creation order when compared as text or bytes, a millisecond at a time: two ids made in the same millisecond can sort either way. They suit database keys, where new rows land next to each other; they also show when the id was made, so use `v4` when that must stay hidden.

Reading is strict: `is_valid` and `to_bytes` take exactly 36 characters, hex digits in either case with `-` at the four standard places, and nothing around them (no braces, no `urn:uuid:` prefix, no form without hyphens). Any hex digits are accepted, whatever version they claim, so the all-zero and all-`f` ids are valid too.

```nim
let id = try uuid::v7()
let key = try uuid::to_bytes(id)
assert(try uuid::from_bytes(key) == id)
if !uuid::is_valid(text) then
    return null
end
```

The module declares the error set `UuidError`:

| Variant | When |
| :------ | :--- |
| `InvalidUuid` | `to_bytes` with a character out of place: not a hex digit, or no `-` where one belongs |
| `InvalidLength` | `to_bytes` with text that isn't 36 characters, or `from_bytes` with a buffer that isn't 16 bytes |
| `EntropyUnavailable` | `v4` or `v7` when the system's secure random source failed or isn't available |

## std/http

HTTP/1.1 clients and servers. `http::request` sends a request and reads the whole response; `http::open` sends one and returns as soon as the response's head arrives, so its body can be read piece by piece. Both take a `http://` or `https://` URL, follow redirects, and reuse connections. `http::listen` and `server.serve` answer requests (see Serving HTTP below). Like every network call, they only make the calling task wait (see [Tasks](language-ref.md#13-tasks)).

```nim
import "std/http"
import "std/io"
import "std/time"

func main() -> !void
    let resp = try http::request("https://api.example.com/users/1", timeout = time::seconds(5))
    if !resp.is_success() then
        io::println("failed: ${resp.status}")
        return
    end
    let user = try resp.text()

    let created = try http::request("https://api.example.com/users", method = "POST",
        body = @(text = user),
        headers = {"Content-Type": "application/json", "Authorization": "Bearer secret"})
    io::println("${created.status} ${created.headers.get("location") orelse "-"}")
end
```

| Function | Returns |
| :------- | :------ |
| `request(url: string, method: string = "GET", headers: map[string, string] = {}, body: ?Body = null, query: map[string, string] = {}, timeout: ?time::Duration = null, max_redirects: int = 10, max_body: int = 67108864, ca: ?string = null, verify: bool = true)` | `HttpError!Response` |
| `open(url: string, method: string = "GET", headers: map[string, string] = {}, body: ?Body = null, query: map[string, string] = {}, timeout: ?time::Duration = null, max_redirects: int = 10, max_body: int = 67108864, ca: ?string = null, verify: bool = true)` | `HttpError!ResponseStream` |

| Parameter | Description |
| :-------- | :---------- |
| `url` | An absolute `http://` or `https://` URL. Spaces, non-ASCII characters and other characters a URL can't hold (`"`, `<`, `>`, `{`...) in the path, query and fragment are percent-encoded for you (`/my files/café` is sent as `/my%20files/caf%C3%A9`); `%XX` already there is kept. Credentials in it (`https://user:pass@host/`, percent-encoded) are sent as `Authorization: Basic ...` unless `headers` has an `Authorization`, and dropped when a redirect goes to another host, like that header. |
| `method` | Any HTTP method, in uppercase: `"GET"`, `"POST"`, `"PUT"`, `"PATCH"`, `"DELETE"`, `"HEAD"`, `"OPTIONS"`... Lowercase letters, spaces and other characters fail with `InvalidMethod`. |
| `headers` | Request headers, as a `map[string, string]`. Names and values are checked before anything is sent: a name with spaces or other characters a header name can't have, or a value with a line break or another control character, fails with `InvalidHeader`. |
| `body` | What to send, as an `http::Body` (see below). `null` sends no body. |
| `query` | Entries to add to the URL's query, encoded with `url::encode`: `query = {"q": "dusky lang"}` on `https://example.com/search?lang=en` asks for `/search?lang=en&q=dusky%20lang`. |
| `timeout` | The time the whole call may take: looking up the name, connecting, the TLS handshake, sending the request, every redirect, and for `request`, reading the whole body. `null` waits forever; zero or negative expires at once; positive sub-millisecond durations round up to 1 ms. |
| `max_redirects` | How many redirects to follow (see below). |
| `max_body` | The largest body `request` reads, in bytes, after decompression (64 MiB by default). A larger one fails with `BodyTooLarge`. For `open`, it's the limit of each `ResponseStream` read that doesn't pass its own `max` (see below). `-1` means no limit. |
| `ca`, `verify` | How `https` servers are checked, as for `net::tls_connect` (see [TLS](#tls)): `ca` trusts only the authorities in that PEM text, `verify = false` skips the check. |

**`Body`** is a union with one variant per kind of body, named like the server's response builders. Where a `Body` is expected, `@(...)` builds one: `body = @(text = json)`.

| Variant | Payload | Sends |
| :------ | :------ | :---- |
| `text` | `string` | The text's bytes. |
| `bytes` | `buffer` | The buffer's bytes: images, archives, any binary data. |
| `stream` | `http::BodyStream` | A body written piece by piece, for uploads too big to hold in memory or made as they go. |

A `BodyStream` has two fields. `write` is a `func(mut http::BodyWriter) -> io::IoError!void`, called after the head is sent, with the same writer a server's `http::stream` gets (`write`, `write_bytes`, `flush`, fits `io::Writer`). `length` defaults to `-1`, which sends the body chunked; with a length it's sent with `Content-Length`, and writing more or less fails the request with `Other`. An error `write` returns fails the request too (mapped like a connection error).

The request gets `Host`, `User-Agent: dusky-http-client` and `Content-Length` (when there's a body, and `0` for a `POST`, `PUT` or `PATCH` without one) unless `headers` has them, plus `Accept-Encoding: gzip, deflate` (see Compression). A `Content-Length` in `headers` is replaced by the real length, and `Transfer-Encoding` isn't allowed (`InvalidHeader`). The URL's `#fragment` is never sent. `Content-Type` is never guessed: set it for the body you send.

**`Response`**

| Field or method | Type | Description |
| :-------------- | :--- | :---------- |
| `status` | `int` | The status code: `200`, `404`... |
| `reason` | `string` | The text after the code: `"OK"`, `"Not Found"`. |
| `headers` | `Headers` | The response headers. |
| `body` | `buffer` | The body's bytes (decompressed, see Compression). Empty for `HEAD` requests and for `204` and `304` responses. |
| `url` | `string` | The URL the response came from, after redirects. |
| `text()` | `HttpError!string` | The body as text; fails with `InvalidUtf8` when it isn't valid UTF-8. |
| `is_success()` | `bool` | Whether `status` is from `200` to `299`. |

A status code is never an error: a `404` or a `500` is a normal `Response`. Calls fail only when the request can't be made or the response is broken.

**`Headers`** keeps the response headers in the order they came, with their names as sent. Lookups ignore case.

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `get(name: string)` | `?string` | The first value of that header, or `null`. |
| `get_all(name: string)` | `[]string` | Every value of that header, in order (`Set-Cookie` can come several times). |
| `has(name: string)` | `bool` | Whether the header is there. |
| `entries()` | `[]Header` | Every header, as `Header(name, value)`, in order. |
| `set(name: string, value: string)`, `add(name: string, value: string)`, `remove(name: string)` | `void` | Change the headers (see Building responses). |

**`ResponseStream`**, from `http::open`, has `status`, `reason`, `headers` and `url` like a `Response`, and reads its body like a `TcpConn`. Each read takes its own `timeout`, and reading fails with `io::IoError` like any connection, so a `ResponseStream` fits `io::Reader` and works with `io::copy`. A `read_line`, `read_all` or `read_all_bytes` called without `max` stops at the `max_body` given to `open` (64 MiB by default), counted after decompression, so a small compressed body can't fill memory: pass a `max` to that read, or `max_body = -1` to `open`, for a larger one.

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `read_bytes(max: int)` | `io::IoError!?buffer` | Up to `max` bytes of the body; `null` once the body is over. Uses the timeout from `set_read_timeout`. |
| `read_line(max: int = -1, timeout: ?time::Duration = null)` | `io::IoError!?string` | The next line of the body, without its `\n` or `\r\n`; `null` once the body is over. Fails with `LineTooLong` past `max` bytes (`-1`: `max_body`). |
| `read_all(max_bytes: int = -1, timeout: ?time::Duration = null)` | `io::IoError!string` | The rest of the body, as text (fails with `TooLarge` past `max_bytes`; `-1`: `max_body`). |
| `read_all_bytes(max_bytes: int = -1, timeout: ?time::Duration = null)` | `io::IoError!buffer` | The rest of the body, as bytes (fails with `TooLarge` past `max_bytes`; `-1`: `max_body`). |
| `set_read_timeout(timeout: ?time::Duration)` | `void` | Sets the default timeout for `read_bytes` (`null`, the default: wait forever). |
| `close()` | `void` | Done with the response. Reads after it fail with `Closed`. |

```nim
import "std/http"
import "std/io"
import "std/time"

func main() -> !void
    let mut events = try http::open("https://example.com/log", timeout = time::seconds(5))
    for true do
        let next = try events.read_line(timeout = time::seconds(30))
        if next: line then
            io::println(line)
        else
            break
        end
    end
    events.close()
end
```

A body that ends before its announced length, or that breaks the chunked format, fails with `UnexpectedEnd` or `Other`.

**Redirects.** A `301`, `302`, `303`, `307` or `308` response with a `Location` header is followed, up to `max_redirects` times; one more fails with `TooManyRedirects`. With `max_redirects = 0`, the redirect itself is returned. A `Location` relative to the current URL works, and a redirect to a URL that isn't `http` or `https` fails with `UnsupportedScheme`.

- A `303`, and a `301` or `302` after any method but `GET` or `HEAD`, is followed with a `GET` without the body (and without `Content-Type`). A `307` or `308` sends the same method and body again.
- When a redirect goes to another scheme, host or port, `Authorization`, `Proxy-Authorization`, `Cookie` and a given `Host` header are left out, so credentials meant for one server don't reach another.
- Every other header goes along, your own credential headers included (`X-Api-Key`, `X-Auth-Token`...), and a `307` or `308` sends the body to the new server as well. A server can redirect to another host (a CDN, a storage service) or, from `https`, to plain `http`, where headers and body travel unencrypted. When a request carries secrets in custom headers or in its body, send the credentials in `Authorization` instead, or pass `max_redirects = 0` and check the `Location` header yourself before following it.
- `response.url` is where the final response came from.

**Connections.** After a response, its connection is kept open for the next request to the same scheme, host and port (and, for `https`, the same `ca` and `verify`), which skips connecting and the TLS handshake. Up to 8 idle connections are kept per server. An idle connection closes after 30 seconds, or as soon as the server closes it, and never keeps the program running. A `ResponseStream` gives its connection back on `close()` when the whole response has arrived; otherwise, the connection is closed. A `ResponseStream` dropped without `close()` has its connection closed after a garbage collection finds it. If a kept connection turns out to be closed when it's reused, before any answer arrives, a `GET`, `HEAD`, `PUT`, `DELETE` or `OPTIONS` request is sent again on a new connection; a `POST` or `PATCH` fails with `ConnectionReset` instead, since the server may already have acted on it.

**Compression.** `request` and `open` ask for compressed bodies (`Accept-Encoding: gzip, deflate`) and decompress them, so `body`, `text()` and a `ResponseStream`'s reads give the original content; `max_body` counts the decompressed bytes. `deflate` bodies are accepted with or without their zlib header, since some servers leave it out. The `Content-Encoding` and `Content-Length` headers stay as the server sent them. Setting `Accept-Encoding` in `headers` turns this off: the body is returned as it came. A `ResponseStream` read fails with `io::IoError.Other` for a broken compressed body and `UnexpectedEnd` for one cut short.

**Streamed uploads.** `io::copy` sends a file or any other `io::Reader` as the body:

```nim
let mut file = try fs::open("backup.tar")
let resp = try http::request("https://example.com/backups", method = "PUT",
    body = @(stream = @(write = func(mut out: http::BodyWriter) -> io::IoError!void
        let sent = try io::copy(file, out)
    end, length = try file.size())))
try file.close()
```

A request with a `stream` body, or a body of 1 MiB or more, asks the server first with `Expect: 100-continue` and waits up to a second for its go-ahead (servers that never answer it get the body after that second). A server that answers right away with a final status (`401`, `413`...) gets no body: the function isn't called, the response is returned as usual and the connection isn't reused. Setting `Expect` in `headers` turns this off. A streamed body can't be sent twice, so a `307` or `308` redirect is returned instead of followed, and a stale kept connection isn't retried.

**Clients.** An `http::Client` keeps settings for many requests to the same service: a base URL, headers sent with every request, and the defaults for the other settings. Build one with the fields you need; the others keep the defaults of `http::request`.

```nim
let mut api = http::Client(base_url = "https://api.example.com/v1", headers = {"Authorization": "Bearer $token"}, timeout = time::seconds(5))
let user = try api.request("/users/7")
let created = try api.request("/users", method = "POST", body = @(text = json), headers = {"Content-Type": http::ContentType.JSON})
let mut export = try api.open("/export.csv")
api.headers["X-Trace"] = trace_id
```

| Field | Default | Description |
| :---- | :------ | :---------- |
| `base_url` | `""` | Put in front of relative URLs, with exactly one `/` between: `.../v1` and `/users`, or `.../v1/` and `users`, both give `.../v1/users`. A URL with a scheme (`https://...`) ignores it. |
| `headers` | `{}` | Sent with every request. A header given to a call replaces the client's header of the same name, ignoring case. |
| `timeout`, `max_redirects`, `max_body`, `ca`, `verify` | as in `request` | The defaults for each call. |
| `proxy` | `null` | A proxy every request goes through (see Proxies); `null` or `""` connects directly. |
| `max_connections_per_host` | `-1` | At most this many connections in use at once to one server (`scheme://host:port`); `-1` means no limit. |

**Proxies.** With `proxy = "http://proxy.example.com:3128"`, requests go through that proxy: an `http://` URL is sent to the proxy whole (`GET http://host/path`), and an `https://` one through a tunnel (`CONNECT host:443`) inside which the TLS connection to the server runs as usual, checked against `ca` / `verify`. The proxy can be `https://` too, so the connection to the proxy is encrypted as well (its certificate is checked with the same `ca` / `verify`); `https://` servers are then reached with TLS inside that TLS connection. Credentials go in the proxy URL (`http://user:pass@proxy:3128`, percent-encoded) and are sent as `Proxy-Authorization: Basic ...`, never to the server. Requests to `localhost`, `*.localhost`, `127.x.x.x` and `::1` always connect directly. A proxy that refuses a tunnel (a `407` for missing credentials, a `403`...) fails the request with `ProxyRefused`; a proxy URL that can't be parsed is `InvalidUrl`, and one that isn't `http://` or `https://` (SOCKS) is `UnsupportedScheme`. The environment isn't read on its own: pass the value of `HTTPS_PROXY` or similar yourself if you want it.

```nim
let corporate = http::Client(proxy = "http://alice:s3cret@proxy.internal:3128")
let page = try corporate.request("https://example.com/")
```

**Connection limit.** Firing many requests at one server at once, from many tasks, opens one connection per request. `max_connections_per_host = 16` caps the connections in use to that server: the other requests wait in line, first come first served, and take a connection as soon as one is free (a request waiting past its `timeout` fails with `TimedOut`). The count covers every request in the program to that server, whichever client sent it, and a `ResponseStream` holds its connection until `close()`. Idle kept-alive connections don't count.

`client.request(url, ...)` and `client.open(url, ...)` take the same arguments as `http::request` and `http::open`; a setting given to the call (`timeout = time::seconds(20)`) overrides the client's for that call only. Changing a field of a `let mut` client affects the requests after it. Every client shares the program's pool of open connections, so two clients talking to the same server reuse each other's connections.

**Serving HTTP.** `http::listen` opens a server and `server.serve(handler)` answers its requests with a handler function, a `func(http::Request) -> E!http::Response`. Each connection runs in its own task, so a slow handler only holds up its own client.

```nim
import "std/http"
import "std/io"

func main() -> !void
    let server = try http::listen("0.0.0.0", 8080)
    io::println("listening on ${server.port()}")
    server.serve(func(req: http::Request) -> !http::Response
        when req.path do
            "/" then return http::text("hello ${req.query_param("name") orelse "world"}") end
            "/users" then
                if req.method != "POST" then
                    return http::status(405)
                end
                return http::json_text(try req.text(), status = 201)
            end
            else then return http::status(404) end
        end
    end)
end
```

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `listen(host: string, port: int, cert: ?net::Certificate = null, max_body: int = 1048576, head_timeout: ?time::Duration = time::seconds(10), body_timeout: ?time::Duration = time::seconds(30), idle_timeout: ?time::Duration = time::seconds(30), backlog: int = 1024, max_connections: int = -1, write_timeout: ?time::Duration = time::seconds(30), compress: bool = true, compression_level: int = 6, stop_on_signal: bool = true, shutdown_timeout: ?time::Duration = time::seconds(10), reuse_port: bool = false)` | `HttpError!Server` | Listens on `host` and `port` like `net::tcp_listen` (port `0` picks a free one; `reuse_port = true` allows several processes to share the port on Linux and FreeBSD). With a `net::Certificate` as `cert`, it serves `https`. With `max_connections` above 0, at most that many connections are open at once: the server stops accepting at the limit, so new clients wait in the system's queue (`backlog`) until a connection closes. There's no limit by default: a connection that hasn't sent anything costs a few KiB, `https` included (a TLS connection allocates its handshake buffers, about 40 KiB, only once the client's first handshake message has fully arrived), and a connection whose request head doesn't arrive within `head_timeout` is closed. Set a limit when the memory or file descriptors of many open connections matter more than turning clients away. `compress` and `compression_level` control response compression (see below); a level outside `0..9` is a runtime error. `stop_on_signal` and `shutdown_timeout` control how the server stops (see Stopping). |

**`Server`**

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `serve(handler: func(Request) -> E!Response, on_error: ?func(Request, Failure[E]) -> void = null)` | `void` | Accepts connections until `close()` or a stop signal, calls `handler` for each request, and returns once every connection is done (see Stopping). `on_error` receives each failure instead of the line on stderr (see below). |
| `port()` | `int` | The port it listens on. |
| `close()` | `void` | Stops the server (see below). |

`close()` stops accepting and closes the connections that are waiting for their next request; requests already being handled finish, and their responses close the connection. Calling it again does nothing.

**Stopping.** While `serve` runs, Ctrl+C (`os::Signal.Interrupt`) or a stop request (`os::Signal.Terminate`, what a service manager sends before a restart) calls `close()` instead of ending the program. `serve` then waits for the requests being handled, up to `shutdown_timeout` (`null` waits as long as they take); past that it closes the connections still open and returns. The code after `serve`, and the `defer`s of the function that called it, run as usual. `shutdown_timeout` applies to a `close()` called by the program too.

- A second signal stops the program at once: the server stops listening for signals after the first one, so a stuck program can still be stopped.
- The program ends when every task is done. A handler still computing past the time limit, or another task the program started, keeps it running; a second signal ends it.
- `stop_on_signal = false` leaves signals alone: they stop the program right away, unless it listens itself with `os::watch_signal`. A program can also listen itself while `stop_on_signal` is on, since each `SignalStream` gets its own copy of a signal.
- On Windows only Ctrl+C is handled, since `Terminate` isn't available there.

```nim
func main() -> !void
    let server = try http::listen("0.0.0.0", 8080)
    let log = try fs::open("access.log", fs::Mode.Append)
    defer log.close()
    server.serve(func(req: http::Request) -> !http::Response
        try log.write("${req.method} ${req.path}\n")
        return http::text("hello")
    end)
end
```

Here Ctrl+C lets the requests in flight finish, then `log.close()` writes what's left in the file's buffer.

**`Request`**

| Field or method | Type | Description |
| :-------------- | :--- | :---------- |
| `method` | `string` | `"GET"`, `"POST"`... |
| `target` | `string` | The path and query as sent: `"/users/7?full=1"`. |
| `path` | `string` | The path, percent-decoded: `"/users/7"`. |
| `query` | `?string` | The query as sent, without the `?`: `"full=1"`; `null` when there's none. |
| `headers` | `Headers` | The request headers. |
| `remote_address` | `net::Address` | The client's address. |
| `version` | `string` | The HTTP version of the request: `"1.1"` or `"1.0"`. |
| `query_param(name: string)` | `?string` | The first value of a query parameter, decoded, with `+` read as a space. |
| `text(timeout: ?time::Duration = null)` | `HttpError!string` | The body as text (`InvalidUtf8` when it isn't valid UTF-8). With `null`, the whole body must arrive within the server's `body_timeout` (`TimedOut` otherwise). |
| `bytes(timeout: ?time::Duration = null)` | `HttpError!buffer` | The body as bytes, with the same timeout. |
| `read_bytes(max: int)` | `io::IoError!?buffer` | The next piece of the body, up to `max` bytes; `null` at its end. Rejects a declared `Content-Length` above `max_body`; chunked bodies aren't limited by `max_body`. Each read waits at most the timeout from `set_read_timeout`. |
| `set_read_timeout(timeout: ?time::Duration)` | `void` | Sets the timeout that `read_bytes`, `text` and `bytes` use for this request (the server's `body_timeout` until then; `null`: wait forever). |

The body is read only when the handler asks for it. `text` and `bytes` fail with `BodyTooLarge` past `max_body` bytes, and with `InvalidRequest` when the client sends a broken body.

**Testing handlers.** `http::test_request(target, method = "GET", headers = {}, body = null, max_body = 1048576, remote_address = net::Address(host = "127.0.0.1", port = 0))` builds an in-memory `Request` so a handler can be called directly in tests without opening a socket. `target` splits `path` and `query` (percent-decoding `path`), and `body` accepts `http::Body(text = ...)` or `http::Body(bytes = ...)`, readable through `text()`, `bytes()` and `read_bytes(max)`.

**Building responses.** A handler returns a `Response`, the same type `http::request` returns, usually made with one of these:

| Function | Response |
| :------- | :------- |
| `text(body: string, status: int = 200)` | `body` with `Content-Type: text/plain; charset=utf-8` |
| `json_text(body: string, status: int = 200)` | `body` with `Content-Type: application/json` |
| `html(body: string, status: int = 200)` | `body` with `Content-Type: text/html; charset=utf-8` |
| `bytes(data: buffer, content_type: string = ContentType.BINARY, status: int = 200)` | the bytes of a `buffer` |
| `status(code: int)` | an empty body |
| `redirect(location: string, status: int = 302)` | an empty body with `Location` |
| `stream(write: func(mut BodyWriter) -> io::IoError!void, content_type: string = ContentType.BINARY, status: int = 200, length: int = -1)` | a body written by `write` after the head is sent (see Streamed responses) |
| `file(path: string, content_type: string, status: int = 200)` | the file's contents, sent in pieces with its size as `Content-Length`; fails with `fs::FsError` when the file can't be opened |
| `upgrade(headers: Headers, on_upgrade: func(net::TcpConn) -> void)` | `101 Switching Protocols` with `headers`, then `on_upgrade` gets the connection to speak another protocol, and it's closed when `on_upgrade` returns. Requests that aren't HTTP/1.1 or have a body get a `400` instead. For WebSockets use [`ws::upgrade`](#stdws) |

**Content types.** `content_type` is a string, so any type works (`"application/vnd.api+json"`). `http::ContentType` names the common ones: `HTML`, `CSS`, `JS`, `TEXT`, `CSV` (all with `; charset=utf-8`), `JSON`, `XML`, `SVG`, `PNG`, `JPEG`, `GIF`, `WEBP`, `ICO`, `WASM`, `PDF`, `EVENT_STREAM`, `FORM` and `BINARY` (`application/octet-stream`). `http::content_type_of(path: string)` picks one from a file name's extension, ignoring case: those types plus `.htm`, `.mjs`, `.map`, `.md`, `.avif`, fonts (`.woff`, `.woff2`, `.ttf`, `.otf`), `.mp4`, `.webm`, `.mp3`, `.ogg`, `.wav`, `.zip` and `.gz`. Anything else, including names without an extension and dotfiles like `.env`, gives `BINARY`.

```nim
"/logo" then return try http::file("assets/logo.svg", http::ContentType.SVG) end
else then
    let relative = str::slice(req.path, 1, str::len(req.path)) catch ""
    let file = fs::resolve_under("public", relative) catch e then
        return http::status(404)
    end
    return http::file(file, http::content_type_of(file)) catch e then
        return http::status(404)
    end
end
```

`http::file` opens the path it's given, like `fs::open`, and follows symbolic links, so a path built from the request must go through `fs::resolve_under` first. It asks the disk where the path leads, `..` parts and symbolic links included, and fails with `InvalidPath` when that's outside the folder and with `NotFound` when there's no such file. It refuses absolute paths, so the example drops the `/` that `req.path` always starts with. Joining `req.path` to the folder as text (`"public${req.path}"`, or `path::join` with `path::normalize`) isn't enough: `/../secret.env`, a symbolic link inside `public`, or on Windows a decoded `//../../secret.env` (read as a network share) can lead outside it.

Headers change through `Headers` methods on a `let mut` response: `set(name: string, value: string)` replaces every value of that header, `add(name: string, value: string)` adds one more, and `remove(name: string)` drops them all.

```nim
let mut response = http::text("created", status = 201)
response.headers.set("Location", "/users/7")
response.headers.add("Set-Cookie", "session=abc; HttpOnly")
return response
```

A `reason` left empty is filled from the status code (`"Not Found"`). The server adds `Date` (unless set), `Content-Length` (except for `1xx`, `204` and `304`) and `Connection: close` when the connection is closing; `Content-Length`, `Transfer-Encoding`, `Connection` and `Keep-Alive` set by the handler are replaced. A `Response` from `http::request` can be returned as it is (a proxy), but its body is already decompressed: remove its `Content-Encoding` header first.

**Streamed responses.** `stream` takes a `func(mut http::BodyWriter) -> io::IoError!void`. The server sends the head, then calls it with a writer for the body, so the body doesn't have to fit in memory and can be sent as it's produced. `BodyWriter` has `write(text: string)`, `write_bytes(data: buffer)` and `flush()`, so it fits `io::Writer`. Writes are collected and sent in pieces of up to 16 KiB, when the writer fills up, on `flush()` and at the end; a slow client makes the writes wait instead of filling memory.

- With `length = -1`, the body is sent with `Transfer-Encoding: chunked`. With a length, it's sent with `Content-Length`: a write past it fails with `io::IoError.Other`, and a function that writes less closes the connection.
- Writes fail with `io::IoError.Closed` when the client is gone, once `server.close()` was called, and for a `HEAD` request (only the head is sent, but the function still runs so it can release what it holds). Return the error and the connection closes.
- The head is already sent when the function runs, so a failure can't become a `500`: the connection closes and the client sees a body cut short. Any error other than `Closed` is also written to stderr: `http: GET /path failed while streaming: <error>`.

```nim
"/events" then
    return http::stream(func(mut events: http::BodyWriter) -> io::IoError!void
        let mut n = 0
        for true do
            try events.write("data: tick $n\n\n")
            try events.flush()
            n = n + 1
            task::sleep(time::milliseconds(1000))
        end
    end, content_type = "text/event-stream")
end
"/report" then
    return http::file("data/report.csv", "text/csv") catch e then
        return http::status(404)
    end
end
```

Server-sent events are a stream with `content_type = "text/event-stream"` and a `flush()` after each event. An endless stream ends when the client leaves or the server closes.

**Failures.** Pass `on_error` to `serve` to handle the failures that would write a line on stderr: log them your way, count them, add a request id. It gets the `Request` and an `http::Failure[E]` union, with `E` the handler's error set. The server still answers the same way (`500`, or the cut-off stream); `on_error` only replaces the line.

| Variant | Payload | When |
| :------ | :------ | :--- |
| `handler` | `E` | The handler returned an error. |
| `invalid_response` | `string` | The handler's response can't be sent; the text says why (`invalid response status '700'`). |
| `streaming` | `io::IoError` | A streamed response's function failed after the head went out (not when the client left: `Closed`). |

```nim
server.serve(handler, on_error = func(req, failure) -> void
    when failure do
        handler: e then io::eprintln("${req.method} ${req.path}: handler failed: $e") end
        invalid_response: why then io::eprintln("${req.method} ${req.path}: $why") end
        streaming: e then io::eprintln("${req.method} ${req.path}: stream failed: $e") end
    end
end)
```

**What the server does on its own:**

- An error that escapes the handler becomes a `500` with an empty body, and a line on stderr: `http: GET /path failed: <error>`. A `BodyTooLarge` that escapes becomes a `413`, and a broken body a `400`, without a line. A response the server can't send (a status outside `100..599`, a line break in the reason or a header value, a bad header name) also becomes a `500`, and a streamed response whose function fails midway is cut off; both write a line too.
- A request that isn't valid HTTP/1.1 (bad framing, `Content-Length` together with `Transfer-Encoding`, bad characters, an unknown method, a path whose `%` escapes don't decode) gets `400`, a head over 64 KiB gets `431`, and the handler isn't called. The connection then closes.
- A client that stops reading a response (a big body, a stream) for `write_timeout` is disconnected, like `TcpConn.set_write_timeout`: a streamed response's next write fails with `TimedOut`. A client that reads slowly but steadily isn't.
- A client has `head_timeout` to start sending a request on a new connection and `head_timeout` to finish its head (`408` otherwise). Between requests on a kept connection, it may stay quiet for `idle_timeout` before the server closes it.
- A body the handler reads has `body_timeout` to arrive: all of it for `text` and `bytes`, each piece for `read_bytes`. A read that runs out fails with `TimedOut`, so a client that stops sending halfway can't hold a connection forever. Raise it along with `max_body` for big uploads on slow networks.
- Connections are kept for the next request unless the client asks to close (`Connection: close`, or HTTP/1.0 without `keep-alive`) or the handler sets `Connection: close`. Requests on one connection are answered in order.
- A body the handler didn't read is read and dropped after the response if it's at most 64 KiB; a bigger one closes the connection.
- `Expect: 100-continue`: the client gets `100 Continue` when the handler first reads the body. If it never does, the response goes out and the connection closes, so the client never sends a body nobody wants.
- A `HEAD` request runs the handler like a `GET` (`req.method` is `"HEAD"`); the body isn't sent, and `Content-Length` keeps its size.

**Compression.** Responses are gzip-compressed (`Content-Encoding: gzip`) when all of these hold, so text crosses the network at a fraction of its size:

- the request's `Accept-Encoding` accepts `gzip` (`gzip;q=0` refuses it, `*` accepts it, no header means no compression);
- the response has a body (not `1xx`, `204` or `304`) and the handler didn't set `Content-Encoding` itself (a body that's already compressed, or `identity` to opt one response out);
- its `Content-Type` is text: `text/*`, `application/json`, `application/javascript`, `application/xml`, `application/wasm`, or a type ending in `+json` or `+xml` (`image/svg+xml`);
- a whole body is at least 1 KiB and actually gets smaller; a stream is compressed unless its `length` is under 1 KiB.

Every response that could be compressed gets `Vary: Accept-Encoding` (added to a `Vary` the handler set), so caches keep both versions. A compressed whole body gets the compressed `Content-Length`, also for `HEAD`. A compressed stream (`http::stream`, `http::file`) is sent chunked even when it has a `length`, since the compressed size isn't known in advance; `flush()` also flushes the compressor, so server-sent events still arrive one by one. `compression_level` goes from `0` to `9` like in `std/compression`: `6` (the default) is a good balance, `1` saves CPU on busy servers. `compress = false` turns it all off.
- With `cert`, each connection's TLS handshake runs in its own task; a client that fails it is just disconnected.

| `http::HttpError` | When |
| :---------------- | :--- |
| `InvalidUrl` | The URL isn't valid (see [std/url](#stdurl)) |
| `UnsupportedScheme` | The URL, or a redirect, isn't `http` or `https` |
| `InvalidMethod` | `method` isn't an uppercase HTTP method |
| `InvalidHeader` | A header name or value that can't be sent, or a `Transfer-Encoding` header |
| `HostNotFound`, `ConnectionRefused`, `NetworkUnreachable` | As in `net::NetError` |
| `TimedOut` | The call didn't finish within `timeout` |
| `HandshakeFailed`, `UntrustedCertificate`, `ExpiredCertificate`, `WrongHostCertificate`, `InvalidCertificate` | As in `net::NetError`, for `https` |
| `ConnectionReset` | The server closed or reset the connection before answering |
| `InvalidResponse` | The server's answer isn't valid HTTP, ends too early, or has a broken compressed body |
| `HeadersTooLarge` | The response head is over 64 KiB |
| `BodyTooLarge` | The body is over `max_body` |
| `TooManyRedirects` | More than `max_redirects` redirects |
| `InvalidUtf8` | `text()` on a body that isn't valid UTF-8 |
| `Closed` | The connection was closed |
| `InvalidRequest` | A request body the client sent broken (bad chunks, or shorter than announced), read with `text` or `bytes` |
| `AddressInUse`, `PermissionDenied` | `listen` failed, as in `net::NetError` |
| `ProxyRefused` | The client's proxy refused to open a tunnel (any status other than `2xx` to `CONNECT`) |
| `Other` | Any other failure |

## std/serialization

Turns values into an outside format and back, through code the compiler writes for each type. A format (JSON, rows from a database, a config file syntax) is an ordinary struct with methods; `std/json` is one, and any module can add its own. Import with `import "std/serialization"`.

```nim
let mut writer = QueryWriter()
try serialization::encode(user, writer)
let mut reader = RowReader(row)
let user: User = try serialization::decode(reader)
```

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `encode[T, W, S: schema](value: T, mut writer: W)` | `SerializationError!void` | Writes `value` through `writer`. |
| `decode[T, R, S: schema](mut reader: R)` | `SerializationError!T` | Reads a `T` from `reader`. |
| `decode_document[T, R, S: schema](mut reader: R)` | `SerializationError!T` | Like `decode`, then calls `reader.end_document()` before any default runs, so a format can reject trailing input first. |
| `plan_of[T, S: schema]()` | `int` | The id of `T`'s plan, the description formats read field and variant names from. Known when compiling. |
| `has_proxies[T, S: schema]()` | `bool` | Whether `T`'s plan uses `via` anywhere. Known when compiling: an `if` on it only compiles the branch taken. |
| `is_proxied[T, S: schema]()` | `bool` | Whether `T` itself (or the type inside a nullable `T`) is written through a whole-type `via`. Known when compiling, like `has_proxies`. |
| `raw(text: string)` | `Raw` | A `Raw` holding `text` as is, without checking it. A format checks it when writing (`json::raw` checks it right away). |

`serialization::Raw` holds one value of any shape as unparsed text in the format's own syntax; `raw.text()` returns it. Reading a `Raw` field captures the next value whatever it is, and writing one puts the text back verbatim, so a format needs `RawReader` / `RawWriter` for it (see [Writing a format](#writing-a-format)). `std/json` re-exports it as `json::Raw`.

For each type, the compiler writes one decode and one encode function that read and fill fields directly, and checks at compile time that the format has every method the type needs. Types must have public instance fields only; functions, tasks, error values and maps with keys other than `string` can't be written, anywhere inside the type (`InvalidType`, naming the path, such as `Hidden at 'inner[].value'`). `buffer` values require a format with `BytesReader` / `BytesWriter` (such as `std/sqlite`), or a `via` proxy (for example `encoding::to_base64` / `encoding::from_base64` in JSON or TOML). Enums are written by variant name; aliases decode by their own names and encode as the first variant with that value.

**Defaults.** A field missing from the input takes its declared default. Defaults made of literals (`0`, `""`, `[]`, `null`) are set right away; defaults that call functions run after the whole input has been read, children before their parents, so they never run for input that turns out to be invalid. Inside a value read through a proxy, they run before its `from` sees it. They can allocate and make the task wait. A field without a default is required, even when it's nullable (`MissingField`). A field given twice is `DuplicateField`.

Values nested deeper than `serialization::MAX_DEPTH` (512) levels fail with `DepthExceeded`, when reading or writing. Writing a value that contains itself (an array or struct found again inside itself) fails with `CycleDetected`.

`SerializationError` contains `InvalidInput`, `TypeMismatch`, `MissingField`, `UnknownField`, `DuplicateField`, `OutOfRange`, `InvalidValue`, `UnknownVariant`, `InvalidUnion`, `DepthExceeded` and `CycleDetected`. Formats map their own failures to these and can keep details (a position, a message) in their own fields.

#### Schemas

A schema is a named set of outside names for one consumer: an API, a database table, a config file. The same type can have several. Without a schema, fields and variants use their declared names.

```nim
schema Api(case = "snake")
    time::Timestamp: via(time::to_utc_iso_string, time::from_iso_string)

    struct models::Address
        zipCode: "postcode"
    end
end

schema Db end

struct User
    userId: int
    displayName: string
    password: string = ""
    nickname: ?string = null
    createdAt: time::Timestamp

    schema Api
        userId: "user_id", "legacy_id"
        password: skip
        nickname: omit_null
    end

    schema Db
        userId: "id"
    end
end

let text = try json::encode[User, Api](user)
let row = try serialization::decode[User, RowReader, Db](reader)
let plain = try json::encode(user)
```

- `schema Name(case = "...", omit_null = true, sort_keys = true) ... end` declares a schema at the top of a file. `case` is `"snake"` (`user_id`), `"camel"` (`userId`), `"kebab"` (`user-id`), `"pascal"` (`UserId`) or `"exact"`, the default. `omit_null = true` leaves out every nullable field that is `null` when writing, as if each one had the `omit_null` rule (default `false`). `sort_keys = true` writes every `map[string, V]` with its keys sorted in UTF-8 byte order instead of insertion order (default `false`; struct fields keep declaration order). An empty schema is `schema Db end`.
- Inside a struct (including inline anonymous structs), enum or union, `schema Name ... end` (after the fields or variants, before the methods) sets that type's names and rules for that schema.
- Inside a schema, a `struct`, `enum` or `union` block does the same for a type declared elsewhere, such as in another module. The keyword must match the type. A generic type is written without its slots, and the rules apply to every version of it.
- A union's `schema Name(...)` section or top-level `union Type(...)` block can choose how variants are represented:
  - `tag = "type"`: writes the variant's outside name in a `"type"` field alongside a struct payload's fields (or alone for a payload-less variant). Every variant with a payload must be a struct, and the tag name can't clash with a payload field.
  - `tag = "type", content = "data"`: puts the payload of any serializable type in a separate `"data"` field (omitted for payload-less variants).
  - `match_by_keys = true`: writes a struct payload directly with no tag field and picks the variant from the keys present. Every variant must be a struct with at least one required key (a field with no default) that no other variant has.
  - `tag` and `match_by_keys = true` can't be combined, `content` requires `tag`, and union options may be declared in only one place for a given `(union, schema)`.
- A member can have rules in only one place for a given schema. Schemas reach public fields only.
- Nested values follow the same schema: encoding a `User` with `Api` uses `Api`'s names for the `Address` inside it.

| Rule | Meaning |
| :--- | :------ |
| `userId: "user_id"` | The outside name. |
| `userId: "user_id", "legacy_id"` | The first name is written; every name is accepted when reading. Getting two of them is a duplicate. |
| `password: skip` | Never read or written; the field takes its default, so it must have one. |
| `nickname: omit_null` | Not written when `null`. Only for nullable fields. |
| `paging: flatten` | Reads and writes a non-nullable struct, union, or `map[string, V]` field's keys directly in the parent object instead of a nested one. Can't be combined with other rules, can't form a cycle, and its keys can't clash with sibling keys. At most one flattened map is allowed per flattened object hierarchy. |
| `createdAt: "created", via(to, from)` | The field is written as another type (see Proxies). Rules combine with commas. |
| `OnHold: "on-hold"` | A variant's outside name, in an enum or union. Variants only take names. |
| `time::Timestamp: via(to, from)` | Directly inside a schema: every value of that type is written as another type. |

Names are worked out when compiling, never by changing incoming text. `case` applies first, then explicit names. It splits a name at `_`, `-`, a capital after a lowercase letter or digit, and the last capital of a run of capitals before a lowercase letter: `userID` becomes `user_id`, `HTTPServer` becomes `http_server`, `line2` stays one word. Letters outside ASCII don't change case. Two members ending up with the same name, an unknown member, `skip` without a default, `omit_null` on a field that can't be null, and flattening more than one map in the same object hierarchy are compile errors (`InvalidSchema`).

#### Collecting unknown fields (`flatten` on a map)

Flattening a `map[string, V]` captures every key in the parent object that isn't claimed by a declared field, a sibling flattened struct or union, or an enclosing union's tag field. Combined with `json::Raw`, it handles forward-compatible payloads and lossless round-tripping without modeling every field:

```nim
import "std/json"

schema Api end

struct Event
    id: string
    extra: map[string, json::Raw]

    schema Api
        extra: flatten
    end
end
```

- When no unknown keys appear in the input, the flattened map decodes to `{}` (no default value is required).
- When `should_reject_unknown_fields = true` is set, unknown keys are still accepted because the flattened map consumes them.
- Each flattened object hierarchy may contain at most one flattened map (`InvalidSchema` otherwise), and it always runs after declared fields and other flattened structs/unions have claimed their keys.
- On encode, the map's entries are written into the parent object (respecting `sort_keys = true`). If a key in the map is one the object reserves, encoding fails with `DuplicateField` (`DuplicateKey` in `std/json` and `std/toml`). Reserved keys are every name and alias of a declared field (written or omitted as `null`), the keys of flattened sibling structs and unions, union tag and content fields, and, for a `match_by_keys = true` union, every key that would identify one of its other variants when read back.

#### Proxies

`via(to, from)` writes a value as another type through two functions: `to` takes the value and returns the other type (or fails), and `from` takes it back, returning the value or failing. The other type can be anything serializable, including a struct with its own schema sections. A `to` or `from` that fails makes encoding or reading fail with `InvalidValue`.

```nim
func ms_to_seconds(milliseconds: int) -> int
    return milliseconds // 1000
end

func seconds_to_ms(seconds: int) -> int
    return seconds * 1000
end

struct Job
    timeoutMs: int

    schema Api
        timeoutMs: "timeout_s", via(ms_to_seconds, seconds_to_ms)
    end
end
```

Proxies are how a type with private fields, such as `time::Timestamp` or a generic container like `Set[T]`, gets written. Both functions must be named functions (concrete or generic, not lambdas); for a generic function, its type slots are worked out from the target type and the other type. A whole-type proxy can't return its own type, since it would apply again. Proxies can chain (a `Stamp` written as a `time::Timestamp`, itself written as text), but not through a nullable: a `via` whose other type is nullable and has its own `via` is `InvalidSchema`.

#### Writing a format

A format is a struct whose methods match traits in `std/serialization`. A type only needs the traits for what it contains: a format without `write_null` can't write a type with nullable fields, and that's a compile error naming the field (`'QueryWriter' can't encode 'User': 'User.nickname' is nullable and it has no method 'write_null'`).

| Writer trait | Methods |
| :----------- | :------ |
| `ScalarWriter` | `write_int(value: int)`, `write_float(value: float)`, `write_bool(value: bool)`, `write_string(value: string)` |
| `NullWriter` | `write_null()` |
| `BytesWriter` | `write_bytes(value: buffer)` |
| `RawWriter` | `write_raw(text: string)` |
| `StructWriter` | `begin_struct(fields: int, count: int)`, `field(fields: int, index: int)`, `end_struct()` |
| `ArrayWriter` | `begin_array(length: int)`, `item(index: int)`, `end_array()` |
| `MapWriter` | `begin_map(length: int)`, `key(name: string)`, `end_map()` |
| `EnumWriter` | `write_variant(variants: int, index: int)` |
| `UnionWriter` | `begin_union(variants: int, index: int)`, `end_union()` |
| `ObjectWriter` | `required_key(name: string)` (for tagged/flattened union keys that must not be omitted when null). Tagged and key-matched unions and flattened fields are written through `MapWriter` too. |

| Reader trait | Methods |
| :----------- | :------ |
| `ScalarReader` | `read_int()`, `read_float()`, `read_bool()`, `read_string()` |
| `NullReader` | `read_null() -> bool`: `true` when the next value is null, which it consumes |
| `BytesReader` | `read_bytes() -> buffer` |
| `RawReader` | `read_raw() -> string`: captures the next value of any shape as raw text |
| `StructReader` | `begin_struct(fields: int)`, `next_field(fields: int) -> int`, `missing_field(fields: int, index: int)` |
| `ArrayReader` | `begin_array()`, `has_item() -> bool` |
| `MapReader` | `begin_map()`, `next_key() -> ?string` |
| `EnumReader` | `read_variant(variants: int) -> int` |
| `UnionReader` | `begin_union(variants: int) -> int`, `end_union()` |
| `ObjectReader` | `peek_tag(field: string)`, `peek_keys()`, `begin_tagged_struct(fields: int, skip_key: string)`, `begin_flat_struct(fields: int)`, `begin_flat_map()`, `check_flat_unknown()`, `begin_content_union(tag_field: string, content_field: string, has_payload: bool, should_check_unknown: bool)`, `end_content_union()` |
| `DocumentReader` | `end_document()`, for `decode_document` |

Every method is `pub` (the derived code calling it lives in `std/serialization`), takes `mut self: @` and returns `SerializationError!` its result. `byte` values go through `read_int` / `write_int` and are checked against `0..255` (`OutOfRange`).

`fields` and `variants` are plan ids. Read names with `field_count(fields: int) -> int`, `field_name(fields: int, index: int) -> string`, `variant_count(variants: int) -> int`, `variant_name(variants: int, index: int) -> string` and `variant_has_payload(variants: int, index: int) -> bool`, and match input with `find_field(fields: int, name: string) -> int`, `find_variant(variants: int, name: string) -> int`, and `match_variant_keys(variants: int, keys: []string) -> int`, which accept every outside name, aliases included, and return an index or `-1`. For a payload-less union variant, derived codecs call `begin_union` and `end_union` with no payload read or write in between. `find_field_in(fields: int, text: string, start: int, stop: int) -> int` and `find_variant_in` (same arguments) match a slice of the input without copying it. `next_field` returns the index of the next known field, or `-1` when the struct ends; unknown names are the format's choice to skip or reject. For flattened objects, `begin_flat_map` opens a map cursor (read with `next_key`) over the keys not yet consumed by declared fields, flattened structs/unions, or union tags, marking them consumed. A format reading rows can match column names once per result and then answer `next_field` by position.

```nim
import "std/serialization"
import "std/array"
import "std/str"
import "std/url"

struct QueryWriter
    parts: []string = []

    pub func write_int(mut self: @, value: int) -> serialization::SerializationError!void
        array::append(self.parts, "${value}")
    end

    pub func write_float(mut self: @, value: float) -> serialization::SerializationError!void
        array::append(self.parts, "${value}")
    end

    pub func write_bool(mut self: @, value: bool) -> serialization::SerializationError!void
        array::append(self.parts, if value then "1" else "0" end)
    end

    pub func write_string(mut self: @, value: string) -> serialization::SerializationError!void
        array::append(self.parts, url::encode(value))
    end

    pub func begin_struct(mut self: @, fields: int, count: int) -> serialization::SerializationError!void
    end

    pub func field(mut self: @, fields: int, index: int) -> serialization::SerializationError!void
        if index > 0 then
            array::append(self.parts, "&")
        end
        array::append(self.parts, "${serialization::field_name(fields, index)}=")
    end

    pub func end_struct(mut self: @) -> serialization::SerializationError!void
    end
end

struct Search
    term: string
    page: int = 1
end

func main() -> !void
    let mut writer = QueryWriter()
    try serialization::encode(Search(term = "dusky lang"), writer)
    assert(str::join(writer.parts) == "term=dusky%20lang&page=1")
end
```

## std/json

`json::encode[T, S: schema](value: T, options: EncodeOptions = @()) -> JsonError!string` writes compact JSON. `json::decode[T, S: schema](text: string, options: DecodeOptions = @()) -> JsonError!T` reads one complete JSON value; trailing whitespace is allowed. The target type can be explicit or come from the expected result type, and the schema is optional (see [Schemas](#schemas)):

```dusky
import "std/json"

struct User
    name: string
    age: int
    email: ?string = null
end

func main() -> !void
    let text = "{\"name\":\"Ada\",\"age\":42}"
    let user: User = try json::decode(text)
    let another = try json::decode[User](text)
    assert(user.name == another.name)
    assert(user.email == null)
    assert((try json::encode(user)) == "{\"name\":\"Ada\",\"age\":42,\"email\":null}")
end
```

Supported types, at the root and inside other values, are the ones `std/serialization` supports:

| Dusky type | JSON representation |
| :--- | :--- |
| `int`, `byte`, `float` | Number |
| `bool` | Boolean |
| `string` | String |
| `?T` | Null or the representation of `T` |
| `[]T` | Array |
| `map[string, T]` | Object |
| Struct | Object with the field names (or the schema's names) |
| Enum | Variant name as a string |
| Union | Object with one variant-named member and its payload, or the variant name as a string when payload-less (other shapes through the schema's `tag`, `content` or `match` options) |
| `json::Raw` | Any valid JSON value, kept verbatim |

Concrete generic and recursive types work. A union built as `Response(success = value)` uses `{"success": ...}`, and a payload-less variant like `Token(eof)` uses `"eof"`. Static fields and methods do not participate.

**Raw JSON (`json::Raw`).** `json::Raw` is re-exported from `std/serialization` (`serialization::Raw`) and holds an unparsed sub-value verbatim—useful for pass-through metadata, webhooks, plugin config, or two-phase decoding (and can be combined with a flattened `map[string, json::Raw]` field to capture unknown keys alongside known fields). Construct a validated JSON raw value with `json::raw(text: string, options: DecodeOptions = @()) -> JsonError!Raw` (or decode directly into `json::Raw`). Read the underlying text with `raw.text() -> string`, and decode it later with `json::decode[T](raw.text())`. On encode, `std/json` validates that `raw.text()` is a single complete JSON value (failing with `InvalidValue` otherwise) and writes it verbatim. A nullable `?json::Raw` decodes JSON `null` as Dusky `null`, whereas non-nullable `json::Raw` decodes it as `Raw("null")`. Custom formats built on `std/serialization` can support `Raw` by implementing `RawReader` (`read_raw`) and `RawWriter` (`write_raw`); formats that don't (such as `std/toml` or `std/sqlite`) reject `Raw` at compile time unless proxied with `via`.

**Polymorphic JSON.** By default a union is written with its variant name as the key. A schema can choose another shape (see [Schemas](#schemas)): a tag field inside the object with `tag = "type"` (`{"type": "circle", "radius": 2.5}`), a tag and a content field with `tag = "type", content = "data"` (`{"type": "circle", "data": {...}}`), or no tag at all with `match_by_keys = true`, where the variant is picked from the keys present (`{"radius": 2.5}`). The tag can appear anywhere in the object. A union whose variant depends on the kind of value (`"api"` or `["api", "web"]`) is not supported directly: proxy it through `json::Raw` with `via(to, from)` and inspect the raw text.

**Fields and numbers.** Missing fields and defaults follow `std/serialization`: an absent field uses its declared default or fails with `MissingField`, and defaults that call functions run only after the whole document passed. Explicit JSON null is accepted only for nullable fields, regardless of defaults.

Unknown fields are ignored by default, but their values must still be valid JSON. Duplicate keys fail everywhere, including ignored objects; escaped spellings of the same key, and two accepted names of the same field, count as duplicates. String input must be valid UTF-8, with valid escape sequences and paired surrogate escapes. Encoding also rejects invalid UTF-8.

`int` and `byte` accept integer-form tokens only: `42` works, while `42.0`, `42e0` and `"42"` fail with `TypeMismatch`. Integers preserve their full range; `byte` is checked against `0..255`. Floats accept integer, decimal and exponent forms and round to their representable precision; overflow fails, and sufficiently small values can underflow to signed zero. Encoding NaN or infinity fails with `NonFiniteNumber`.

Encoding includes null fields (unless the schema says `omit_null`, for the field or the whole schema) and fields equal to their defaults. Struct fields appear in declaration order, and map entries in insertion order. Shared objects are written independently wherever they occur; cycles fail with `CycleDetected`. Decoding does not restore sharing between separate JSON objects.

**Schemas and proxies.** `json::encode[User, Api](user)` and `json::decode[User, Api](text)` use a schema's names. A fast built-in engine handles every type, proxies included: it reads or writes the other type, and only the `to` and `from` functions themselves run as Dusky code. A `from` that fails makes decoding fail with `InvalidValue`, and a `json::Diagnostic` then points at that value (its path and position). A `to` that fails, or mutates the value being encoded, makes encoding fail with `InvalidValue`.

**Options.** `DecodeOptions` has `should_reject_unknown_fields: bool = false` and `max_depth: int = 128`. `EncodeOptions` has `max_depth: int = 128`. A depth limit must be between 1 and 512, otherwise the operation fails with `InvalidOptions`. Each array or object adds one level; nullable wrappers and scalar values do not. Ignored values use the same limit.

```dusky
let user = try json::decode[User](text,
    options = json::DecodeOptions(should_reject_unknown_fields = true))
let encoded = try json::encode(user, json::EncodeOptions(max_depth = 64))
```

**Diagnostics.** Decode errors carry a `json::Diagnostic` payload containing `path: string`, `byte_offset: ?int`, `line: ?int` and `column: ?int`. Read it with `e.diagnostic()` (returns `?Diagnostic`, `null` for encode/options variants without a location) or match the variant in `when`:

```dusky
let user: User = json::decode(text) catch e then
    if e.diagnostic(): diag then
        io::eprintln("invalid user at ${diag.path}, byte ${diag.byte_offset}")
    end
    return e
end
```

Paths use forms such as `users[2].age`; map keys and field names containing punctuation are quoted, as in `["a.b"][0]`. The root path is empty. Byte offsets start at zero; lines and byte columns start at one. Missing fields point to the closing object; lexical errors report where the invalid input was detected.

`JsonError` contains `InvalidJson: Diagnostic`, `TypeMismatch: Diagnostic`, `MissingField: Diagnostic`, `UnknownField: Diagnostic`, `DuplicateKey: Diagnostic`, `NumberOutOfRange: Diagnostic`, `UnknownVariant: Diagnostic`, `InvalidUnion: Diagnostic`, `DepthExceeded: Diagnostic`, `InvalidValue: Diagnostic`, plus bare variants `NonFiniteNumber`, `CycleDetected` and `InvalidOptions`. Pretty printing and streaming are not supported.

## std/toml

`toml::encode[T, S: schema](value: T, options: EncodeOptions = @()) -> TomlError!string` writes a TOML v1.0.0 document. `toml::decode[T, S: schema](text: string, options: DecodeOptions = @()) -> TomlError!T` reads one complete TOML v1.0.0 document. Built on `std/serialization`, the target type can be explicit or come from the expected result type, and the schema is optional (see [Schemas](#schemas)):

```dusky
import "std/toml"

struct Server
    host: string
    port: int = 8080
end

struct Config
    title: string
    nickname: ?string = null
    server: Server
end

func main() -> !void
    let text = "title = \"App\"\n\n[server]\nhost = \"127.0.0.1\"\n"
    let cfg: Config = try toml::decode(text)
    assert(cfg.server.port == 8080)
    assert(cfg.nickname == null)
    let encoded = try toml::encode(cfg)
    assert((try toml::decode[Config](encoded)).title == "App")
end
```

Supported types are the ones `std/serialization` supports, with the TOML requirement that the root value is a table (a struct, `map[string, T]`, or a payload-bearing union variant):

| Dusky type | TOML representation |
| :--- | :--- |
| `int`, `byte` | Integer (decimal, `0x`, `0o`, `0b`, `_` separators) |
| `float` | Float (decimal, exponent, `inf`, `-inf`, `nan`; integers also decode as floats) |
| `bool` | Boolean (`true`, `false`) |
| `string` | String (basic, multiline basic, literal, multiline literal); also decodes TOML date-time values as canonical ISO-8601 text |
| `?T` | Absent key when `null` on encode; decodes `T` when present |
| `[]T` | Array, or `[[array_of_tables]]` when non-empty and all elements are tables |
| `map[string, T]` | Table (`[section]` or inline `{ ... }`) |
| Struct | Table with the field names (or the schema's names) |
| Enum | Variant name as a string |
| Union | Single-key table `{ variant = payload }` (or section), or variant name as a string when payload-less (other shapes through the schema's `tag`, `content` or `match_by_keys` options) |

**Nulls and root values.** TOML has no null value. When encoding, `null` struct fields and map entries are omitted automatically, while `null` inside an array, as a union payload, as a flattened externally-tagged payload-less union variant (use `tag = "..."` instead), or at the root fails with `NullNotSupported`. Encoding a non-table value (a scalar, array, enum, or payload-less union variant) at the root fails with `InvalidRoot`. When decoding, absent nullable fields use their declared default (or fail with `MissingField` if they have none).

**Tables, keys and numbers.** Standard `[table]` headers, `[[array_of_tables]]` headers, dotted keys, inline tables, and out-of-order super-tables follow TOML v1.0.0 rules, rejecting duplicate keys, reopening dotted or explicit tables, and mutating inline tables or static arrays (`DuplicateKey`). Unknown fields are ignored by default (while still validated for TOML syntax); set `should_reject_unknown_fields = true` to fail with `UnknownField`. Integers accept signed 64-bit values (`NumberOutOfRange` on overflow; `byte` is checked against `0..255`). Encoding orders scalar and inline keys before `[subtable]` and `[[array_of_tables]]` sections, using inline tables inside nested arrays of tables.

**Dates and times.** Offset date-time, local date-time, local date, and local time literals are parsed and calendar-validated. Decoding them into a `string` (or a `time::Timestamp` via a schema `via(time::to_utc_iso_string, time::from_iso_string)` proxy) yields canonical ISO-8601 text (`T` separator and uppercase `Z`).

**Options and diagnostics.** `DecodeOptions` has `should_reject_unknown_fields: bool = false` and `max_depth: int = 128`. `EncodeOptions` has `max_depth: int = 128` and `max_section_depth: ?int = null`. Depth limits must be between 1 and 512 (`InvalidOptions`). `max_section_depth` decides how deep `[table]` and `[[array_of_tables]]` sections go: tables nested deeper are written inline (`{ ... }`), so `1` gives `[dependencies]` followed by `zlib = { git = "..." }` lines, and `0` writes everything under the root inline. `null` (the default) has no limit; a negative value is `InvalidOptions`. Decode errors carry a `toml::Diagnostic` payload (`path`, `byte_offset`, `line`, `column`), readable via `e.diagnostic()` (`?Diagnostic`) or `when`.

`TomlError` contains `InvalidToml: Diagnostic`, `TypeMismatch: Diagnostic`, `MissingField: Diagnostic`, `UnknownField: Diagnostic`, `DuplicateKey: Diagnostic`, `NumberOutOfRange: Diagnostic`, `UnknownVariant: Diagnostic`, `InvalidUnion: Diagnostic`, `DepthExceeded: Diagnostic`, `InvalidValue: Diagnostic`, plus bare variants `CycleDetected`, `InvalidOptions`, `InvalidRoot` and `NullNotSupported`.

## std/sqlite

Embedded SQL databases using a bundled SQLite. Import with `import "std/sqlite"`. Database work runs on a dedicated worker pool so a slow query or busy wait pauses only the calling task, while other tasks keep running.

### Opening and closing

| Function / method | Returns | Description |
| :---------------- | :------ | :---------- |
| `open(path: string, journal: Journal = Journal.Wal, foreign_keys: bool = true, busy_timeout: ?time::Duration = time::seconds(5), read_only: bool = false, create: bool = true)` | `SqliteError!Database` | Opens a database file or `":memory:"`. |
| `db.close()` | `void` | Closes the connection after pending operations finish. Safe to call more than once. |
| `version()` | `string` | The bundled SQLite version string. |

By default, `open` enables WAL journaling (`Journal.Wal`, ignored for `":memory:"` and read-only connections), turns foreign-key checks on, sets a 5-second busy timeout (`busy_timeout`), and creates missing files. Pass `journal = sqlite::Journal.Delete` for classic rollback journaling, `read_only = true` to prevent writes, or `create = false` to fail with `CantOpen` when the file does not exist.

Close connections with `defer db.close()` when finished. A `Database` dropped without closing is closed after a garbage collection and when the program ends.

### Executing statements and parameters

| Method (`Database` and `Tx`) | Returns | Description |
| :--------------------------- | :------ | :---------- |
| `execute(sql: string, timeout: ?time::Duration = null)` | `SqliteError!Changes` | Runs one or more statements separated by `;` (no parameters). |
| `execute_with[P, S: schema](sql: string, params: P, timeout: ?time::Duration = null)` | `SqliteError!Changes` | Runs one statement, binding `:name` parameters from a struct. |
| `execute_many[P, S: schema](sql: string, rows: []P, timeout: ?time::Duration = null)` | `SqliteError!Changes` | Runs one statement once for each struct in `rows`, in a single worker job. |

`Changes` has `rows: int` (total rows changed) and `last_id: int` (the last inserted rowid). `execute_with` and `execute_many` take exactly one statement and cache prepared statements per connection. Wrap `execute_many` in `db.transaction` when inserting many rows so all rows commit atomically.

**Always pass values through `_with` parameters rather than string interpolation.** Interpolating user input into SQL strings (`"where name = '$name'"`) allows SQL injection; use `:name` placeholders and pass a named or anonymous struct instead:

```nim
try db.execute("create table users (id integer primary key, name text not null, age integer)")
let added = try db.execute_with(
    "insert into users (name, age) values (:name, :age)",
    @(name = "Ana", age = 30),
)
```

Parameters are encoded through `std/serialization`, so schema renames (`S: schema`) and proxies (`via`) apply. Every `:name` in the SQL must have a field in `params` (`MissingParameter` otherwise), and every field in `params` must appear in the SQL (`UnknownParameter` otherwise). Unnamed `?` placeholders fail with `MissingParameter`.

### Queries

| Method (`Database` and `Tx`) | Returns | Description |
| :--------------------------- | :------ | :---------- |
| `query[T, S: schema](sql: string, timeout: ?time::Duration = null, max_bytes: int = 67108864)` | `SqliteError![]T` | Returns every row decoded into `T`. |
| `query_with[T, S: schema, P](sql: string, params: P, timeout: ?time::Duration = null, max_bytes: int = 67108864)` | `SqliteError![]T` | Same, with `:name` parameters from `params`. |
| `query_one[T, S: schema](sql: string, timeout: ?time::Duration = null, max_bytes: int = 67108864)` | `SqliteError!?T` | Returns the first row, or `null` when no rows match. |
| `query_one_with[T, S: schema, P](sql: string, params: P, timeout: ?time::Duration = null, max_bytes: int = 67108864)` | `SqliteError!?T` | Same, with `:name` parameters from `params`. |

For `_with` queries, name the row type (and optional schema) in brackets and let the compiler infer the parameter struct's type:

```nim
struct User
    id: int
    name: string
    email: ?string
end

let users = try db.query_with[User](
    "select id, name, email from users where age >= :min order by id",
    @(min = 18),
)
let count = try db.query_one[int]("select count(*) from users")
```

Rows decode through `std/serialization`: column names match struct field names (or a schema's renamed names), extra columns are ignored, missing required columns fail with `MissingColumn`, and duplicate column names for the same field fail with `TypeMismatch`. Scalar root types such as `query_one[int]` read the first column. `query_one` returns the first row when a query yields several; add `LIMIT 1` in SQL when only one row is needed.

`max_bytes` caps the raw result size collected before decoding (64 MiB by default; `-1` disables the limit) and fails with `TooLarge` when exceeded.

### Type mapping

| Dusky type | Bound as | Read back from |
| :-------- | :------- | :------------- |
| `int` | `INTEGER` | `INTEGER` |
| `float` | `REAL` | `REAL` or `INTEGER` |
| `bool` | `INTEGER` (`0` or `1`) | `INTEGER` (`0` or `1`) |
| `string` | `TEXT` | Valid UTF-8 `TEXT` |
| `buffer` | `BLOB` | `BLOB` |
| `?T` | `NULL` or `T` | `NULL` or `T` |
| Enum | `TEXT` (variant name) | `TEXT` (variant name or schema alias) |
| Proxied type (`via`) | The proxy's target type | The proxy's target type |

A column whose storage class does not match the field fails with `TypeMismatch`. Arrays, maps, unions and nested structs cannot be bound as parameters or decoded as columns.

### Transactions

```nim
let total = try db.transaction(func(tx)
    try tx.execute_with("update accounts set balance = balance - :n where holder = :h", @(n = 30, h = "Ana"))
    try tx.execute_with("update accounts set balance = balance + :n where holder = :h", @(n = 30, h = "Bo"))
    return (try tx.query_one[int]("select sum(balance) from accounts")) orelse 0
end)
```

`db.transaction[T](body: func(Tx) -> SqliteError!T) -> SqliteError!T` starts a `BEGIN IMMEDIATE` transaction, runs `body` with a `sqlite::Tx` handle (which has the same six execute and query methods as `Database`), commits when `body` returns, and rolls back if `body` or `COMMIT` fails.

While a transaction is open, operations from other tasks on the same `Database` wait in order until it ends. Inside `body`, always use `tx`: calling `db` methods, `db.close()` or a nested `db.transaction` from the task that owns the transaction is a runtime error, and using a `Tx` after its transaction has ended (or from another task) is also a runtime error.

### Timeouts and diagnostics

Every execute and query method accepts `timeout: ?time::Duration = null` (`null` means no timeout, zero or negative expires at once, positive sub-millisecond durations round up to 1 ms). When a timeout expires, a running statement is interrupted and fails with `TimedOut`, and an operation waiting in the connection's queue is removed and fails with `TimedOut` immediately. The connection remains usable afterward. `busy_timeout` on `open` controls how long SQLite waits for another connection's lock before failing with `Busy` (`null` or zero disables busy waiting).

Every `SqliteError` variant carries a `sqlite::Diagnostic` payload containing SQLite's error text (`message: string`) and statement byte offset (`offset: ?int`, `null` when SQLite does not report one), readable via `e.diagnostic()` or `when`:

```nim
db.execute("select * frm users") catch e then
    let diag = e.diagnostic()
    io::eprintln("${diag.message} (offset ${diag.offset})")
end
```

### Errors

| `SqliteError` | When |
| :------------ | :--- |
| `CantOpen` | The database file could not be opened or created. |
| `ReadOnly` | A write was attempted on a read-only connection or file. |
| `Busy` | Another connection held a lock past `busy_timeout`. |
| `Constraint` | A `UNIQUE`, `NOT NULL`, `CHECK` or `FOREIGN KEY` constraint failed. |
| `InvalidSql` | Syntax error, unknown table or column, empty SQL, or multiple statements in a single-statement call. |
| `MissingParameter` | A `:name` parameter was missing from `params`, or an unnamed `?` placeholder was used. |
| `UnknownParameter` | `params` contained a field not present in the SQL statement. |
| `TypeMismatch` | A column's value did not match the target Dusky type, or `params` had an unsupported shape. |
| `MissingColumn` | A required struct field had no matching column in the query result. |
| `TooLarge` | A query result exceeded `max_bytes`, or a string or blob is longer than SQLite allows (1,000,000,000 bytes by default). |
| `TimedOut` | The call exceeded `timeout`. |
| `Full` | The disk or database is full. |
| `Corrupt` | The database file is corrupt or not a SQLite database. |
| `Closed` | The connection was already closed. |
| `Other` | Any other SQLite error (check `Diagnostic.message`). |

## std/ws

`import "std/ws"` provides a WebSocket client (`ws://` and `wss://`) and server upgrades on top of `std/http`, implementing RFC 6455 framing and RFC 7692 `permessage-deflate` compression.

### Functions

| Function | Returns | Description |
| :------- | :------ | :---------- |
| `connect(target: string, headers: ?map[string, string] = null, protocols: ?[]string = null, timeout: ?time::Duration = time::seconds(30), ca: ?string = null, verify: bool = true, max_message_size: int = 1048576, compression: Compression = Compression.NoContextTakeover, read_timeout: ?time::Duration = null, write_timeout: ?time::Duration = time::seconds(30))` | `WsError!Conn` | Opens a `ws://` or `wss://` connection, performs the HTTP/1.1 upgrade handshake, validates `Sec-WebSocket-Accept`, subprotocol and extension responses, and returns a `ws::Conn`. |
| `upgrade(request: http::Request, on_open: func(Conn) -> void, protocols: ?[]string = null, origins: ?[]string = null, headers: ?map[string, string] = null, max_message_size: int = 1048576, compression: Compression = Compression.NoContextTakeover, read_timeout: ?time::Duration = null, write_timeout: ?time::Duration = null)` | `http::Response` | Validates an HTTP/1.1 upgrade request (returning `405`, `400`, `426` or `403` when invalid or rejected by origin checks), negotiates subprotocols and `permessage-deflate`, writes `101 Switching Protocols`, and runs `on_open(conn)` inside the connection task. |

### Client

```nim
import "std/buffer"
import "std/io"
import "std/ws"

let conn = try ws::connect("wss://example.com/ws", protocols = ["chat"])
try conn.send_text("hello")
let msg = try conn.recv()
when msg do
    text: t then io::println(t) end
    binary: b then io::println("binary: ${buffer::len(b)} bytes") end
end
try conn.close(1000, "bye")
```

### Server upgrade

Inside an `http::Server` handler, return `ws::upgrade(...)` to accept a WebSocket connection:

```nim
import "std/http"
import "std/ws"

server.serve(func(req: http::Request) -> http::Response
    if req.path == "/ws" then
        return ws::upgrade(
            req,
            func(conn: ws::Conn) -> void
                for true do
                    let msg = conn.recv() catch break
                    when msg do
                        text: t then conn.send_text(t) catch break end
                        binary: b then conn.send_bytes(b) catch break end
                    end
                end
            end,
            origins = ["https://app.example"]
        )
    end
    return http::status(404)
end)
```

When `origins` is `null` (the default), requests with an `Origin` header must match the request's `Host` (same-origin), while non-browser requests without `Origin` are allowed. Pass an explicit allowlist (such as `origins = ["https://app.example"]`) to allow specific cross-origin browser clients, or `origins = ["*"]` to opt in to unrestricted origins. The default check compares host and port but can't tell `http` from `https` pages when both use their default port, so a site served over HTTPS (directly or behind a proxy) that trusts cookies should pass its `https://` origin explicitly. Upgraded connections keep the HTTP server's `write_timeout` (30 s by default) unless `write_timeout` is passed; set `read_timeout` (or pass `timeout` to `recv` with periodic `ping` heartbeats) and `http::listen(..., max_connections = ...)` to bound idle connections.

`http::upgrade(headers, on_upgrade)` in `std/http` is the underlying `101 Switching Protocols` response builder that hands the detached `net::TcpConn` (with any pipelined bytes preserved) to `on_upgrade`.

### Types

| Type | Kind | Description |
| :---- | :--- | :---------- |
| `Message` | `union` | Incoming WebSocket message with variants `text: string` and `binary: buffer`. |
| `Compression` | `enum` | `permessage-deflate` mode: `Disabled`, `NoContextTakeover` (default, resets deflate context per message), or `ContextTakeover`. Use `Compression.Disabled` over `wss://` if a single message of 512 bytes or more can combine secrets with untrusted input. |
| `Conn` | `struct` | An open client or server WebSocket connection. |

### `Conn` methods

| Method | Returns | Description |
| :----- | :------ | :---------- |
| `recv(timeout: ?time::Duration = null)` | `WsError!Message` | Reads the next complete message, reassembling fragments, inflating compressed messages, validating UTF-8 on text frames, and automatically replying `Pong` to incoming `Ping` frames. Fails with `Closed` when the peer sends a `Close` frame (echoing a `Close` reply automatically), or `ConnectionReset` on an abrupt disconnect. |
| `send_text(text: string)` | `WsError!void` | Sends a text message (compressing messages of 512 bytes or more when `permessage-deflate` was negotiated). Safe to call concurrently from multiple tasks while one task reads. |
| `send_bytes(data: buffer)` | `WsError!void` | Sends a binary message (compressing messages of 512 bytes or more when `permessage-deflate` was negotiated). Safe to call concurrently from multiple tasks while one task reads. |
| `ping(data: ?buffer = null)` | `WsError!void` | Sends a `Ping` control frame (payload up to 125 bytes). |
| `pong(data: ?buffer = null)` | `WsError!void` | Sends a `Pong` control frame (payload up to 125 bytes). |
| `close(code: int = 1000, reason: string = "")` | `WsError!void` | Sends a `Close` frame (validating the status code and 123-byte reason limit) and closes the connection. |
| `close_now()` | `void` | Closes the underlying TCP connection immediately without sending a `Close` frame. |
| `protocol()` | `string` | The negotiated `Sec-WebSocket-Protocol`, or `""` when none was negotiated. |
| `headers()` | `http::Headers` | The HTTP `101` response headers from the handshake. |
| `remote_address()` | `net::Address` | The peer's network address. |
| `is_compressed()` | `bool` | Whether `permessage-deflate` compression was negotiated for this connection. |
| `close_code()` | `?int` | The peer's `Close` status code, or `null` if none was received. |
| `close_reason()` | `string` | The peer's `Close` reason text, or `""` if none was received. |
| `set_read_timeout(timeout: ?time::Duration)` | `void` | Sets the default read timeout for subsequent `recv` calls (`null` disables it). |
| `set_write_timeout(timeout: ?time::Duration)` | `void` | Sets the write timeout for outgoing frames (`null` disables it). |
| `set_max_message_size(max: int)` | `void` | Updates the maximum accepted message size in bytes (a negative value removes the limit). |

### Errors

| `WsError` | When |
| :-------- | :--- |
| `InvalidUrl` | The target URL could not be parsed or has no host. |
| `UnsupportedScheme` | The URL scheme was not `ws` or `wss`. |
| `InvalidHandshake` | The handshake request or `101` response failed WebSocket validation (missing/invalid headers, bad `Sec-WebSocket-Accept`, unexpected subprotocol or extension). |
| `UpgradeRejected` | The server responded with a non-`101` HTTP status (such as `400`, `403`, `404`, `426`). |
| `HostNotFound` | DNS lookup for the target host failed. |
| `ConnectionRefused` | The remote host refused the TCP connection. |
| `NetworkUnreachable` | The network or host could not be reached. |
| `TimedOut` | The handshake, `recv`, or a write exceeded its timeout. |
| `HandshakeFailed` | The TLS handshake failed. |
| `UntrustedCertificate` | The server's TLS certificate is not trusted by the configured CA store. |
| `ExpiredCertificate` | The server's TLS certificate has expired or is not yet valid. |
| `WrongHostCertificate` | The server's TLS certificate does not match the target host name. |
| `InvalidCertificate` | The server's TLS certificate or provided CA bundle is malformed. |
| `ConnectionReset` | The peer closed or reset the underlying connection abruptly without a `Close` frame. |
| `ProtocolError` | A WebSocket framing, masking, control-frame, close-code, or `permessage-deflate` protocol violation occurred. |
| `InvalidUtf8` | A text message or `Close` reason contained invalid UTF-8 bytes. |
| `MessageTooLarge` | A received message (compressed or inflated) exceeded `max_message_size`. |
| `Closed` | The connection was closed cleanly via a `Close` frame or is already closed. |
| `Busy` | Another task is already reading from the same connection. |
| `Other` | Any other network, I/O, or internal error. |

## Shared error sets

Functions that can fail return an error union, handled with `try` or `catch` like any failing call. Error sets from the standard library are written with their module (`str::StringError.OutOfRange`) unless they're imported by name. Each module's section lists its own error set; these are the small ones shared by the collection modules:

| Error | When |
| :---- | :--- |
| `ArrayError.Empty` | `pop` on an empty array. |
| `ArrayError.OutOfRange` | `insert`, `remove` or `slice` outside the array. |
| `StringError.OutOfRange` | `str::slice` with a negative bound, `start > stop`, `stop > str::len(text)`, or a bound inside a multi-byte character. |
| `StringError.NegativeCount` | `str::repeat` with a negative `count`. |
| `StringError.InvalidUtf8` | `str::from_bytes` with bytes that aren't valid UTF-8, or `str::from_codepoint` with a value outside `0`..`0x10FFFF` or in the surrogate range `0xD800`..`0xDFFF`. |
| `BufferError.NegativeSize` | `buffer::new` with a negative size. |
| `BufferError.OutOfRange` | `buffer::put`, `buffer::put_bytes` or `buffer::slice` with bounds outside the buffer (or `start > stop`). |

## Known limitations

These are known gaps in v0.19. Most are planned in the [roadmap](https://github.com/orgs/duskylang/projects/4).

- **Strings**: Positions are byte offsets; only `str::char_count` and `str::char_at` count characters (`char_at` scans from the start), and case changes cover ASCII and Latin-1 letters only. There's no case-insensitive comparison: compare `str::lower(a) == str::lower(b)`.
- **Slices keep their original alive**: a slice from `str::slice` or `buffer::slice` holds on to the whole original string or buffer. Use `copy(str::slice(...))` / `copy(buffer::slice(...))` to keep a small part of a large value without the rest. `str::split` and `str::trim` copy their results.
- **Building strings in a loop**: `s = str::concat(s, x)` copies the whole string every time. To build a long string, collect the pieces in an array and call `str::join` once.
- **Network**: TCP and TLS only: no UDP, no half-closing a connection and no socket options other than `reuse_port` on listeners. Only one task at a time can wait in `accept` on a listener. TLS has no client certificates, no choosing a server certificate by host name, and no revocation checks.
- **HTTP**: HTTP/1.1 only (no HTTP/2). The client uses only `http://` and `https://` proxies (no SOCKS, and `HTTP_PROXY` and similar variables aren't read on their own), doesn't store cookies between requests, has no client certificates, and decompresses only gzip and deflate (not `br` or `zstd`). The server has no router (handlers match `req.path` themselves) and compresses only with gzip.
- **Serialization**: map keys must be strings, and unions can't pick their variant from the kind of value (a string or an array) rather than from a tag or keys. Values written through `std/serialization` are read field by field into the type, never into a general tree of values.
- **SQLite**: queries load their rows (up to `max_bytes`) rather than streaming a cursor.
