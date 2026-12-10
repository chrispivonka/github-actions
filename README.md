# github-actions

[![Pipeline](https://github.com/chrispivonka/github-actions/actions/workflows/self.yml/badge.svg?branch=main)](https://github.com/chrispivonka/github-actions/actions/workflows/self.yml)
[![Release](https://img.shields.io/github/v/release/chrispivonka/github-actions?sort=semver)](https://github.com/chrispivonka/github-actions/releases/latest)
[![Last commit](https://img.shields.io/github/last-commit/chrispivonka/github-actions/main)](https://github.com/chrispivonka/github-actions/commits/main)
[![Open PRs](https://img.shields.io/github/issues-pr/chrispivonka/github-actions)](https://github.com/chrispivonka/github-actions/pulls)
[![License: Apache 2.0](https://img.shields.io/github/license/chrispivonka/github-actions)](LICENSE)

[![GitHub Actions](https://img.shields.io/badge/reusable%20workflows-GitHub%20Actions-2088ff?logo=githubactions&logoColor=white)](.github/workflows/pipeline.yml)
[![Bash 5](https://img.shields.io/badge/scripts-bash%205-4eaa25?logo=gnubash&logoColor=white)](scripts/)
[![actionlint](https://img.shields.io/badge/lint-actionlint%20%2B%20zizmor-2088ff)](scripts/tool-versions.env)
[![Dependabot](https://img.shields.io/badge/dependabot-enabled-025e8c?logo=dependabot)](.github/dependabot.yml)
[![Conventional Commits](https://img.shields.io/badge/Conventional%20Commits-1.0.0-fe5196?logo=conventionalcommits&logoColor=white)](https://www.conventionalcommits.org)

The CI/CD pipeline for all of [chrispivonka](https://github.com/chrispivonka)'s repositories:
checks, releases, deployments, scheduled jobs and auto-merge. Every repository runs the same
pipeline; only the steps inside each stage change with the stack.

| Document | What it covers |
| --- | --- |
| [Principles](docs/PRINCIPLES.md) | The rules everything here follows, and how to extend it |
| [Onboarding](docs/onboarding.md) | Moving a repository over, configuration names, and the plan for each repository |
| [Reference](docs/reference.md) | Every input and every deployment target's options (generated) |
| [Maintaining](docs/maintaining.md) | Releasing this repository, updating pins, testing |

## Contents

- [Architecture](#architecture)
- [Repository layout](#repository-layout)
- [Getting started](#getting-started)
- [Workflows](#workflows)
- [Testing](#testing)
- [CI/CD and releases](#cicd-and-releases)
- [Contributing](#contributing)
- [License](#license)

## Architecture

```text
pull request ──► plan ──► CI ──► "pipeline / ci / CI passed" ──► preview deploys (URLs on the PR)
                                    │
                    owner / Dependabot (majors too) / automation PR: merges itself when green
                    anyone else: waits for the owner's approval
                                    ▼
merge to main ──► plan ──► CI ──► release? ──yes──► vX.Y.Z tag + GitHub Release ──► production deploys
                                  (feat, fix, perf, refactor, revert, breaking)
                                  no (docs, chore, ci, ...) ──► nothing ships

PR closed ──► preview clean-up          manual run ──► redeploy any release tag (rollback)
```

The stages never change. What runs inside them does:

| Stage | Same everywhere | Fitted to the repository |
| --- | --- | --- |
| Plan | validates `with:`, resolves deployments | |
| CI | PR title, secrets, new vulnerabilities, workflow lint, one required check | detected: Node (npm/pnpm/bun), Python (uv), Go, Rust (Cargo), shell, Docker (optionally multi-platform), Compose, CloudFormation/SAM; opt-in: Playwright, Lighthouse, links, custom commands, Rust coverage gate, PR checklist |
| Release | SemVer tag and notes from Conventional Commits | optional: attached files, components, major tag |
| Deploy | one job for every deployment: settings → toolchains → credentials → build → deploy → post-deploy → URL | declared: `aws-s3-site`, `aws-sam`, `cloudflare-workers`, `vercel`, `github-pages`, `script` |

- Reusable workflows call each other with `./.github/workflows/...`, which resolves to this
  repository at the running commit, so a consumer always gets one consistent version.
- Logic of any size lives in `scripts/*.sh` (bash 5), which keeps the YAML to orchestration and
  makes the logic testable. Deploy targets are declared in `scripts/deploy/targets.yml` and run by
  `scripts/deploy/<target>.sh`.
- AWS access uses OIDC roles that trust only each repository's `production` environment; no keys
  are stored.

## Repository layout

```text
.github/workflows/   pipeline.yml and its stages, auto-merge, run-task, and this repository's
                     own pipeline (self.yml)
actions/             composite action shared by the workflows (setup-project)
scripts/             the logic behind the workflows (deploy targets in scripts/deploy/), tool
                     pins (tool-versions.env, install-tool.sh), and tests (tests/run.sh)
templates/           the files every repository copies
bootstrap/           repository setup (setup.sh for all of them, bootstrap-repo.sh for one), rulesets,
                     AWS OIDC CloudFormation
tests/fixtures/      sample projects that CI runs against itself (Node npm/pnpm/bun, Python uv,
                     Go, Rust, Docker, CloudFormation)
docs/                principles, onboarding, reference, maintenance
```

## Getting started

A repository's whole setup is `.github/workflows/pipeline.yml`, `merge-when-green.yml` and
`.github/dependabot.yml` (all from [`templates/`](templates/)), plus its settings.
`bootstrap/setup.sh` checks every repository and sets up whatever is missing (settings, rules,
variables and secrets, the workflow files); run it after creating one. The pipeline file is the
same in every repository except for `with:`:

```yaml
jobs:
  pipeline:
    uses: chrispivonka/github-actions/.github/workflows/pipeline.yml@v1
    permissions: { ... }
    secrets: inherit
    with:
      deploy: |
        - target: aws-sam
          path: api
        - target: aws-s3-site
          path: site
      lighthouse: true
```

To work on this repository you need:

| Tool | Version | Pinned in |
| --- | --- | --- |
| [Bash](https://www.gnu.org/software/bash/) | 5 | on macOS use Homebrew's `/opt/homebrew/bin/bash`; `/bin/bash` is 3.2 |
| [actionlint](https://github.com/rhysd/actionlint) | 1.7 | `scripts/install-tool.sh` |
| [uv](https://docs.astral.sh/uv/) | any recent | runs zizmor at the version in `scripts/tool-versions.env` |

## Workflows

| Workflow | Called by | What it does |
| --- | --- | --- |
| [`pipeline.yml`](.github/workflows/pipeline.yml) | every repository's `pipeline.yml` | The pipeline: plan, CI, release, deploys, clean-up. |
| [`auto-merge.yml`](.github/workflows/auto-merge.yml) | every repository's `merge-when-green.yml` | Merges eligible pull requests as soon as the pipeline is green. |
| [`run-task.yml`](.github/workflows/run-task.yml) | scheduled jobs (`templates/task.yml`) | Runs a command; file changes become a bot pull request; failures are tracked in an issue. |
| [`ci.yml`](.github/workflows/ci.yml), [`release.yml`](.github/workflows/release.yml), [`publish-release-assets.yml`](.github/workflows/publish-release-assets.yml), [`deploy.yml`](.github/workflows/deploy.yml) | `pipeline.yml` | Its stages. Internal: they may change within a major version. |

## Testing

Run these before every change:

```sh
actionlint
uvx zizmor@$(grep ZIZMOR_VERSION scripts/tool-versions.env | cut -d= -f2) --config .github/zizmor.yml .github actions
/opt/homebrew/bin/bash scripts/tests/run.sh
```

- `scripts/tests/run.sh` tests the scripts (release numbering, deploy planning, auto-merge, the
  Dependabot generator...) with fake `gh` and `git` where needed, and lints `templates/`.
- `self.yml` runs this repository's pipeline by path on every pull request, so a change to the
  workflows is tested as changed, including CI against `tests/fixtures/`.

## CI/CD and releases

| Event | What happens |
| --- | --- |
| Pull request | `self.yml` runs the pipeline as changed: actionlint, zizmor, `scripts/tests/run.sh` and CI against the fixtures |
| Merge to `main` | A `vX.Y.Z` release for `feat`, `fix`, `perf`, `refactor`, `revert` or breaking changes, and the `v1` tag moves to it |

- Call workflows at `@v1`. It moves to each new `v1.x.y` release after this repository's own
  pipeline passes; breaking changes ship as `v2`.
- PR titles must follow [Conventional Commits](https://www.conventionalcommits.org); the title
  decides the release.
- Dependabot opens weekly updates for GitHub Actions, and updates merge themselves once the
  pipeline passes. Tool pins it can't see (`scripts/tool-versions.env`, `scripts/install-tool.sh`)
  are bumped by hand; [Maintaining](docs/maintaining.md) has the steps.

## Contributing

Read [docs/PRINCIPLES.md](docs/PRINCIPLES.md) first: every change has to fit it, and new stacks,
hosts or tools are added the way principle 15 describes. Pin third-party actions to full commit
SHAs, give new inputs and target options a `description` and run `scripts/gen-reference.sh`, and
make sure the three checks above pass.

## License

[Apache 2.0](LICENSE)
