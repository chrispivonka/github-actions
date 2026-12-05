# CLAUDE.md

Context for working in this repository.

## What it is

The CI/CD pipeline for all of chrispivonka's repositories. Read `docs/PRINCIPLES.md` first:
every change has to fit it, and new stacks, hosts or tools are added the way principle 15
describes. `docs/onboarding.md` has the plan for each consumer repository.

## How it's put together

- Consumers call three workflows at `@v1`: `pipeline.yml` (everything from CI to production),
  `auto-merge.yml` and `run-task.yml`. Their caller files are `templates/`, identical in every
  repository except `pipeline.yml`'s `with:`. `self.yml` and `merge-when-green.yml` are this
  repository's own callers; `self.yml` calls `./.github/workflows/pipeline.yml` by path, so
  pull requests test the workflows as changed.
- `pipeline.yml` composes `ci.yml`, `release.yml`, `publish-release-assets.yml` and
  `deploy.yml` with `uses: ./.github/workflows/...`. Inside a reusable workflow called from
  another repository, `./` resolves to *this* repository at the running commit (verified live;
  see docs/maintaining.md). The stages never vary by stack: CI detects what to check, and
  deployments are declared in the `deploy` input.
- `scripts/plan.sh` turns the `deploy` input into fully resolved deployments using
  `scripts/deploy/targets.yml` (options, defaults, fixed settings per target). `deploy.yml` runs
  one job shape for all of them and calls `scripts/deploy/<target>.sh` for the host-specific
  step. Change a target's options in `targets.yml`, never as special cases in the workflow.
- Reusable workflows check out this repository at `job.workflow_sha` into `.git/gha-toolkit`
  (inside `.git` so the caller's linters never see it) and use `scripts/` and
  `actions/setup-project` from there.
- Logic of any size goes in `scripts/*.sh` (bash 5, `source lib.sh`, `set -euo pipefail`),
  which keeps YAML to orchestration and makes the logic testable in `scripts/tests/run.sh`.
- Values only reach `run:` through `env:`; never put `${{ }}` expressions inside shell code.

## Conventions

- Pin third-party actions to full commit SHAs with a `# vX.Y.Z` comment. Resolve them with
  `gh api repos/O/R/git/ref/tags/TAG`, dereferencing annotated tags; never from memory. A pin
  appears in several files, so update every occurrence.
- Every job: `runs-on: ubuntu-24.04`, `timeout-minutes`, explicit `permissions`. Workflows
  start with `permissions: {}`.
- `pipeline.yml` declares every `ci.yml` input unchanged and passes it through (a test checks).
- New or changed inputs or target options need a `description`; then run
  `scripts/gen-reference.sh`.
- Commit and PR titles are Conventional Commits; they decide this repository's releases.

## Checking a change

```sh
actionlint
uvx zizmor@$(grep ZIZMOR_VERSION scripts/tool-versions.env | cut -d= -f2) --config .github/zizmor.yml .github actions
/opt/homebrew/bin/bash scripts/tests/run.sh
```

On macOS use Homebrew's bash 5 (`/opt/homebrew/bin/bash`); `/bin/bash` is 3.2 and lacks
`mapfile`. In this environment `cat`, `ls`, `rm`, `grep` and `diff` are aliased in zsh; use
`command cat` etc. in shell snippets.
