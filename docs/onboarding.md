# Moving a repository onto the shared workflows

## Checklist

1. **Bootstrap the repository settings** (idempotent; `--dry-run` shows what would change):

   ```sh
   bootstrap/bootstrap-repo.sh chrispivonka/<repo> --app-id <id> --app-key-file <key.pem> [--pages]
   ```

   Make sure the automation GitHub App is installed on the repository.

2. **Copy the workflow files** into `.github/workflows/`:
   - `templates/<archetype>/pipeline.yml` (see the table below), adjusted for the repository;
   - `templates/common/merge-when-green.yml`;
   - and `templates/common/dependabot.yml` into `.github/dependabot.yml`, keeping the
     ecosystems the repository uses.

   Delete the repository's old workflows in the same pull request.

3. **Make the repository fit the conventions** if it doesn't yet:
   - a committed lockfile and a pinned runtime version (`.nvmrc`, `packageManager`,
     `.python-version`, `go.mod`);
   - `package.json` scripts with the standard names (`lint`, `test`, `build`, ...), or pass
     `node-checks` to `ci.yml`;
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

## Which template

| Archetype | Use for |
|---|---|
| `ci-only` | Code that isn't released or deployed |
| `library` | Releases with downloadable files (packages, scripts, PDFs) |
| `static-site-aws` | Static sites on S3 + CloudFront |
| `aws-sam` | Serverless back ends on AWS SAM (one or more stacks) |
| `cloudflare-workers` | Cloudflare Workers, with per-PR previews (and optional Neon branches) |
| `vercel` | Vercel projects, with per-PR previews |
| `github-pages` | GitHub Pages sites |
| `scheduled-task` | Scheduled or manual jobs (add alongside any of the above) |

Repositories with several parts combine jobs from more than one template in a single
`pipeline.yml` (for example a static site plus SAM stacks).

## Configuration names

Variables are non-secret configuration; secrets are secret. Put them on the environment that
uses them (`production`, `preview`); values shared by both can live at repository level.

| Name | Kind | Used by |
|---|---|---|
| `AWS_ROLE_ARN` | variable | every AWS deploy (OIDC role to assume) |
| `AWS_REGION` | variable | AWS deploys (default `us-east-1`) |
| `S3_BUCKET`, `CLOUDFRONT_DISTRIBUTION_ID`, `SITE_URL` | variables | `deploy-aws-s3-site` (unless the stack outputs `BucketName`, `DistributionId`, `SiteUrl`) |
| `CLOUDFLARE_ACCOUNT_ID` | variable | `deploy-cloudflare-workers` |
| `CLOUDFLARE_API_TOKEN` | secret | `deploy-cloudflare-workers` |
| `NEON_PROJECT_ID` / `NEON_API_KEY` | variable / secret | Neon preview branches |
| `VERCEL_ORG_ID`, `VERCEL_PROJECT_ID` / `VERCEL_TOKEN` | variables / secret | `deploy-vercel` |
| `AUTOMATION_APP_ID` | variable (repository) | `auto-merge`, `run-task` pull requests |
| `AUTOMATION_APP_PRIVATE_KEY` | secret (`automation` environment and Dependabot) | same |

Every variable on an environment is also visible to the build and deploy steps as an
environment variable, so app settings like `VITE_API_URL` go there too. Secrets are only
exported when a workflow is told to (`secret-env`, `sync-env`, `sync-secrets`).

## Repository plan

| Repository | Template(s) | Notes |
|---|---|---|
| santaclaus.events | static-site-aws (+ preview) | `development` retired; preprod stack becomes the `preview` environment; Apps Script via `post-deploy` or `deploy-script`; CI with `e2e`, `e2e-browsers: all`, `lighthouse`, `link-check` |
| chrispivonka.com | static-site-aws + aws-sam + scheduled-task | site + 3dprinting and kittycam subdomains; 3 SAM stacks; Notion blog publish via `repository_dispatch`; GitHub Pages mirror removed |
| wedding-website | aws-sam + static-site-aws | Go functions; three sites |
| aws-ses-contact-form-handler | aws-sam | matrix over forms; move to uv |
| MyAwesome | deploy-script (SST, `aws: true`) + scheduled-task | |
| pivonka.co | cloudflare-workers | `neon-branch: true`, `migrate-command` |
| henneberry.co | cloudflare-workers | `d1-database` |
| stephan-family-tree | cloudflare-workers | |
| osrscomps.com | vercel | release components `www` and `db` (`component` + `path` on `release.yml`); Supabase migrations as a job |
| pivonka.photography, internet-deal-finder | vercel | internet-deal-finder also attaches its release package (library template's `assets` job) |
| chrispy.io | ci-only | until it has a site |
| linux-auto-update-script | library | the script as a release asset |
| resume | library | PDF as a release asset; no more commits to `main` |
| dotfiles | github-pages | Jekyll: `build: ""`, `build-command: bundle exec jekyll build -d _site`, `output-dir: _site` |
| maplestory-idle-build-helper | github-pages | `development` retired |
| hoodwinkle, pingle | github-pages | `build: ""`, `output-dir: .` |
| fantasy-football-draft-simulator | ci-only + scheduled-task | ADP refresh as a bot pull request |
| game-servers | ci-only | `custom-checks` for the image smoke tests |
| runescape-name-checker | ci-only + scheduled-task | |
| fantasy-football, league-of-legends-ai-assistant, espn-fantasy-skill, home-assistant-config, chrispivonka, pivonka.cloud, pivonka.us, runescape-classic | ci-only | home-assistant-config: Home Assistant config check via `custom-checks` |
