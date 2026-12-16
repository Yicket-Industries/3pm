# 3PM roadmap

## Stage 0: safe local engine (implemented in prototype)

- Parse TOML recipes and preserve provenance.
- Validate URLs, names and SHA-256 format.
- Resolve a local dependency DAG; report cycles and missing packages.
- Generate non-executable dry-run install plan and verify downloaded files.

## Stage 1: package registry

- Signed index specification and multiple mirrors.
- Source registry entries with explicit origin URL, package authority and credentials policy.
- SQLite installed-state database with schema migrations.
- Version constraints, reverse dependencies, architecture and ABI metadata.
- Search indexes and caching with retry limits.

## Stage 2: adapters (first 6 families)

- Native 3PM TOML.
- Arch packaging metadata / PKGBUILD parser for draft recipes (not executing untrusted PKGBUILDs).
- Gentoo ebuild metadata / Gentoo overlays.
- Nixpkgs derivation metadata / expression references (not using Nix expressions as native 3PM shell recipes).
- Alpine aports metadata and musl/glibc compatibility warnings.
- Generic verified source archives with Autotools, CMake, Meson and Cargo detection.

## Stage 3: reliable installation

- Fetch with HTTPS and checksum verification, plus signed release/repo metadata.
- Build in an isolated root or sandbox; dependency graph lockfile with exact versions/hashes.
- Install into staging directories; check ownership/path conflicts and ELF ABI requirements.
- Journal transaction and installed file manifest; rollback/recovery on interruption.
- Avoid overwriting LFS-managed base system files unless explicitly opted in.

## Stage 4: multi-source and updates

- Source pinning per package, including dependencies.
- Display source and recipe lineage with `3pm source` and `3pm history`.
- `3pm upgrade --dry-run` shows all source changes, ABI deltas and rebuild impact.
- Source migrations require explicit approval; lost registries never trigger silent fallback.
- Test 50+ *specific, real, distinct* registry endpoints using shared adapters.

## Stage 5: UX

- Interactive recipe wizard with generated draft files and human-readable review.
- `3pm doctor`, `3pm why`, package audit, reproducible build reports.
- Offline mode and source mirror failover with verified digests.
