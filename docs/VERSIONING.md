# 3PM five-part versioning

Format: MAJOR.MINOR.ATOMICAL.NONCODE-CHANGES.BRANCH

Example: 0.3.0.0.development

- MAJOR: breaking interfaces, file formats or compatibility; reset the other numeric fields to zero.
- MINOR: new backward-compatible capabilities; reset ATOMICAL and NONCODE-CHANGES.
- ATOMICAL: bug fixes and small code changes; reset NONCODE-CHANGES.
- NONCODE-CHANGES: documentation, metadata, and other non-executable revisions; reset nothing.
- BRANCH: the Git channel at configuration time, not a stability claim.

This is a project-specific scheme, **not SemVer 2.0.0**. Do not assume that external
three-field SemVer parsers accept it.

## Branches

Allowed suffixes: main, experimental, development, alpha, nightly, beta,
linux-spc, macos-spc, mac-ci, wintest and source.

A Git checkout gets its actual branch at ./configure time. A release archive
or detached checkout defaults to source. Override explicitly with:

    ./configure --with-release-branch=development

After switching branches, reconfigure to refresh the embedded version.
Release archives are named using the numeric version only; the branch suffix
is build metadata. Avoid treating the branch alone as a release tag.

## Bump workflow

configure.ac AC_INIT is the single numeric source of truth.
Increment only the highest applicable field for a given change.
Version bumps are explicit, not automatic on every Git commit.

    python3 tools/bump-version.py --dry-run atomical
    python3 tools/bump-version.py atomical
    autoreconf -fi
    ./configure
    make
    make check
    ./3pm version

The bump utility edits only configure.ac. It never commits, tags, pushes,
or changes branches.
