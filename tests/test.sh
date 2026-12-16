#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
BINARY="$(pwd)/3pm"
ROOT="$(pwd)/examples"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

"$BINARY" --recipes "$ROOT" list | grep -q '^tmux '
"$BINARY" --recipes "$ROOT" search tmux | grep -q '^tmux 3.6a'
"$BINARY" --recipes "$ROOT" source tmux | grep -q 'github.com/tmux/tmux'
"$BINARY" --recipes "$ROOT" version | grep -q '0.1.0-c'
"$BINARY" --recipes "$ROOT" install tmux > "$TMP/plan.json"
grep -q '"install_enabled": false' "$TMP/plan.json"
grep -q '"source_repository": "github-releases"' "$TMP/plan.json"
python3 - "$TMP/plan.json" <<'PY'
import json, sys
p=json.load(open(sys.argv[1], encoding='utf-8'))
assert [x['name'] for x in p['packages']] == ['make','libevent','ncurses','tmux']
assert len(p['packages'][-1]['recipe_sha256']) == 64
PY

printf abc > "$TMP/abc"
cp examples/tmux.toml "$TMP/tmux.toml"
cp examples/libevent.toml "$TMP/libevent.toml"
cp examples/make.toml "$TMP/make.toml"
cp examples/ncurses.toml "$TMP/ncurses.toml"
sed 's/^sha256 = "[^"]*"/sha256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"/' "$ROOT/tmux.toml" > "$TMP/tmux.toml"
"$BINARY" --recipes "$TMP" verify tmux "$TMP/abc" | grep -q 'verified'
printf abcd > "$TMP/abc"
if "$BINARY" --recipes "$TMP" verify tmux "$TMP/abc" > /dev/null 2>&1; then
  echo 'expected wrong hash failure' >&2; exit 1
fi

mkdir "$TMP/missing"
cp "$ROOT/tmux.toml" "$TMP/missing/tmux.toml"
if "$BINARY" --recipes "$TMP/missing" install tmux > /dev/null 2> "$TMP/error"; then
  echo 'expected missing dependency failure' >&2; exit 1
fi
grep -q 'missing dependency' "$TMP/error"

mkdir "$TMP/cycle"
cp "$ROOT/tmux.toml" "$TMP/cycle/tmux.toml"
cp "$ROOT/libevent.toml" "$TMP/cycle/libevent.toml"
cp "$ROOT/make.toml" "$TMP/cycle/make.toml"
cp "$ROOT/ncurses.toml" "$TMP/cycle/ncurses.toml"
sed 's/runtime = \[\]/runtime = ["tmux"]/' "$ROOT/libevent.toml" > "$TMP/cycle/libevent.toml"
if "$BINARY" --recipes "$TMP/cycle" install tmux > /dev/null 2> "$TMP/error"; then
  echo 'expected cycle failure' >&2; exit 1
fi
grep -q 'dependency cycle' "$TMP/error"

mkdir "$TMP/bad"
sed 's@https://github.com/tmux/tmux@http://github.com/tmux/tmux@' "$ROOT/tmux.toml" > "$TMP/bad/tmux.toml"
if "$BINARY" --recipes "$TMP/bad" list > /dev/null 2> "$TMP/error"; then
  echo 'expected URL validation failure' >&2; exit 1
fi
grep -q 'invalid or missing provenance' "$TMP/error"

mkdir "$TMP/dupe"
cp "$ROOT/tmux.toml" "$TMP/dupe/a.toml"
cp "$ROOT/tmux.toml" "$TMP/dupe/b.toml"
if "$BINARY" --recipes "$TMP/dupe" list > /dev/null 2> "$TMP/error"; then
  echo 'expected duplicate failure' >&2; exit 1
fi
grep -q 'duplicate package' "$TMP/error"


