# github-actions

Shared GitHub Actions workflows for all of [chrispivonka](https://github.com/chrispivonka)'s
repositories: checks, releases, deployments, scheduled jobs and auto-merge, set up the same way
everywhere.

- **[Principles](docs/PRINCIPLES.md)**: the rules everything here follows, and how to extend it.
- **[Onboarding](docs/onboarding.md)**: moving a repository over, configuration names, and the
  plan for each repository.
- **[Reference](docs/reference.md)**: every workflow's inputs and outputs (generated).
- **[Maintaining](docs/maintaining.md)**: releasing this repository, updating pins, testing.

## How a repository works with it

```text
pull request ──► CI ──► "ci / CI passed" ──► preview deploy (own URL, posted on the PR)
                                    │
                    owner / Dependabot patch+minor / automation PR: merges itself when green
                    anyone else: waits for the owner's approval
                                    ▼
merge to main ──► CI ──► release? ──yes──► vX.Y.Z tag + GitHub Release ──► production deploy
                         (feat, fix, perf, refactor, revert, breaking)
                         no (docs, chore, ci, ...) ──► nothing ships

manual run ──► redeploy any release tag to production (rollback)
```

A repository's whole setup is `.github/workflows/pipeline.yml` (from a [template](templates/)),
`.github/workflows/merge-when-green.yml`, `.github/dependabot.yml`, and its settings, which
`bootstrap/bootstrap-repo.sh` applies.

```yaml
# .github/workflows/pipeline.yml (excerpt)
jobs:
  ci:
    uses: chrispivonka/github-actions/.github/workflows/ci.yml@v1
    permissions:
      contents: read
  release:
    needs: ci
    if: github.event_name == 'push'
    uses: chrispivonka/github-actions/.github/workflows/release.yml@v1
    permissions:
      contents: write
  production:
    needs: release
    if: ${{ !cancelled() && !failure() && (needs.release.outputs.created == 'true' || github.event_name == 'workflow_dispatch') }}
    uses: chrispivonka/github-actions/.github/workflows/deploy-cloudflare-workers.yml@v1
    permissions:
      contents: read
      pull-requests: write
    with:
      environment: production
      ref: ${{ inputs.ref || needs.release.outputs.sha }}
    secrets: inherit
```

## Workflows

| Workflow | What it does |
|---|---|
| [`ci.yml`](.github/workflows/ci.yml) | Detects the stacks in a repository and runs their checks: Node (npm, pnpm, bun), Python (uv), Go, shell, Docker, Compose, CloudFormation/SAM; always PR-title, secret, dependency-vulnerability and workflow checks; opt-in Playwright, Lighthouse and link checks. Ends in the one required check. |
| [`release.yml`](.github/workflows/release.yml) | SemVer tag and GitHub Release from Conventional Commits, when something release-worthy merged. Supports components in monorepos. |
| [`publish-release-assets.yml`](.github/workflows/publish-release-assets.yml) | Builds files, attaches them with checksums (and provenance on public repositories), publishes the release. |
| [`deploy-aws-s3-site.yml`](.github/workflows/deploy-aws-s3-site.yml) | Static site to S3 + CloudFront, optionally deploying its CloudFormation stack first. |
| [`deploy-aws-sam.yml`](.github/workflows/deploy-aws-sam.yml) | AWS SAM / CloudFormation applications. |
| [`deploy-cloudflare-workers.yml`](.github/workflows/deploy-cloudflare-workers.yml) | Cloudflare Workers: per-PR preview URLs, Neon branch per PR, D1 migrations, secret sync. |
| [`deploy-vercel.yml`](.github/workflows/deploy-vercel.yml) | Vercel from Actions, with environment sync and per-PR previews. |
| [`deploy-github-pages.yml`](.github/workflows/deploy-github-pages.yml) | GitHub Pages via Actions. |
| [`deploy-script.yml`](.github/workflows/deploy-script.yml) | Any other host, through the repository's own deploy command. |
| [`run-task.yml`](.github/workflows/run-task.yml) | Scheduled/manual jobs; file changes become a bot pull request; failures tracked in an issue. |
| [`auto-merge.yml`](.github/workflows/auto-merge.yml) | Merges eligible pull requests as soon as the pipeline is green. |

## Versioning

Call workflows at `@v1`. It moves to each new `v1.x.y` release after this repository's own
pipeline passes; breaking changes ship as `v2`.

## Layout

```text
.github/workflows/   reusable workflows (the public API) + this repository's own pipeline
actions/             composite action shared by the workflows (setup-project)
scripts/             the workflows' helper scripts, tool pins, and tests
templates/           caller workflows to copy into repositories
bootstrap/           repository setup script, rulesets, AWS OIDC CloudFormation
tests/fixtures/      sample projects that CI runs against itself
docs/                principles, onboarding, reference, maintenance
```
