#!/bin/sh
# Generate real Autoconf/Automake files for a Git checkout.
set -eu
command -v autoreconf >/dev/null 2>&1 || {
  echo '3PM: install GNU autoconf and automake, then rerun ./autogen.sh' >&2
  exit 1
}
autoreconf --install --force
printf '\nAutotools bootstrap complete. Run ./configure && make && make check.\n'