# Curated source registry: exactly 35 Linux and 15 macOS entries.
"$BINARY" repos --validate > "$TMP/sources.txt"
grep -q '50 total (35 linux, 15 macos)' "$TMP/sources.txt"
"$BINARY" repos linux > "$TMP/linux.txt"
"$BINARY" repos macos > "$TMP/macos.txt"
test "$(grep -c '^.* linux ' "$TMP/linux.txt")" -eq 35
test "$(grep -c '^.* macos ' "$TMP/macos.txt")" -eq 15
"$BINARY" repo arch-aur | grep -q 'Live?: live'
"$BINARY" repo homebrew-core | grep -q 'Live?: live'
"$BINARY" repo homebrew-core | grep -q 'Integration: metadata'
if "$BINARY" repo missing-source >/dev/null 2>&1; then
  echo 'expected unknown source failure' >&2; exit 1
fi
# Fail closed on malformed metadata, duplicate identities, insecure transport, inconsistent live status.
printf 'broken\tlinux\tdistro\thttp://example.com\tpkgbuild\tcatalog\tno\n' > "$TMP/invalid.tsv"
if "$BINARY" --sources "$TMP/invalid.tsv" repos --validate >/dev/null 2>&1; then
  echo 'expected invalid source URL failure' >&2; exit 1
fi
printf 'same\tlinux\tdistro\thttps://example.com\tpkgbuild\tcatalog\tno\nsame\tmacos\tdistro\thttps://example.org\tpkgbuild\tcatalog\tno\n' > "$TMP/duplicate.tsv"
if "$BINARY" --sources "$TMP/duplicate.tsv" repos --validate >/dev/null 2>&1; then
  echo 'expected duplicate source failure' >&2; exit 1
fi
printf 'inconsistent\tlinux\tdistro\thttps://example.com\tpkgbuild\tcatalog\tlive\n' > "$TMP/inconsistent.tsv"
if "$BINARY" --sources "$TMP/inconsistent.tsv" repos --validate >/dev/null 2>&1; then
  echo 'expected inconsistent live status failure' >&2; exit 1
fi

# Network adapters are tested with deterministic fake curl rather than live network.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/curl" <<'SH'
#!/bin/sh
for url do :; done
case "$url" in
  https://pypi.org/pypi/requests/json)
    printf '{"info":{"name":"requests","version":"2.32.5"},"releases":{"version":"wrong"}}\n' ;;
  https://crates.io/api/v1/crates/serde)
    printf '{"crate":{"id":"serde","newest_version":"1.0.228"}}\n' ;;
  https://registry.npmjs.org/express/latest)
    printf '{"name":"express","version":"5.1.0"}\n' ;;
  https://rubygems.org/api/v1/gems/rails.json)
    printf '{"name":"rails","version":"8.0.2"}\n' ;;
  https://formulae.brew.sh/api/formula/wget.json)
    printf '{"versions":{"stable":"1.25.0"},"name":"wget"}\n' ;;
  https://formulae.brew.sh/api/cask/firefox.json)
    printf '{"token":"firefox","version":"145.0"}\n' ;;
  https://aur.archlinux.org/rpc/v5/info/yay)
    printf '{"version":5,"resultcount":1,"results":[{"Name":"yay","Version":"12.5.2-1"}]}\n' ;;
  https://archlinux.org/packages/search/json/?name=tmux)
    printf '{"version":2,"results":[{"pkgname":"tmux","pkgver":"3.6a","pkgrel":"1"}]}\n' ;;
  https://sources.debian.org/api/src/tmux/)
    printf '{"package":"tmux","versions":[{"version":"3.5a-3"},{"version":"3.4-1"}]}\n' ;;
  https://api.anaconda.org/package/conda-forge/numpy)
    printf '{"name":"numpy","latest_version":"2.4.0"}\n' ;;
  https://ports.macports.org/api/v1/ports/tmux/)
    printf '{"name":"tmux","version":"3.8"}\n' ;;
  https://fastapi.metacpan.org/v1/release/Moose)
    printf '{"name":"Moose","version":"2.2207"}\n' ;;
  'https://search.maven.org/solrsearch/select?q=g%3A%22org.apache.commons%22%20AND%20a%3A%22commons-lang3%22&rows=1&wt=json')
    printf '{"response":{"numFound":1,"docs":[{"id":"org.apache.commons:commons-lang3","latestVersion":"3.18.0"}]}}\n' ;;
  'https://api.launchpad.net/1.0/ubuntu/+archive/primary?ws.op=getPublishedSources&source_name=tmux&exact_match=true')
    printf '{"entries":[{"source_package_name":"tmux","source_package_version":"3.5a-1ubuntu1"}]}' ;;
  https://raw.githubusercontent.com/void-linux/void-packages/master/srcpkgs/tmux/template)
    printf 'pkgname=tmux\nversion=3.8\nrevision=1\n' ;;
  https://raw.githubusercontent.com/spack/spack-packages/develop/repos/spack_repo/builtin/packages/zlib/package.py)
    printf 'class Zlib(Package):\n    version("develop", branch="main")\n    version("1.3.1", sha256="abcd")\n    version("1.2.13", sha256="efgh")\n' ;;
  'https://gitlab.gnome.org/api/v4/projects/GNOME%2Fgtk/repository/tags?per_page=1&order_by=updated&sort=desc')
    printf '[{"name":"4.18.0","commit":{"id":"abc"}}]' ;;
  'https://gitlab.xfce.org/api/v4/projects/xfce%2Fxfce4-panel/repository/tags?per_page=1&order_by=updated&sort=desc')
    printf '[{"name":"xfce4-panel-4.20.0"}]' ;;
  https://aur.archlinux.org) exit 0 ;;
  *) echo "Unexpected mock URL: $url" >&2; exit 22 ;;
