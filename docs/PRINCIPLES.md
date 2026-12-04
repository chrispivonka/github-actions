# Principles

These are the rules every workflow here follows. When adding a language, a host or a new kind of
job, extend the system in the way these describe; if something doesn't fit, change this file
first.

They're tuned for one person's projects: the safety a professional setup gives, with no
checkpoints that only exist to slow you down.

## How repositories use this one

1. **One central repository, thin callers.** All pipeline logic lives here as reusable workflows.
   A repository carries one `pipeline.yml` (about 25–60 lines, copied from `templates/`), plus
   `merge-when-green.yml` and `dependabot.yml`. Pipeline steps are never copy-pasted between
   repositories.
2. **The repository owns *how*; the workflows own *when* and *where*.** CI runs each stack's
   standard commands: the `package.json` scripts `format:check`, `lint`, `typecheck`, `check`,
   `test`, `build` and `test:e2e` when they exist; ruff, mypy and pytest for Python; gofmt,
   vet and `go test` for Go. Repository-specific behaviour goes in those scripts, not in YAML.
3. **Versions come from the repository's own files**: `.nvmrc`, `.node-version`, `engines`,
   `packageManager`, `.python-version`, `go.mod`, `.ruby-version`. Lockfiles are mandatory and
   installs never modify them (`npm ci`, `--frozen-lockfile`, `uv sync --locked`).
4. **One required check: `ci / CI passed`.** It's the last job in `ci.yml` and fails if any other
   check failed. Checks that don't apply are skipped without blocking anything, so pull requests
   only run what they touch.

## How changes ship

5. **`main` is the only long-lived branch.** Every change goes through a pull request,
   squash-merged. Pull request titles are Conventional Commits, because the title becomes the
   commit on `main`.
6. **Merging is shipping.** If a merge contains `feat`, `fix`, `perf`, `refactor`, `revert` or a
   breaking change (`!`), it becomes the next SemVer release (tag and GitHub Release with
   notes) and deploys to production. `docs`, `chore`, `ci`, `test`, `style` and `build` merges
   don't ship. Versions live only in tags; nothing commits version bumps back. Every production
   deploy is therefore a numbered release; rolling back means redeploying an older tag
   (Actions → Pipeline → Run workflow).
7. **Two environments.** `preview` gets pull requests, each with its own URL where the host makes
   that cheap (Cloudflare, Vercel, Neon), and `production` gets `main`. No staging environment
   and no second branch: previews already answer "what will this look like".

## Safety

8. **Pinned and least privilege.**
   - Third-party actions are pinned to full commit SHAs here, in one place; Dependabot keeps
     them current. Repositories reference this one as `@v1`, which only moves after the
     self-tests pass; breaking changes go to `v2`.
   - Workflows start with `permissions: {}` and each job asks for exactly what it needs.
   - Checkouts never keep the token (`persist-credentials: false`).
   - Untrusted text never goes into a shell script: values reach `run:` through `env:`.
   - `secrets: inherit` is used only when calling this repository's deploy and task workflows,
     because it's the only way GitHub lets Environment secrets reach a reusable workflow; those
     workflows export only the secrets they're explicitly given (`secret-env`, `sync-env`).
   - actionlint and zizmor enforce all of this on every change to a workflow.
9. **Keyless where possible, GitHub as the source of truth.** AWS deploys use OIDC (a role per
   repository and environment, no stored keys). Cloudflare and Vercel use narrowly scoped
   tokens. Settings live on GitHub Environments: non-secret values as variables, secret ones as
   secrets. Deploys copy what the host needs at runtime to the host on every deploy, so
   switching hosts doesn't mean hunting for configuration.
10. **Bots propose; they never push.** Scheduled jobs that change files open a pull request from
    the automation app. Pull requests merge themselves once green when they're the owner's own
    (every commit by the owner), a Dependabot patch or minor update, or the automation app's.
    Everyone else's wait for the owner's approval.
11. **Artifacts, not commits.** Generated outputs (packages, PDFs, data) go to GitHub Releases,
    with SHA-256 checksums and, on public repositories, build provenance attestations.
12. **GitHub never reaches into the home network.** Dockerfiles and Compose files are linted
    and built in CI; home servers build or pull for themselves.

## Speed and cost

13. **Fast and cheap by default.** Superseded pull request runs are cancelled, every job has a
    timeout, dependency and build caches are on, checkouts are shallow unless history is
    needed, projects a pull request doesn't touch are skipped, and the expensive suites
    (three-browser Playwright, Lighthouse) are opt-in per repository.

## Growing it

14. **Adding things.**
    - A **language or stack**: a detection rule in `scripts/detect.sh`, a job in `ci.yml`, setup
      in `actions/setup-project`, and a sample project in `tests/fixtures/`.
    - A **host**: use `deploy-script.yml` with a `deploy` script in the repository; once a
      second repository needs the same host, write `deploy-<host>.yml`.
    - A **CLI tool**: pin it with its checksum in `scripts/install-tool.sh` (binaries) or in
      `scripts/tool-versions.env` (Python and Node CLIs).
15. **Helpers always match their workflow.** Reusable workflows load this repository's scripts
    and composite action from the exact commit they run from (`job.workflow_sha`), so a
    workflow and its helpers can never be out of step.
