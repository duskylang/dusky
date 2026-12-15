# Build

## Dependencies

- [Zig 0.16.0](https://ziglang.org/download/)

## Building

- Clone the project: `git clone https://github.com/duskylang/dusky.git <dir>`
- Navigate to the cloned directory: `cd <dir>`
- If you want the latest stable version, check out the `release` branch
- Run the build command: `zig build -Doptimize=ReleaseFast`
- A binary file should be generated at `./zig-out/bin`
- Execute a Dusky file using the generated binary: `./zig-out/bin/dusky run <your-file.dsk>`

Named timezone rules are fetched from [`duskylang/dusky-timezone-data`](https://github.com/duskylang/dusky-timezone-data) through `build.zig.zon`. Normal builds embed the pre-built data directly without regenerating it.

## Running

After cloning the project you can also run a file directly:

- Run the command: `zig build run -- run <file.dsk>`

### Watch mode

`dusky run --watch [file.dsk] [-- args...]` (or `-w`) runs the program, then runs it again each time a `.dsk` file under the project root (or the entry file's folder) is added, removed or saved. When `file.dsk` is omitted, it uses `entry` from `dusky.toml`. Arguments after `--` go to the program on every run.

- Folders whose names start with `.` (`.git`, `.zig-cache`) and `zig-out` are not watched, and neither are files outside the project root (or the entry file's folder when there is no `dusky.toml`).
- Changes are picked up through the system's file change notifications. When those can't be used (for example, when the system's limit on watched folders is reached), the watcher says so and checks the folder every 200 ms instead.
- A program that is still running when a file changes, such as a server, is stopped first: `SIGTERM`, then `SIGKILL` if it hasn't exited after a second. On Windows the program is stopped right away, without the grace period.
- A compile error or a failed run doesn't stop the watcher: it reports the exit code and waits for the next change.
- Messages from the watcher go to stderr and start with `[watch]`. Stop it with Ctrl-C; the program stops with it, and the watcher exits with `128` plus the signal number (`130` for Ctrl-C, `143` for `SIGTERM`, `129` for `SIGHUP`). A watcher started with `SIGINT` or `SIGHUP` ignored (`nohup`) keeps ignoring them.

From a checkout: `zig build run -- run --watch <file.dsk>`.

## Tests

The suite compiles and runs assertion cases, checks expected diagnostics, and exercises native helpers and task/I/O integration. It also builds the `dusky` binary and a small helper program, and runs `dusky` as a separate process for what only the command line shows: arguments and exit codes, signals, child processes, watch mode, and the local time zone under different `TZ` settings. Run it in both modes:

```sh
zig build test --summary all
zig build test -Doptimize=ReleaseFast --summary all
```

Cross-builds check compilation and linking; runtime behavior, particularly system-local discovery, must also be tested on the target operating system.
