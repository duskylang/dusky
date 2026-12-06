# Roadmap

> This is a moving target and can change anytime and i do change my mind a lot about it D>

## Version 0.19 - Kageyama
- Zero-copy views over byte ranges in strings and buffers (`str::view` and `buffer::view`)
- Module re-exports (so modules and libraries can centralize their public API across multiple files)
- Package Manager
- Watch mode
- HTTP/2
- Websockets
- Regex

## Version 0.20 - Shouyou
- Native SQL Support:
  - Plan: Postgres, Mysql, Mariadb
- `buffer` support in `std/serialization` (unlocks BLOB columns and `buffer` parameters in `std/sqlite`)
- `std/time` calendar fields (year/month/day/hour/minute/second/weekday, date-only ISO parsing, building timestamps from fields)
- std::dusky (compiler front-end expose read-only apis)
- Code Formatter
- Worker Threads
- Test suite platform
- Auto gen docs

## Version 0.21 - Gon Freecs
- Building a single binary
- Bytecode file generation + caching (Each compilation step)
- `task::all` and `task::race`
- Source line numbers in runtime errors (instruction-to-line map in bytecode)

## Version 0.22 - Killua
- Improve VM Performance
- Improve memory usage
  - Special look at compiler phase


## Backlog

- Language Server
- Fuzz testing
- Channels between tasks, cancelling a task, timeouts
- Bitwise operators (`&`, `|`, `^`, `~`, `<<`, `>>`)