esac
SH
chmod +x "$TMP/bin/curl"
PATH="$TMP/bin:$PATH" "$BINARY" query ubuntu tmux | grep -q '^Latest: 3.5a-1ubuntu1 '^Latest: 2.32.5$'
PATH="$TMP/bin:$PATH" "$BINARY" query crates-io serde | grep -q '^Latest: 1.0.228$'
PATH="$TMP/bin:$PATH" "$BINARY" query npm express | grep -q '^Latest: 5.1.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query rubygems rails | grep -q '^Latest: 8.0.2$'
PATH="$TMP/bin:$PATH" "$BINARY" query homebrew-core wget | grep -q '^Latest: 1.25.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query homebrew-cask firefox | grep -q '^Latest: 145.0$'

PATH="$TMP/bin:$PATH" "$BINARY" query arch-aur yay | grep -q '^Latest: 12.5.2-1$'
PATH="$TMP/bin:$PATH" "$BINARY" query arch-official tmux | grep -q '^Latest: 3.6a$'
PATH="$TMP/bin:$PATH" "$BINARY" query debian tmux | grep -q '^Latest: 3.5a-3$'
PATH="$TMP/bin:$PATH" "$BINARY" query conda-forge numpy | grep -q '^Latest: 2.4.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query macports tmux | grep -q '^Latest: 3.8$'
PATH="$TMP/bin:$PATH" "$BINARY" query cpan Moose | grep -q '^Latest: 2.2207$'
PATH="$TMP/bin:$PATH" "$BINARY" query maven-central org.apache.commons:commons-lang3 | grep -q '^Latest: 3.18.0$'
if PATH="$TMP/bin:$PATH" "$BINARY" query nixpkgs tmux >/dev/null 2>&1; then
  echo 'catalog-only source incorrectly exposed as live' >&2; exit 1
fi
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package name accepted' >&2; exit 1
fi

PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
if PATH="$TMP/bin:$PATH" "$BINARY" probe missing-source >/dev/null 2>&1; then
  echo 'expected unknown probe source failure' >&2; exit 1
fi

