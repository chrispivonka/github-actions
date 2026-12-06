# github-actions

The CI/CD pipeline for all of [chrispivonka](https://github.com/chrispivonka)'s repositories:
checks, releases, deployments, scheduled jobs and auto-merge. Every repository runs the same
pipeline; only the steps inside each stage change with the stack.

- **[Principles](docs/PRINCIPLES.md)**: the rules everything here follows, and how to extend it.
- **[Onboarding](docs/onboarding.md)**: moving a repository over, configuration names, and the
  plan for each repository.
- **[Reference](docs/reference.md)**: every input and every deployment target's options
  (generated).
- **[Maintaining](docs/maintaining.md)**: releasing this repository, updating pins, testing.

## How a repository works with it

```text
pull request ──► plan ──► CI ──► "pipeline / ci / CI passed" ──► preview deploys (URLs on the PR)
                                    │
                    owner / Dependabot patch+minor / automation PR: merges itself when green
                    anyone else: waits for the owner's approval
                                    ▼
merge to main ──► plan ──► CI ──► release? ──yes──► vX.Y.Z tag + GitHub Release ──► production deploys
                                  (feat, fix, perf, refactor, revert, breaking)
                                  no (docs, chore, ci, ...) ──► nothing ships

PR closed ──► preview clean-up          manual run ──► redeploy any release tag (rollback)
```

The stages never change. What runs inside them does:

| Stage | Same everywhere | Fitted to the repository |
|---|---|---|
| Plan | validates `with:`, resolves deployments | |
| CI | PR title, secrets, new vulnerabilities, workflow lint, one required check | detected: Node (npm/pnpm/bun), Python (uv), Go, Rust (Cargo), shell, Docker (optionally multi-platform), Compose, CloudFormation/SAM; opt-in: Playwright, Lighthouse, links, custom commands, Rust coverage gate, PR checklist |
| Release | SemVer tag and notes from Conventional Commits | optional: attached files, components, major tag |
| Deploy | one job for every deployment: settings → toolchains → credentials → build → deploy → post-deploy → URL | declared: `aws-s3-site`, `aws-sam`, `cloudflare-workers`, `vercel`, `github-pages`, `script` |

A repository's whole setup is `.github/workflows/pipeline.yml`, `merge-when-green.yml` and
`.github/dependabot.yml` (all from [`templates/`](templates/)), plus its settings. `bootstrap/setup.sh`
checks every repository and sets up whatever is missing (settings, rules, variables and secrets,
the workflow files); run it after creating one. The pipeline file is the same in every repository
except for `with:`:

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

## Workflows

| Workflow | Called by | What it does |
|---|---|---|
| [`pipeline.yml`](.github/workflows/pipeline.yml) | every repository's `pipeline.yml` | The pipeline: plan, CI, release, deploys, clean-up. |
| [`auto-merge.yml`](.github/workflows/auto-merge.yml) | every repository's `merge-when-green.yml` | Merges eligible pull requests as soon as the pipeline is green. |
| [`run-task.yml`](.github/workflows/run-task.yml) | scheduled jobs (`templates/task.yml`) | Runs a command; file changes become a bot pull request; failures are tracked in an issue. |
| [`ci.yml`](.github/workflows/ci.yml), [`release.yml`](.github/workflows/release.yml), [`publish-release-assets.yml`](.github/workflows/publish-release-assets.yml), [`deploy.yml`](.github/workflows/deploy.yml) | `pipeline.yml` | Its stages. Internal: they may change within a major version. |

## Versioning

Call workflows at `@v1`. It moves to each new `v1.x.y` release after this repository's own
pipeline passes; breaking changes ship as `v2`.

## Layout

```text
.github/workflows/   pipeline.yml and its stages, auto-merge, run-task, and this repository's
                     own pipeline (self.yml)
actions/             composite action shared by the workflows (setup-project)
scripts/             the logic behind the workflows (deploy targets in scripts/deploy/), tool
                     pins, and tests
templates/           the files every repository copies
bootstrap/           repository setup (setup.sh for all of them, bootstrap-repo.sh for one), rulesets,
                     AWS OIDC CloudFormation
tests/fixtures/      sample projects that CI runs against itself
docs/                principles, onboarding, reference, maintenance
```
