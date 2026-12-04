# Maintaining this repository

## How a change ships

Same as everywhere else: a pull request with a Conventional Commit title, `ci / CI passed`,
squash merge. On `main`, a release-worthy merge creates `vX.Y.Z` and the pipeline moves the
major tag (`v1`) to it, which is when every repository picks the change up. So:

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

See principle 14 in [PRINCIPLES.md](PRINCIPLES.md). For a stack: detection in
`scripts/detect.sh`, a job in `ci.yml` (added to the `ci-passed` job's `needs`), setup in
`actions/setup-project` and `scripts/project-info.sh`, and a sample in `tests/fixtures/`. For a
host: `deploy-<host>.yml` modelled on the existing deploy workflows (environment, concurrency,
toolkit checkout, `export-env.sh`, URL output, preview comment), plus a template.

## Follow-ups to revisit

- **actionlint and `job.workflow_*`.** `.github/actionlint.yaml` ignores two "unknown property"
  errors because actionlint doesn't know `job.workflow_sha` and `job.workflow_repository` yet.
  Remove the ignore once it does.
- **`uses: $/...`.** GitHub's self-repository syntax (July 2026) might replace the toolkit
  checkout for the composite action. Before switching, confirm that inside a reusable workflow
  called from another repository it resolves to *this* repository at the called commit.
- **Behaviour to watch on the first live runs:** `run-task.yml` with no `environment`
  (`environment: ''`), and auto-merge of Dependabot pull requests (Dependabot-triggered runs
  only see Dependabot secrets, which is why bootstrap stores the app key there too).