echo '3PM C tests: passed'

PATH="$TMP/bin:$PATH" "$BINARY" query macports tmux | grep -q '^Latest: 3.8$'
PATH="$TMP/bin:$PATH" "$BINARY" query cpan Moose | grep -q '^Latest: 2.2207$'
PATH="$TMP/bin:$PATH" "$BINARY" query maven-central org.apache.commons:commons-lang3 | grep -q '^Latest: 3.18.0$'
if PATH="$TMP/bin:$PATH" "$BINARY" query nixpkgs tmux >/dev/null 2>&1; then
  echo 'catalog-only source incorrectly exposed as live' >&2; exit 1
fi
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package name accepted' >&2; exit 1
fi

PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
if PATH="$TMP/bin:$PATH" "$BINARY" probe missing-source >/dev/null 2>&1; then
  echo 'expected unknown probe source failure' >&2; exit 1
fi

echo '3PM C tests: passed'

PATH="$TMP/bin:$PATH" "$BINARY" query void-packages tmux | grep -q '^Latest: 3.8 '^Latest: 2.32.5$'
PATH="$TMP/bin:$PATH" "$BINARY" query crates-io serde | grep -q '^Latest: 1.0.228$'
PATH="$TMP/bin:$PATH" "$BINARY" query npm express | grep -q '^Latest: 5.1.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query rubygems rails | grep -q '^Latest: 8.0.2$'
PATH="$TMP/bin:$PATH" "$BINARY" query homebrew-core wget | grep -q '^Latest: 1.25.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query homebrew-cask firefox | grep -q '^Latest: 145.0$'

PATH="$TMP/bin:$PATH" "$BINARY" query arch-aur yay | grep -q '^Latest: 12.5.2-1$'
PATH="$TMP/bin:$PATH" "$BINARY" query arch-official tmux | grep -q '^Latest: 3.6a$'
PATH="$TMP/bin:$PATH" "$BINARY" query debian tmux | grep -q '^Latest: 3.5a-3$'
PATH="$TMP/bin:$PATH" "$BINARY" query conda-forge numpy | grep -q '^Latest: 2.4.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query macports tmux | grep -q '^Latest: 3.8$'
PATH="$TMP/bin:$PATH" "$BINARY" query cpan Moose | grep -q '^Latest: 2.2207$'
PATH="$TMP/bin:$PATH" "$BINARY" query maven-central org.apache.commons:commons-lang3 | grep -q '^Latest: 3.18.0$'
if PATH="$TMP/bin:$PATH" "$BINARY" query nixpkgs tmux >/dev/null 2>&1; then
  echo 'catalog-only source incorrectly exposed as live' >&2; exit 1
fi
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package name accepted' >&2; exit 1
fi

PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
if PATH="$TMP/bin:$PATH" "$BINARY" probe missing-source >/dev/null 2>&1; then
  echo 'expected unknown probe source failure' >&2; exit 1
fi

echo '3PM C tests: passed'

PATH="$TMP/bin:$PATH" "$BINARY" query macports tmux | grep -q '^Latest: 3.8$'
PATH="$TMP/bin:$PATH" "$BINARY" query cpan Moose | grep -q '^Latest: 2.2207$'
PATH="$TMP/bin:$PATH" "$BINARY" query maven-central org.apache.commons:commons-lang3 | grep -q '^Latest: 3.18.0$'
if PATH="$TMP/bin:$PATH" "$BINARY" query nixpkgs tmux >/dev/null 2>&1; then
  echo 'catalog-only source incorrectly exposed as live' >&2; exit 1
fi
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package name accepted' >&2; exit 1
fi

PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
if PATH="$TMP/bin:$PATH" "$BINARY" probe missing-source >/dev/null 2>&1; then
  echo 'expected unknown probe source failure' >&2; exit 1
fi

echo '3PM C tests: passed'

