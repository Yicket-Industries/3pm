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
"$BINARY" --recipes "$ROOT" version | grep -Eq '^3pm 0\.2\.0\.0\.(main|experimental|development|alpha|nightly|beta|linux-spc|macos-spc|mac-ci|wintest|source)
"$BINARY" --recipes "$ROOT" plan tmux > "$TMP/plan.json"
grep -q '"install_enabled": false' "$TMP/plan.json"
grep -q '"source_repository": "github-releases"' "$TMP/plan.json"
# Recipe parser accepts compiler/configuration options without misparsing them as dependencies.
mkdir -p "$TMP/flag-recipes"
sed '/^system = "autotools"$/a\
configure_args = ["--without-cxx", "--enable-widec"]' "$ROOT/ncurses.toml" > "$TMP/flag-recipes/ncurses.toml"
"$BINARY" --recipes "$TMP/flag-recipes" list | grep -q '^ncurses '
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
if "$BINARY" --recipes "$TMP/missing" plan tmux > /dev/null 2> "$TMP/error"; then
  echo 'expected missing dependency failure' >&2; exit 1
fi
grep -q 'missing dependency' "$TMP/error"

mkdir "$TMP/cycle"
cp "$ROOT/tmux.toml" "$TMP/cycle/tmux.toml"
cp "$ROOT/libevent.toml" "$TMP/cycle/libevent.toml"
cp "$ROOT/make.toml" "$TMP/cycle/make.toml"
cp "$ROOT/ncurses.toml" "$TMP/cycle/ncurses.toml"
sed 's/runtime = \[\]/runtime = ["tmux"]/' "$ROOT/libevent.toml" > "$TMP/cycle/libevent.toml"
if "$BINARY" --recipes "$TMP/cycle" plan tmux > /dev/null 2> "$TMP/error"; then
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

# Deterministic network adapter tests with a curl mock.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
for arg do
  [ "$arg" = '--server-response' ] && probe_mode=yes
  url=$arg
done
if [ "${probe_mode:-}" = yes ]; then
  case "$url" in
    https://aur.archlinux.org) printf '  HTTP/1.1 200 OK\n' >&2; exit 0 ;;
    *) exit 8 ;;
  esac
fi
case "$url" in
  'https://pypi.org/pypi/requests/json') printf '%b' '{"info":{"version":"2.32.5"}}' ;;
  'https://crates.io/api/v1/crates/serde') printf '%b' '{"crate":{"newest_version":"1.0.228"}}' ;;
  'https://registry.npmjs.org/express/latest') printf '%b' '{"version":"5.1.0"}' ;;
  'https://rubygems.org/api/v1/gems/rails.json') printf '%b' '{"version":"8.0.2"}' ;;
  'https://formulae.brew.sh/api/formula/wget.json') printf '%b' '{"versions":{"stable":"1.25.0"}}' ;;
  'https://formulae.brew.sh/api/cask/firefox.json') printf '%b' '{"version":"145.0"}' ;;
  'https://aur.archlinux.org/rpc/v5/info/yay') printf '%b' '{"results":[{"Version":"12.5.2-1"}]}' ;;
  'https://archlinux.org/packages/search/json/?name=tmux') printf '%b' '{"results":[{"pkgver":"3.6a"}]}' ;;
  'https://sources.debian.org/api/src/tmux/') printf '%b' '{"versions":[{"version":"3.5a-3"}]}' ;;
  'https://ports.macports.org/api/v1/ports/tmux/') printf '%b' '{"version":"3.8"}' ;;
  'https://fastapi.metacpan.org/v1/release/Moose') printf '%b' '{"version":"2.2207"}' ;;
  'https://search.maven.org/solrsearch/select?q=g%3A%22org.apache.commons%22%20AND%20a%3A%22commons-lang3%22&rows=1&wt=json') printf '%b' '{"response":{"docs":[{"latestVersion":"3.18.0"}]}}' ;;
  'https://api.anaconda.org/package/conda-forge/numpy') printf '%b' '{"latest_version":"2.4.0"}' ;;
  'https://api.launchpad.net/1.0/ubuntu/+archive/primary?ws.op=getPublishedSources&source_name=tmux&exact_match=true') printf '%b' '{"entries":[{"source_package_version":"3.5a-1ubuntu1"}]}' ;;
  'https://raw.githubusercontent.com/void-linux/void-packages/master/srcpkgs/tmux/template') printf '%b' 'pkgname=tmux\nversion=3.8\n' ;;
  'https://raw.githubusercontent.com/spack/spack-packages/develop/repos/spack_repo/builtin/packages/zlib/package.py') printf '%b' 'class Zlib(Package):\n    version("develop", branch="main")\n    version("1.3.1", sha256="abcd")\n' ;;
  'https://gitlab.gnome.org/api/v4/projects/GNOME%2Fgtk/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%b' '[{"name":"4.18.0"}]' ;;
  'https://gitlab.xfce.org/api/v4/projects/xfce%2Fxfce4-panel/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%b' '[{"name":"xfce4-panel-4.20.0"}]' ;;
  'https://pkg.bot/api/repos/nix_unstable/packages?name=tmux') printf '%b' '{"data":[{"repo":"nix_unstable","slug":"tmuxp","version":"9999"},{"repo":"nix_unstable","slug":"tmux","version":"3.6a"},{"repo":"not_nix_unstable","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/gentoo/packages?name=app-misc~2Ftmux') printf '%b' '{"data":[{"repo":"gentoo","slug":"app-misc~2Ftmuxp","version":"9999"},{"repo":"gentoo","slug":"app-misc~2Ftmux","version":"3.6a"},{"repo":"not_gentoo","slug":"app-misc~2Ftmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/alpine_edge/packages?name=tmux') printf '%b' '{"data":[{"repo":"alpine_edge","slug":"tmuxp","version":"9999"},{"repo":"alpine_edge","slug":"tmux","version":"3.6a"},{"repo":"not_alpine_edge","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/fedora_44/packages?name=tmux') printf '%b' '{"data":[{"repo":"fedora_44","slug":"tmuxp","version":"9999"},{"repo":"fedora_44","slug":"tmux","version":"3.6a"},{"repo":"not_fedora_44","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/opensuse_tumbleweed/packages?name=tmux') printf '%b' '{"data":[{"repo":"opensuse_tumbleweed","slug":"tmuxp","version":"9999"},{"repo":"opensuse_tumbleweed","slug":"tmux","version":"3.6a"},{"repo":"not_opensuse_tumbleweed","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/slackbuilds/packages?name=tmux') printf '%b' '{"data":[{"repo":"slackbuilds","slug":"tmuxp","version":"9999"},{"repo":"slackbuilds","slug":"tmux","version":"3.6a"},{"repo":"not_slackbuilds","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/artix/packages?name=tmux') printf '%b' '{"data":[{"repo":"artix","slug":"tmuxp","version":"9999"},{"repo":"artix","slug":"tmux","version":"3.6a"},{"repo":"not_artix","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/manjaro_stable/packages?name=tmux') printf '%b' '{"data":[{"repo":"manjaro_stable","slug":"tmuxp","version":"9999"},{"repo":"manjaro_stable","slug":"tmux","version":"3.8-1"},{"repo":"not_manjaro_stable","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/kali_rolling/packages?name=tmux') printf '%b' '{"data":[{"repo":"kali_rolling","slug":"tmuxp","version":"9999"},{"repo":"kali_rolling","slug":"tmux","version":"3.6a"},{"repo":"not_kali_rolling","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/parrot/packages?name=tmux') printf '%b' '{"data":[{"repo":"parrot","slug":"tmuxp","version":"9999"},{"repo":"parrot","slug":"tmux","version":"3.6a"},{"repo":"not_parrot","slug":"tmux","version":"8888"}]}' ;;
  'https://invent.kde.org/api/v4/projects/plasma%2Fplasma-desktop/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%s' '[{"name":"6.6.2"}]' ;;
  'https://www.kernel.org/releases.json') printf '%s' '{"releases":[{"moniker":"mainline","version":"7.4-rc7"},{"moniker":"stable","version":"7.3.9"},{"moniker":"longterm","version":"6.18.68"}],"latest_stable":{"version":"7.3.9"}}' ;;
  'https://repology.org/api/v1/project/tmux') printf '%s' '[{"repo":"crux_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"guix_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"chimera_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"kiss_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"exherbo_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"solus_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"mageia_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"openmandriva_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"openwrt_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"pkgsrc_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"}]' ;;
  'https://repology.org/api/v1/project/wget') printf '%s' '[{"repo":"cachyos_stable","version":"1.2.3"},{"repo":"endeavouros_stable","version":"1.2.3"},{"repo":"pardus_stable","version":"1.2.3"},{"repo":"rpmfusion_stable","version":"1.2.3"},{"repo":"fink_stable","version":"1.2.3"},{"repo":"rudix_stable","version":"1.2.3"},{"repo":"luarocks_stable","version":"1.2.3"}]' ;;
  'https://ftp.gnu.org/gnu/make/') printf '%s' '<a href="make-4.4.1.tar.gz">make-4.4.1.tar.gz</a>' ;;
  'https://dist.pkgx.dev/gnu.org/wget/versions.txt') printf '1.21.0\n1.22.0\n' ;;
  'https://api.flakehub.com/f/DeterminateSystems/flake-checker/releases') printf '%s' '[{"version":"0.2.15"},{"version":"0.2.14"}]' ;;
  'https://pkg.bot/api/repos/manjaro_stable/packages?name=missing') printf '%s' '{"data":[{"repo":"manjaro_stable","slug":"missing-extra","version":"100"}]}' ;;
  'https://repo.manjaro.org/') exit 0 ;;
  'https://summer.exherbo.org/repositories/arbor/index.html') exit 0 ;;
  'https://aur.archlinux.org') exit 0 ;;
  *) printf 'Unexpected mock URL: %s\n' "$url" >&2; exit 22 ;;
esac
SH
chmod +x "$TMP/bin/wget"
PATH="$TMP/bin:$PATH" "$BINARY" query 'pypi' 'requests' | grep -Fqx 'Latest: 2.32.5'
PATH="$TMP/bin:$PATH" "$BINARY" query 'crates-io' 'serde' | grep -Fqx 'Latest: 1.0.228'
PATH="$TMP/bin:$PATH" "$BINARY" query 'npm' 'express' | grep -Fqx 'Latest: 5.1.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'rubygems' 'rails' | grep -Fqx 'Latest: 8.0.2'
PATH="$TMP/bin:$PATH" "$BINARY" query 'homebrew-core' 'wget' | grep -Fqx 'Latest: 1.25.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'homebrew-cask' 'firefox' | grep -Fqx 'Latest: 145.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'arch-aur' 'yay' | grep -Fqx 'Latest: 12.5.2-1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'arch-official' 'tmux' | grep -Fqx 'Latest: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'debian' 'tmux' | grep -Fqx 'Latest: 3.5a-3'
PATH="$TMP/bin:$PATH" "$BINARY" query 'macports' 'tmux' | grep -Fqx 'Latest: 3.8'
PATH="$TMP/bin:$PATH" "$BINARY" query 'cpan' 'Moose' | grep -Fqx 'Latest: 2.2207'
PATH="$TMP/bin:$PATH" "$BINARY" query 'maven-central' 'org.apache.commons:commons-lang3' | grep -Fqx 'Latest: 3.18.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'conda-forge' 'numpy' | grep -Fqx 'Latest: 2.4.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'ubuntu' 'tmux' | grep -Fqx 'Latest: 3.5a-1ubuntu1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'void-packages' 'tmux' | grep -Fqx 'Latest: 3.8'
PATH="$TMP/bin:$PATH" "$BINARY" query 'spack' 'zlib' | grep -Fqx 'Declared version: 1.3.1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'gnome' 'gtk' | grep -Fqx 'Recently updated tag: 4.18.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'xfce' 'xfce4-panel' | grep -Fqx 'Recently updated tag: xfce4-panel-4.20.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'nixpkgs' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'gentoo' 'app-misc~2Ftmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'alpine-aports' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'fedora' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'opensuse' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'slackbuilds' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'artix' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'manjaro' 'tmux' | grep -Fqx 'Indexed version: 3.8-1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'kali' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'parrot' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package accepted' >&2; exit 1
fi
# Every registered source is metadata-enabled now; unknown sources must fail.
if PATH="$TMP/bin:$PATH" "$BINARY" query nonexistent-source tmux >/dev/null 2>&1; then
  echo 'unregistered source incorrectly accepted' >&2; exit 1
fi
PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
PATH="$TMP/bin:$PATH" "$BINARY" query kde plasma-desktop | grep -Fqx 'Recently updated tag: 6.6.2'
PATH="$TMP/bin:$PATH" "$BINARY" query kernel-org stable | grep -Fqx 'Latest: 7.3.9'
PATH="$TMP/bin:$PATH" "$BINARY" query kernel-org mainline | grep -Fqx 'Latest: 7.4-rc7'
PATH="$TMP/bin:$PATH" "$BINARY" query crux-ports tmux | grep -Fqx 'Indexed repository: crux_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query crux-ports tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-guix tmux | grep -Fqx 'Indexed repository: guix_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-guix tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query chimera-cports tmux | grep -Fqx 'Indexed repository: chimera_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query chimera-cports tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query kiss tmux | grep -Fqx 'Indexed repository: kiss_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query kiss tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query exherbo tmux | grep -Fqx 'Indexed repository: exherbo_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query exherbo tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query solus tmux | grep -Fqx 'Indexed repository: solus_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query solus tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query mageia tmux | grep -Fqx 'Indexed repository: mageia_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query mageia tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query openmandriva tmux | grep -Fqx 'Indexed repository: openmandriva_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query openmandriva tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query openwrt tmux | grep -Fqx 'Indexed repository: openwrt_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query openwrt tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgsrc tmux | grep -Fqx 'Indexed repository: pkgsrc_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgsrc tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query cachyos wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query cachyos wget | grep -Fqx 'Indexed repository: cachyos_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query endeavouros wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query endeavouros wget | grep -Fqx 'Indexed repository: endeavouros_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query pardus wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query pardus wget | grep -Fqx 'Indexed repository: pardus_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query rpmfusion wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query rpmfusion wget | grep -Fqx 'Indexed repository: rpmfusion_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query fink wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query fink wget | grep -Fqx 'Indexed repository: fink_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query rudix wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query rudix wget | grep -Fqx 'Indexed repository: rudix_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query luarocks wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query luarocks wget | grep -Fqx 'Indexed repository: luarocks_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-ftp make | grep -Fqx 'Listed archive: 4.4.1'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgx-pantry gnu.org~wget | grep -Fqx 'Listed version: 1.22.0'
PATH="$TMP/bin:$PATH" "$BINARY" query flakehub DeterminateSystems~flake-checker | grep -Fqx 'Listed release: 0.2.15'
if PATH="$TMP/bin:$PATH" "$BINARY" query flakehub '../evil' >/dev/null 2>&1; then echo 'invalid flake accepted' >&2; exit 1; fi
# Search results may contain partial matches, but must never resolve them.
if PATH="$TMP/bin:$PATH" "$BINARY" query manjaro missing > "$TMP/pkg-bot-missing.out" 2>&1; then
  echo 'pkg.bot partial match incorrectly accepted' >&2; exit 1
fi
grep -q 'exact package' "$TMP/pkg-bot-missing.out"
# Fully mocked HTTP probes; tests never touch live repository networks.
# Wget mock: deterministic HTTP and transport conditions, no real network.
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
method=GET
for arg do
  [ "$arg" = '--spider' ] && method=HEAD
  case "$arg" in
    --user-agent=*) agent=$(printf '%s' "$arg" | sed 's/^--user-agent=//') ;;
    --server-response) headers=yes ;;
    --https-only) secure=yes ;;
  esac
  url=$arg
done
[ "$agent" = '3pm/0.2 (+https://github.com/Yicket-Industries/3pm)' ] || exit 2
[ "$headers" = yes ] && [ "$secure" = yes ] || exit 2
case "$url" in
  https://crates.io/api/v1/crates/serde|https://registry.npmjs.org/express/latest)
    [ "$method" = GET ] || exit 8 ;;
  https://codeberg.org/guix/guix)
    [ "$method" = HEAD ] || exit 8 ;;
  https://repo.manjaro.org/|https://summer.exherbo.org/repositories/arbor/index.html)
    [ "$method" = HEAD ] || [ "$PROBE_SCENARIO" = head-blocked ] || exit 8 ;;
  *) exit 8 ;;
esac
case "$PROBE_SCENARIO" in
  intermittent)
    if [ ! -f "$PROBE_COUNTER" ]; then
      : > "$PROBE_COUNTER"
      printf '  HTTP/1.1 503 Service Unavailable\n' >&2; exit 8
    fi ;;
  rate-limit) printf '  HTTP/1.1 429 Too Many Requests\n' >&2; exit 8 ;;
  not-found) printf '  HTTP/1.1 404 Not Found\n' >&2; exit 8 ;;
  timeout) exit 4 ;;
  head-blocked)
    if [ "$method" = HEAD ]; then printf '  HTTP/1.1 405 Method Not Allowed\n' >&2; exit 8; fi ;;
esac
printf '  HTTP/1.1 200 OK\n' >&2
SH
chmod +x "$TMP/bin/wget"
for source in manjaro exherbo crates-io npm gnu-guix; do
  PATH="$TMP/bin:$PATH" "$BINARY" probe "$source" | grep -q 'Transport probe: 1/1 reachable'
done
PATH="$TMP/bin:$PATH" "$BINARY" probe npm | grep -Fq 'https://registry.npmjs.org/express/latest'
PATH="$TMP/bin:$PATH" "$BINARY" probe crates-io | grep -Fq 'https://crates.io/api/v1/crates/serde'
PATH="$TMP/bin:$PATH" "$BINARY" probe gnu-guix | grep -Fq 'https://codeberg.org/guix/guix'
"$BINARY" repo gnu-guix | grep -Fq 'URL: https://codeberg.org/guix/guix'
PROBE_COUNTER="$TMP/probe-first" PROBE_SCENARIO=intermittent PATH="$TMP/bin:$PATH" \
  "$BINARY" probe npm > "$TMP/probe-result"
grep -Eq '^npm[[:space:]]+unstable ' "$TMP/probe-result"
grep -Fq 'attempts=2' "$TMP/probe-result"
PROBE_SCENARIO=head-blocked PATH="$TMP/bin:$PATH" "$BINARY" probe manjaro > "$TMP/probe-result"
grep -Fq 'HEAD rejected; GET succeeded' "$TMP/probe-result"
for scenario in rate-limit not-found timeout; do
  if PROBE_SCENARIO="$scenario" PATH="$TMP/bin:$PATH" "$BINARY" probe npm > "$TMP/probe-result"; then
    echo "expected probe failure for $scenario" >&2; exit 1
  fi
  case "$scenario" in
    rate-limit) grep -q rate-limited "$TMP/probe-result" ;;
    not-found) grep -q http-error "$TMP/probe-result" ;;
    timeout) grep -q unreachable "$TMP/probe-result" ;;
  esac
