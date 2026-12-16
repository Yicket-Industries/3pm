# 3PM

## Coming out sometime (like hl3)

~~Third~~ Second Package Manager`'s Episode 2` | The Missing Package Manager for Linux From Scratch

3PM is a native **C11** package-manager project for Linux From Scratch. It is designed around verifiable package provenance, explicit source pinning, multi-repository indexing, and transaction safety.

## Build on Linux or macOS

A C11 compiler and `make` are sufficient. 3PM itself has **no third-party runtime dependencies**.

```sh
make
./3pm list
./3pm search tmux
./3pm source tmux
./3pm install tmux
make test
```

Install the executable if desired:

```sh
sudo make install PREFIX=/usr/local
```

Use `make install PREFIX=/usr` on an LFS system when appropriate. You can also run `./3pm` from the source directory without installing. The default recipe directory is `./examples`; use `--recipes /path/to/recipes` or the `THREEPM_RECIPES` environment variable elsewhere.

## Current commands

```text
3pm [--recipes DIRECTORY] list
3pm [--recipes DIRECTORY] search NAME
3pm [--recipes DIRECTORY] source NAME
3pm [--recipes DIRECTORY] install NAME [NAME ...]
3pm [--recipes DIRECTORY] verify NAME ARCHIVE_FILE
3pm version
```

## Package provenance

Every recipe requires package identity, a recipe repository and revision, source repository, origin and archive URLs, and SHA-256 digest. The planner also computes the SHA-256 of the exact recipe file. Dependency lists are separated into runtime and build dependencies.

```toml
[package]
name = "tmux"
version = "3.6a"

[recipe]
repository = "3pm-official"
revision = 1

[source]
repository = "upstream-release"
origin = "https://github.com/tmux/tmux"
archive = "https://github.com/tmux/tmux/releases/download/3.6a/tmux-3.6a.tar.gz"
sha256 = "REPLACE_WITH_VERIFIED_64_HEX_DIGEST"

[dependencies]
runtime = ["libevent", "ncurses"]
build = ["make"]

[build]
system = "autotools"
```

## Source tree

- `src/threepm.c`: CLI, strict recipe-subset parser, provenance and dependency graph planning.
- `src/sha256.c`: standalone SHA-256 implementation for recipe/archive verification.
- `examples/`: four deliberately unverified sample recipes.
- `tests/test.sh`: parser, dependency ordering, cycle detection, missing dependencies, hash verification, and CLI tests.
- `.github/workflows/ci.yml`: Linux and macOS compile/test CI.
- `docs/ROADMAP.md`: milestones for a safe real package manager.

## License

MIT. See `LICENSE`.

## Valve
Please release 3 😔
