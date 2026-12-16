# Contributing to 3PM

Thanks for contributing to 3PM. This project is experimental. Review its source and avoid using it to install untrusted recipes into privileged locations.

## Branch promotion

The intended maturity order is:

experimental → development → alpha → nightly → beta → main

Features can be skipped, rejected or postponed; a branch's age does not determine maturity. Special-purpose branches: linux-spc, macos-spc, mac-ci, wintest.

- Open ordinary feature and bugfix PRs against **development**.
- Prototypes can target **experimental**.
- Platform compatibility work can target **linux-spc** or **macos-spc**.
- Isolated macOS CI experiments can target **mac-ci**.
- Changes promoted to alpha, nightly, beta and main require a reviewed PR and passing platform-appropriate checks.
- For changes to the main release branch, use **beta → main**. Do not bypass review with direct pushes.
- Prefer small, reviewable PRs and descriptive commit messages.

## Checks

- Run \`autoreconf --install --force && ./configure --prefix=/usr --enable-werror && make -j2 && make check\`.
- Linux checks run on branches other than mac-ci and macos-spc. macOS checks run only on mac-ci and macos-spc.
- A successful CI run does not by itself imply a stable release.
- Review network, extraction and prefix-writing code for security regressions.

## Pull request policy

1. Explain the change, why it's needed, testing performed and remaining risks.
2. No direct pushes to main; require a pull request and at least one independent approval when a reviewer is available.
3. Require passing relevant CI before release-channel promotion.
4. Resolve conversations before merging and avoid force-pushing protected release branches.
5. Never commit private tokens, credentials or signing keys.

These policies document intent. GitHub repository rulesets must be enabled separately to technically enforce them.

## Release tags

Use SemVer tags: \`vMAJOR.MINOR.PATCH\` for stable releases and \`vMAJOR.MINOR.PATCH-alpha.N\`, \`-nightly.N\` or \`-beta.N\` for prereleases. Do not create a stable tag until the software has passed the release checklist. Prefer annotated, signed tags and immutable release tags after publication.