done
# Real GNU Autotools generates this Makefile from Makefile.am.
grep -Eq '^prefix = /usr$' Makefile
grep -Fq 'bindir = ${exec_prefix}/bin' Makefile
grep -q 'THREEPM_DEFAULT_SOURCES' Makefile
# Staged installation must not touch the host operating system.
make -s install DESTDIR="$TMP/stage"
test -x "$TMP/stage/usr/bin/3pm"
test -f "$TMP/stage/usr/share/3pm/sources.tsv"
test -f "$TMP/stage/usr/share/3pm/recipes/tmux.toml"
"$TMP/stage/usr/bin/3pm" --sources "$TMP/stage/usr/share/3pm/sources.tsv" repos --validate | grep -q '50 total'
make -s uninstall DESTDIR="$TMP/stage"
test ! -e "$TMP/stage/usr/bin/3pm"
# Offline end-to-end source installation: pinned archive, make, install and
# unattended mode are tested without modifying the host system.
mkdir -p "$TMP/fixture/demo-1.0" "$TMP/fixture-recipes" "$TMP/home"
cat > "$TMP/fixture/demo-1.0/Makefile" <<'MAKE'
all:
	@printf 'demo compiled\n'
install:
	@mkdir -p "$(PREFIX)/bin"
	@printf '#!/bin/sh\necho 3pm-demo\n' > "$(PREFIX)/bin/demo"
	@chmod 755 "$(PREFIX)/bin/demo"
MAKE
tar -czf "$TMP/demo-source.tar.gz" -C "$TMP/fixture" demo-1.0
checksum=$(python3 - "$TMP/demo-source.tar.gz" <<'PY'
import hashlib,sys
print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())
PY
)
cat > "$TMP/fixture-recipes/demo.toml" <<EOF
[package]
name = "demo"
version = "1.0"
[recipe]
repository = "3pm-test"
revision = 1
[source]
repository = "3pm-test"
origin = "https://example.test/demo"
archive = "https://example.test/demo.tar.gz"
sha256 = "$checksum"
[dependencies]
runtime = []
build = []
[build]
system = "make"
EOF
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
out=
previous=
for arg do
  if [ "$previous" = '--output-document' ]; then out=$arg; fi
  previous=$arg
  url=$arg
done
[ "$url" = 'https://example.test/demo.tar.gz' ] || exit 8
[ -n "$out" ] || exit 2
cp "$THREEPM_TEST_ARCHIVE" "$out"
SH
chmod +x "$TMP/bin/wget"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo
test -x "$TMP/prefix/bin/demo"
test "$("$TMP/prefix/bin/demo")" = 3pm-demo
# Installed receipt should prevent recompiling an identical recipe.
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo > "$TMP/reinstall.log" 2>&1
grep -Fq 'SKIP' "$TMP/reinstall.log"
# Losing a receipt must not force recompilation when a verified worktree exists.
test -n "$(find "$TMP/home/.cache/3pm/build" -name '.3pm-build-ok' -print -quit)"
rm "$TMP/prefix/share/3pm/receipts/demo"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo > "$TMP/reuse.log" 2>&1
grep -Fq 'reusing compiled worktree' "$TMP/reuse.log"
test "$("$TMP/prefix/bin/demo")" = 3pm-demo
# A pinned, platform-matched binary should bypass source building entirely.
os=$(uname -s)
case "$os" in Linux) os=linux ;; Darwin) os=macos ;; esac
arch=$(uname -m)
[ "$arch" = arm64 ] && arch=aarch64
mkdir -p "$TMP/binary-fixture/bin" "$TMP/binary-recipes"
printf '#!/bin/sh\necho 3pm-binary\n' > "$TMP/binary-fixture/bin/bindemo"
chmod +x "$TMP/binary-fixture/bin/bindemo"
tar -czf "$TMP/binary.tar.gz" -C "$TMP/binary-fixture" bin
binary_checksum=$(python3 - "$TMP/binary.tar.gz" <<'PY'
import hashlib,sys
print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())
PY
)
cp "$TMP/fixture-recipes/demo.toml" "$TMP/binary-recipes/demo.toml"
cat >> "$TMP/binary-recipes/demo.toml" <<EOF
[binary]
url = "https://example.test/demo-binary.tar.gz"
sha256 = "$binary_checksum"
os = "$os"
arch = "$arch"
EOF
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
out=;previous=
for arg do
  if [ "$previous" = '--output-document' ]; then out=$arg; fi
  previous=$arg
  url=$arg
done
case "$url" in
  https://example.test/demo-binary.tar.gz) cp "$THREEPM_TEST_BINARY" "$out" ;;
  https://example.test/demo.tar.gz) cp "$THREEPM_TEST_ARCHIVE" "$out" ;;
  *) exit 8 ;;
esac
SH
chmod +x "$TMP/bin/wget"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" THREEPM_TEST_BINARY="$TMP/binary.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/binary-recipes" --prefix "$TMP/binary-prefix" install demo > "$TMP/binary.log" 2>&1
test "$("$TMP/binary-prefix/bin/bindemo")" = 3pm-binary
grep -Fq 'BINARY' "$TMP/binary.log"
# A mismatched pin MUST prevent both downloads being accepted and execution.
mkdir -p "$TMP/invalid-recipes"
sed "s|sha256 = \"$checksum\"|sha256 = \"0000000000000000000000000000000000000000000000000000000000000000\"|" \
  "$TMP/fixture-recipes/demo.toml" > "$TMP/invalid-recipes/demo.toml"
if HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
    "$BINARY" --yes --recipes "$TMP/invalid-recipes" --prefix "$TMP/wrong-prefix" install demo > "$TMP/reject.log" 2>&1; then
  echo "mismatched pinned source hash was accepted" >&2; exit 1
fi
grep -q 'SHA-256 mismatch' "$TMP/reject.log"
test ! -e "$TMP/wrong-prefix/bin/demo"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" fetch demo

echo '3PM C tests: passed'

test "$("$BINARY" version)" = "$("$BINARY" --version)"
python3 tools/bump-version.py --dry-run atomical | grep -q '^0\.2\.1\.0
"$BINARY" --recipes "$ROOT" plan tmux > "$TMP/plan.json"
grep -q '"install_enabled": false' "$TMP/plan.json"
grep -q '"source_repository": "github-releases"' "$TMP/plan.json"
# Recipe parser accepts compiler/configuration options without misparsing them as dependencies.
mkdir -p "$TMP/flag-recipes"
sed '/^system = "autotools"$/a\
configure_args = ["--without-cxx", "--enable-widec"]' "$ROOT/ncurses.toml" > "$TMP/flag-recipes/ncurses.toml"
"$BINARY" --recipes "$TMP/flag-recipes" list | grep -q '^ncurses '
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
if "$BINARY" --recipes "$TMP/missing" plan tmux > /dev/null 2> "$TMP/error"; then
  echo 'expected missing dependency failure' >&2; exit 1
fi
grep -q 'missing dependency' "$TMP/error"

mkdir "$TMP/cycle"
cp "$ROOT/tmux.toml" "$TMP/cycle/tmux.toml"
cp "$ROOT/libevent.toml" "$TMP/cycle/libevent.toml"
cp "$ROOT/make.toml" "$TMP/cycle/make.toml"
cp "$ROOT/ncurses.toml" "$TMP/cycle/ncurses.toml"
sed 's/runtime = \[\]/runtime = ["tmux"]/' "$ROOT/libevent.toml" > "$TMP/cycle/libevent.toml"
if "$BINARY" --recipes "$TMP/cycle" plan tmux > /dev/null 2> "$TMP/error"; then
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

# Deterministic network adapter tests with a curl mock.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
for arg do
  [ "$arg" = '--server-response' ] && probe_mode=yes
  url=$arg
done
if [ "${probe_mode:-}" = yes ]; then
  case "$url" in
    https://aur.archlinux.org) printf '  HTTP/1.1 200 OK\n' >&2; exit 0 ;;
    *) exit 8 ;;
  esac
fi
case "$url" in
  'https://pypi.org/pypi/requests/json') printf '%b' '{"info":{"version":"2.32.5"}}' ;;
  'https://crates.io/api/v1/crates/serde') printf '%b' '{"crate":{"newest_version":"1.0.228"}}' ;;
  'https://registry.npmjs.org/express/latest') printf '%b' '{"version":"5.1.0"}' ;;
  'https://rubygems.org/api/v1/gems/rails.json') printf '%b' '{"version":"8.0.2"}' ;;
  'https://formulae.brew.sh/api/formula/wget.json') printf '%b' '{"versions":{"stable":"1.25.0"}}' ;;
  'https://formulae.brew.sh/api/cask/firefox.json') printf '%b' '{"version":"145.0"}' ;;
  'https://aur.archlinux.org/rpc/v5/info/yay') printf '%b' '{"results":[{"Version":"12.5.2-1"}]}' ;;
  'https://archlinux.org/packages/search/json/?name=tmux') printf '%b' '{"results":[{"pkgver":"3.6a"}]}' ;;
  'https://sources.debian.org/api/src/tmux/') printf '%b' '{"versions":[{"version":"3.5a-3"}]}' ;;
  'https://ports.macports.org/api/v1/ports/tmux/') printf '%b' '{"version":"3.8"}' ;;
  'https://fastapi.metacpan.org/v1/release/Moose') printf '%b' '{"version":"2.2207"}' ;;
  'https://search.maven.org/solrsearch/select?q=g%3A%22org.apache.commons%22%20AND%20a%3A%22commons-lang3%22&rows=1&wt=json') printf '%b' '{"response":{"docs":[{"latestVersion":"3.18.0"}]}}' ;;
  'https://api.anaconda.org/package/conda-forge/numpy') printf '%b' '{"latest_version":"2.4.0"}' ;;
  'https://api.launchpad.net/1.0/ubuntu/+archive/primary?ws.op=getPublishedSources&source_name=tmux&exact_match=true') printf '%b' '{"entries":[{"source_package_version":"3.5a-1ubuntu1"}]}' ;;
  'https://raw.githubusercontent.com/void-linux/void-packages/master/srcpkgs/tmux/template') printf '%b' 'pkgname=tmux\nversion=3.8\n' ;;
  'https://raw.githubusercontent.com/spack/spack-packages/develop/repos/spack_repo/builtin/packages/zlib/package.py') printf '%b' 'class Zlib(Package):\n    version("develop", branch="main")\n    version("1.3.1", sha256="abcd")\n' ;;
  'https://gitlab.gnome.org/api/v4/projects/GNOME%2Fgtk/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%b' '[{"name":"4.18.0"}]' ;;
  'https://gitlab.xfce.org/api/v4/projects/xfce%2Fxfce4-panel/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%b' '[{"name":"xfce4-panel-4.20.0"}]' ;;
  'https://pkg.bot/api/repos/nix_unstable/packages?name=tmux') printf '%b' '{"data":[{"repo":"nix_unstable","slug":"tmuxp","version":"9999"},{"repo":"nix_unstable","slug":"tmux","version":"3.6a"},{"repo":"not_nix_unstable","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/gentoo/packages?name=app-misc~2Ftmux') printf '%b' '{"data":[{"repo":"gentoo","slug":"app-misc~2Ftmuxp","version":"9999"},{"repo":"gentoo","slug":"app-misc~2Ftmux","version":"3.6a"},{"repo":"not_gentoo","slug":"app-misc~2Ftmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/alpine_edge/packages?name=tmux') printf '%b' '{"data":[{"repo":"alpine_edge","slug":"tmuxp","version":"9999"},{"repo":"alpine_edge","slug":"tmux","version":"3.6a"},{"repo":"not_alpine_edge","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/fedora_44/packages?name=tmux') printf '%b' '{"data":[{"repo":"fedora_44","slug":"tmuxp","version":"9999"},{"repo":"fedora_44","slug":"tmux","version":"3.6a"},{"repo":"not_fedora_44","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/opensuse_tumbleweed/packages?name=tmux') printf '%b' '{"data":[{"repo":"opensuse_tumbleweed","slug":"tmuxp","version":"9999"},{"repo":"opensuse_tumbleweed","slug":"tmux","version":"3.6a"},{"repo":"not_opensuse_tumbleweed","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/slackbuilds/packages?name=tmux') printf '%b' '{"data":[{"repo":"slackbuilds","slug":"tmuxp","version":"9999"},{"repo":"slackbuilds","slug":"tmux","version":"3.6a"},{"repo":"not_slackbuilds","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/artix/packages?name=tmux') printf '%b' '{"data":[{"repo":"artix","slug":"tmuxp","version":"9999"},{"repo":"artix","slug":"tmux","version":"3.6a"},{"repo":"not_artix","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/manjaro_stable/packages?name=tmux') printf '%b' '{"data":[{"repo":"manjaro_stable","slug":"tmuxp","version":"9999"},{"repo":"manjaro_stable","slug":"tmux","version":"3.8-1"},{"repo":"not_manjaro_stable","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/kali_rolling/packages?name=tmux') printf '%b' '{"data":[{"repo":"kali_rolling","slug":"tmuxp","version":"9999"},{"repo":"kali_rolling","slug":"tmux","version":"3.6a"},{"repo":"not_kali_rolling","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/parrot/packages?name=tmux') printf '%b' '{"data":[{"repo":"parrot","slug":"tmuxp","version":"9999"},{"repo":"parrot","slug":"tmux","version":"3.6a"},{"repo":"not_parrot","slug":"tmux","version":"8888"}]}' ;;
  'https://invent.kde.org/api/v4/projects/plasma%2Fplasma-desktop/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%s' '[{"name":"6.6.2"}]' ;;
  'https://www.kernel.org/releases.json') printf '%s' '{"releases":[{"moniker":"mainline","version":"7.4-rc7"},{"moniker":"stable","version":"7.3.9"},{"moniker":"longterm","version":"6.18.68"}],"latest_stable":{"version":"7.3.9"}}' ;;
  'https://repology.org/api/v1/project/tmux') printf '%s' '[{"repo":"crux_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"guix_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"chimera_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"kiss_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"exherbo_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"solus_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"mageia_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"openmandriva_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"openwrt_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"pkgsrc_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"}]' ;;
  'https://repology.org/api/v1/project/wget') printf '%s' '[{"repo":"cachyos_stable","version":"1.2.3"},{"repo":"endeavouros_stable","version":"1.2.3"},{"repo":"pardus_stable","version":"1.2.3"},{"repo":"rpmfusion_stable","version":"1.2.3"},{"repo":"fink_stable","version":"1.2.3"},{"repo":"rudix_stable","version":"1.2.3"},{"repo":"luarocks_stable","version":"1.2.3"}]' ;;
  'https://ftp.gnu.org/gnu/make/') printf '%s' '<a href="make-4.4.1.tar.gz">make-4.4.1.tar.gz</a>' ;;
  'https://dist.pkgx.dev/gnu.org/wget/versions.txt') printf '1.21.0\n1.22.0\n' ;;
  'https://api.flakehub.com/f/DeterminateSystems/flake-checker/releases') printf '%s' '[{"version":"0.2.15"},{"version":"0.2.14"}]' ;;
  'https://pkg.bot/api/repos/manjaro_stable/packages?name=missing') printf '%s' '{"data":[{"repo":"manjaro_stable","slug":"missing-extra","version":"100"}]}' ;;
  'https://repo.manjaro.org/') exit 0 ;;
  'https://summer.exherbo.org/repositories/arbor/index.html') exit 0 ;;
  'https://aur.archlinux.org') exit 0 ;;
  *) printf 'Unexpected mock URL: %s\n' "$url" >&2; exit 22 ;;
esac
SH
chmod +x "$TMP/bin/wget"
PATH="$TMP/bin:$PATH" "$BINARY" query 'pypi' 'requests' | grep -Fqx 'Latest: 2.32.5'
PATH="$TMP/bin:$PATH" "$BINARY" query 'crates-io' 'serde' | grep -Fqx 'Latest: 1.0.228'
PATH="$TMP/bin:$PATH" "$BINARY" query 'npm' 'express' | grep -Fqx 'Latest: 5.1.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'rubygems' 'rails' | grep -Fqx 'Latest: 8.0.2'
PATH="$TMP/bin:$PATH" "$BINARY" query 'homebrew-core' 'wget' | grep -Fqx 'Latest: 1.25.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'homebrew-cask' 'firefox' | grep -Fqx 'Latest: 145.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'arch-aur' 'yay' | grep -Fqx 'Latest: 12.5.2-1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'arch-official' 'tmux' | grep -Fqx 'Latest: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'debian' 'tmux' | grep -Fqx 'Latest: 3.5a-3'
PATH="$TMP/bin:$PATH" "$BINARY" query 'macports' 'tmux' | grep -Fqx 'Latest: 3.8'
PATH="$TMP/bin:$PATH" "$BINARY" query 'cpan' 'Moose' | grep -Fqx 'Latest: 2.2207'
PATH="$TMP/bin:$PATH" "$BINARY" query 'maven-central' 'org.apache.commons:commons-lang3' | grep -Fqx 'Latest: 3.18.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'conda-forge' 'numpy' | grep -Fqx 'Latest: 2.4.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'ubuntu' 'tmux' | grep -Fqx 'Latest: 3.5a-1ubuntu1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'void-packages' 'tmux' | grep -Fqx 'Latest: 3.8'
PATH="$TMP/bin:$PATH" "$BINARY" query 'spack' 'zlib' | grep -Fqx 'Declared version: 1.3.1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'gnome' 'gtk' | grep -Fqx 'Recently updated tag: 4.18.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'xfce' 'xfce4-panel' | grep -Fqx 'Recently updated tag: xfce4-panel-4.20.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'nixpkgs' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'gentoo' 'app-misc~2Ftmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'alpine-aports' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'fedora' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'opensuse' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'slackbuilds' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'artix' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'manjaro' 'tmux' | grep -Fqx 'Indexed version: 3.8-1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'kali' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'parrot' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package accepted' >&2; exit 1
fi
# Every registered source is metadata-enabled now; unknown sources must fail.
if PATH="$TMP/bin:$PATH" "$BINARY" query nonexistent-source tmux >/dev/null 2>&1; then
  echo 'unregistered source incorrectly accepted' >&2; exit 1
