# Maintaining this repository

## How a change ships

Same as everywhere else: a pull request with a Conventional Commit title, `pipeline / ci / CI passed`,
squash merge. On `main`, a release-worthy merge creates `vX.Y.Z` and the pipeline moves the
major tag (`v1`) to it (`major-tag: true`), which is when every repository picks the change up. So:

- `fix:` / `feat:` for anything that changes what callers get;
- `docs:` / `chore:` / `ci:` for changes that shouldn't move `v1`;
- **breaking changes** (removed or renamed inputs, changed defaults that alter behaviour) use
  `feat!:`. That creates `v2.0.0` and a new `v2` tag while `v1` stays where it was;
  repositories move by changing `@v1` to `@v2` (Dependabot proposes it as a major update).

The pipeline tests every change before it can merge: actionlint and zizmor on the workflows,
ShellCheck on the scripts, `scripts/tests/run.sh` (script tests, template linting, reference
freshness), and the full CI against each sample project in `tests/fixtures/`.

## Testing locally

```sh
/opt/homebrew/bin/bash scripts/tests/run.sh   # needs bash 5, actionlint, shellcheck, uv, yq
actionlint
uvx zizmor@<version> --config .github/zizmor.yml .github actions
scripts/gen-reference.sh                      # after changing any workflow's inputs or header
```

## Updating pins

- **Actions** are bumped by Dependabot (`fix(deps)`, so merging releases a patch). To pin one by
  hand, resolve the tag to a commit, dereferencing annotated tags:
  `gh api repos/OWNER/REPO/git/ref/tags/TAG` (then `git/tags/SHA` if the object type is `tag`).
  Never use a remembered SHA. Pins appear in several workflows; change them all.
- **Binary CLIs** (actionlint, gitleaks, osv-scanner, hadolint) live in the table in
  `scripts/install-tool.sh`: version, URL and the SHA-256 from the tool's published checksums.
- **Python and Node CLIs** (zizmor, cfn-lint, ruff, Lighthouse CI, Vercel CLI) live in
  `scripts/tool-versions.env`.

## Adding a stack or a host

See principle 15 in [PRINCIPLES.md](PRINCIPLES.md).

- **A stack:** detection in `scripts/detect.sh`, a job in `ci.yml` (added to the `ci-passed`
  job's `needs`), setup in `actions/setup-project` and `scripts/project-info.sh`, and a sample in
  `tests/fixtures/`.
- **A host:** a target in `scripts/deploy/targets.yml` (its options, defaults and fixed
  settings), `scripts/deploy/<target>.sh` (runs in the deployment's path, reads options with
  `opt`, writes the `url` output), and tests in `scripts/tests/run.sh`. If it needs a step the
  shared deploy job doesn't have yet (credentials, a toolchain), add it to `deploy.yml` behind a
  fixed setting, so every target keeps the same sequence of steps. Then regenerate the reference.

## Follow-ups to revisit

- **actionlint and `job.workflow_*`.** `.github/actionlint.yaml` ignores two "unknown property"
  errors because actionlint doesn't know `job.workflow_sha` and `job.workflow_repository` yet.
  Remove the ignore once it does.
- **`uses: $/...`.** A live probe (2026-12-04, a reusable workflow in this repository called
  from another repository) showed that `$/` and `./` both resolve to this repository at the
  running commit, for nested reusable workflows and for composite actions; a `$/` action also
  gets the whole repository (its `scripts/` are reachable from `github.action_path`).
  `pipeline.yml` uses `./` because actionlint 1.7.12 rejects `$/`. Once actionlint supports
  it, switch, and consider loading `actions/setup-project` through `$/` too.
- **Behaviour to watch on the first live runs:** each deployment target's first real deploy
  (they were checked against the tools' sources, not run), `run-task.yml` with no
  `environment` (`environment: ''`), and auto-merge of Dependabot pull requests
  (Dependabot-triggered runs only see Dependabot secrets, which is why bootstrap stores the
  app key there too, and why previews skip Dependabot pull requests).
