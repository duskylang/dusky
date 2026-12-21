MIT License

Copyright (c) 2023 Guilherme Nascimento

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## Linked libraries

Dusky statically links these libraries. Each one comes from a fork in the
duskylang GitHub organization that holds the upstream release unchanged plus
a build.zig.

| Library | Version | License |
| :------ | :------ | :------ |
| [libuv](https://github.com/duskylang/libuv/tree/v1.53.0-dusk) | 1.53.0 | [MIT](https://github.com/duskylang/libuv/blob/v1.53.0-dusk/LICENSE) (parts: MIT, BSD 2-Clause, ISC; see [LICENSE-extra](https://github.com/duskylang/libuv/blob/v1.53.0-dusk/LICENSE-extra)) |
| [Mbed TLS](https://github.com/duskylang/mbedtls/tree/v4.1.2-dusk) (with TF-PSA-Crypto) | 4.1.2 | [Apache 2.0](https://github.com/duskylang/mbedtls/blob/v4.1.2-dusk/LICENSE) (dual-licensed Apache 2.0 or GPL 2.0 or later; used under Apache 2.0) |
| [llhttp](https://github.com/duskylang/llhttp/tree/v9.4.3-dusk) | 9.4.3 | [MIT](https://github.com/duskylang/llhttp/blob/v9.4.3-dusk/LICENSE) |
| [zlib-ng](https://github.com/duskylang/zlib-ng/tree/v2.3.3-dusk) | 2.3.3 | [zlib](https://github.com/duskylang/zlib-ng/blob/v2.3.3-dusk/LICENSE.md) |
| [SQLite](https://github.com/duskylang/sqlite/tree/v3.54.1-dusk) | 3.54.1 | [Public Domain](https://github.com/duskylang/sqlite/blob/v3.54.1-dusk/LICENSE.md) |
| [dusky-timezone-data](https://github.com/duskylang/dusky-timezone-data/tree/v2026f) (IANA tzdb + Unicode CLDR) | 2026f | [Public Domain](https://github.com/duskylang/dusky-timezone-data/blob/v2026f/LICENSE.tzdb) (IANA tzdb), [Unicode-3.0](https://github.com/duskylang/dusky-timezone-data/blob/v2026f/LICENSE.unicode) (CLDR) |
| [zig-toml](https://github.com/sam701/zig-toml/tree/zig-0.16) | 0.3.0 | [MIT](https://github.com/sam701/zig-toml/blob/zig-0.16/LICENSE) |
| [zig-cli](https://github.com/sam701/zig-cli/tree/zig-0.16) | 0.11.0 | [MIT](https://github.com/sam701/zig-cli/blob/zig-0.16/LICENSE) |