fi
PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
PATH="$TMP/bin:$PATH" "$BINARY" query kde plasma-desktop | grep -Fqx 'Recently updated tag: 6.6.2'
PATH="$TMP/bin:$PATH" "$BINARY" query kernel-org stable | grep -Fqx 'Latest: 7.3.9'
PATH="$TMP/bin:$PATH" "$BINARY" query kernel-org mainline | grep -Fqx 'Latest: 7.4-rc7'
PATH="$TMP/bin:$PATH" "$BINARY" query crux-ports tmux | grep -Fqx 'Indexed repository: crux_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query crux-ports tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-guix tmux | grep -Fqx 'Indexed repository: guix_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-guix tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query chimera-cports tmux | grep -Fqx 'Indexed repository: chimera_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query chimera-cports tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query kiss tmux | grep -Fqx 'Indexed repository: kiss_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query kiss tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query exherbo tmux | grep -Fqx 'Indexed repository: exherbo_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query exherbo tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query solus tmux | grep -Fqx 'Indexed repository: solus_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query solus tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query mageia tmux | grep -Fqx 'Indexed repository: mageia_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query mageia tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query openmandriva tmux | grep -Fqx 'Indexed repository: openmandriva_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query openmandriva tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query openwrt tmux | grep -Fqx 'Indexed repository: openwrt_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query openwrt tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgsrc tmux | grep -Fqx 'Indexed repository: pkgsrc_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgsrc tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query cachyos wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query cachyos wget | grep -Fqx 'Indexed repository: cachyos_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query endeavouros wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query endeavouros wget | grep -Fqx 'Indexed repository: endeavouros_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query pardus wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query pardus wget | grep -Fqx 'Indexed repository: pardus_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query rpmfusion wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query rpmfusion wget | grep -Fqx 'Indexed repository: rpmfusion_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query fink wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query fink wget | grep -Fqx 'Indexed repository: fink_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query rudix wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query rudix wget | grep -Fqx 'Indexed repository: rudix_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query luarocks wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query luarocks wget | grep -Fqx 'Indexed repository: luarocks_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-ftp make | grep -Fqx 'Listed archive: 4.4.1'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgx-pantry gnu.org~wget | grep -Fqx 'Listed version: 1.22.0'
PATH="$TMP/bin:$PATH" "$BINARY" query flakehub DeterminateSystems~flake-checker | grep -Fqx 'Listed release: 0.2.15'
if PATH="$TMP/bin:$PATH" "$BINARY" query flakehub '../evil' >/dev/null 2>&1; then echo 'invalid flake accepted' >&2; exit 1; fi
# Search results may contain partial matches, but must never resolve them.
if PATH="$TMP/bin:$PATH" "$BINARY" query manjaro missing > "$TMP/pkg-bot-missing.out" 2>&1; then
  echo 'pkg.bot partial match incorrectly accepted' >&2; exit 1
fi
grep -q 'exact package' "$TMP/pkg-bot-missing.out"
# Fully mocked HTTP probes; tests never touch live repository networks.
# Wget mock: deterministic HTTP and transport conditions, no real network.
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
method=GET
for arg do
  [ "$arg" = '--spider' ] && method=HEAD
  case "$arg" in
    --user-agent=*) agent=$(printf '%s' "$arg" | sed 's/^--user-agent=//') ;;
    --server-response) headers=yes ;;
    --https-only) secure=yes ;;
  esac
  url=$arg
done
[ "$agent" = '3pm/0.2 (+https://github.com/Yicket-Industries/3pm)' ] || exit 2
[ "$headers" = yes ] && [ "$secure" = yes ] || exit 2
case "$url" in
  https://crates.io/api/v1/crates/serde|https://registry.npmjs.org/express/latest)
    [ "$method" = GET ] || exit 8 ;;
  https://codeberg.org/guix/guix)
    [ "$method" = HEAD ] || exit 8 ;;
  https://repo.manjaro.org/|https://summer.exherbo.org/repositories/arbor/index.html)
    [ "$method" = HEAD ] || [ "$PROBE_SCENARIO" = head-blocked ] || exit 8 ;;
  *) exit 8 ;;
esac
case "$PROBE_SCENARIO" in
  intermittent)
    if [ ! -f "$PROBE_COUNTER" ]; then
      : > "$PROBE_COUNTER"
      printf '  HTTP/1.1 503 Service Unavailable\n' >&2; exit 8
    fi ;;
  rate-limit) printf '  HTTP/1.1 429 Too Many Requests\n' >&2; exit 8 ;;
  not-found) printf '  HTTP/1.1 404 Not Found\n' >&2; exit 8 ;;
  timeout) exit 4 ;;
  head-blocked)
    if [ "$method" = HEAD ]; then printf '  HTTP/1.1 405 Method Not Allowed\n' >&2; exit 8; fi ;;
esac
printf '  HTTP/1.1 200 OK\n' >&2
SH
chmod +x "$TMP/bin/wget"
for source in manjaro exherbo crates-io npm gnu-guix; do
  PATH="$TMP/bin:$PATH" "$BINARY" probe "$source" | grep -q 'Transport probe: 1/1 reachable'
done
PATH="$TMP/bin:$PATH" "$BINARY" probe npm | grep -Fq 'https://registry.npmjs.org/express/latest'
PATH="$TMP/bin:$PATH" "$BINARY" probe crates-io | grep -Fq 'https://crates.io/api/v1/crates/serde'
PATH="$TMP/bin:$PATH" "$BINARY" probe gnu-guix | grep -Fq 'https://codeberg.org/guix/guix'
"$BINARY" repo gnu-guix | grep -Fq 'URL: https://codeberg.org/guix/guix'
PROBE_COUNTER="$TMP/probe-first" PROBE_SCENARIO=intermittent PATH="$TMP/bin:$PATH" \
  "$BINARY" probe npm > "$TMP/probe-result"
grep -Eq '^npm[[:space:]]+unstable ' "$TMP/probe-result"
grep -Fq 'attempts=2' "$TMP/probe-result"
PROBE_SCENARIO=head-blocked PATH="$TMP/bin:$PATH" "$BINARY" probe manjaro > "$TMP/probe-result"
grep -Fq 'HEAD rejected; GET succeeded' "$TMP/probe-result"
for scenario in rate-limit not-found timeout; do
  if PROBE_SCENARIO="$scenario" PATH="$TMP/bin:$PATH" "$BINARY" probe npm > "$TMP/probe-result"; then
    echo "expected probe failure for $scenario" >&2; exit 1
  fi
  case "$scenario" in
    rate-limit) grep -q rate-limited "$TMP/probe-result" ;;
    not-found) grep -q http-error "$TMP/probe-result" ;;
    timeout) grep -q unreachable "$TMP/probe-result" ;;
  esac
done
# Real GNU Autotools generates this Makefile from Makefile.am.
grep -Eq '^prefix = /usr$' Makefile
grep -Fq 'bindir = ${exec_prefix}/bin' Makefile
grep -q 'THREEPM_DEFAULT_SOURCES' Makefile
# Staged installation must not touch the host operating system.
make -s install DESTDIR="$TMP/stage"
test -x "$TMP/stage/usr/bin/3pm"
test -f "$TMP/stage/usr/share/3pm/sources.tsv"
test -f "$TMP/stage/usr/share/3pm/recipes/tmux.toml"
"$TMP/stage/usr/bin/3pm" --sources "$TMP/stage/usr/share/3pm/sources.tsv" repos --validate | grep -q '50 total'
make -s uninstall DESTDIR="$TMP/stage"
test ! -e "$TMP/stage/usr/bin/3pm"
# Offline end-to-end source installation: pinned archive, make, install and
# unattended mode are tested without modifying the host system.
mkdir -p "$TMP/fixture/demo-1.0" "$TMP/fixture-recipes" "$TMP/home"
cat > "$TMP/fixture/demo-1.0/Makefile" <<'MAKE'
all:
	@printf 'demo compiled\n'
install:
	@mkdir -p "$(PREFIX)/bin"
	@printf '#!/bin/sh\necho 3pm-demo\n' > "$(PREFIX)/bin/demo"
	@chmod 755 "$(PREFIX)/bin/demo"
MAKE
tar -czf "$TMP/demo-source.tar.gz" -C "$TMP/fixture" demo-1.0
checksum=$(python3 - "$TMP/demo-source.tar.gz" <<'PY'
import hashlib,sys
print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())
PY
)
cat > "$TMP/fixture-recipes/demo.toml" <<EOF
[package]
name = "demo"
version = "1.0"
[recipe]
repository = "3pm-test"
revision = 1
[source]
repository = "3pm-test"
origin = "https://example.test/demo"
archive = "https://example.test/demo.tar.gz"
sha256 = "$checksum"
[dependencies]
runtime = []
build = []
[build]
system = "make"
EOF
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
out=
previous=
for arg do
  if [ "$previous" = '--output-document' ]; then out=$arg; fi
  previous=$arg
  url=$arg
done
[ "$url" = 'https://example.test/demo.tar.gz' ] || exit 8
[ -n "$out" ] || exit 2
cp "$THREEPM_TEST_ARCHIVE" "$out"
SH
chmod +x "$TMP/bin/wget"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo
test -x "$TMP/prefix/bin/demo"
test "$("$TMP/prefix/bin/demo")" = 3pm-demo
# Installed receipt should prevent recompiling an identical recipe.
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo > "$TMP/reinstall.log" 2>&1
grep -Fq 'SKIP' "$TMP/reinstall.log"
# Losing a receipt must not force recompilation when a verified worktree exists.
test -n "$(find "$TMP/home/.cache/3pm/build" -name '.3pm-build-ok' -print -quit)"
rm "$TMP/prefix/share/3pm/receipts/demo"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo > "$TMP/reuse.log" 2>&1
grep -Fq 'reusing compiled worktree' "$TMP/reuse.log"
test "$("$TMP/prefix/bin/demo")" = 3pm-demo
# A pinned, platform-matched binary should bypass source building entirely.
os=$(uname -s)
case "$os" in Linux) os=linux ;; Darwin) os=macos ;; esac
arch=$(uname -m)
[ "$arch" = arm64 ] && arch=aarch64
mkdir -p "$TMP/binary-fixture/bin" "$TMP/binary-recipes"
printf '#!/bin/sh\necho 3pm-binary\n' > "$TMP/binary-fixture/bin/bindemo"
chmod +x "$TMP/binary-fixture/bin/bindemo"
tar -czf "$TMP/binary.tar.gz" -C "$TMP/binary-fixture" bin
binary_checksum=$(python3 - "$TMP/binary.tar.gz" <<'PY'
import hashlib,sys
print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())
PY
)
cp "$TMP/fixture-recipes/demo.toml" "$TMP/binary-recipes/demo.toml"
cat >> "$TMP/binary-recipes/demo.toml" <<EOF
[binary]
url = "https://example.test/demo-binary.tar.gz"
sha256 = "$binary_checksum"
os = "$os"
arch = "$arch"
EOF
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
out=;previous=
for arg do
  if [ "$previous" = '--output-document' ]; then out=$arg; fi
  previous=$arg
  url=$arg
done
case "$url" in
  https://example.test/demo-binary.tar.gz) cp "$THREEPM_TEST_BINARY" "$out" ;;
  https://example.test/demo.tar.gz) cp "$THREEPM_TEST_ARCHIVE" "$out" ;;
  *) exit 8 ;;
esac
SH
chmod +x "$TMP/bin/wget"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" THREEPM_TEST_BINARY="$TMP/binary.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/binary-recipes" --prefix "$TMP/binary-prefix" install demo > "$TMP/binary.log" 2>&1
test "$("$TMP/binary-prefix/bin/bindemo")" = 3pm-binary
grep -Fq 'BINARY' "$TMP/binary.log"
# A mismatched pin MUST prevent both downloads being accepted and execution.
mkdir -p "$TMP/invalid-recipes"
sed "s|sha256 = \"$checksum\"|sha256 = \"0000000000000000000000000000000000000000000000000000000000000000\"|" \
  "$TMP/fixture-recipes/demo.toml" > "$TMP/invalid-recipes/demo.toml"
if HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
    "$BINARY" --yes --recipes "$TMP/invalid-recipes" --prefix "$TMP/wrong-prefix" install demo > "$TMP/reject.log" 2>&1; then
  echo "mismatched pinned source hash was accepted" >&2; exit 1
fi
grep -q 'SHA-256 mismatch' "$TMP/reject.log"
test ! -e "$TMP/wrong-prefix/bin/demo"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" fetch demo

echo '3PM C tests: passed'

python3 tools/bump-version.py --dry-run noncode | grep -q '^0\.2\.0\.1
"$BINARY" --recipes "$ROOT" plan tmux > "$TMP/plan.json"
grep -q '"install_enabled": false' "$TMP/plan.json"
grep -q '"source_repository": "github-releases"' "$TMP/plan.json"
# Recipe parser accepts compiler/configuration options without misparsing them as dependencies.
mkdir -p "$TMP/flag-recipes"
sed '/^system = "autotools"$/a\
configure_args = ["--without-cxx", "--enable-widec"]' "$ROOT/ncurses.toml" > "$TMP/flag-recipes/ncurses.toml"
"$BINARY" --recipes "$TMP/flag-recipes" list | grep -q '^ncurses '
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
if "$BINARY" --recipes "$TMP/missing" plan tmux > /dev/null 2> "$TMP/error"; then
  echo 'expected missing dependency failure' >&2; exit 1
fi
grep -q 'missing dependency' "$TMP/error"

mkdir "$TMP/cycle"
cp "$ROOT/tmux.toml" "$TMP/cycle/tmux.toml"
cp "$ROOT/libevent.toml" "$TMP/cycle/libevent.toml"
cp "$ROOT/make.toml" "$TMP/cycle/make.toml"
cp "$ROOT/ncurses.toml" "$TMP/cycle/ncurses.toml"
sed 's/runtime = \[\]/runtime = ["tmux"]/' "$ROOT/libevent.toml" > "$TMP/cycle/libevent.toml"
if "$BINARY" --recipes "$TMP/cycle" plan tmux > /dev/null 2> "$TMP/error"; then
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

# Deterministic network adapter tests with a curl mock.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
for arg do
  [ "$arg" = '--server-response' ] && probe_mode=yes
  url=$arg
done
if [ "${probe_mode:-}" = yes ]; then
  case "$url" in
    https://aur.archlinux.org) printf '  HTTP/1.1 200 OK\n' >&2; exit 0 ;;
    *) exit 8 ;;
  esac
fi
case "$url" in
  'https://pypi.org/pypi/requests/json') printf '%b' '{"info":{"version":"2.32.5"}}' ;;
  'https://crates.io/api/v1/crates/serde') printf '%b' '{"crate":{"newest_version":"1.0.228"}}' ;;
  'https://registry.npmjs.org/express/latest') printf '%b' '{"version":"5.1.0"}' ;;
  'https://rubygems.org/api/v1/gems/rails.json') printf '%b' '{"version":"8.0.2"}' ;;
  'https://formulae.brew.sh/api/formula/wget.json') printf '%b' '{"versions":{"stable":"1.25.0"}}' ;;
  'https://formulae.brew.sh/api/cask/firefox.json') printf '%b' '{"version":"145.0"}' ;;
  'https://aur.archlinux.org/rpc/v5/info/yay') printf '%b' '{"results":[{"Version":"12.5.2-1"}]}' ;;
  'https://archlinux.org/packages/search/json/?name=tmux') printf '%b' '{"results":[{"pkgver":"3.6a"}]}' ;;
  'https://sources.debian.org/api/src/tmux/') printf '%b' '{"versions":[{"version":"3.5a-3"}]}' ;;
  'https://ports.macports.org/api/v1/ports/tmux/') printf '%b' '{"version":"3.8"}' ;;
  'https://fastapi.metacpan.org/v1/release/Moose') printf '%b' '{"version":"2.2207"}' ;;
  'https://search.maven.org/solrsearch/select?q=g%3A%22org.apache.commons%22%20AND%20a%3A%22commons-lang3%22&rows=1&wt=json') printf '%b' '{"response":{"docs":[{"latestVersion":"3.18.0"}]}}' ;;
  'https://api.anaconda.org/package/conda-forge/numpy') printf '%b' '{"latest_version":"2.4.0"}' ;;
  'https://api.launchpad.net/1.0/ubuntu/+archive/primary?ws.op=getPublishedSources&source_name=tmux&exact_match=true') printf '%b' '{"entries":[{"source_package_version":"3.5a-1ubuntu1"}]}' ;;
  'https://raw.githubusercontent.com/void-linux/void-packages/master/srcpkgs/tmux/template') printf '%b' 'pkgname=tmux\nversion=3.8\n' ;;
  'https://raw.githubusercontent.com/spack/spack-packages/develop/repos/spack_repo/builtin/packages/zlib/package.py') printf '%b' 'class Zlib(Package):\n    version("develop", branch="main")\n    version("1.3.1", sha256="abcd")\n' ;;
  'https://gitlab.gnome.org/api/v4/projects/GNOME%2Fgtk/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%b' '[{"name":"4.18.0"}]' ;;
  'https://gitlab.xfce.org/api/v4/projects/xfce%2Fxfce4-panel/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%b' '[{"name":"xfce4-panel-4.20.0"}]' ;;
  'https://pkg.bot/api/repos/nix_unstable/packages?name=tmux') printf '%b' '{"data":[{"repo":"nix_unstable","slug":"tmuxp","version":"9999"},{"repo":"nix_unstable","slug":"tmux","version":"3.6a"},{"repo":"not_nix_unstable","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/gentoo/packages?name=app-misc~2Ftmux') printf '%b' '{"data":[{"repo":"gentoo","slug":"app-misc~2Ftmuxp","version":"9999"},{"repo":"gentoo","slug":"app-misc~2Ftmux","version":"3.6a"},{"repo":"not_gentoo","slug":"app-misc~2Ftmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/alpine_edge/packages?name=tmux') printf '%b' '{"data":[{"repo":"alpine_edge","slug":"tmuxp","version":"9999"},{"repo":"alpine_edge","slug":"tmux","version":"3.6a"},{"repo":"not_alpine_edge","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/fedora_44/packages?name=tmux') printf '%b' '{"data":[{"repo":"fedora_44","slug":"tmuxp","version":"9999"},{"repo":"fedora_44","slug":"tmux","version":"3.6a"},{"repo":"not_fedora_44","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/opensuse_tumbleweed/packages?name=tmux') printf '%b' '{"data":[{"repo":"opensuse_tumbleweed","slug":"tmuxp","version":"9999"},{"repo":"opensuse_tumbleweed","slug":"tmux","version":"3.6a"},{"repo":"not_opensuse_tumbleweed","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/slackbuilds/packages?name=tmux') printf '%b' '{"data":[{"repo":"slackbuilds","slug":"tmuxp","version":"9999"},{"repo":"slackbuilds","slug":"tmux","version":"3.6a"},{"repo":"not_slackbuilds","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/artix/packages?name=tmux') printf '%b' '{"data":[{"repo":"artix","slug":"tmuxp","version":"9999"},{"repo":"artix","slug":"tmux","version":"3.6a"},{"repo":"not_artix","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/manjaro_stable/packages?name=tmux') printf '%b' '{"data":[{"repo":"manjaro_stable","slug":"tmuxp","version":"9999"},{"repo":"manjaro_stable","slug":"tmux","version":"3.8-1"},{"repo":"not_manjaro_stable","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/kali_rolling/packages?name=tmux') printf '%b' '{"data":[{"repo":"kali_rolling","slug":"tmuxp","version":"9999"},{"repo":"kali_rolling","slug":"tmux","version":"3.6a"},{"repo":"not_kali_rolling","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/parrot/packages?name=tmux') printf '%b' '{"data":[{"repo":"parrot","slug":"tmuxp","version":"9999"},{"repo":"parrot","slug":"tmux","version":"3.6a"},{"repo":"not_parrot","slug":"tmux","version":"8888"}]}' ;;
  'https://invent.kde.org/api/v4/projects/plasma%2Fplasma-desktop/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%s' '[{"name":"6.6.2"}]' ;;
  'https://www.kernel.org/releases.json') printf '%s' '{"releases":[{"moniker":"mainline","version":"7.4-rc7"},{"moniker":"stable","version":"7.3.9"},{"moniker":"longterm","version":"6.18.68"}],"latest_stable":{"version":"7.3.9"}}' ;;
  'https://repology.org/api/v1/project/tmux') printf '%s' '[{"repo":"crux_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"guix_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"chimera_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"kiss_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"exherbo_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"solus_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"mageia_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"openmandriva_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"openwrt_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"pkgsrc_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"}]' ;;
  'https://repology.org/api/v1/project/wget') printf '%s' '[{"repo":"cachyos_stable","version":"1.2.3"},{"repo":"endeavouros_stable","version":"1.2.3"},{"repo":"pardus_stable","version":"1.2.3"},{"repo":"rpmfusion_stable","version":"1.2.3"},{"repo":"fink_stable","version":"1.2.3"},{"repo":"rudix_stable","version":"1.2.3"},{"repo":"luarocks_stable","version":"1.2.3"}]' ;;
  'https://ftp.gnu.org/gnu/make/') printf '%s' '<a href="make-4.4.1.tar.gz">make-4.4.1.tar.gz</a>' ;;
  'https://dist.pkgx.dev/gnu.org/wget/versions.txt') printf '1.21.0\n1.22.0\n' ;;
  'https://api.flakehub.com/f/DeterminateSystems/flake-checker/releases') printf '%s' '[{"version":"0.2.15"},{"version":"0.2.14"}]' ;;
  'https://pkg.bot/api/repos/manjaro_stable/packages?name=missing') printf '%s' '{"data":[{"repo":"manjaro_stable","slug":"missing-extra","version":"100"}]}' ;;
  'https://repo.manjaro.org/') exit 0 ;;
  'https://summer.exherbo.org/repositories/arbor/index.html') exit 0 ;;
  'https://aur.archlinux.org') exit 0 ;;
  *) printf 'Unexpected mock URL: %s\n' "$url" >&2; exit 22 ;;
