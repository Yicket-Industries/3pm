#!/usr/bin/env python3
"""Explicit 3PM numeric version bump; never modifies Git state."""
import argparse
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[1]
CONFIGURE = ROOT / "configure.ac"
PATTERN = re.compile(
    r"(?m)^(AC_INIT\(\[3PM\], \[)(\d+)\.(\d+)\.(\d+)\.(\d+)(\], \[)"
)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("part", choices=("major", "minor", "atomical", "noncode"))
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    old = CONFIGURE.read_text(encoding="utf-8")
    matches = list(PATTERN.finditer(old))
    if len(matches) != 1:
        parser.error("expected exactly one four-part AC_INIT version")
    match = matches[0]
    fields = [int(match.group(i)) for i in range(2, 6)]
    index = {"major": 0, "minor": 1, "atomical": 2, "noncode": 3}[args.part]
    fields[index] += 1
    for i in range(index + 1, 4):
        fields[i] = 0
    version = ".".join(map(str, fields))
    if not args.dry_run:
        new = old[:match.start(2)] + version + old[match.end(5):]
        CONFIGURE.write_text(new, encoding="utf-8")
    print(version)

if __name__ == "__main__":
    raise SystemExit(main())
