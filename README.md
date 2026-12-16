# 3PM

## Coming out sometime (like hl3)

The Missing Package Manager for Linux From Scratch | The **Not** Missing Package Manager for macOS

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
sudo make install
```

By default, 3PM installs as `/usr/bin/3pm`, with its registry at `/usr/share/3pm/sources.tsv`. You can also run `./3pm` from the source directory without installing. The default recipe directory is `./examples`; use `--recipes /path/to/recipes` or the `THREEPM_RECIPES` environment variable elsewhere.

## Current commands

```text
3pm [--recipes DIRECTORY] list
3pm [--recipes DIRECTORY] search NAME
3pm [--recipes DIRECTORY] source NAME
3pm [--recipes DIRECTORY] install NAME [NAME ...]
3pm [--recipes DIRECTORY] verify NAME ARCHIVE_FILE
3pm repos [linux|macos|--validate]
3pm repo SOURCE_ID
3pm query SOURCE_ID PACKAGE
3pm version
```

## Repository sources

3PM includes a **curated catalog of 50 upstream package sources**: **35 Linux-oriented** and **15 macOS-compatible**. See [the complete source list](registry/sources.tsv).

```sh
./3pm repos
./3pm repos linux
./3pm repos macos
./3pm repos --validate
./3pm repo arch-aur
./3pm repo homebrew-core
```

You can use `--sources /path/to/sources.tsv` or the `THREEPM_SOURCES` environment variable to point to another catalog. `make install` installs the catalog under `$(PREFIX)/share/3pm`.

### Episode Two: live package metadata

Queries use `curl` as an external HTTPS client (no shell evaluation of package names). Install `curl` before trying network lookups:

```sh
./3pm query pypi requests
./3pm query crates-io serde
./3pm query npm express
./3pm query rubygems rails
./3pm query homebrew-core wget
./3pm query homebrew-cask firefox
./3pm query arch-aur yay
./3pm query arch-official tmux
./3pm query debian tmux
./3pm query macports tmux
./3pm query cpan Moose
./3pm query maven-central org.apache.commons:commons-lang3
./3pm query conda-forge numpy
./3pm query ubuntu tmux
./3pm query void-packages tmux
./3pm query spack zlib
./3pm query gnome gtk
./3pm query xfce xfce4-panel
./3pm query kde plasma-desktop
./3pm query kernel-org stable
./3pm query kernel-org mainline
./3pm query crux-ports tmux
./3pm query gnu-guix tmux
./3pm query chimera-cports tmux
./3pm query kiss tmux
./3pm query exherbo tmux
./3pm query solus tmux
./3pm query mageia tmux
./3pm query openmandriva tmux
./3pm query openwrt tmux
./3pm query pkgsrc tmux
./3pm query cachyos wget
./3pm query endeavouros wget
./3pm query pardus wget
./3pm query rpmfusion wget
./3pm query fink wget
./3pm query rudix wget
./3pm query luarocks wget
./3pm query gnu-ftp make
./3pm query pkgx-pantry gnu.org~wget
./3pm query flakehub DeterminateSystems~flake-checker
./3pm query nixpkgs tmux
./3pm query gentoo app-misc~2Ftmux
./3pm query alpine-aports tmux
./3pm query fedora tmux
./3pm query opensuse tmux
./3pm query slackbuilds tmux
./3pm query artix tmux
./3pm query manjaro tmux
./3pm query kali tmux
./3pm query parrot tmux
```

All fifty sources are now marked `live` in the registry; live endpoint health still requires verification (the others remain `no` in the registry). Each query prints the upstream version and precise metadata URL for auditability. For Debian, the result is the first version listed by the Debian Sources API, which may not be the version in your preferred release. Ubuntu returns the first matching source publication in Launchpad (not necessarily the newest version for a specific Ubuntu release). Void reads the literal `version=` assignment from its upstream template without evaluating shell code; packages requiring computed versions cannot be parsed. Spack reports the first numeric version declared in its upstream Python recipe (not necessarily the highest version). GNOME and Xfce report the most recently updated upstream GitLab tag, which is not necessarily the latest stable release. GitLab and raw GitHub fetches may be subject to upstream rate limits. Ten distribution integrations use pkg.bot's search API (`/api/repos/REPOSITORY/packages?name=PACKAGE`), require an exact repository and package-slug match (ignoring similar results like `tmuxp`), and use the third-party pkg.bot JSON API, which is populated from Repology and refreshed periodically rather than on each upstream release. Results from these sources are labeled `Indexed version`, not `Latest`; they may be weeks behind or differ by distribution branch. The fixed index choices are nixpkgs unstable, Gentoo, Alpine edge, Fedora 44, openSUSE Tumbleweed, SlackBuilds, Artix, Manjaro stable, Kali rolling, and Parrot. Gentoo requires a category-encoded package slug such as `app-misc~2Ftmux`. These indexes do not provide a verified package recipe or enable installation. KDE queries target the `plasma` group on KDE Invent and return the most recently updated tag, which may be unstable. The kernel.org adapter reads its official releases.json and selects the requested release channel (`stable`, `mainline`, `linux-next`, or `longterm`); the `longterm` option returns the first longterm listing. Ten more source families (CRUX, Guix, Chimera, KISS, Exherbo, Solus, Mageia, OpenMandriva, OpenWrt and pkgsrc) use the Repology project API, which reports indexed package versions rather than directly querying each upstream repository. Their `Indexed repository` output reveals which repository/channel was selected. A query uses a Repology *project name* and selects the first matching repository-family record; it does not resolve project aliases or guarantee the newest release. Repology permits no more than one request per second and discourages bulk requests; do not run these commands in rapid-fire loops. The final 10 entries use seven additional Repology repository-family lookups (CachyOS, EndeavourOS, Pardus, RPM Fusion, Fink, Rudix, LuaRocks) plus three upstream formats. GNU FTP reads a named `.tar.gz` file from a package directory (a *listed archive*, not necessarily the latest release); pkgx reads the final entry in its sorted `versions.txt` source index; FlakeHub reads the first object in its public release-list endpoint. For pkgx and FlakeHub use `~` as a safe path separator (examples above). Sources using Repology or pkg.bot are periodically indexed, so their data may lag or omit packages. The registry flag is not a guarantee of live endpoint availability or correct per-package coverage. The source must be listed as `metadata` in the registry. Queries are **read-only**; there is no automatic conversion or installation of Python, Rust, npm, Ruby or Homebrew packages. The tested command path requires an available `curl` executable, while the rest of the native C prototype does not.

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
sha256 = "b6d8d9c76585db8ef5fa00d4931902fa4b8cbe8166f528f44fc403961a3f3759"

[dependencies]
runtime = ["libevent", "ncurses"]
build = ["make"]

[build]
system = "autotools"
```