PATH="$TMP/bin:$PATH" "$BINARY" query spack zlib | grep -q '^Declared version: 1.3.1 '^Latest: 2.32.5$'
PATH="$TMP/bin:$PATH" "$BINARY" query crates-io serde | grep -q '^Latest: 1.0.228$'
PATH="$TMP/bin:$PATH" "$BINARY" query npm express | grep -q '^Latest: 5.1.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query rubygems rails | grep -q '^Latest: 8.0.2$'
PATH="$TMP/bin:$PATH" "$BINARY" query homebrew-core wget | grep -q '^Latest: 1.25.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query homebrew-cask firefox | grep -q '^Latest: 145.0$'

PATH="$TMP/bin:$PATH" "$BINARY" query arch-aur yay | grep -q '^Latest: 12.5.2-1$'
PATH="$TMP/bin:$PATH" "$BINARY" query arch-official tmux | grep -q '^Latest: 3.6a$'
PATH="$TMP/bin:$PATH" "$BINARY" query debian tmux | grep -q '^Latest: 3.5a-3$'
PATH="$TMP/bin:$PATH" "$BINARY" query conda-forge numpy | grep -q '^Latest: 2.4.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query macports tmux | grep -q '^Latest: 3.8$'
PATH="$TMP/bin:$PATH" "$BINARY" query cpan Moose | grep -q '^Latest: 2.2207$'
PATH="$TMP/bin:$PATH" "$BINARY" query maven-central org.apache.commons:commons-lang3 | grep -q '^Latest: 3.18.0$'
if PATH="$TMP/bin:$PATH" "$BINARY" query nixpkgs tmux >/dev/null 2>&1; then
  echo 'catalog-only source incorrectly exposed as live' >&2; exit 1
fi
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package name accepted' >&2; exit 1
fi

PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
if PATH="$TMP/bin:$PATH" "$BINARY" probe missing-source >/dev/null 2>&1; then
  echo 'expected unknown probe source failure' >&2; exit 1
fi

echo '3PM C tests: passed'

PATH="$TMP/bin:$PATH" "$BINARY" query macports tmux | grep -q '^Latest: 3.8$'
PATH="$TMP/bin:$PATH" "$BINARY" query cpan Moose | grep -q '^Latest: 2.2207$'
PATH="$TMP/bin:$PATH" "$BINARY" query maven-central org.apache.commons:commons-lang3 | grep -q '^Latest: 3.18.0$'
if PATH="$TMP/bin:$PATH" "$BINARY" query nixpkgs tmux >/dev/null 2>&1; then
  echo 'catalog-only source incorrectly exposed as live' >&2; exit 1
fi
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package name accepted' >&2; exit 1
fi

PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
if PATH="$TMP/bin:$PATH" "$BINARY" probe missing-source >/dev/null 2>&1; then
  echo 'expected unknown probe source failure' >&2; exit 1
fi

echo '3PM C tests: passed'

PATH="$TMP/bin:$PATH" "$BINARY" query gnome gtk | grep -q '^Recently updated tag: 4.18.0 '^Latest: 2.32.5$'
PATH="$TMP/bin:$PATH" "$BINARY" query crates-io serde | grep -q '^Latest: 1.0.228$'
PATH="$TMP/bin:$PATH" "$BINARY" query npm express | grep -q '^Latest: 5.1.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query rubygems rails | grep -q '^Latest: 8.0.2$'
PATH="$TMP/bin:$PATH" "$BINARY" query homebrew-core wget | grep -q '^Latest: 1.25.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query homebrew-cask firefox | grep -q '^Latest: 145.0$'

