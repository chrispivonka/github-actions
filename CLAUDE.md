# CLAUDE.md

Context for working in this repository.

## What it is

The shared GitHub Actions workflows for all of chrispivonka's repositories. Read
`docs/PRINCIPLES.md` first: every change has to fit it, and new stacks, hosts or tools are added
the way principle 14 describes. `docs/onboarding.md` has the plan for each consumer repository.

## How it's put together

- `.github/workflows/*.yml` with `on: workflow_call` are the public API. Consumers call them at
  `@v1`. `pipeline.yml` and `merge-when-green.yml` are this repository's own pipeline, which
  calls the reusable workflows by path, so pull requests test them as changed.
- Reusable workflows check out this repository at `job.workflow_sha` into `.git/gha-toolkit`
  (inside `.git` so the caller's linters never see it) and use `scripts/` and
  `actions/setup-project` from there. Don't reference the composite action as
  `chrispivonka/github-actions/actions/...@v1`: that would decouple it from the workflow's
  commit.
- Logic of any size goes in `scripts/*.sh` (bash 5, `source lib.sh`, `set -euo pipefail`),
  which keeps YAML to orchestration and makes the logic testable in `scripts/tests/run.sh`.
- Values only reach `run:` through `env:`; never put `${{ }}` expressions inside shell code.

## Conventions

- Pin third-party actions to full commit SHAs with a `# vX.Y.Z` comment. Resolve them with
  `gh api repos/O/R/git/ref/tags/TAG`, dereferencing annotated tags; never from memory. A pin
  appears in several files, so update every occurrence.
- Every job: `runs-on: ubuntu-24.04`, `timeout-minutes`, explicit `permissions`. Workflows
  start with `permissions: {}`.
- New or changed inputs need a `description`; then run `scripts/gen-reference.sh`.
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