## License

GNU General Public License, version 2 only (**GPL-2.0-only**). See [`LICENSE`](LICENSE).

## Valve
Please release 3 😔

### Transport probe endpoint selection

`3pm probe SOURCE_ID|all` checks HTTPS transport, not package metadata parsing. Manjaro now links to its official repository mirror status and Exherbo to the published arbor repository page rather than obsolete Git hosting. crates.io and npm are probed with a bounded GET request to known package metadata endpoints (`/api/v1/crates/serde` and `/express/latest` respectively), since some homepages reject automated HEAD requests. The probe prints the URL it actually checked. Probes retry twice after transient HTTP failures or connection problems, with a one-second delay; persistent failures still count as failed. Both HEAD and GET probes use the same identifying `3pm/0.2` user-agent as metadata queries (important for crates.io, which may reject requests without one). An accessible probe endpoint does **not** imply all package records are available.

## Configuring and installing

The default executable path is **`/usr/bin/3pm`**, not `/usr/3pm` or `/usr/local/bin/3pm`. The source registry defaults to `/usr/share/3pm/sources.tsv`. A POSIX `./configure` script creates a local, git-ignored `config.mk` with many build options, but `make` still works without configuring.

```sh
./configure --help
./configure --enable-debug --enable-werror
make -j4
make test
sudo make install

# Choose compiler, hardening and LTO:
./configure --with-cc=clang --enable-hardening --enable-lto
make rebuild

# Address and undefined-behavior sanitizers:
./configure --enable-sanitizer=address,undefined
make rebuild
make test

# Staged install, does not modify /usr:
./configure --prefix=/usr
make rebuild
make install DESTDIR=/tmp/3pm-package

# Custom install paths:
./configure --prefix=/opt/3pm --bindir=/opt/3pm/bin
make rebuild
make install DESTDIR=/tmp/3pm-package

# Direct make overrides and other targets:
make print-config
make install-strip DESTDIR=/tmp/3pm-package
make uninstall DESTDIR=/tmp/3pm-package
make distclean
```

Available make targets: `all`, `build`, `test`, `check`, `install`, `install-strip`, `uninstall`, `clean`, `distclean`, `rebuild`, `print-config`, `help`. Options include `PREFIX`, `BINDIR`, `DATADIR`, `DESTDIR`, `PROGRAM_PREFIX`, `PROGRAM_SUFFIX`, `CC`, `CFLAGS`, `CPPFLAGS`, `LDFLAGS`, `LDLIBS`. The compiled fallback registry path tracks `DATADIR`; run `make rebuild` after changing build paths.
