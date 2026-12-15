# Packages

Dusky uses decentralized packages without a central registry. A project declares its metadata, public entrypoints, and dependencies in `dusky.toml`, pins exact commits and content hashes in `dusky.lock`, and stores downloaded packages in a local content-addressed cache.

## Quick start

Create an application:

```sh
mkdir my-app && cd my-app
dusky init
dusky run
```

Create a library:

```sh
mkdir my-lib && cd my-lib
dusky init --lib
```

Pass `--name <name>` to override the default package name (inferred from the directory name). Both templates set `root = "src"` in `dusky.toml`.

## Manifest (`dusky.toml`)

```toml
[package]
name = "my-app"
version = "0.1.0"
dusky = "0.18.0"
entry = "src/main.dsk"
root = "src"

[exports]
"." = "src/lib.dsk"
"helpers" = "src/helpers.dsk"

[dependencies]
router = { git = "https://example.com/org/router", version = "1.2.0" }
pinned = { git = "https://example.com/org/pinned", rev = "0123456789abcdef0123456789abcdef01234567" }
archive = { url = "https://example.com/archive-1.0.0.tar.gz", hash = "h1:..." }
local_util = { path = "../local_util" }
```

### `[package]`

- `name` (required): ASCII letters, digits, `_`, and `-`, starting with a letter or digit. `"std"` is reserved.
- `version` (default `"0.1.0"`): semantic version of the package.
- `dusky` (optional): minimum Dusky version required by the package.
- `entry` (optional): default entrypoint file used by `dusky run` when no file is passed.
- `root` (optional): subdirectory that `"@/"` imports resolve from (for example, `root = "src"` maps `"@/ui/button"` to `src/ui/button.dsk`). Both `entry` and `[exports]` always resolve relative to the directory containing `dusky.toml`.

### `[exports]`

Libraries must explicitly list the modules they expose:

- `"."` is the root entrypoint for `import "<alias>"`.
- Any other key (such as `"helpers"` or `"http/router"`) is a submodule entrypoint for `import "<alias>/<key>"`.

Importing a package without `[exports]` fails with `LibraryHasNoExports`, and importing an unlisted submodule fails with `LibraryExportNotFound`.

### `[dependencies]`

Each key under `[dependencies]` is the local import alias (same naming rules as `package.name`). Three source kinds are supported:

- **Git** (`git` + `version` or `rev`): accepts `https://`, `ssh://`, `git@host:org/repo`, host shorthands like `example.com/org/repo`, and `file://` for local repositories. `version` resolves a semver tag (`vX.Y.Z` or `X.Y.Z`); `rev` pins a specific commit SHA.
- **Archive URL** (`url` + optional `hash`): downloads a `.tar.gz`, `.tgz`, or `.tar` archive. Must use `https://` (`http://` is allowed only for `localhost` / `127.0.0.1` / `::1` in local projects). `hash` is an `h1:<sha256>` directory hash and is required when a remote package declares a `url` dependency.
- **Local path** (`path`): relative or absolute path to another package directory on disk. Local `path` dependencies are only allowed in local projects, not inside remote dependencies.

## Imports

- `"std/..."` imports a standard library module.
- `"@/..."` imports a module from the current package's `root` (or the `dusky.toml` directory when `root` is omitted).
- `"<alias>"` or `"<alias>/<subpath>"` imports a dependency declared in the current package's `[dependencies]`.

Each package has its own `"@/"` root and its own dependency alias scope. A dependency cannot import files outside its own package directory (`ModuleOutsidePackage`) or reference aliases declared only by the root project (`UnknownLibrary`).

## Version resolution & `dusky.lock`

When multiple packages depend on the same git repository within the same compatibility track, Dusky selects the highest requested version in that track (minimal version selection):

- `1.x.y` and higher: same major version (`1.2.0` and `1.4.0` unify to `1.4.0`).
- `0.x.y` (`x > 0`): same `0.x` minor version (`0.2.1` and `0.2.3` unify to `0.2.3`).
- `0.0.x`: exact patch version.

Dependencies on different compatibility tracks (for example `1.x` and `2.x`) coexist independently in the same program.

`dusky.lock` records the resolved dependency graph, versions, git commits, and `h1:<sha256>` directory hashes. Commit `dusky.lock` for applications so builds are reproducible.

`dusky run` ensures every package pinned in `dusky.lock` is present in the cache (using the same rules as `dusky fetch --frozen`), unless `--offline` is passed. If `dusky.lock` is missing or out of date with `dusky.toml`, `dusky run` asks you to run `dusky fetch`.

## Commands

| Command | Description |
| --- | --- |
| `dusky init [--lib] [--name <name>]` | Create a new app or library with `dusky.toml` and starter files. |
| `dusky add <source> [--as <name>] [--rev <sha>] [--hash <h1:...>]` | Resolve and add a local path, archive URL, or git dependency (optionally with `@<version>`) to `dusky.toml` and `dusky.lock`. |
| `dusky remove <name>` | Remove a dependency from `dusky.toml` and update `dusky.lock`. |
| `dusky fetch [--frozen] [--offline]` | Resolve and cache dependencies, updating `dusky.lock`. `--frozen` fails if `dusky.lock` is missing or would change; `--offline` never touches the network. |
| `dusky update [name] [--dry-run]` | Update versioned git dependencies (or one named dependency) to the latest compatible version. `--dry-run` prints available updates without changing files. |
| `dusky cache dir` | Print the resolved package cache directory. |
| `dusky cache clean` | Delete cached packages while leaving other files in the cache directory untouched. |
| `dusky cache verify` | Rehash every cached package pinned in `dusky.lock` and fail if any was modified. |
| `dusky run [--watch] [--offline] [file.dsk] [-- args...]` | Run the project's `entry` (or a specific file), fetching missing locked packages unless `--offline` is set. |

## Cache & security

Downloaded packages are stored by content hash under `<cache>/pkg/<sha256-hex>`. The cache directory is resolved in this order:

1. `DUSKY_CACHE_DIR` (if set and non-empty).
2. The platform cache directory:
   - Linux: `$XDG_CACHE_HOME/dusky` or `~/.cache/dusky`
   - macOS: `~/Library/Caches/dusky`
   - Windows: `%LOCALAPPDATA%\dusky` or `%USERPROFILE%\.cache\dusky`

If none of these can be determined, commands that need the cache ask you to set `DUSKY_CACHE_DIR`. Local `path` dependencies work without a cache directory.

Safety checks applied when fetching remote packages:

- Remote packages cannot declare local `path` dependencies, `file://` git URLs, unhashed `url` dependencies, or `http://` archive URLs.
- Symlinks are removed before hashing and caching; cached files are marked read-only on Unix.
- Downloading a cold cache entry for a version-pinned `dusky.lock` entry verifies that the remote tag still points to the locked commit before fetching.
- Git runs with hooks disabled, terminal prompts disabled, a time limit, and enclosing repository environment variables (`GIT_DIR`, `GIT_WORK_TREE`, ...) cleared.
- Archive downloads time out after 60 seconds, cap redirects at 10, and refuse `https` to `http` downgrades.