PATH="$TMP/bin:$PATH" "$BINARY" query arch-aur yay | grep -q '^Latest: 12.5.2-1$'
PATH="$TMP/bin:$PATH" "$BINARY" query arch-official tmux | grep -q '^Latest: 3.6a$'
PATH="$TMP/bin:$PATH" "$BINARY" query debian tmux | grep -q '^Latest: 3.5a-3$'
PATH="$TMP/bin:$PATH" "$BINARY" query conda-forge numpy | grep -q '^Latest: 2.4.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query macports tmux | grep -q '^Latest: 3.8$'
PATH="$TMP/bin:$PATH" "$BINARY" query cpan Moose | grep -q '^Latest: 2.2207$'
PATH="$TMP/bin:$PATH" "$BINARY" query maven-central org.apache.commons:commons-lang3 | grep -q '^Latest: 3.18.0$'
if PATH="$TMP/bin:$PATH" "$BINARY" query nixpkgs tmux >/dev/null 2>&1; then
  echo 'catalog-only source incorrectly exposed as live' >&2; exit 1
fi
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package name accepted' >&2; exit 1
fi

PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
if PATH="$TMP/bin:$PATH" "$BINARY" probe missing-source >/dev/null 2>&1; then
  echo 'expected unknown probe source failure' >&2; exit 1
fi

echo '3PM C tests: passed'

PATH="$TMP/bin:$PATH" "$BINARY" query macports tmux | grep -q '^Latest: 3.8$'
PATH="$TMP/bin:$PATH" "$BINARY" query cpan Moose | grep -q '^Latest: 2.2207$'
PATH="$TMP/bin:$PATH" "$BINARY" query maven-central org.apache.commons:commons-lang3 | grep -q '^Latest: 3.18.0$'
if PATH="$TMP/bin:$PATH" "$BINARY" query nixpkgs tmux >/dev/null 2>&1; then
  echo 'catalog-only source incorrectly exposed as live' >&2; exit 1
fi
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package name accepted' >&2; exit 1
fi

PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
if PATH="$TMP/bin:$PATH" "$BINARY" probe missing-source >/dev/null 2>&1; then
  echo 'expected unknown probe source failure' >&2; exit 1
fi

echo '3PM C tests: passed'

PATH="$TMP/bin:$PATH" "$BINARY" query xfce xfce4-panel | grep -q '^Recently updated tag: xfce4-panel-4.20.0 '^Latest: 2.32.5$'
PATH="$TMP/bin:$PATH" "$BINARY" query crates-io serde | grep -q '^Latest: 1.0.228$'
PATH="$TMP/bin:$PATH" "$BINARY" query npm express | grep -q '^Latest: 5.1.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query rubygems rails | grep -q '^Latest: 8.0.2$'
PATH="$TMP/bin:$PATH" "$BINARY" query homebrew-core wget | grep -q '^Latest: 1.25.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query homebrew-cask firefox | grep -q '^Latest: 145.0$'

PATH="$TMP/bin:$PATH" "$BINARY" query arch-aur yay | grep -q '^Latest: 12.5.2-1$'
PATH="$TMP/bin:$PATH" "$BINARY" query arch-official tmux | grep -q '^Latest: 3.6a$'
PATH="$TMP/bin:$PATH" "$BINARY" query debian tmux | grep -q '^Latest: 3.5a-3$'
PATH="$TMP/bin:$PATH" "$BINARY" query conda-forge numpy | grep -q '^Latest: 2.4.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query macports tmux | grep -q '^Latest: 3.8$'
PATH="$TMP/bin:$PATH" "$BINARY" query cpan Moose | grep -q '^Latest: 2.2207$'
PATH="$TMP/bin:$PATH" "$BINARY" query maven-central org.apache.commons:commons-lang3 | grep -q '^Latest: 3.18.0$'
if PATH="$TMP/bin:$PATH" "$BINARY" query nixpkgs tmux >/dev/null 2>&1; then
  echo 'catalog-only source incorrectly exposed as live' >&2; exit 1
fi
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package name accepted' >&2; exit 1
fi

PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
if PATH="$TMP/bin:$PATH" "$BINARY" probe missing-source >/dev/null 2>&1; then
  echo 'expected unknown probe source failure' >&2; exit 1
