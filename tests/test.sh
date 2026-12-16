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
sed 's/^sha256 = "0\{64\}"/sha256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"/' "$ROOT/tmux.toml" > "$TMP/tmux.toml"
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
"$BINARY" repo arch-aur | grep -q 'Metadata format: arch-pkgbuild'
"$BINARY" repo homebrew-core | grep -q 'Platform: macos'
"$BINARY" repo homebrew-core | grep -q 'Integration: catalog (not live)'
if "$BINARY" repo missing-source >/dev/null 2>&1; then
  echo 'expected unknown source failure' >&2; exit 1
fi
# Fail closed on malformed metadata, duplicate identities, or insecure transport.
printf 'broken\tlinux\tdistro\thttp://example.com\tpkgbuild\tcatalog\n' > "$TMP/invalid.tsv"
if "$BINARY" --sources "$TMP/invalid.tsv" repos --validate >/dev/null 2>&1; then
  echo 'expected invalid source URL failure' >&2; exit 1
fi
printf 'same\tlinux\tdistro\thttps://example.com\tpkgbuild\tcatalog\nsame\tmacos\tdistro\thttps://example.org\tpkgbuild\tcatalog\n' > "$TMP/duplicate.tsv"
if "$BINARY" --sources "$TMP/duplicate.tsv" repos --validate >/dev/null 2>&1; then
  echo 'expected duplicate source failure' >&2; exit 1
fi

echo '3PM C tests: passed'