esac
SH
chmod +x "$TMP/bin/wget"
PATH="$TMP/bin:$PATH" "$BINARY" query 'pypi' 'requests' | grep -Fqx 'Latest: 2.32.5'
PATH="$TMP/bin:$PATH" "$BINARY" query 'crates-io' 'serde' | grep -Fqx 'Latest: 1.0.228'
PATH="$TMP/bin:$PATH" "$BINARY" query 'npm' 'express' | grep -Fqx 'Latest: 5.1.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'rubygems' 'rails' | grep -Fqx 'Latest: 8.0.2'
PATH="$TMP/bin:$PATH" "$BINARY" query 'homebrew-core' 'wget' | grep -Fqx 'Latest: 1.25.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'homebrew-cask' 'firefox' | grep -Fqx 'Latest: 145.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'arch-aur' 'yay' | grep -Fqx 'Latest: 12.5.2-1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'arch-official' 'tmux' | grep -Fqx 'Latest: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'debian' 'tmux' | grep -Fqx 'Latest: 3.5a-3'
PATH="$TMP/bin:$PATH" "$BINARY" query 'macports' 'tmux' | grep -Fqx 'Latest: 3.8'
PATH="$TMP/bin:$PATH" "$BINARY" query 'cpan' 'Moose' | grep -Fqx 'Latest: 2.2207'
PATH="$TMP/bin:$PATH" "$BINARY" query 'maven-central' 'org.apache.commons:commons-lang3' | grep -Fqx 'Latest: 3.18.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'conda-forge' 'numpy' | grep -Fqx 'Latest: 2.4.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'ubuntu' 'tmux' | grep -Fqx 'Latest: 3.5a-1ubuntu1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'void-packages' 'tmux' | grep -Fqx 'Latest: 3.8'
PATH="$TMP/bin:$PATH" "$BINARY" query 'spack' 'zlib' | grep -Fqx 'Declared version: 1.3.1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'gnome' 'gtk' | grep -Fqx 'Recently updated tag: 4.18.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'xfce' 'xfce4-panel' | grep -Fqx 'Recently updated tag: xfce4-panel-4.20.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'nixpkgs' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'gentoo' 'app-misc~2Ftmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'alpine-aports' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'fedora' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'opensuse' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'slackbuilds' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'artix' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'manjaro' 'tmux' | grep -Fqx 'Indexed version: 3.8-1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'kali' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'parrot' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package accepted' >&2; exit 1
fi
# Every registered source is metadata-enabled now; unknown sources must fail.
if PATH="$TMP/bin:$PATH" "$BINARY" query nonexistent-source tmux >/dev/null 2>&1; then
  echo 'unregistered source incorrectly accepted' >&2; exit 1
fi
PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
PATH="$TMP/bin:$PATH" "$BINARY" query kde plasma-desktop | grep -Fqx 'Recently updated tag: 6.6.2'
PATH="$TMP/bin:$PATH" "$BINARY" query kernel-org stable | grep -Fqx 'Latest: 7.3.9'
PATH="$TMP/bin:$PATH" "$BINARY" query kernel-org mainline | grep -Fqx 'Latest: 7.4-rc7'
PATH="$TMP/bin:$PATH" "$BINARY" query crux-ports tmux | grep -Fqx 'Indexed repository: crux_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query crux-ports tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-guix tmux | grep -Fqx 'Indexed repository: guix_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-guix tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query chimera-cports tmux | grep -Fqx 'Indexed repository: chimera_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query chimera-cports tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query kiss tmux | grep -Fqx 'Indexed repository: kiss_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query kiss tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query exherbo tmux | grep -Fqx 'Indexed repository: exherbo_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query exherbo tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query solus tmux | grep -Fqx 'Indexed repository: solus_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query solus tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query mageia tmux | grep -Fqx 'Indexed repository: mageia_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query mageia tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query openmandriva tmux | grep -Fqx 'Indexed repository: openmandriva_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query openmandriva tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query openwrt tmux | grep -Fqx 'Indexed repository: openwrt_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query openwrt tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgsrc tmux | grep -Fqx 'Indexed repository: pkgsrc_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgsrc tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query cachyos wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query cachyos wget | grep -Fqx 'Indexed repository: cachyos_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query endeavouros wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query endeavouros wget | grep -Fqx 'Indexed repository: endeavouros_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query pardus wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query pardus wget | grep -Fqx 'Indexed repository: pardus_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query rpmfusion wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query rpmfusion wget | grep -Fqx 'Indexed repository: rpmfusion_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query fink wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query fink wget | grep -Fqx 'Indexed repository: fink_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query rudix wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query rudix wget | grep -Fqx 'Indexed repository: rudix_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query luarocks wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query luarocks wget | grep -Fqx 'Indexed repository: luarocks_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-ftp make | grep -Fqx 'Listed archive: 4.4.1'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgx-pantry gnu.org~wget | grep -Fqx 'Listed version: 1.22.0'
PATH="$TMP/bin:$PATH" "$BINARY" query flakehub DeterminateSystems~flake-checker | grep -Fqx 'Listed release: 0.2.15'
if PATH="$TMP/bin:$PATH" "$BINARY" query flakehub '../evil' >/dev/null 2>&1; then echo 'invalid flake accepted' >&2; exit 1; fi
# Search results may contain partial matches, but must never resolve them.
if PATH="$TMP/bin:$PATH" "$BINARY" query manjaro missing > "$TMP/pkg-bot-missing.out" 2>&1; then
  echo 'pkg.bot partial match incorrectly accepted' >&2; exit 1
fi
grep -q 'exact package' "$TMP/pkg-bot-missing.out"
# Fully mocked HTTP probes; tests never touch live repository networks.
# Wget mock: deterministic HTTP and transport conditions, no real network.
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
method=GET
for arg do
  [ "$arg" = '--spider' ] && method=HEAD
  case "$arg" in
    --user-agent=*) agent=$(printf '%s' "$arg" | sed 's/^--user-agent=//') ;;
    --server-response) headers=yes ;;
    --https-only) secure=yes ;;
  esac
  url=$arg
done
[ "$agent" = '3pm/0.2 (+https://github.com/Yicket-Industries/3pm)' ] || exit 2
[ "$headers" = yes ] && [ "$secure" = yes ] || exit 2
case "$url" in
  https://crates.io/api/v1/crates/serde|https://registry.npmjs.org/express/latest)
    [ "$method" = GET ] || exit 8 ;;
  https://codeberg.org/guix/guix)
    [ "$method" = HEAD ] || exit 8 ;;
  https://repo.manjaro.org/|https://summer.exherbo.org/repositories/arbor/index.html)
    [ "$method" = HEAD ] || [ "$PROBE_SCENARIO" = head-blocked ] || exit 8 ;;
  *) exit 8 ;;
esac
case "$PROBE_SCENARIO" in
  intermittent)
    if [ ! -f "$PROBE_COUNTER" ]; then
      : > "$PROBE_COUNTER"
      printf '  HTTP/1.1 503 Service Unavailable\n' >&2; exit 8
    fi ;;
  rate-limit) printf '  HTTP/1.1 429 Too Many Requests\n' >&2; exit 8 ;;
  not-found) printf '  HTTP/1.1 404 Not Found\n' >&2; exit 8 ;;
  timeout) exit 4 ;;
  head-blocked)
    if [ "$method" = HEAD ]; then printf '  HTTP/1.1 405 Method Not Allowed\n' >&2; exit 8; fi ;;
esac
printf '  HTTP/1.1 200 OK\n' >&2
SH
chmod +x "$TMP/bin/wget"
for source in manjaro exherbo crates-io npm gnu-guix; do
  PATH="$TMP/bin:$PATH" "$BINARY" probe "$source" | grep -q 'Transport probe: 1/1 reachable'
done
PATH="$TMP/bin:$PATH" "$BINARY" probe npm | grep -Fq 'https://registry.npmjs.org/express/latest'
PATH="$TMP/bin:$PATH" "$BINARY" probe crates-io | grep -Fq 'https://crates.io/api/v1/crates/serde'
PATH="$TMP/bin:$PATH" "$BINARY" probe gnu-guix | grep -Fq 'https://codeberg.org/guix/guix'
"$BINARY" repo gnu-guix | grep -Fq 'URL: https://codeberg.org/guix/guix'
PROBE_COUNTER="$TMP/probe-first" PROBE_SCENARIO=intermittent PATH="$TMP/bin:$PATH" \
  "$BINARY" probe npm > "$TMP/probe-result"
grep -Eq '^npm[[:space:]]+unstable ' "$TMP/probe-result"
grep -Fq 'attempts=2' "$TMP/probe-result"
PROBE_SCENARIO=head-blocked PATH="$TMP/bin:$PATH" "$BINARY" probe manjaro > "$TMP/probe-result"
grep -Fq 'HEAD rejected; GET succeeded' "$TMP/probe-result"
for scenario in rate-limit not-found timeout; do
  if PROBE_SCENARIO="$scenario" PATH="$TMP/bin:$PATH" "$BINARY" probe npm > "$TMP/probe-result"; then
    echo "expected probe failure for $scenario" >&2; exit 1
  fi
  case "$scenario" in
    rate-limit) grep -q rate-limited "$TMP/probe-result" ;;
    not-found) grep -q http-error "$TMP/probe-result" ;;
    timeout) grep -q unreachable "$TMP/probe-result" ;;
  esac
done
# Real GNU Autotools generates this Makefile from Makefile.am.
grep -Eq '^prefix = /usr$' Makefile
grep -Fq 'bindir = ${exec_prefix}/bin' Makefile
grep -q 'THREEPM_DEFAULT_SOURCES' Makefile
# Staged installation must not touch the host operating system.
make -s install DESTDIR="$TMP/stage"
test -x "$TMP/stage/usr/bin/3pm"
test -f "$TMP/stage/usr/share/3pm/sources.tsv"
test -f "$TMP/stage/usr/share/3pm/recipes/tmux.toml"
"$TMP/stage/usr/bin/3pm" --sources "$TMP/stage/usr/share/3pm/sources.tsv" repos --validate | grep -q '50 total'
make -s uninstall DESTDIR="$TMP/stage"
test ! -e "$TMP/stage/usr/bin/3pm"
# Offline end-to-end source installation: pinned archive, make, install and
# unattended mode are tested without modifying the host system.
mkdir -p "$TMP/fixture/demo-1.0" "$TMP/fixture-recipes" "$TMP/home"
cat > "$TMP/fixture/demo-1.0/Makefile" <<'MAKE'
all:
	@printf 'demo compiled\n'
install:
	@mkdir -p "$(PREFIX)/bin"
	@printf '#!/bin/sh\necho 3pm-demo\n' > "$(PREFIX)/bin/demo"
	@chmod 755 "$(PREFIX)/bin/demo"
MAKE
tar -czf "$TMP/demo-source.tar.gz" -C "$TMP/fixture" demo-1.0
checksum=$(python3 - "$TMP/demo-source.tar.gz" <<'PY'
import hashlib,sys
print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())
PY
)
cat > "$TMP/fixture-recipes/demo.toml" <<EOF
[package]
name = "demo"
version = "1.0"
[recipe]
repository = "3pm-test"
revision = 1
[source]
repository = "3pm-test"
origin = "https://example.test/demo"
archive = "https://example.test/demo.tar.gz"
sha256 = "$checksum"
[dependencies]
runtime = []
build = []
[build]
system = "make"
EOF
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
out=
previous=
for arg do
  if [ "$previous" = '--output-document' ]; then out=$arg; fi
  previous=$arg
  url=$arg
done
[ "$url" = 'https://example.test/demo.tar.gz' ] || exit 8
[ -n "$out" ] || exit 2
cp "$THREEPM_TEST_ARCHIVE" "$out"
SH
chmod +x "$TMP/bin/wget"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo
test -x "$TMP/prefix/bin/demo"
test "$("$TMP/prefix/bin/demo")" = 3pm-demo
# Installed receipt should prevent recompiling an identical recipe.
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo > "$TMP/reinstall.log" 2>&1
grep -Fq 'SKIP' "$TMP/reinstall.log"
# Losing a receipt must not force recompilation when a verified worktree exists.
test -n "$(find "$TMP/home/.cache/3pm/build" -name '.3pm-build-ok' -print -quit)"
rm "$TMP/prefix/share/3pm/receipts/demo"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo > "$TMP/reuse.log" 2>&1
grep -Fq 'reusing compiled worktree' "$TMP/reuse.log"
test "$("$TMP/prefix/bin/demo")" = 3pm-demo
# A pinned, platform-matched binary should bypass source building entirely.
os=$(uname -s)
case "$os" in Linux) os=linux ;; Darwin) os=macos ;; esac
arch=$(uname -m)
[ "$arch" = arm64 ] && arch=aarch64
mkdir -p "$TMP/binary-fixture/bin" "$TMP/binary-recipes"
printf '#!/bin/sh\necho 3pm-binary\n' > "$TMP/binary-fixture/bin/bindemo"
chmod +x "$TMP/binary-fixture/bin/bindemo"
tar -czf "$TMP/binary.tar.gz" -C "$TMP/binary-fixture" bin
binary_checksum=$(python3 - "$TMP/binary.tar.gz" <<'PY'
import hashlib,sys
print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())
PY
)
cp "$TMP/fixture-recipes/demo.toml" "$TMP/binary-recipes/demo.toml"
cat >> "$TMP/binary-recipes/demo.toml" <<EOF
[binary]
url = "https://example.test/demo-binary.tar.gz"
sha256 = "$binary_checksum"
os = "$os"
arch = "$arch"
EOF
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
out=;previous=
for arg do
  if [ "$previous" = '--output-document' ]; then out=$arg; fi
  previous=$arg
  url=$arg
done
case "$url" in
  https://example.test/demo-binary.tar.gz) cp "$THREEPM_TEST_BINARY" "$out" ;;
  https://example.test/demo.tar.gz) cp "$THREEPM_TEST_ARCHIVE" "$out" ;;
  *) exit 8 ;;
esac
SH
chmod +x "$TMP/bin/wget"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" THREEPM_TEST_BINARY="$TMP/binary.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/binary-recipes" --prefix "$TMP/binary-prefix" install demo > "$TMP/binary.log" 2>&1
test "$("$TMP/binary-prefix/bin/bindemo")" = 3pm-binary
grep -Fq 'BINARY' "$TMP/binary.log"
# A mismatched pin MUST prevent both downloads being accepted and execution.
mkdir -p "$TMP/invalid-recipes"
sed "s|sha256 = \"$checksum\"|sha256 = \"0000000000000000000000000000000000000000000000000000000000000000\"|" \
  "$TMP/fixture-recipes/demo.toml" > "$TMP/invalid-recipes/demo.toml"
if HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
    "$BINARY" --yes --recipes "$TMP/invalid-recipes" --prefix "$TMP/wrong-prefix" install demo > "$TMP/reject.log" 2>&1; then
  echo "mismatched pinned source hash was accepted" >&2; exit 1
fi
grep -q 'SHA-256 mismatch' "$TMP/reject.log"
test ! -e "$TMP/wrong-prefix/bin/demo"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" fetch demo

echo '3PM C tests: passed'

python3 tools/bump-version.py --dry-run minor | grep -q '^0\.3\.0\.0
"$BINARY" --recipes "$ROOT" plan tmux > "$TMP/plan.json"
grep -q '"install_enabled": false' "$TMP/plan.json"
grep -q '"source_repository": "github-releases"' "$TMP/plan.json"
# Recipe parser accepts compiler/configuration options without misparsing them as dependencies.
mkdir -p "$TMP/flag-recipes"
sed '/^system = "autotools"$/a\
configure_args = ["--without-cxx", "--enable-widec"]' "$ROOT/ncurses.toml" > "$TMP/flag-recipes/ncurses.toml"
"$BINARY" --recipes "$TMP/flag-recipes" list | grep -q '^ncurses '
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
if "$BINARY" --recipes "$TMP/missing" plan tmux > /dev/null 2> "$TMP/error"; then
  echo 'expected missing dependency failure' >&2; exit 1
