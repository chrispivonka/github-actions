# Principles

These are the rules every workflow here follows. When adding a language, a host or a new kind of
job, extend the system in the way these describe; if something doesn't fit, change this file
first.

They're tuned for one person's projects: the safety a professional setup gives, with no
checkpoints that only exist to slow you down.

## How repositories use this one

1. **One pipeline, the same file everywhere.** Every repository's
   `.github/workflows/pipeline.yml` is `templates/pipeline.yml`, which calls
   `pipeline.yml@v1`; only its `with:` block differs. Next to it sit `merge-when-green.yml` and
   `dependabot.yml`, also straight from `templates/`. Pipeline logic lives only here, never
   copy-pasted into a repository.
2. **Same stages everywhere; only the steps inside them differ.** Every pipeline runs plan →
   CI → release → deploy (previews on pull requests, production on release) → preview
   clean-up, in that order, with the same triggers and the same rules. Inside a stage, the
   steps fit the stack: **checks are detected** (adding a `go.mod` adds Go checks, with no
   configuration), **deployments are declared** (a repository lists its deployments in
   `deploy`, because adding a file must never start shipping somewhere). Every deployment, on
   any host, runs the same job: check out → load the environment's settings → toolchains →
   cloud credentials → build → deploy → post-deploy → report the URL.
3. **The repository owns *how*; the workflows own *when* and *where*.** CI runs each stack's
   standard commands: the `package.json` scripts `format:check`, `lint`, `typecheck`, `check`,
   `test`, `build` and `test:e2e` when they exist; ruff, mypy and pytest for Python; gofmt,
   vet and `go test` for Go; `cargo fmt`, Clippy and `cargo test` for Rust. Repository-specific
   behaviour goes in those scripts, not in YAML.
4. **Versions come from the repository's own files**: `mise.toml` (Node, Bun, pnpm), `.nvmrc`,
   `.node-version`, `engines`, `packageManager`, `.python-version`, `go.mod`,
   `rust-toolchain.toml`, `.ruby-version`. A file in the project's directory wins over one at
   the repository root, as in mise itself; `packageManager` wins over `mise.toml`.
   Lockfiles are mandatory and installs never modify them (`npm ci`, `--frozen-lockfile`,
   `uv sync --locked`, `cargo --locked`).
5. **One required check: `pipeline / ci / CI passed`.** It's the last job of CI and fails if any
   other check failed. Checks that don't apply are skipped without blocking anything, so pull
   requests only run what they touch. A mistake in `with:` fails the plan, which comes first,
   so it's caught in the pull request rather than at deploy time.

## How changes ship

6. **`main` is the only long-lived branch.** Every change goes through a pull request,
   squash-merged. Pull request titles are Conventional Commits, because the title becomes the
   commit on `main`.
7. **Merging is shipping.** If a merge contains `feat`, `fix`, `perf`, `refactor`, `revert` or a
   breaking change (`!`), it becomes the next SemVer release (tag and GitHub Release with
   notes) and deploys to production. `docs`, `chore`, `ci`, `test`, `style` and `build` merges
   don't ship. Versions live only in tags; nothing commits version bumps back. Every production
   deploy is therefore a numbered release; rolling back means redeploying an older tag
   (Actions → Pipeline → Run workflow).
8. **Two environments.** `preview` gets pull requests, each with its own URL where the host makes
   that cheap (Cloudflare, Vercel, Neon) and one shared slot elsewhere, and `production` gets
   `main`. No staging environment and no second branch: previews already answer "what will
   this look like". A repository without previews has no `preview` environment; bootstrap creates
   `production` and `automation` (the app's key), and `preview` appears with the first preview.
   (GitHub Pages deploys to the `github-pages` environment GitHub requires.)

## Safety

9. **Pinned and least privilege.**
   - Third-party actions are pinned to full commit SHAs here, in one place; Dependabot keeps
     them current. Repositories reference this one as `@v1`, which only moves after the
     self-tests pass; breaking changes go to `v2`.
   - Workflows start with `permissions: {}` and each job asks for exactly what it needs. The
     caller grants `pipeline.yml` the union its stages might use; jobs inside get only their
     own share, and fork pull requests get read-only tokens regardless.
   - Checkouts never keep the token (`persist-credentials: false`).
   - Untrusted text never goes into a shell script: values reach `run:` through `env:`.
   - `secrets: inherit` is used only when calling `pipeline.yml` and `run-task.yml`, because
     it's the only way GitHub lets Environment secrets reach a reusable workflow; each
     deployment exports only the secrets its target needs and the ones it names
     (`secret-env`, `sync-env`, `sync-secrets`).
   - actionlint and zizmor enforce all of this on every change to a workflow.
10. **Keyless where possible, GitHub as the source of truth.** AWS deploys use OIDC (a role per
    repository and environment, no stored keys). Cloudflare and Vercel use narrowly scoped
    tokens. Settings live on GitHub Environments: non-secret values as variables, secret ones
    as secrets. Deploys copy what the host needs at runtime to the host on every deploy, so
    switching hosts doesn't mean hunting for configuration.
11. **Bots propose; they never push.** Scheduled jobs that change files open a pull request from
    the automation app. Pull requests merge themselves once green when they're the owner's own
    (every commit by the owner), Dependabot's (major updates too: a failing check is what holds
    one back), or the automation app's.
    Everyone else's wait for the owner's approval.
12. **Artifacts, not commits.** Generated outputs (packages, PDFs, data) go to GitHub Releases,
    with SHA-256 checksums and, on public repositories, build provenance attestations.
13. **GitHub never reaches into the home network.** Dockerfiles and Compose files are linted
    and built in CI; home servers build or pull for themselves.

## Speed and cost

14. **Fast and cheap by default.** Superseded pull request runs are cancelled, every job has a
    timeout, dependency and build caches are on, checkouts are shallow unless history is
    needed, projects a pull request doesn't touch are skipped, deployments run in parallel, and
    the expensive suites (three-browser Playwright, Lighthouse) are opt-in per repository.

## Growing it

15. **Adding things** keeps the stages and the deploy job's shape; only the steps inside grow.
    - A **language or stack**: a detection rule in `scripts/detect.sh`, a job in `ci.yml`, setup
      in `actions/setup-project`, and a sample project in `tests/fixtures/`.
    - A **host**: start with the `script` target and a deploy command in the repository; once a
      second repository needs the same host, make it a target (`scripts/deploy/targets.yml`
      plus `scripts/deploy/<target>.sh`).
    - A **CLI tool**: pin it with its checksum in `scripts/install-tool.sh` (binaries) or in
      `scripts/tool-versions.env` (Python and Node CLIs).
16. **Helpers always match their workflow.** Reusable workflows load this repository's scripts
    and composite action from the exact commit they run from (`job.workflow_sha`), and call
    each other by path, so a workflow and its helpers can never be out of step.
