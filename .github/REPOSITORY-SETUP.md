# GitHub repository configuration

The website is in \`/docs\` on \`main\`. Publish via **Settings → Pages → Build and deployment → Deploy from a branch → main → /docs → Save**. The site URL after activation should be https://yicket-industries.github.io/3pm/ (verify in Pages settings).

## Custom properties (suggested)

Custom properties are defined at the GitHub **organization** level and assigned to repositories. Proposed values for 3PM:

| Property | Value | Type |
| --- | --- | --- |
| project-type | package-manager | single-select |
| lifecycle | experimental | single-select |
| languages | C11 | text |
| primary-platform | linux | single-select |
| supported-platforms | linux, macos | text |
| release-channel | development | single-select |

If custom properties aren't supported by your organization plan or permissions, use repository topics instead. These suggestions are not configured automatically.

## Rulesets (suggested)

Import the adjacent \`stable-ruleset.json\` from **Settings → Rules → Rulesets → New ruleset → Import JSON**, review it and change enforcement from disabled to active once PR review is practical. Protect \`main\` and \`beta\` from deletion, force-pushes and unreviewed direct changes. Add required status checks after confirming their exact names, as branch-specific CI differs.

For other release channels, consider a less restrictive rule requiring PRs but zero approvals initially. Allow automated merges only when they pass appropriate CI and match branch promotion policy.

## Tags

Documented tag strategy in \`CONTRIBUTING.md\`. No new version tags are created by these files; tagging requires an actual reviewed release commit.

## PR policy

The repository's \`.github/pull_request_template.md\` and \`CONTRIBUTING.md\` make the policy visible, while rulesets and branch-protection settings are needed for enforcement.