fi
grep -q 'missing dependency' "$TMP/error"

mkdir "$TMP/cycle"
cp "$ROOT/tmux.toml" "$TMP/cycle/tmux.toml"
cp "$ROOT/libevent.toml" "$TMP/cycle/libevent.toml"
cp "$ROOT/make.toml" "$TMP/cycle/make.toml"
cp "$ROOT/ncurses.toml" "$TMP/cycle/ncurses.toml"
sed 's/runtime = \[\]/runtime = ["tmux"]/' "$ROOT/libevent.toml" > "$TMP/cycle/libevent.toml"
if "$BINARY" --recipes "$TMP/cycle" plan tmux > /dev/null 2> "$TMP/error"; then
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

# Deterministic network adapter tests with a curl mock.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
for arg do
  [ "$arg" = '--server-response' ] && probe_mode=yes
  url=$arg
done
if [ "${probe_mode:-}" = yes ]; then
  case "$url" in
    https://aur.archlinux.org) printf '  HTTP/1.1 200 OK\n' >&2; exit 0 ;;
    *) exit 8 ;;
  esac
fi
case "$url" in
  'https://pypi.org/pypi/requests/json') printf '%b' '{"info":{"version":"2.32.5"}}' ;;
  'https://crates.io/api/v1/crates/serde') printf '%b' '{"crate":{"newest_version":"1.0.228"}}' ;;
  'https://registry.npmjs.org/express/latest') printf '%b' '{"version":"5.1.0"}' ;;
  'https://rubygems.org/api/v1/gems/rails.json') printf '%b' '{"version":"8.0.2"}' ;;
  'https://formulae.brew.sh/api/formula/wget.json') printf '%b' '{"versions":{"stable":"1.25.0"}}' ;;
  'https://formulae.brew.sh/api/cask/firefox.json') printf '%b' '{"version":"145.0"}' ;;
  'https://aur.archlinux.org/rpc/v5/info/yay') printf '%b' '{"results":[{"Version":"12.5.2-1"}]}' ;;
  'https://archlinux.org/packages/search/json/?name=tmux') printf '%b' '{"results":[{"pkgver":"3.6a"}]}' ;;
  'https://sources.debian.org/api/src/tmux/') printf '%b' '{"versions":[{"version":"3.5a-3"}]}' ;;
  'https://ports.macports.org/api/v1/ports/tmux/') printf '%b' '{"version":"3.8"}' ;;
  'https://fastapi.metacpan.org/v1/release/Moose') printf '%b' '{"version":"2.2207"}' ;;
  'https://search.maven.org/solrsearch/select?q=g%3A%22org.apache.commons%22%20AND%20a%3A%22commons-lang3%22&rows=1&wt=json') printf '%b' '{"response":{"docs":[{"latestVersion":"3.18.0"}]}}' ;;
  'https://api.anaconda.org/package/conda-forge/numpy') printf '%b' '{"latest_version":"2.4.0"}' ;;
  'https://api.launchpad.net/1.0/ubuntu/+archive/primary?ws.op=getPublishedSources&source_name=tmux&exact_match=true') printf '%b' '{"entries":[{"source_package_version":"3.5a-1ubuntu1"}]}' ;;
  'https://raw.githubusercontent.com/void-linux/void-packages/master/srcpkgs/tmux/template') printf '%b' 'pkgname=tmux\nversion=3.8\n' ;;
  'https://raw.githubusercontent.com/spack/spack-packages/develop/repos/spack_repo/builtin/packages/zlib/package.py') printf '%b' 'class Zlib(Package):\n    version("develop", branch="main")\n    version("1.3.1", sha256="abcd")\n' ;;
  'https://gitlab.gnome.org/api/v4/projects/GNOME%2Fgtk/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%b' '[{"name":"4.18.0"}]' ;;
  'https://gitlab.xfce.org/api/v4/projects/xfce%2Fxfce4-panel/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%b' '[{"name":"xfce4-panel-4.20.0"}]' ;;
  'https://pkg.bot/api/repos/nix_unstable/packages?name=tmux') printf '%b' '{"data":[{"repo":"nix_unstable","slug":"tmuxp","version":"9999"},{"repo":"nix_unstable","slug":"tmux","version":"3.6a"},{"repo":"not_nix_unstable","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/gentoo/packages?name=app-misc~2Ftmux') printf '%b' '{"data":[{"repo":"gentoo","slug":"app-misc~2Ftmuxp","version":"9999"},{"repo":"gentoo","slug":"app-misc~2Ftmux","version":"3.6a"},{"repo":"not_gentoo","slug":"app-misc~2Ftmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/alpine_edge/packages?name=tmux') printf '%b' '{"data":[{"repo":"alpine_edge","slug":"tmuxp","version":"9999"},{"repo":"alpine_edge","slug":"tmux","version":"3.6a"},{"repo":"not_alpine_edge","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/fedora_44/packages?name=tmux') printf '%b' '{"data":[{"repo":"fedora_44","slug":"tmuxp","version":"9999"},{"repo":"fedora_44","slug":"tmux","version":"3.6a"},{"repo":"not_fedora_44","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/opensuse_tumbleweed/packages?name=tmux') printf '%b' '{"data":[{"repo":"opensuse_tumbleweed","slug":"tmuxp","version":"9999"},{"repo":"opensuse_tumbleweed","slug":"tmux","version":"3.6a"},{"repo":"not_opensuse_tumbleweed","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/slackbuilds/packages?name=tmux') printf '%b' '{"data":[{"repo":"slackbuilds","slug":"tmuxp","version":"9999"},{"repo":"slackbuilds","slug":"tmux","version":"3.6a"},{"repo":"not_slackbuilds","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/artix/packages?name=tmux') printf '%b' '{"data":[{"repo":"artix","slug":"tmuxp","version":"9999"},{"repo":"artix","slug":"tmux","version":"3.6a"},{"repo":"not_artix","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/manjaro_stable/packages?name=tmux') printf '%b' '{"data":[{"repo":"manjaro_stable","slug":"tmuxp","version":"9999"},{"repo":"manjaro_stable","slug":"tmux","version":"3.8-1"},{"repo":"not_manjaro_stable","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/kali_rolling/packages?name=tmux') printf '%b' '{"data":[{"repo":"kali_rolling","slug":"tmuxp","version":"9999"},{"repo":"kali_rolling","slug":"tmux","version":"3.6a"},{"repo":"not_kali_rolling","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/parrot/packages?name=tmux') printf '%b' '{"data":[{"repo":"parrot","slug":"tmuxp","version":"9999"},{"repo":"parrot","slug":"tmux","version":"3.6a"},{"repo":"not_parrot","slug":"tmux","version":"8888"}]}' ;;
  'https://invent.kde.org/api/v4/projects/plasma%2Fplasma-desktop/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%s' '[{"name":"6.6.2"}]' ;;
  'https://www.kernel.org/releases.json') printf '%s' '{"releases":[{"moniker":"mainline","version":"7.4-rc7"},{"moniker":"stable","version":"7.3.9"},{"moniker":"longterm","version":"6.18.68"}],"latest_stable":{"version":"7.3.9"}}' ;;
  'https://repology.org/api/v1/project/tmux') printf '%s' '[{"repo":"crux_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"guix_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"chimera_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"kiss_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"exherbo_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"solus_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"mageia_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"openmandriva_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"openwrt_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"pkgsrc_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"}]' ;;
  'https://repology.org/api/v1/project/wget') printf '%s' '[{"repo":"cachyos_stable","version":"1.2.3"},{"repo":"endeavouros_stable","version":"1.2.3"},{"repo":"pardus_stable","version":"1.2.3"},{"repo":"rpmfusion_stable","version":"1.2.3"},{"repo":"fink_stable","version":"1.2.3"},{"repo":"rudix_stable","version":"1.2.3"},{"repo":"luarocks_stable","version":"1.2.3"}]' ;;
  'https://ftp.gnu.org/gnu/make/') printf '%s' '<a href="make-4.4.1.tar.gz">make-4.4.1.tar.gz</a>' ;;
  'https://dist.pkgx.dev/gnu.org/wget/versions.txt') printf '1.21.0\n1.22.0\n' ;;
  'https://api.flakehub.com/f/DeterminateSystems/flake-checker/releases') printf '%s' '[{"version":"0.2.15"},{"version":"0.2.14"}]' ;;
  'https://pkg.bot/api/repos/manjaro_stable/packages?name=missing') printf '%s' '{"data":[{"repo":"manjaro_stable","slug":"missing-extra","version":"100"}]}' ;;
  'https://repo.manjaro.org/') exit 0 ;;
  'https://summer.exherbo.org/repositories/arbor/index.html') exit 0 ;;
  'https://aur.archlinux.org') exit 0 ;;
  *) printf 'Unexpected mock URL: %s\n' "$url" >&2; exit 22 ;;
esac
SH
chmod +x "$TMP/bin/wget"
PATH="$TMP/bin:$PATH" "$BINARY" query 'pypi' 'requests' | grep -Fqx 'Latest: 2.32.5'
PATH="$TMP/bin:$PATH" "$BINARY" query 'crates-io' 'serde' | grep -Fqx 'Latest: 1.0.228'
PATH="$TMP/bin:$PATH" "$BINARY" query 'npm' 'express' | grep -Fqx 'Latest: 5.1.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'rubygems' 'rails' | grep -Fqx 'Latest: 8.0.2'
PATH="$TMP/bin:$PATH" "$BINARY" query 'homebrew-core' 'wget' | grep -Fqx 'Latest: 1.25.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'homebrew-cask' 'firefox' | grep -Fqx 'Latest: 145.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'arch-aur' 'yay' | grep -Fqx 'Latest: 12.5.2-1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'arch-official' 'tmux' | grep -Fqx 'Latest: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'debian' 'tmux' | grep -Fqx 'Latest: 3.5a-3'
PATH="$TMP/bin:$PATH" "$BINARY" query 'macports' 'tmux' | grep -Fqx 'Latest: 3.8'
PATH="$TMP/bin:$PATH" "$BINARY" query 'cpan' 'Moose' | grep -Fqx 'Latest: 2.2207'
PATH="$TMP/bin:$PATH" "$BINARY" query 'maven-central' 'org.apache.commons:commons-lang3' | grep -Fqx 'Latest: 3.18.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'conda-forge' 'numpy' | grep -Fqx 'Latest: 2.4.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'ubuntu' 'tmux' | grep -Fqx 'Latest: 3.5a-1ubuntu1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'void-packages' 'tmux' | grep -Fqx 'Latest: 3.8'
PATH="$TMP/bin:$PATH" "$BINARY" query 'spack' 'zlib' | grep -Fqx 'Declared version: 1.3.1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'gnome' 'gtk' | grep -Fqx 'Recently updated tag: 4.18.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'xfce' 'xfce4-panel' | grep -Fqx 'Recently updated tag: xfce4-panel-4.20.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'nixpkgs' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'gentoo' 'app-misc~2Ftmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'alpine-aports' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'fedora' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'opensuse' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'slackbuilds' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'artix' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'manjaro' 'tmux' | grep -Fqx 'Indexed version: 3.8-1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'kali' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'parrot' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package accepted' >&2; exit 1
fi
# Every registered source is metadata-enabled now; unknown sources must fail.
if PATH="$TMP/bin:$PATH" "$BINARY" query nonexistent-source tmux >/dev/null 2>&1; then
  echo 'unregistered source incorrectly accepted' >&2; exit 1
fi
PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
PATH="$TMP/bin:$PATH" "$BINARY" query kde plasma-desktop | grep -Fqx 'Recently updated tag: 6.6.2'
PATH="$TMP/bin:$PATH" "$BINARY" query kernel-org stable | grep -Fqx 'Latest: 7.3.9'
PATH="$TMP/bin:$PATH" "$BINARY" query kernel-org mainline | grep -Fqx 'Latest: 7.4-rc7'
PATH="$TMP/bin:$PATH" "$BINARY" query crux-ports tmux | grep -Fqx 'Indexed repository: crux_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query crux-ports tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-guix tmux | grep -Fqx 'Indexed repository: guix_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-guix tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query chimera-cports tmux | grep -Fqx 'Indexed repository: chimera_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query chimera-cports tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query kiss tmux | grep -Fqx 'Indexed repository: kiss_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query kiss tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query exherbo tmux | grep -Fqx 'Indexed repository: exherbo_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query exherbo tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query solus tmux | grep -Fqx 'Indexed repository: solus_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query solus tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query mageia tmux | grep -Fqx 'Indexed repository: mageia_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query mageia tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query openmandriva tmux | grep -Fqx 'Indexed repository: openmandriva_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query openmandriva tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query openwrt tmux | grep -Fqx 'Indexed repository: openwrt_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query openwrt tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgsrc tmux | grep -Fqx 'Indexed repository: pkgsrc_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgsrc tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query cachyos wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query cachyos wget | grep -Fqx 'Indexed repository: cachyos_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query endeavouros wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query endeavouros wget | grep -Fqx 'Indexed repository: endeavouros_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query pardus wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query pardus wget | grep -Fqx 'Indexed repository: pardus_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query rpmfusion wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query rpmfusion wget | grep -Fqx 'Indexed repository: rpmfusion_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query fink wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query fink wget | grep -Fqx 'Indexed repository: fink_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query rudix wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query rudix wget | grep -Fqx 'Indexed repository: rudix_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query luarocks wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query luarocks wget | grep -Fqx 'Indexed repository: luarocks_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-ftp make | grep -Fqx 'Listed archive: 4.4.1'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgx-pantry gnu.org~wget | grep -Fqx 'Listed version: 1.22.0'
PATH="$TMP/bin:$PATH" "$BINARY" query flakehub DeterminateSystems~flake-checker | grep -Fqx 'Listed release: 0.2.15'
if PATH="$TMP/bin:$PATH" "$BINARY" query flakehub '../evil' >/dev/null 2>&1; then echo 'invalid flake accepted' >&2; exit 1; fi
# Search results may contain partial matches, but must never resolve them.
if PATH="$TMP/bin:$PATH" "$BINARY" query manjaro missing > "$TMP/pkg-bot-missing.out" 2>&1; then
  echo 'pkg.bot partial match incorrectly accepted' >&2; exit 1
fi
grep -q 'exact package' "$TMP/pkg-bot-missing.out"
# Fully mocked HTTP probes; tests never touch live repository networks.
# Wget mock: deterministic HTTP and transport conditions, no real network.
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
method=GET
for arg do
  [ "$arg" = '--spider' ] && method=HEAD
  case "$arg" in
    --user-agent=*) agent=$(printf '%s' "$arg" | sed 's/^--user-agent=//') ;;
    --server-response) headers=yes ;;
    --https-only) secure=yes ;;
  esac
  url=$arg
done
[ "$agent" = '3pm/0.2 (+https://github.com/Yicket-Industries/3pm)' ] || exit 2
[ "$headers" = yes ] && [ "$secure" = yes ] || exit 2
case "$url" in
  https://crates.io/api/v1/crates/serde|https://registry.npmjs.org/express/latest)
    [ "$method" = GET ] || exit 8 ;;
  https://codeberg.org/guix/guix)
    [ "$method" = HEAD ] || exit 8 ;;
  https://repo.manjaro.org/|https://summer.exherbo.org/repositories/arbor/index.html)
    [ "$method" = HEAD ] || [ "$PROBE_SCENARIO" = head-blocked ] || exit 8 ;;
  *) exit 8 ;;
esac
case "$PROBE_SCENARIO" in
  intermittent)
    if [ ! -f "$PROBE_COUNTER" ]; then
      : > "$PROBE_COUNTER"
      printf '  HTTP/1.1 503 Service Unavailable\n' >&2; exit 8
    fi ;;
  rate-limit) printf '  HTTP/1.1 429 Too Many Requests\n' >&2; exit 8 ;;
  not-found) printf '  HTTP/1.1 404 Not Found\n' >&2; exit 8 ;;
  timeout) exit 4 ;;
  head-blocked)
    if [ "$method" = HEAD ]; then printf '  HTTP/1.1 405 Method Not Allowed\n' >&2; exit 8; fi ;;
esac
printf '  HTTP/1.1 200 OK\n' >&2
SH
chmod +x "$TMP/bin/wget"
for source in manjaro exherbo crates-io npm gnu-guix; do
  PATH="$TMP/bin:$PATH" "$BINARY" probe "$source" | grep -q 'Transport probe: 1/1 reachable'
done
PATH="$TMP/bin:$PATH" "$BINARY" probe npm | grep -Fq 'https://registry.npmjs.org/express/latest'
PATH="$TMP/bin:$PATH" "$BINARY" probe crates-io | grep -Fq 'https://crates.io/api/v1/crates/serde'
PATH="$TMP/bin:$PATH" "$BINARY" probe gnu-guix | grep -Fq 'https://codeberg.org/guix/guix'
"$BINARY" repo gnu-guix | grep -Fq 'URL: https://codeberg.org/guix/guix'
PROBE_COUNTER="$TMP/probe-first" PROBE_SCENARIO=intermittent PATH="$TMP/bin:$PATH" \
  "$BINARY" probe npm > "$TMP/probe-result"
grep -Eq '^npm[[:space:]]+unstable ' "$TMP/probe-result"
grep -Fq 'attempts=2' "$TMP/probe-result"
PROBE_SCENARIO=head-blocked PATH="$TMP/bin:$PATH" "$BINARY" probe manjaro > "$TMP/probe-result"
grep -Fq 'HEAD rejected; GET succeeded' "$TMP/probe-result"
for scenario in rate-limit not-found timeout; do
  if PROBE_SCENARIO="$scenario" PATH="$TMP/bin:$PATH" "$BINARY" probe npm > "$TMP/probe-result"; then
    echo "expected probe failure for $scenario" >&2; exit 1
  fi
  case "$scenario" in
    rate-limit) grep -q rate-limited "$TMP/probe-result" ;;
    not-found) grep -q http-error "$TMP/probe-result" ;;
    timeout) grep -q unreachable "$TMP/probe-result" ;;
  esac
