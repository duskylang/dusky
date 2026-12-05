# Build

## Dependencies

- [Zig 0.16.0](https://ziglang.org/download/)

## Building

- Clone the project: `git clone https://github.com/duskylang/dusky.git <dir>`
- Navigate to the cloned directory: `cd <dir>`
- If you want the latest stable version, check out the `release` branch
- Run the build command: `zig build -Doptimize=ReleaseFast`
- A binary file should be generated at `./zig-out/bin`
- Execute a Dusky file using the generated binary: `./zig-out/bin/dusky <your-file.dsk>`

Named timezone rules are fetched from [`duskylang/dusky-timezone-data`](https://github.com/duskylang/dusky-timezone-data) through `build.zig.zon`. Normal builds embed the pre-built data directly without regenerating it.

## Running

After cloning the project you can also run a file directly:

- Run the command: `zig build run -- <file.dsk>`

### Watch mode

`dusky --watch <file.dsk> [args...]` runs the program, then runs it again each time a `.dsk` file under the entry file's folder is added, removed or saved. Arguments after the file go to the program on every run, and flags go before the file.

- Folders whose names start with `.` (`.git`, `.zig-cache`) and `zig-out` are not watched.
- A program that is still running when a file changes, such as a server, is stopped first: `SIGTERM`, then `SIGKILL` if it hasn't exited after a second.
- A compile error or a failed run doesn't stop the watcher: it reports the exit code and waits for the next change.
- Messages from the watcher go to stderr and start with `[watch]`. Stop it with Ctrl-C; the program stops with it, and the watcher exits with `130` (or `143` for `SIGTERM`).
- Watch mode is built for Linux and other POSIX systems. Windows is not supported yet: `dusky --watch` there prints `error: watch mode is not supported on this platform yet` and exits with `1`.

From a checkout: `zig build run -- --watch <file.dsk>`.

## Tests

The suite compiles and runs assertion cases, checks expected diagnostics, and exercises native helpers and task/I/O integration. It also builds the `dusky` binary and a small helper program, and runs `dusky` as a separate process for what only the command line shows: arguments and exit codes, signals, child processes, watch mode, and the local time zone under different `TZ` settings. Run it in both modes:

```sh
zig build test --summary all
zig build test -Doptimize=ReleaseFast --summary all
```

Cross-builds check compilation and linking; runtime behavior, particularly system-local discovery, must also be tested on the target operating system.

## Vendor security audit

The `Vendor security updates` workflow audits dependency pins daily at 00:19 and 12:19 in `America/Sao_Paulo`. Manual runs default to `dry_run`, which logs planned issue and comment changes without applying them. To preview locally, run `zig build run -- tools/vendor_security/main.dsk --dry-run` with `GITHUB_REPOSITORY` set to the target repository and `GITHUB_TOKEN` available for GitHub API requests.

Each affected library gets one open tracking issue, including CVEs whose fixed release is unknown. Later CVEs and newly verified fixes are added as comments; unchanged findings do not produce another notification. The audit recognizes its own issues and comments, preserves maintainer notes, and reuses existing issues from the previous per-CVE format. It closes an issue only when all its tracked CVEs have verified fixes contained in the current pin and none are still reported as affected. A CVE disappearing from advisory results without a verified fix keeps its issue open for investigation.

Fix verification combines NVD's `versionEndExcluding` bounds and OSV's fix commits with newer upstream version tags. A candidate must match an NVD version hint or contain an OSV fix commit according to GitHub's compare API, and a fresh advisory lookup for that version must no longer report the CVE. The audit does not test exploits or infer a fix from release age. Findings include links to NVD, OSV and upstream tags, the version and commit hints, the number of newer tags checked, and the reason no fixed release was verified. Missing hints, unmatched tags and candidates still reported as affected are reported separately.