fi

echo '3PM C tests: passed'

PATH="$TMP/bin:$PATH" "$BINARY" query macports tmux | grep -q '^Latest: 3.8$'
PATH="$TMP/bin:$PATH" "$BINARY" query cpan Moose | grep -q '^Latest: 2.2207$'
PATH="$TMP/bin:$PATH" "$BINARY" query maven-central org.apache.commons:commons-lang3 | grep -q '^Latest: 3.18.0$'
if PATH="$TMP/bin:$PATH" "$BINARY" query nixpkgs tmux >/dev/null 2>&1; then
  echo 'catalog-only source incorrectly exposed as live' >&2; exit 1
fi
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package name accepted' >&2; exit 1
fi

PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
if PATH="$TMP/bin:$PATH" "$BINARY" probe missing-source >/dev/null 2>&1; then
  echo 'expected unknown probe source failure' >&2; exit 1
fi

echo '3PM C tests: passed'

PATH="$TMP/bin:$PATH" "$BINARY" query pypi requests | grep -q '^Latest: 2.32.5$'
PATH="$TMP/bin:$PATH" "$BINARY" query crates-io serde | grep -q '^Latest: 1.0.228$'
PATH="$TMP/bin:$PATH" "$BINARY" query npm express | grep -q '^Latest: 5.1.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query rubygems rails | grep -q '^Latest: 8.0.2$'
PATH="$TMP/bin:$PATH" "$BINARY" query homebrew-core wget | grep -q '^Latest: 1.25.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query homebrew-cask firefox | grep -q '^Latest: 145.0$'

PATH="$TMP/bin:$PATH" "$BINARY" query arch-aur yay | grep -q '^Latest: 12.5.2-1$'
PATH="$TMP/bin:$PATH" "$BINARY" query arch-official tmux | grep -q '^Latest: 3.6a$'
PATH="$TMP/bin:$PATH" "$BINARY" query debian tmux | grep -q '^Latest: 3.5a-3$'
PATH="$TMP/bin:$PATH" "$BINARY" query conda-forge numpy | grep -q '^Latest: 2.4.0$'
PATH="$TMP/bin:$PATH" "$BINARY" query macports tmux | grep -q '^Latest: 3.8$'
PATH="$TMP/bin:$PATH" "$BINARY" query cpan Moose | grep -q '^Latest: 2.2207$'
PATH="$TMP/bin:$PATH" "$BINARY" query maven-central org.apache.commons:commons-lang3 | grep -q '^Latest: 3.18.0$'
if PATH="$TMP/bin:$PATH" "$BINARY" query nixpkgs tmux >/dev/null 2>&1; then
  echo 'catalog-only source incorrectly exposed as live' >&2; exit 1
fi
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package name accepted' >&2; exit 1
fi

PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
if PATH="$TMP/bin:$PATH" "$BINARY" probe missing-source >/dev/null 2>&1; then
  echo 'expected unknown probe source failure' >&2; exit 1
fi

echo '3PM C tests: passed'

PATH="$TMP/bin:$PATH" "$BINARY" query macports tmux | grep -q '^Latest: 3.8$'
PATH="$TMP/bin:$PATH" "$BINARY" query cpan Moose | grep -q '^Latest: 2.2207$'
PATH="$TMP/bin:$PATH" "$BINARY" query maven-central org.apache.commons:commons-lang3 | grep -q '^Latest: 3.18.0$'
if PATH="$TMP/bin:$PATH" "$BINARY" query nixpkgs tmux >/dev/null 2>&1; then
  echo 'catalog-only source incorrectly exposed as live' >&2; exit 1
fi
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package name accepted' >&2; exit 1
fi

PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
if PATH="$TMP/bin:$PATH" "$BINARY" probe missing-source >/dev/null 2>&1; then
  echo 'expected unknown probe source failure' >&2; exit 1
fi

echo '3PM C tests: passed'