done
# Real GNU Autotools generates this Makefile from Makefile.am.
grep -Eq '^prefix = /usr$' Makefile
grep -Fq 'bindir = ${exec_prefix}/bin' Makefile
grep -q 'THREEPM_DEFAULT_SOURCES' Makefile
# Staged installation must not touch the host operating system.
make -s install DESTDIR="$TMP/stage"
test -x "$TMP/stage/usr/bin/3pm"
test -f "$TMP/stage/usr/share/3pm/sources.tsv"
test -f "$TMP/stage/usr/share/3pm/recipes/tmux.toml"
"$TMP/stage/usr/bin/3pm" --sources "$TMP/stage/usr/share/3pm/sources.tsv" repos --validate | grep -q '50 total'
make -s uninstall DESTDIR="$TMP/stage"
test ! -e "$TMP/stage/usr/bin/3pm"
# Offline end-to-end source installation: pinned archive, make, install and
# unattended mode are tested without modifying the host system.
mkdir -p "$TMP/fixture/demo-1.0" "$TMP/fixture-recipes" "$TMP/home"
cat > "$TMP/fixture/demo-1.0/Makefile" <<'MAKE'
all:
	@printf 'demo compiled\n'
install:
	@mkdir -p "$(PREFIX)/bin"
	@printf '#!/bin/sh\necho 3pm-demo\n' > "$(PREFIX)/bin/demo"
	@chmod 755 "$(PREFIX)/bin/demo"
MAKE
tar -czf "$TMP/demo-source.tar.gz" -C "$TMP/fixture" demo-1.0
checksum=$(python3 - "$TMP/demo-source.tar.gz" <<'PY'
import hashlib,sys
print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())
PY
)
cat > "$TMP/fixture-recipes/demo.toml" <<EOF
[package]
name = "demo"
version = "1.0"
[recipe]
repository = "3pm-test"
revision = 1
[source]
repository = "3pm-test"
origin = "https://example.test/demo"
archive = "https://example.test/demo.tar.gz"
sha256 = "$checksum"
[dependencies]
runtime = []
build = []
[build]
system = "make"
EOF
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
out=
previous=
for arg do
  if [ "$previous" = '--output-document' ]; then out=$arg; fi
  previous=$arg
  url=$arg
done
[ "$url" = 'https://example.test/demo.tar.gz' ] || exit 8
[ -n "$out" ] || exit 2
cp "$THREEPM_TEST_ARCHIVE" "$out"
SH
chmod +x "$TMP/bin/wget"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo
test -x "$TMP/prefix/bin/demo"
test "$("$TMP/prefix/bin/demo")" = 3pm-demo
# Installed receipt should prevent recompiling an identical recipe.
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo > "$TMP/reinstall.log" 2>&1
grep -Fq 'SKIP' "$TMP/reinstall.log"
# Losing a receipt must not force recompilation when a verified worktree exists.
test -n "$(find "$TMP/home/.cache/3pm/build" -name '.3pm-build-ok' -print -quit)"
rm "$TMP/prefix/share/3pm/receipts/demo"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo > "$TMP/reuse.log" 2>&1
grep -Fq 'reusing compiled worktree' "$TMP/reuse.log"
test "$("$TMP/prefix/bin/demo")" = 3pm-demo
# A pinned, platform-matched binary should bypass source building entirely.
os=$(uname -s)
case "$os" in Linux) os=linux ;; Darwin) os=macos ;; esac
arch=$(uname -m)
[ "$arch" = arm64 ] && arch=aarch64
mkdir -p "$TMP/binary-fixture/bin" "$TMP/binary-recipes"
printf '#!/bin/sh\necho 3pm-binary\n' > "$TMP/binary-fixture/bin/bindemo"
chmod +x "$TMP/binary-fixture/bin/bindemo"
tar -czf "$TMP/binary.tar.gz" -C "$TMP/binary-fixture" bin
binary_checksum=$(python3 - "$TMP/binary.tar.gz" <<'PY'
import hashlib,sys
print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())
PY
)
cp "$TMP/fixture-recipes/demo.toml" "$TMP/binary-recipes/demo.toml"
cat >> "$TMP/binary-recipes/demo.toml" <<EOF
[binary]
url = "https://example.test/demo-binary.tar.gz"
sha256 = "$binary_checksum"
os = "$os"
arch = "$arch"
EOF
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
out=;previous=
for arg do
  if [ "$previous" = '--output-document' ]; then out=$arg; fi
  previous=$arg
  url=$arg
done
case "$url" in
  https://example.test/demo-binary.tar.gz) cp "$THREEPM_TEST_BINARY" "$out" ;;
  https://example.test/demo.tar.gz) cp "$THREEPM_TEST_ARCHIVE" "$out" ;;
  *) exit 8 ;;
esac
SH
chmod +x "$TMP/bin/wget"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" THREEPM_TEST_BINARY="$TMP/binary.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/binary-recipes" --prefix "$TMP/binary-prefix" install demo > "$TMP/binary.log" 2>&1
test "$("$TMP/binary-prefix/bin/bindemo")" = 3pm-binary
grep -Fq 'BINARY' "$TMP/binary.log"
# A mismatched pin MUST prevent both downloads being accepted and execution.
mkdir -p "$TMP/invalid-recipes"
sed "s|sha256 = \"$checksum\"|sha256 = \"0000000000000000000000000000000000000000000000000000000000000000\"|" \
  "$TMP/fixture-recipes/demo.toml" > "$TMP/invalid-recipes/demo.toml"
if HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
    "$BINARY" --yes --recipes "$TMP/invalid-recipes" --prefix "$TMP/wrong-prefix" install demo > "$TMP/reject.log" 2>&1; then
  echo "mismatched pinned source hash was accepted" >&2; exit 1
fi
grep -q 'SHA-256 mismatch' "$TMP/reject.log"
test ! -e "$TMP/wrong-prefix/bin/demo"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" fetch demo

echo '3PM C tests: passed'

python3 tools/bump-version.py --dry-run major | grep -q '^1\.0\.0\.0
"$BINARY" --recipes "$ROOT" plan tmux > "$TMP/plan.json"
grep -q '"install_enabled": false' "$TMP/plan.json"
grep -q '"source_repository": "github-releases"' "$TMP/plan.json"
# Recipe parser accepts compiler/configuration options without misparsing them as dependencies.
mkdir -p "$TMP/flag-recipes"
sed '/^system = "autotools"$/a\
configure_args = ["--without-cxx", "--enable-widec"]' "$ROOT/ncurses.toml" > "$TMP/flag-recipes/ncurses.toml"
"$BINARY" --recipes "$TMP/flag-recipes" list | grep -q '^ncurses '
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
if "$BINARY" --recipes "$TMP/missing" plan tmux > /dev/null 2> "$TMP/error"; then
  echo 'expected missing dependency failure' >&2; exit 1
fi
grep -q 'missing dependency' "$TMP/error"

mkdir "$TMP/cycle"
cp "$ROOT/tmux.toml" "$TMP/cycle/tmux.toml"
cp "$ROOT/libevent.toml" "$TMP/cycle/libevent.toml"
cp "$ROOT/make.toml" "$TMP/cycle/make.toml"
cp "$ROOT/ncurses.toml" "$TMP/cycle/ncurses.toml"
sed 's/runtime = \[\]/runtime = ["tmux"]/' "$ROOT/libevent.toml" > "$TMP/cycle/libevent.toml"
if "$BINARY" --recipes "$TMP/cycle" plan tmux > /dev/null 2> "$TMP/error"; then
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

# Deterministic network adapter tests with a curl mock.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
for arg do
  [ "$arg" = '--server-response' ] && probe_mode=yes
  url=$arg
done
if [ "${probe_mode:-}" = yes ]; then
  case "$url" in
    https://aur.archlinux.org) printf '  HTTP/1.1 200 OK\n' >&2; exit 0 ;;
    *) exit 8 ;;
  esac
fi
case "$url" in
  'https://pypi.org/pypi/requests/json') printf '%b' '{"info":{"version":"2.32.5"}}' ;;
  'https://crates.io/api/v1/crates/serde') printf '%b' '{"crate":{"newest_version":"1.0.228"}}' ;;
  'https://registry.npmjs.org/express/latest') printf '%b' '{"version":"5.1.0"}' ;;
  'https://rubygems.org/api/v1/gems/rails.json') printf '%b' '{"version":"8.0.2"}' ;;
  'https://formulae.brew.sh/api/formula/wget.json') printf '%b' '{"versions":{"stable":"1.25.0"}}' ;;
  'https://formulae.brew.sh/api/cask/firefox.json') printf '%b' '{"version":"145.0"}' ;;
  'https://aur.archlinux.org/rpc/v5/info/yay') printf '%b' '{"results":[{"Version":"12.5.2-1"}]}' ;;
  'https://archlinux.org/packages/search/json/?name=tmux') printf '%b' '{"results":[{"pkgver":"3.6a"}]}' ;;
  'https://sources.debian.org/api/src/tmux/') printf '%b' '{"versions":[{"version":"3.5a-3"}]}' ;;
  'https://ports.macports.org/api/v1/ports/tmux/') printf '%b' '{"version":"3.8"}' ;;
  'https://fastapi.metacpan.org/v1/release/Moose') printf '%b' '{"version":"2.2207"}' ;;
  'https://search.maven.org/solrsearch/select?q=g%3A%22org.apache.commons%22%20AND%20a%3A%22commons-lang3%22&rows=1&wt=json') printf '%b' '{"response":{"docs":[{"latestVersion":"3.18.0"}]}}' ;;
  'https://api.anaconda.org/package/conda-forge/numpy') printf '%b' '{"latest_version":"2.4.0"}' ;;
  'https://api.launchpad.net/1.0/ubuntu/+archive/primary?ws.op=getPublishedSources&source_name=tmux&exact_match=true') printf '%b' '{"entries":[{"source_package_version":"3.5a-1ubuntu1"}]}' ;;
  'https://raw.githubusercontent.com/void-linux/void-packages/master/srcpkgs/tmux/template') printf '%b' 'pkgname=tmux\nversion=3.8\n' ;;
  'https://raw.githubusercontent.com/spack/spack-packages/develop/repos/spack_repo/builtin/packages/zlib/package.py') printf '%b' 'class Zlib(Package):\n    version("develop", branch="main")\n    version("1.3.1", sha256="abcd")\n' ;;
  'https://gitlab.gnome.org/api/v4/projects/GNOME%2Fgtk/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%b' '[{"name":"4.18.0"}]' ;;
  'https://gitlab.xfce.org/api/v4/projects/xfce%2Fxfce4-panel/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%b' '[{"name":"xfce4-panel-4.20.0"}]' ;;
  'https://pkg.bot/api/repos/nix_unstable/packages?name=tmux') printf '%b' '{"data":[{"repo":"nix_unstable","slug":"tmuxp","version":"9999"},{"repo":"nix_unstable","slug":"tmux","version":"3.6a"},{"repo":"not_nix_unstable","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/gentoo/packages?name=app-misc~2Ftmux') printf '%b' '{"data":[{"repo":"gentoo","slug":"app-misc~2Ftmuxp","version":"9999"},{"repo":"gentoo","slug":"app-misc~2Ftmux","version":"3.6a"},{"repo":"not_gentoo","slug":"app-misc~2Ftmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/alpine_edge/packages?name=tmux') printf '%b' '{"data":[{"repo":"alpine_edge","slug":"tmuxp","version":"9999"},{"repo":"alpine_edge","slug":"tmux","version":"3.6a"},{"repo":"not_alpine_edge","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/fedora_44/packages?name=tmux') printf '%b' '{"data":[{"repo":"fedora_44","slug":"tmuxp","version":"9999"},{"repo":"fedora_44","slug":"tmux","version":"3.6a"},{"repo":"not_fedora_44","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/opensuse_tumbleweed/packages?name=tmux') printf '%b' '{"data":[{"repo":"opensuse_tumbleweed","slug":"tmuxp","version":"9999"},{"repo":"opensuse_tumbleweed","slug":"tmux","version":"3.6a"},{"repo":"not_opensuse_tumbleweed","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/slackbuilds/packages?name=tmux') printf '%b' '{"data":[{"repo":"slackbuilds","slug":"tmuxp","version":"9999"},{"repo":"slackbuilds","slug":"tmux","version":"3.6a"},{"repo":"not_slackbuilds","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/artix/packages?name=tmux') printf '%b' '{"data":[{"repo":"artix","slug":"tmuxp","version":"9999"},{"repo":"artix","slug":"tmux","version":"3.6a"},{"repo":"not_artix","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/manjaro_stable/packages?name=tmux') printf '%b' '{"data":[{"repo":"manjaro_stable","slug":"tmuxp","version":"9999"},{"repo":"manjaro_stable","slug":"tmux","version":"3.8-1"},{"repo":"not_manjaro_stable","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/kali_rolling/packages?name=tmux') printf '%b' '{"data":[{"repo":"kali_rolling","slug":"tmuxp","version":"9999"},{"repo":"kali_rolling","slug":"tmux","version":"3.6a"},{"repo":"not_kali_rolling","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/parrot/packages?name=tmux') printf '%b' '{"data":[{"repo":"parrot","slug":"tmuxp","version":"9999"},{"repo":"parrot","slug":"tmux","version":"3.6a"},{"repo":"not_parrot","slug":"tmux","version":"8888"}]}' ;;
  'https://invent.kde.org/api/v4/projects/plasma%2Fplasma-desktop/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%s' '[{"name":"6.6.2"}]' ;;
  'https://www.kernel.org/releases.json') printf '%s' '{"releases":[{"moniker":"mainline","version":"7.4-rc7"},{"moniker":"stable","version":"7.3.9"},{"moniker":"longterm","version":"6.18.68"}],"latest_stable":{"version":"7.3.9"}}' ;;
  'https://repology.org/api/v1/project/tmux') printf '%s' '[{"repo":"crux_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"guix_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"chimera_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"kiss_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"exherbo_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"solus_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"mageia_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"openmandriva_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"openwrt_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"pkgsrc_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"}]' ;;
  'https://repology.org/api/v1/project/wget') printf '%s' '[{"repo":"cachyos_stable","version":"1.2.3"},{"repo":"endeavouros_stable","version":"1.2.3"},{"repo":"pardus_stable","version":"1.2.3"},{"repo":"rpmfusion_stable","version":"1.2.3"},{"repo":"fink_stable","version":"1.2.3"},{"repo":"rudix_stable","version":"1.2.3"},{"repo":"luarocks_stable","version":"1.2.3"}]' ;;
  'https://ftp.gnu.org/gnu/make/') printf '%s' '<a href="make-4.4.1.tar.gz">make-4.4.1.tar.gz</a>' ;;
  'https://dist.pkgx.dev/gnu.org/wget/versions.txt') printf '1.21.0\n1.22.0\n' ;;
  'https://api.flakehub.com/f/DeterminateSystems/flake-checker/releases') printf '%s' '[{"version":"0.2.15"},{"version":"0.2.14"}]' ;;
  'https://pkg.bot/api/repos/manjaro_stable/packages?name=missing') printf '%s' '{"data":[{"repo":"manjaro_stable","slug":"missing-extra","version":"100"}]}' ;;
  'https://repo.manjaro.org/') exit 0 ;;
  'https://summer.exherbo.org/repositories/arbor/index.html') exit 0 ;;
  'https://aur.archlinux.org') exit 0 ;;
  *) printf 'Unexpected mock URL: %s\n' "$url" >&2; exit 22 ;;
esac
SH
chmod +x "$TMP/bin/wget"
PATH="$TMP/bin:$PATH" "$BINARY" query 'pypi' 'requests' | grep -Fqx 'Latest: 2.32.5'
PATH="$TMP/bin:$PATH" "$BINARY" query 'crates-io' 'serde' | grep -Fqx 'Latest: 1.0.228'
PATH="$TMP/bin:$PATH" "$BINARY" query 'npm' 'express' | grep -Fqx 'Latest: 5.1.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'rubygems' 'rails' | grep -Fqx 'Latest: 8.0.2'
PATH="$TMP/bin:$PATH" "$BINARY" query 'homebrew-core' 'wget' | grep -Fqx 'Latest: 1.25.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'homebrew-cask' 'firefox' | grep -Fqx 'Latest: 145.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'arch-aur' 'yay' | grep -Fqx 'Latest: 12.5.2-1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'arch-official' 'tmux' | grep -Fqx 'Latest: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'debian' 'tmux' | grep -Fqx 'Latest: 3.5a-3'
PATH="$TMP/bin:$PATH" "$BINARY" query 'macports' 'tmux' | grep -Fqx 'Latest: 3.8'
PATH="$TMP/bin:$PATH" "$BINARY" query 'cpan' 'Moose' | grep -Fqx 'Latest: 2.2207'
PATH="$TMP/bin:$PATH" "$BINARY" query 'maven-central' 'org.apache.commons:commons-lang3' | grep -Fqx 'Latest: 3.18.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'conda-forge' 'numpy' | grep -Fqx 'Latest: 2.4.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'ubuntu' 'tmux' | grep -Fqx 'Latest: 3.5a-1ubuntu1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'void-packages' 'tmux' | grep -Fqx 'Latest: 3.8'
PATH="$TMP/bin:$PATH" "$BINARY" query 'spack' 'zlib' | grep -Fqx 'Declared version: 1.3.1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'gnome' 'gtk' | grep -Fqx 'Recently updated tag: 4.18.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'xfce' 'xfce4-panel' | grep -Fqx 'Recently updated tag: xfce4-panel-4.20.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'nixpkgs' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'gentoo' 'app-misc~2Ftmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'alpine-aports' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'fedora' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'opensuse' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'slackbuilds' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'artix' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'manjaro' 'tmux' | grep -Fqx 'Indexed version: 3.8-1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'kali' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'parrot' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package accepted' >&2; exit 1
fi
# Every registered source is metadata-enabled now; unknown sources must fail.
if PATH="$TMP/bin:$PATH" "$BINARY" query nonexistent-source tmux >/dev/null 2>&1; then
  echo 'unregistered source incorrectly accepted' >&2; exit 1
