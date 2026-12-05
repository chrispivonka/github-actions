# Moving a repository onto the shared workflows

Every repository gets the same pipeline. What differs between them is only the `with:` block of
`pipeline.yml`: which deployments it has, and a few opt-ins. CI needs no configuration; it
detects the repository's languages and tools.

## Checklist

1. **Bootstrap the repository settings** (idempotent; `--dry-run` shows what would change):

   ```sh
   bootstrap/bootstrap-repo.sh chrispivonka/<repo> --app-id <id> --app-key-file <key.pem> [--pages]
   ```

   The automation app (auto-merge, task pull requests) can be connected to every repository at
   once, and re-run whenever repositories are added:

   ```sh
   bootstrap/setup-app.sh --app-id <id> --app-key-file <key.pem>   # --dry-run to preview
   ```

   It checks the app's permissions and which repositories its installation reaches, then runs
   the bootstrap with the app on each one.

2. **Copy the workflow files**, unchanged apart from `with:`:
   - `templates/pipeline.yml` into `.github/workflows/pipeline.yml`, with the repository's
     `with:` from the plan below;
   - `templates/merge-when-green.yml` into `.github/workflows/`;
   - `templates/dependabot.yml` into `.github/dependabot.yml`, keeping the ecosystems the
     repository uses;
   - for scheduled jobs, `templates/task.yml` into `.github/workflows/<task>.yml`.

   Delete the repository's old workflows in the same pull request.

3. **Make the repository fit the conventions** if it doesn't yet:
   - a committed lockfile and a pinned runtime version (`.nvmrc`, `packageManager`,
     `.python-version`, `go.mod`);
   - `package.json` scripts with the standard names (`lint`, `test`, `build`, ...), or set
     `node-checks`;
   - Python on uv (`uv init` / `uv lock`) instead of bare `requirements.txt`.

4. **Move configuration onto the environments** (names below). For AWS, deploy
   `bootstrap/aws/github-oidc-provider.yml` once per account and
   `bootstrap/aws/github-deploy-role.yml` per repository and environment, put the role ARN in
   `AWS_ROLE_ARN`, then delete any stored AWS access keys.

5. **Hosts that deploy on their own:** turn off Vercel's Git deployments
   (`"git": {"deploymentEnabled": false}` in `vercel.json`) and Cloudflare's Git integration, and
   set Pages' source to GitHub Actions.

6. **Open the pull request with a Conventional Commit title**, e.g.
   `ci: move to chrispivonka/github-actions v1`. It merges itself once green.

## What goes in `with:`

All of it is optional; a repository that only needs CI and releases has no `with:` at all.
[reference.md](reference.md) lists every input and every deployment option.

| Input | For |
|---|---|
| `deploy` | Where the repository deploys: a YAML list, one entry per deployment, each a `target` (`aws-s3-site`, `aws-sam`, `cloudflare-workers`, `vercel`, `github-pages`, `script`) plus that target's options. Deployments run in parallel. |
| `release-files`, `release-assets` | Files attached to every release (packages, scripts, PDFs), and the command that builds them if they aren't in the repository. |
| `release-components` | Repositories that version parts separately (`www-v1.2.0`, `db-v0.3.0`). |
| `release: false` | Repositories that should never create releases. |
| `major-tag` | Repositories that publish GitHub Actions (moves `v1` to each release). |
| `e2e`, `e2e-browsers`, `lighthouse`, `link-check`, `custom-checks`, `node-checks`, `exclude`, `docker-build` | CI extras and adjustments. |

## Configuration names

Variables are non-secret configuration; secrets are secret. Put them on the environment that
uses them (`production`, `preview`); values shared by both can live at repository level.

| Name | Kind | Used by |
|---|---|---|
| `AWS_ROLE_ARN` | variable | every AWS deployment (OIDC role to assume) |
| `AWS_REGION` | variable | AWS deployments (default `us-east-1`) |
| `S3_BUCKET`, `CLOUDFRONT_DISTRIBUTION_ID`, `SITE_URL` | variables | `aws-s3-site`, unless set as options or output by its stack (`BucketName`, `DistributionId`, `SiteUrl`) |
| `CLOUDFLARE_ACCOUNT_ID` / `CLOUDFLARE_API_TOKEN` | variable / secret | `cloudflare-workers` |
| `NEON_PROJECT_ID` / `NEON_API_KEY` | variable / secret | `cloudflare-workers` with `neon-branch` |
| `VERCEL_ORG_ID`, `VERCEL_PROJECT_ID` / `VERCEL_TOKEN` | variables / secret | `vercel` |
| `AUTOMATION_APP_ID` | variable (repository) | auto-merge, `run-task` pull requests |
| `AUTOMATION_APP_PRIVATE_KEY` | secret (`automation` environment and Dependabot) | same |

Every variable on an environment is also visible to the build and deploy steps as an
environment variable, so app settings like `VITE_API_URL` go there too. Secrets are only
exported when a deployment names them (`secret-env`, `sync-env`, `sync-secrets`).

## Repository plan

| Repository | `with:` | Notes |
|---|---|---|
| santaclaus.events | `deploy`: `aws-s3-site` with `preview: true`; `e2e: true`, `e2e-browsers: all`, `lighthouse: true`, `link-check: true` | `development` retired; the preprod stack becomes the `preview` environment; Apps Script as a `script` deployment or the site's `post-deploy` |
| chrispivonka.com | `deploy`: three `aws-s3-site` (site, 3dprinting, kittycam) and three `aws-sam` | GitHub Pages mirror removed; Notion blog publish as a `task.yml` triggered by `repository_dispatch` |
| wedding-website | `deploy`: `aws-sam` (Go functions) and three `aws-s3-site` | |
| aws-ses-contact-form-handler | `deploy`: one `aws-sam` per form | move to uv |
| MyAwesome | `deploy`: `script` (SST, `aws: true`) | plus a `task.yml` |
| pivonka.co | `deploy`: `cloudflare-workers` with `neon-branch: true`, `migrate-command` | |
| henneberry.co | `deploy`: `cloudflare-workers` with `d1-database` | |
| stephan-family-tree | `deploy`: `cloudflare-workers` | |
| osrscomps.com | `deploy`: `vercel` (www) and `script` (db: Supabase migrations); `release-components`: `www`, `db` | |
| pivonka.photography | `deploy`: `vercel` | |
| internet-deal-finder | `deploy`: `vercel`; `release-assets`, `release-files` (its release package) | |
| linux-auto-update-script | `release-assets`, `release-files` (the script) | |
| resume | `release-assets`, `release-files` (the PDF) | no more commits to `main` |
| dotfiles | `deploy`: `github-pages` with `build-command: bundle exec jekyll build -d _site`, `output-dir: _site` | |
| maplestory-idle-build-helper | `deploy`: `github-pages` | `development` retired |
| hoodwinkle, pingle | `deploy`: `github-pages` with `build: ""`, `output-dir: .` | |
| game-servers, home-assistant-config | `custom-checks` (image smoke tests; Home Assistant config check) | |
| fantasy-football-draft-simulator, runescape-name-checker | none | plus a `task.yml` (ADP refresh, name checks) whose changes arrive as bot pull requests |
| chrispy.io, fantasy-football, league-of-legends-ai-assistant, espn-fantasy-skill, chrispivonka, pivonka.cloud, pivonka.us, runescape-classic | none | chrispy.io gains a `deploy` when it has a site |