fi
PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
PATH="$TMP/bin:$PATH" "$BINARY" query kde plasma-desktop | grep -Fqx 'Recently updated tag: 6.6.2'
PATH="$TMP/bin:$PATH" "$BINARY" query kernel-org stable | grep -Fqx 'Latest: 7.3.9'
PATH="$TMP/bin:$PATH" "$BINARY" query kernel-org mainline | grep -Fqx 'Latest: 7.4-rc7'
PATH="$TMP/bin:$PATH" "$BINARY" query crux-ports tmux | grep -Fqx 'Indexed repository: crux_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query crux-ports tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-guix tmux | grep -Fqx 'Indexed repository: guix_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-guix tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query chimera-cports tmux | grep -Fqx 'Indexed repository: chimera_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query chimera-cports tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query kiss tmux | grep -Fqx 'Indexed repository: kiss_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query kiss tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query exherbo tmux | grep -Fqx 'Indexed repository: exherbo_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query exherbo tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query solus tmux | grep -Fqx 'Indexed repository: solus_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query solus tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query mageia tmux | grep -Fqx 'Indexed repository: mageia_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query mageia tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query openmandriva tmux | grep -Fqx 'Indexed repository: openmandriva_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query openmandriva tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query openwrt tmux | grep -Fqx 'Indexed repository: openwrt_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query openwrt tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgsrc tmux | grep -Fqx 'Indexed repository: pkgsrc_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgsrc tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query cachyos wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query cachyos wget | grep -Fqx 'Indexed repository: cachyos_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query endeavouros wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query endeavouros wget | grep -Fqx 'Indexed repository: endeavouros_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query pardus wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query pardus wget | grep -Fqx 'Indexed repository: pardus_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query rpmfusion wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query rpmfusion wget | grep -Fqx 'Indexed repository: rpmfusion_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query fink wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query fink wget | grep -Fqx 'Indexed repository: fink_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query rudix wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query rudix wget | grep -Fqx 'Indexed repository: rudix_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query luarocks wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query luarocks wget | grep -Fqx 'Indexed repository: luarocks_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-ftp make | grep -Fqx 'Listed archive: 4.4.1'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgx-pantry gnu.org~wget | grep -Fqx 'Listed version: 1.22.0'
PATH="$TMP/bin:$PATH" "$BINARY" query flakehub DeterminateSystems~flake-checker | grep -Fqx 'Listed release: 0.2.15'
if PATH="$TMP/bin:$PATH" "$BINARY" query flakehub '../evil' >/dev/null 2>&1; then echo 'invalid flake accepted' >&2; exit 1; fi
# Search results may contain partial matches, but must never resolve them.
if PATH="$TMP/bin:$PATH" "$BINARY" query manjaro missing > "$TMP/pkg-bot-missing.out" 2>&1; then
  echo 'pkg.bot partial match incorrectly accepted' >&2; exit 1
fi
grep -q 'exact package' "$TMP/pkg-bot-missing.out"
# Fully mocked HTTP probes; tests never touch live repository networks.
# Wget mock: deterministic HTTP and transport conditions, no real network.
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
method=GET
for arg do
  [ "$arg" = '--spider' ] && method=HEAD
  case "$arg" in
    --user-agent=*) agent=$(printf '%s' "$arg" | sed 's/^--user-agent=//') ;;
    --server-response) headers=yes ;;
    --https-only) secure=yes ;;
  esac
  url=$arg
done
[ "$agent" = '3pm/0.2 (+https://github.com/Yicket-Industries/3pm)' ] || exit 2
[ "$headers" = yes ] && [ "$secure" = yes ] || exit 2
case "$url" in
  https://crates.io/api/v1/crates/serde|https://registry.npmjs.org/express/latest)
    [ "$method" = GET ] || exit 8 ;;
  https://codeberg.org/guix/guix)
    [ "$method" = HEAD ] || exit 8 ;;
  https://repo.manjaro.org/|https://summer.exherbo.org/repositories/arbor/index.html)
    [ "$method" = HEAD ] || [ "$PROBE_SCENARIO" = head-blocked ] || exit 8 ;;
  *) exit 8 ;;
esac
case "$PROBE_SCENARIO" in
  intermittent)
    if [ ! -f "$PROBE_COUNTER" ]; then
      : > "$PROBE_COUNTER"
      printf '  HTTP/1.1 503 Service Unavailable\n' >&2; exit 8
    fi ;;
  rate-limit) printf '  HTTP/1.1 429 Too Many Requests\n' >&2; exit 8 ;;
  not-found) printf '  HTTP/1.1 404 Not Found\n' >&2; exit 8 ;;
  timeout) exit 4 ;;
  head-blocked)
    if [ "$method" = HEAD ]; then printf '  HTTP/1.1 405 Method Not Allowed\n' >&2; exit 8; fi ;;
esac
printf '  HTTP/1.1 200 OK\n' >&2
SH
chmod +x "$TMP/bin/wget"
for source in manjaro exherbo crates-io npm gnu-guix; do
  PATH="$TMP/bin:$PATH" "$BINARY" probe "$source" | grep -q 'Transport probe: 1/1 reachable'
done
PATH="$TMP/bin:$PATH" "$BINARY" probe npm | grep -Fq 'https://registry.npmjs.org/express/latest'
PATH="$TMP/bin:$PATH" "$BINARY" probe crates-io | grep -Fq 'https://crates.io/api/v1/crates/serde'
PATH="$TMP/bin:$PATH" "$BINARY" probe gnu-guix | grep -Fq 'https://codeberg.org/guix/guix'
"$BINARY" repo gnu-guix | grep -Fq 'URL: https://codeberg.org/guix/guix'
PROBE_COUNTER="$TMP/probe-first" PROBE_SCENARIO=intermittent PATH="$TMP/bin:$PATH" \
  "$BINARY" probe npm > "$TMP/probe-result"
grep -Eq '^npm[[:space:]]+unstable ' "$TMP/probe-result"
grep -Fq 'attempts=2' "$TMP/probe-result"
PROBE_SCENARIO=head-blocked PATH="$TMP/bin:$PATH" "$BINARY" probe manjaro > "$TMP/probe-result"
grep -Fq 'HEAD rejected; GET succeeded' "$TMP/probe-result"
for scenario in rate-limit not-found timeout; do
  if PROBE_SCENARIO="$scenario" PATH="$TMP/bin:$PATH" "$BINARY" probe npm > "$TMP/probe-result"; then
    echo "expected probe failure for $scenario" >&2; exit 1
  fi
  case "$scenario" in
    rate-limit) grep -q rate-limited "$TMP/probe-result" ;;
    not-found) grep -q http-error "$TMP/probe-result" ;;
    timeout) grep -q unreachable "$TMP/probe-result" ;;
  esac
done
# Real GNU Autotools generates this Makefile from Makefile.am.
grep -Eq '^prefix = /usr$' Makefile
grep -Fq 'bindir = ${exec_prefix}/bin' Makefile
grep -q 'THREEPM_DEFAULT_SOURCES' Makefile
# Staged installation must not touch the host operating system.
make -s install DESTDIR="$TMP/stage"
test -x "$TMP/stage/usr/bin/3pm"
test -f "$TMP/stage/usr/share/3pm/sources.tsv"
test -f "$TMP/stage/usr/share/3pm/recipes/tmux.toml"
"$TMP/stage/usr/bin/3pm" --sources "$TMP/stage/usr/share/3pm/sources.tsv" repos --validate | grep -q '50 total'
make -s uninstall DESTDIR="$TMP/stage"
test ! -e "$TMP/stage/usr/bin/3pm"
# Offline end-to-end source installation: pinned archive, make, install and
# unattended mode are tested without modifying the host system.
mkdir -p "$TMP/fixture/demo-1.0" "$TMP/fixture-recipes" "$TMP/home"
cat > "$TMP/fixture/demo-1.0/Makefile" <<'MAKE'
all:
	@printf 'demo compiled\n'
install:
	@mkdir -p "$(PREFIX)/bin"
	@printf '#!/bin/sh\necho 3pm-demo\n' > "$(PREFIX)/bin/demo"
	@chmod 755 "$(PREFIX)/bin/demo"
MAKE
tar -czf "$TMP/demo-source.tar.gz" -C "$TMP/fixture" demo-1.0
checksum=$(python3 - "$TMP/demo-source.tar.gz" <<'PY'
import hashlib,sys
print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())
PY
)
cat > "$TMP/fixture-recipes/demo.toml" <<EOF
[package]
name = "demo"
version = "1.0"
[recipe]
repository = "3pm-test"
revision = 1
[source]
repository = "3pm-test"
origin = "https://example.test/demo"
archive = "https://example.test/demo.tar.gz"
sha256 = "$checksum"
[dependencies]
runtime = []
build = []
[build]
system = "make"
EOF
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
out=
previous=
for arg do
  if [ "$previous" = '--output-document' ]; then out=$arg; fi
  previous=$arg
  url=$arg
done
[ "$url" = 'https://example.test/demo.tar.gz' ] || exit 8
[ -n "$out" ] || exit 2
cp "$THREEPM_TEST_ARCHIVE" "$out"
SH
chmod +x "$TMP/bin/wget"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo
test -x "$TMP/prefix/bin/demo"
test "$("$TMP/prefix/bin/demo")" = 3pm-demo
# Installed receipt should prevent recompiling an identical recipe.
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo > "$TMP/reinstall.log" 2>&1
grep -Fq 'SKIP' "$TMP/reinstall.log"
# Losing a receipt must not force recompilation when a verified worktree exists.
test -n "$(find "$TMP/home/.cache/3pm/build" -name '.3pm-build-ok' -print -quit)"
rm "$TMP/prefix/share/3pm/receipts/demo"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo > "$TMP/reuse.log" 2>&1
grep -Fq 'reusing compiled worktree' "$TMP/reuse.log"
test "$("$TMP/prefix/bin/demo")" = 3pm-demo
# A pinned, platform-matched binary should bypass source building entirely.
os=$(uname -s)
case "$os" in Linux) os=linux ;; Darwin) os=macos ;; esac
arch=$(uname -m)
[ "$arch" = arm64 ] && arch=aarch64
mkdir -p "$TMP/binary-fixture/bin" "$TMP/binary-recipes"
printf '#!/bin/sh\necho 3pm-binary\n' > "$TMP/binary-fixture/bin/bindemo"
chmod +x "$TMP/binary-fixture/bin/bindemo"
tar -czf "$TMP/binary.tar.gz" -C "$TMP/binary-fixture" bin
binary_checksum=$(python3 - "$TMP/binary.tar.gz" <<'PY'
import hashlib,sys
print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())
PY
)
cp "$TMP/fixture-recipes/demo.toml" "$TMP/binary-recipes/demo.toml"
cat >> "$TMP/binary-recipes/demo.toml" <<EOF
[binary]
url = "https://example.test/demo-binary.tar.gz"
sha256 = "$binary_checksum"
os = "$os"
arch = "$arch"
EOF
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
out=;previous=
for arg do
  if [ "$previous" = '--output-document' ]; then out=$arg; fi
  previous=$arg
  url=$arg
done
case "$url" in
  https://example.test/demo-binary.tar.gz) cp "$THREEPM_TEST_BINARY" "$out" ;;
  https://example.test/demo.tar.gz) cp "$THREEPM_TEST_ARCHIVE" "$out" ;;
  *) exit 8 ;;
esac
SH
chmod +x "$TMP/bin/wget"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" THREEPM_TEST_BINARY="$TMP/binary.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/binary-recipes" --prefix "$TMP/binary-prefix" install demo > "$TMP/binary.log" 2>&1
test "$("$TMP/binary-prefix/bin/bindemo")" = 3pm-binary
grep -Fq 'BINARY' "$TMP/binary.log"
# A mismatched pin MUST prevent both downloads being accepted and execution.
mkdir -p "$TMP/invalid-recipes"
sed "s|sha256 = \"$checksum\"|sha256 = \"0000000000000000000000000000000000000000000000000000000000000000\"|" \
  "$TMP/fixture-recipes/demo.toml" > "$TMP/invalid-recipes/demo.toml"
if HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
    "$BINARY" --yes --recipes "$TMP/invalid-recipes" --prefix "$TMP/wrong-prefix" install demo > "$TMP/reject.log" 2>&1; then
  echo "mismatched pinned source hash was accepted" >&2; exit 1
fi
grep -q 'SHA-256 mismatch' "$TMP/reject.log"
test ! -e "$TMP/wrong-prefix/bin/demo"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" fetch demo

echo '3PM C tests: passed'

"$BINARY" --recipes "$ROOT" plan tmux > "$TMP/plan.json"
grep -q '"install_enabled": false' "$TMP/plan.json"
grep -q '"source_repository": "github-releases"' "$TMP/plan.json"
# Recipe parser accepts compiler/configuration options without misparsing them as dependencies.
mkdir -p "$TMP/flag-recipes"
sed '/^system = "autotools"$/a\
configure_args = ["--without-cxx", "--enable-widec"]' "$ROOT/ncurses.toml" > "$TMP/flag-recipes/ncurses.toml"
"$BINARY" --recipes "$TMP/flag-recipes" list | grep -q '^ncurses '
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
if "$BINARY" --recipes "$TMP/missing" plan tmux > /dev/null 2> "$TMP/error"; then
  echo 'expected missing dependency failure' >&2; exit 1
fi
grep -q 'missing dependency' "$TMP/error"

mkdir "$TMP/cycle"
cp "$ROOT/tmux.toml" "$TMP/cycle/tmux.toml"
cp "$ROOT/libevent.toml" "$TMP/cycle/libevent.toml"
cp "$ROOT/make.toml" "$TMP/cycle/make.toml"
cp "$ROOT/ncurses.toml" "$TMP/cycle/ncurses.toml"
sed 's/runtime = \[\]/runtime = ["tmux"]/' "$ROOT/libevent.toml" > "$TMP/cycle/libevent.toml"
if "$BINARY" --recipes "$TMP/cycle" plan tmux > /dev/null 2> "$TMP/error"; then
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

# Deterministic network adapter tests with a curl mock.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
for arg do
  [ "$arg" = '--server-response' ] && probe_mode=yes
  url=$arg
done
if [ "${probe_mode:-}" = yes ]; then
  case "$url" in
    https://aur.archlinux.org) printf '  HTTP/1.1 200 OK\n' >&2; exit 0 ;;
    *) exit 8 ;;
  esac
fi
case "$url" in
  'https://pypi.org/pypi/requests/json') printf '%b' '{"info":{"version":"2.32.5"}}' ;;
  'https://crates.io/api/v1/crates/serde') printf '%b' '{"crate":{"newest_version":"1.0.228"}}' ;;
  'https://registry.npmjs.org/express/latest') printf '%b' '{"version":"5.1.0"}' ;;
  'https://rubygems.org/api/v1/gems/rails.json') printf '%b' '{"version":"8.0.2"}' ;;
  'https://formulae.brew.sh/api/formula/wget.json') printf '%b' '{"versions":{"stable":"1.25.0"}}' ;;
  'https://formulae.brew.sh/api/cask/firefox.json') printf '%b' '{"version":"145.0"}' ;;
  'https://aur.archlinux.org/rpc/v5/info/yay') printf '%b' '{"results":[{"Version":"12.5.2-1"}]}' ;;
  'https://archlinux.org/packages/search/json/?name=tmux') printf '%b' '{"results":[{"pkgver":"3.6a"}]}' ;;
  'https://sources.debian.org/api/src/tmux/') printf '%b' '{"versions":[{"version":"3.5a-3"}]}' ;;
  'https://ports.macports.org/api/v1/ports/tmux/') printf '%b' '{"version":"3.8"}' ;;
  'https://fastapi.metacpan.org/v1/release/Moose') printf '%b' '{"version":"2.2207"}' ;;
  'https://search.maven.org/solrsearch/select?q=g%3A%22org.apache.commons%22%20AND%20a%3A%22commons-lang3%22&rows=1&wt=json') printf '%b' '{"response":{"docs":[{"latestVersion":"3.18.0"}]}}' ;;
  'https://api.anaconda.org/package/conda-forge/numpy') printf '%b' '{"latest_version":"2.4.0"}' ;;
  'https://api.launchpad.net/1.0/ubuntu/+archive/primary?ws.op=getPublishedSources&source_name=tmux&exact_match=true') printf '%b' '{"entries":[{"source_package_version":"3.5a-1ubuntu1"}]}' ;;
  'https://raw.githubusercontent.com/void-linux/void-packages/master/srcpkgs/tmux/template') printf '%b' 'pkgname=tmux\nversion=3.8\n' ;;
  'https://raw.githubusercontent.com/spack/spack-packages/develop/repos/spack_repo/builtin/packages/zlib/package.py') printf '%b' 'class Zlib(Package):\n    version("develop", branch="main")\n    version("1.3.1", sha256="abcd")\n' ;;
  'https://gitlab.gnome.org/api/v4/projects/GNOME%2Fgtk/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%b' '[{"name":"4.18.0"}]' ;;
  'https://gitlab.xfce.org/api/v4/projects/xfce%2Fxfce4-panel/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%b' '[{"name":"xfce4-panel-4.20.0"}]' ;;
  'https://pkg.bot/api/repos/nix_unstable/packages?name=tmux') printf '%b' '{"data":[{"repo":"nix_unstable","slug":"tmuxp","version":"9999"},{"repo":"nix_unstable","slug":"tmux","version":"3.6a"},{"repo":"not_nix_unstable","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/gentoo/packages?name=app-misc~2Ftmux') printf '%b' '{"data":[{"repo":"gentoo","slug":"app-misc~2Ftmuxp","version":"9999"},{"repo":"gentoo","slug":"app-misc~2Ftmux","version":"3.6a"},{"repo":"not_gentoo","slug":"app-misc~2Ftmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/alpine_edge/packages?name=tmux') printf '%b' '{"data":[{"repo":"alpine_edge","slug":"tmuxp","version":"9999"},{"repo":"alpine_edge","slug":"tmux","version":"3.6a"},{"repo":"not_alpine_edge","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/fedora_44/packages?name=tmux') printf '%b' '{"data":[{"repo":"fedora_44","slug":"tmuxp","version":"9999"},{"repo":"fedora_44","slug":"tmux","version":"3.6a"},{"repo":"not_fedora_44","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/opensuse_tumbleweed/packages?name=tmux') printf '%b' '{"data":[{"repo":"opensuse_tumbleweed","slug":"tmuxp","version":"9999"},{"repo":"opensuse_tumbleweed","slug":"tmux","version":"3.6a"},{"repo":"not_opensuse_tumbleweed","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/slackbuilds/packages?name=tmux') printf '%b' '{"data":[{"repo":"slackbuilds","slug":"tmuxp","version":"9999"},{"repo":"slackbuilds","slug":"tmux","version":"3.6a"},{"repo":"not_slackbuilds","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/artix/packages?name=tmux') printf '%b' '{"data":[{"repo":"artix","slug":"tmuxp","version":"9999"},{"repo":"artix","slug":"tmux","version":"3.6a"},{"repo":"not_artix","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/manjaro_stable/packages?name=tmux') printf '%b' '{"data":[{"repo":"manjaro_stable","slug":"tmuxp","version":"9999"},{"repo":"manjaro_stable","slug":"tmux","version":"3.8-1"},{"repo":"not_manjaro_stable","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/kali_rolling/packages?name=tmux') printf '%b' '{"data":[{"repo":"kali_rolling","slug":"tmuxp","version":"9999"},{"repo":"kali_rolling","slug":"tmux","version":"3.6a"},{"repo":"not_kali_rolling","slug":"tmux","version":"8888"}]}' ;;
  'https://pkg.bot/api/repos/parrot/packages?name=tmux') printf '%b' '{"data":[{"repo":"parrot","slug":"tmuxp","version":"9999"},{"repo":"parrot","slug":"tmux","version":"3.6a"},{"repo":"not_parrot","slug":"tmux","version":"8888"}]}' ;;
  'https://invent.kde.org/api/v4/projects/plasma%2Fplasma-desktop/repository/tags?per_page=1&order_by=updated&sort=desc') printf '%s' '[{"name":"6.6.2"}]' ;;
  'https://www.kernel.org/releases.json') printf '%s' '{"releases":[{"moniker":"mainline","version":"7.4-rc7"},{"moniker":"stable","version":"7.3.9"},{"moniker":"longterm","version":"6.18.68"}],"latest_stable":{"version":"7.3.9"}}' ;;
  'https://repology.org/api/v1/project/tmux') printf '%s' '[{"repo":"crux_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"guix_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"chimera_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"kiss_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"exherbo_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"solus_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"mageia_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"openmandriva_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"openwrt_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"},{"repo":"pkgsrc_rolling","version":"3.6a"},{"repo":"otherrepo","version":"999.0"}]' ;;
  'https://repology.org/api/v1/project/wget') printf '%s' '[{"repo":"cachyos_stable","version":"1.2.3"},{"repo":"endeavouros_stable","version":"1.2.3"},{"repo":"pardus_stable","version":"1.2.3"},{"repo":"rpmfusion_stable","version":"1.2.3"},{"repo":"fink_stable","version":"1.2.3"},{"repo":"rudix_stable","version":"1.2.3"},{"repo":"luarocks_stable","version":"1.2.3"}]' ;;
  'https://ftp.gnu.org/gnu/make/') printf '%s' '<a href="make-4.4.1.tar.gz">make-4.4.1.tar.gz</a>' ;;
  'https://dist.pkgx.dev/gnu.org/wget/versions.txt') printf '1.21.0\n1.22.0\n' ;;
  'https://api.flakehub.com/f/DeterminateSystems/flake-checker/releases') printf '%s' '[{"version":"0.2.15"},{"version":"0.2.14"}]' ;;
  'https://pkg.bot/api/repos/manjaro_stable/packages?name=missing') printf '%s' '{"data":[{"repo":"manjaro_stable","slug":"missing-extra","version":"100"}]}' ;;
  'https://repo.manjaro.org/') exit 0 ;;
  'https://summer.exherbo.org/repositories/arbor/index.html') exit 0 ;;
  'https://aur.archlinux.org') exit 0 ;;
  *) printf 'Unexpected mock URL: %s\n' "$url" >&2; exit 22 ;;
esac
SH
chmod +x "$TMP/bin/wget"
PATH="$TMP/bin:$PATH" "$BINARY" query 'pypi' 'requests' | grep -Fqx 'Latest: 2.32.5'
PATH="$TMP/bin:$PATH" "$BINARY" query 'crates-io' 'serde' | grep -Fqx 'Latest: 1.0.228'
PATH="$TMP/bin:$PATH" "$BINARY" query 'npm' 'express' | grep -Fqx 'Latest: 5.1.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'rubygems' 'rails' | grep -Fqx 'Latest: 8.0.2'
PATH="$TMP/bin:$PATH" "$BINARY" query 'homebrew-core' 'wget' | grep -Fqx 'Latest: 1.25.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'homebrew-cask' 'firefox' | grep -Fqx 'Latest: 145.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'arch-aur' 'yay' | grep -Fqx 'Latest: 12.5.2-1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'arch-official' 'tmux' | grep -Fqx 'Latest: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'debian' 'tmux' | grep -Fqx 'Latest: 3.5a-3'
PATH="$TMP/bin:$PATH" "$BINARY" query 'macports' 'tmux' | grep -Fqx 'Latest: 3.8'
PATH="$TMP/bin:$PATH" "$BINARY" query 'cpan' 'Moose' | grep -Fqx 'Latest: 2.2207'
PATH="$TMP/bin:$PATH" "$BINARY" query 'maven-central' 'org.apache.commons:commons-lang3' | grep -Fqx 'Latest: 3.18.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'conda-forge' 'numpy' | grep -Fqx 'Latest: 2.4.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'ubuntu' 'tmux' | grep -Fqx 'Latest: 3.5a-1ubuntu1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'void-packages' 'tmux' | grep -Fqx 'Latest: 3.8'
PATH="$TMP/bin:$PATH" "$BINARY" query 'spack' 'zlib' | grep -Fqx 'Declared version: 1.3.1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'gnome' 'gtk' | grep -Fqx 'Recently updated tag: 4.18.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'xfce' 'xfce4-panel' | grep -Fqx 'Recently updated tag: xfce4-panel-4.20.0'
PATH="$TMP/bin:$PATH" "$BINARY" query 'nixpkgs' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'gentoo' 'app-misc~2Ftmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'alpine-aports' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'fedora' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'opensuse' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'slackbuilds' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'artix' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'manjaro' 'tmux' | grep -Fqx 'Indexed version: 3.8-1'
PATH="$TMP/bin:$PATH" "$BINARY" query 'kali' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query 'parrot' 'tmux' | grep -Fqx 'Indexed version: 3.6a'
if PATH="$TMP/bin:$PATH" "$BINARY" query pypi '../evil' >/dev/null 2>&1; then
  echo 'invalid package accepted' >&2; exit 1
fi
# Every registered source is metadata-enabled now; unknown sources must fail.
if PATH="$TMP/bin:$PATH" "$BINARY" query nonexistent-source tmux >/dev/null 2>&1; then
  echo 'unregistered source incorrectly accepted' >&2; exit 1
fi
PATH="$TMP/bin:$PATH" "$BINARY" probe arch-aur | grep -q 'Transport probe: 1/1 reachable'
PATH="$TMP/bin:$PATH" "$BINARY" query kde plasma-desktop | grep -Fqx 'Recently updated tag: 6.6.2'
PATH="$TMP/bin:$PATH" "$BINARY" query kernel-org stable | grep -Fqx 'Latest: 7.3.9'
PATH="$TMP/bin:$PATH" "$BINARY" query kernel-org mainline | grep -Fqx 'Latest: 7.4-rc7'
PATH="$TMP/bin:$PATH" "$BINARY" query crux-ports tmux | grep -Fqx 'Indexed repository: crux_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query crux-ports tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-guix tmux | grep -Fqx 'Indexed repository: guix_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-guix tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query chimera-cports tmux | grep -Fqx 'Indexed repository: chimera_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query chimera-cports tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query kiss tmux | grep -Fqx 'Indexed repository: kiss_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query kiss tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query exherbo tmux | grep -Fqx 'Indexed repository: exherbo_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query exherbo tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query solus tmux | grep -Fqx 'Indexed repository: solus_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query solus tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query mageia tmux | grep -Fqx 'Indexed repository: mageia_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query mageia tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query openmandriva tmux | grep -Fqx 'Indexed repository: openmandriva_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query openmandriva tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query openwrt tmux | grep -Fqx 'Indexed repository: openwrt_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query openwrt tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgsrc tmux | grep -Fqx 'Indexed repository: pkgsrc_rolling'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgsrc tmux | grep -Fqx 'Indexed version: 3.6a'
PATH="$TMP/bin:$PATH" "$BINARY" query cachyos wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query cachyos wget | grep -Fqx 'Indexed repository: cachyos_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query endeavouros wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query endeavouros wget | grep -Fqx 'Indexed repository: endeavouros_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query pardus wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query pardus wget | grep -Fqx 'Indexed repository: pardus_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query rpmfusion wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query rpmfusion wget | grep -Fqx 'Indexed repository: rpmfusion_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query fink wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query fink wget | grep -Fqx 'Indexed repository: fink_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query rudix wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query rudix wget | grep -Fqx 'Indexed repository: rudix_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query luarocks wget | grep -Fqx 'Indexed version: 1.2.3'
PATH="$TMP/bin:$PATH" "$BINARY" query luarocks wget | grep -Fqx 'Indexed repository: luarocks_stable'
PATH="$TMP/bin:$PATH" "$BINARY" query gnu-ftp make | grep -Fqx 'Listed archive: 4.4.1'
PATH="$TMP/bin:$PATH" "$BINARY" query pkgx-pantry gnu.org~wget | grep -Fqx 'Listed version: 1.22.0'
PATH="$TMP/bin:$PATH" "$BINARY" query flakehub DeterminateSystems~flake-checker | grep -Fqx 'Listed release: 0.2.15'
if PATH="$TMP/bin:$PATH" "$BINARY" query flakehub '../evil' >/dev/null 2>&1; then echo 'invalid flake accepted' >&2; exit 1; fi
# Search results may contain partial matches, but must never resolve them.
if PATH="$TMP/bin:$PATH" "$BINARY" query manjaro missing > "$TMP/pkg-bot-missing.out" 2>&1; then
  echo 'pkg.bot partial match incorrectly accepted' >&2; exit 1
fi
grep -q 'exact package' "$TMP/pkg-bot-missing.out"
# Fully mocked HTTP probes; tests never touch live repository networks.
# Wget mock: deterministic HTTP and transport conditions, no real network.
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
method=GET
for arg do
  [ "$arg" = '--spider' ] && method=HEAD
  case "$arg" in
    --user-agent=*) agent=$(printf '%s' "$arg" | sed 's/^--user-agent=//') ;;
    --server-response) headers=yes ;;
    --https-only) secure=yes ;;
  esac
  url=$arg
done
[ "$agent" = '3pm/0.2 (+https://github.com/Yicket-Industries/3pm)' ] || exit 2
[ "$headers" = yes ] && [ "$secure" = yes ] || exit 2
case "$url" in
  https://crates.io/api/v1/crates/serde|https://registry.npmjs.org/express/latest)
    [ "$method" = GET ] || exit 8 ;;
  https://codeberg.org/guix/guix)
    [ "$method" = HEAD ] || exit 8 ;;
  https://repo.manjaro.org/|https://summer.exherbo.org/repositories/arbor/index.html)
    [ "$method" = HEAD ] || [ "$PROBE_SCENARIO" = head-blocked ] || exit 8 ;;
  *) exit 8 ;;
esac
case "$PROBE_SCENARIO" in
  intermittent)
    if [ ! -f "$PROBE_COUNTER" ]; then
      : > "$PROBE_COUNTER"
      printf '  HTTP/1.1 503 Service Unavailable\n' >&2; exit 8
    fi ;;
  rate-limit) printf '  HTTP/1.1 429 Too Many Requests\n' >&2; exit 8 ;;
  not-found) printf '  HTTP/1.1 404 Not Found\n' >&2; exit 8 ;;
  timeout) exit 4 ;;
  head-blocked)
    if [ "$method" = HEAD ]; then printf '  HTTP/1.1 405 Method Not Allowed\n' >&2; exit 8; fi ;;
esac
printf '  HTTP/1.1 200 OK\n' >&2
SH
chmod +x "$TMP/bin/wget"
for source in manjaro exherbo crates-io npm gnu-guix; do
  PATH="$TMP/bin:$PATH" "$BINARY" probe "$source" | grep -q 'Transport probe: 1/1 reachable'
done
PATH="$TMP/bin:$PATH" "$BINARY" probe npm | grep -Fq 'https://registry.npmjs.org/express/latest'
PATH="$TMP/bin:$PATH" "$BINARY" probe crates-io | grep -Fq 'https://crates.io/api/v1/crates/serde'
PATH="$TMP/bin:$PATH" "$BINARY" probe gnu-guix | grep -Fq 'https://codeberg.org/guix/guix'
"$BINARY" repo gnu-guix | grep -Fq 'URL: https://codeberg.org/guix/guix'
PROBE_COUNTER="$TMP/probe-first" PROBE_SCENARIO=intermittent PATH="$TMP/bin:$PATH" \
  "$BINARY" probe npm > "$TMP/probe-result"
grep -Eq '^npm[[:space:]]+unstable ' "$TMP/probe-result"
grep -Fq 'attempts=2' "$TMP/probe-result"
PROBE_SCENARIO=head-blocked PATH="$TMP/bin:$PATH" "$BINARY" probe manjaro > "$TMP/probe-result"
grep -Fq 'HEAD rejected; GET succeeded' "$TMP/probe-result"
for scenario in rate-limit not-found timeout; do
  if PROBE_SCENARIO="$scenario" PATH="$TMP/bin:$PATH" "$BINARY" probe npm > "$TMP/probe-result"; then
    echo "expected probe failure for $scenario" >&2; exit 1
  fi
  case "$scenario" in
    rate-limit) grep -q rate-limited "$TMP/probe-result" ;;
    not-found) grep -q http-error "$TMP/probe-result" ;;
    timeout) grep -q unreachable "$TMP/probe-result" ;;
  esac
done
# Real GNU Autotools generates this Makefile from Makefile.am.
grep -Eq '^prefix = /usr$' Makefile
grep -Fq 'bindir = ${exec_prefix}/bin' Makefile
grep -q 'THREEPM_DEFAULT_SOURCES' Makefile
# Staged installation must not touch the host operating system.
make -s install DESTDIR="$TMP/stage"
test -x "$TMP/stage/usr/bin/3pm"
test -f "$TMP/stage/usr/share/3pm/sources.tsv"
test -f "$TMP/stage/usr/share/3pm/recipes/tmux.toml"
"$TMP/stage/usr/bin/3pm" --sources "$TMP/stage/usr/share/3pm/sources.tsv" repos --validate | grep -q '50 total'
make -s uninstall DESTDIR="$TMP/stage"
test ! -e "$TMP/stage/usr/bin/3pm"
# Offline end-to-end source installation: pinned archive, make, install and
# unattended mode are tested without modifying the host system.
mkdir -p "$TMP/fixture/demo-1.0" "$TMP/fixture-recipes" "$TMP/home"
cat > "$TMP/fixture/demo-1.0/Makefile" <<'MAKE'
all:
	@printf 'demo compiled\n'
install:
	@mkdir -p "$(PREFIX)/bin"
	@printf '#!/bin/sh\necho 3pm-demo\n' > "$(PREFIX)/bin/demo"
	@chmod 755 "$(PREFIX)/bin/demo"
MAKE
tar -czf "$TMP/demo-source.tar.gz" -C "$TMP/fixture" demo-1.0
checksum=$(python3 - "$TMP/demo-source.tar.gz" <<'PY'
import hashlib,sys
print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())
PY
)
cat > "$TMP/fixture-recipes/demo.toml" <<EOF
[package]
name = "demo"
version = "1.0"
[recipe]
repository = "3pm-test"
revision = 1
[source]
repository = "3pm-test"
origin = "https://example.test/demo"
archive = "https://example.test/demo.tar.gz"
sha256 = "$checksum"
[dependencies]
runtime = []
build = []
[build]
system = "make"
EOF
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
out=
previous=
for arg do
  if [ "$previous" = '--output-document' ]; then out=$arg; fi
  previous=$arg
  url=$arg
done
[ "$url" = 'https://example.test/demo.tar.gz' ] || exit 8
[ -n "$out" ] || exit 2
cp "$THREEPM_TEST_ARCHIVE" "$out"
SH
chmod +x "$TMP/bin/wget"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo
test -x "$TMP/prefix/bin/demo"
test "$("$TMP/prefix/bin/demo")" = 3pm-demo
# Installed receipt should prevent recompiling an identical recipe.
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo > "$TMP/reinstall.log" 2>&1
grep -Fq 'SKIP' "$TMP/reinstall.log"
# Losing a receipt must not force recompilation when a verified worktree exists.
test -n "$(find "$TMP/home/.cache/3pm/build" -name '.3pm-build-ok' -print -quit)"
rm "$TMP/prefix/share/3pm/receipts/demo"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" --prefix "$TMP/prefix" install demo > "$TMP/reuse.log" 2>&1
grep -Fq 'reusing compiled worktree' "$TMP/reuse.log"
test "$("$TMP/prefix/bin/demo")" = 3pm-demo
# A pinned, platform-matched binary should bypass source building entirely.
os=$(uname -s)
case "$os" in Linux) os=linux ;; Darwin) os=macos ;; esac
arch=$(uname -m)
[ "$arch" = arm64 ] && arch=aarch64
mkdir -p "$TMP/binary-fixture/bin" "$TMP/binary-recipes"
printf '#!/bin/sh\necho 3pm-binary\n' > "$TMP/binary-fixture/bin/bindemo"
chmod +x "$TMP/binary-fixture/bin/bindemo"
tar -czf "$TMP/binary.tar.gz" -C "$TMP/binary-fixture" bin
binary_checksum=$(python3 - "$TMP/binary.tar.gz" <<'PY'
import hashlib,sys
print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())
PY
)
cp "$TMP/fixture-recipes/demo.toml" "$TMP/binary-recipes/demo.toml"
cat >> "$TMP/binary-recipes/demo.toml" <<EOF
[binary]
url = "https://example.test/demo-binary.tar.gz"
sha256 = "$binary_checksum"
os = "$os"
arch = "$arch"
EOF
cat > "$TMP/bin/wget" <<'SH'
#!/bin/sh
out=;previous=
for arg do
  if [ "$previous" = '--output-document' ]; then out=$arg; fi
  previous=$arg
  url=$arg
done
case "$url" in
  https://example.test/demo-binary.tar.gz) cp "$THREEPM_TEST_BINARY" "$out" ;;
  https://example.test/demo.tar.gz) cp "$THREEPM_TEST_ARCHIVE" "$out" ;;
  *) exit 8 ;;
esac
SH
chmod +x "$TMP/bin/wget"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" THREEPM_TEST_BINARY="$TMP/binary.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/binary-recipes" --prefix "$TMP/binary-prefix" install demo > "$TMP/binary.log" 2>&1
test "$("$TMP/binary-prefix/bin/bindemo")" = 3pm-binary
grep -Fq 'BINARY' "$TMP/binary.log"
# A mismatched pin MUST prevent both downloads being accepted and execution.
mkdir -p "$TMP/invalid-recipes"
sed "s|sha256 = \"$checksum\"|sha256 = \"0000000000000000000000000000000000000000000000000000000000000000\"|" \
  "$TMP/fixture-recipes/demo.toml" > "$TMP/invalid-recipes/demo.toml"
if HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
    "$BINARY" --yes --recipes "$TMP/invalid-recipes" --prefix "$TMP/wrong-prefix" install demo > "$TMP/reject.log" 2>&1; then
  echo "mismatched pinned source hash was accepted" >&2; exit 1
fi
grep -q 'SHA-256 mismatch' "$TMP/reject.log"
test ! -e "$TMP/wrong-prefix/bin/demo"
HOME="$TMP/home" THREEPM_TEST_ARCHIVE="$TMP/demo-source.tar.gz" PATH="$TMP/bin:$PATH" \
  "$BINARY" --yes --recipes "$TMP/fixture-recipes" fetch demo

echo '3PM C tests: passed'
