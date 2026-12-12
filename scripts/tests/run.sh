#!/usr/bin/env bash
# Tests for the toolkit scripts plus linting of templates/. Run locally with bash 5 or in CI
# (pipeline.yml passes it as custom-checks).
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
scripts=$root/scripts
pass=0 fail=0
ok() { pass=$((pass + 1)); printf '  ok  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }
expect() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1 (expected '$3', got '$2')"; fi; }

echo "pr-title.sh"
for t in "feat: add x" "fix(api): y" "feat!: drop z" 'Revert "feat: add x"' "chore(deps): bump a"; do
  if TITLE=$t "$scripts/pr-title.sh" >/dev/null 2>&1; then ok "accepts: $t"; else bad "accepts: $t"; fi
done
for t in "Add x" "feat:missing space" "feature: x"; do
  if TITLE=$t GITHUB_STEP_SUMMARY=/dev/null "$scripts/pr-title.sh" >/dev/null 2>&1; then bad "rejects: $t"; else ok "rejects: $t"; fi
done

echo "pr-checklist.sh"
checklist() { BODY=$1 AUTHOR=${2:-someone} AUTHOR_TYPE=${3:-User} GITHUB_STEP_SUMMARY=/dev/null "$scripts/pr-checklist.sh" >/dev/null 2>&1; }
if checklist $'## Checklist\n- [x] tests pass\n- [X] app checked'; then ok "all ticked passes"; else bad "all ticked passes"; fi
if checklist $'- [x] tests pass\n- [ ] app checked'; then bad "an unticked item fails"; else ok "an unticked item fails"; fi
if checklist $'- [x] done\n<!--\n- [ ] example inside a comment\n-->'; then ok "items in HTML comments are ignored"; else bad "items in HTML comments are ignored"; fi
if checklist $'No checklist at all.'; then ok "no checklist passes"; else bad "no checklist passes"; fi
if checklist $'- [ ] not ticked' "dependabot[bot]" Bot; then ok "Dependabot is skipped"; else bad "Dependabot is skipped"; fi
if checklist $'- [ ] not ticked' "latitude-bot[bot]" Bot; then ok "apps are skipped"; else bad "apps are skipped"; fi

echo "next-release.sh"
repo=$(mktemp -d)
release() { (cd "$repo" && out=$(mktemp) && GITHUB_OUTPUT=$out NOTES_FILE=$repo.notes "$scripts/next-release.sh" >/dev/null && grep -A1 "^$1<<" "$out" | tail -n1); }
commit() { git -C "$repo" commit -q --allow-empty -m "$1"; }
git -C "$repo" init -q && git -C "$repo" config user.email t@t && git -C "$repo" config user.name t
commit "chore: init"
expect "no release-worthy commits" "$(release release)" false
commit "feat: first"
expect "first release is 1.0.0" "$(release version)" 1.0.0
expect "first release notes are brief" "$(cat "$repo.notes")" "First release."
git -C "$repo" tag v1.0.0
commit "fix: bug (#2)"
expect "fix → patch" "$(release version)" 1.0.1
if grep -q '^### Fixes' "$repo.notes" && grep -q '^- bug (#2)$' "$repo.notes"; then ok "notes group fixes"; else bad "notes group fixes"; fi
commit "feat(ui): thing"
expect "feat → minor" "$(release version)" 1.1.0
commit "refactor!: rewrite"
expect "breaking → major" "$(release version)" 2.0.0
git -C "$repo" tag v2026.12.1
expect "CalVer tags ignored" "$(release previous-tag)" v1.0.0
rm -rf "$repo" "$repo.notes"

echo "detect.sh"
out=$(mktemp)
(cd "$root" && GITHUB_OUTPUT=$out "$scripts/detect.sh" >/dev/null 2>&1)
value() { awk -v k="$1" '$0 ~ "^"k"<<" { getline; print; exit }' "$out"; }
expect "node projects" "$(value node | jq -c '[.[].dir]')" '["tests/fixtures/node-bun","tests/fixtures/node-npm","tests/fixtures/node-pnpm"]'
expect "python projects" "$(value python | jq -c '[.[].dir]')" '["tests/fixtures/python-uv"]'
expect "go modules" "$(value go | jq -c '[.[].dir]')" '["tests/fixtures/go"]'
expect "rust workspaces" "$(value rust | jq -c '[.[].dir]')" '["tests/fixtures/rust"]'
expect "dockerfiles" "$(value docker | jq -c '[.[].file]')" '["tests/fixtures/docker/Dockerfile"]'
expect "compose files" "$(value compose)" '["tests/fixtures/docker/compose.yml"]'
expect "cloudformation templates" "$(value cloudformation)" '["bootstrap/aws/github-deploy-role.yml","bootstrap/aws/github-oidc-provider.yml","tests/fixtures/cloudformation/template.yaml"]'
expect "workflows" "$(value workflows)" true
if value shell | jq -e 'index("scripts/detect.sh")' >/dev/null; then ok "shell scripts"; else bad "shell scripts"; fi
: >"$out"
(cd "$root" && GITHUB_OUTPUT=$out EXCLUDE="tests/fixtures/*" "$scripts/detect.sh" >/dev/null 2>&1)
expect "exclude" "$(value node)" '[]'
# Pull requests only run the sub-projects they touch, unless a shared file changed.
mono=$(mktemp -d)
git -C "$mono" init -q && git -C "$mono" config user.email t@t && git -C "$mono" config user.name t
for p in api web; do mkdir -p "$mono/$p" && echo '{}' >"$mono/$p/package.json" && echo '{}' >"$mono/$p/package-lock.json"; done
git -C "$mono" add -A && git -C "$mono" commit -q -m init && base=$(git -C "$mono" rev-parse HEAD)
echo '{"name":"web"}' >"$mono/web/package.json" && git -C "$mono" commit -qam "touch web"
: >"$out"; (cd "$mono" && GITHUB_OUTPUT=$out BASE_SHA=$base "$scripts/detect.sh" >/dev/null 2>&1)
expect "PR touching one project" "$(value node | jq -c '[.[].dir]')" '["web"]'
# Touching only the first project leaves the last one unaffected: detect must still succeed.
api=$(git -C "$mono" rev-parse HEAD)
git -C "$mono" checkout -q "$base" && echo '{"name":"api"}' >"$mono/api/package.json" && git -C "$mono" commit -qam "touch api"
: >"$out"
if (cd "$mono" && GITHUB_OUTPUT=$out BASE_SHA=$base "$scripts/detect.sh" >/dev/null 2>&1); then ok "PR leaving the last project untouched succeeds"; else bad "PR leaving the last project untouched succeeds"; fi
expect "PR touching only the first project" "$(value node | jq -c '[.[].dir]')" '["api"]'
git -C "$mono" checkout -q "$api"
echo "x" >"$mono/README.md" && git -C "$mono" add -A && git -C "$mono" commit -qm "shared"
: >"$out"; (cd "$mono" && GITHUB_OUTPUT=$out BASE_SHA=$base "$scripts/detect.sh" >/dev/null 2>&1)
expect "PR touching a shared file" "$(value node | jq -c '[.[].dir]')" '["api","web"]'
py=$(mktemp -d)
git -C "$py" init -q && mkdir -p "$py/svc" && echo requests >"$py/svc/requirements.txt" && touch "$py/svc/pyproject.toml" && git -C "$py" add -A
: >"$out"; (cd "$py" && GITHUB_OUTPUT=$out "$scripts/detect.sh" >/dev/null 2>&1)
expect "requirements.txt projects, once" "$(value python | jq -c '[.[].dir]')" '["svc"]'
rs=$(mktemp -d)
git -C "$rs" init -q && mkdir -p "$rs/ws/core" "$rs/tools/cli" "$rs/ws/target/x"
printf '[workspace]\nmembers = ["core"]\n' >"$rs/ws/Cargo.toml"
printf '[package]\nname = "core"\n' >"$rs/ws/core/Cargo.toml"
printf '[package]\nname = "cli"\n' >"$rs/tools/cli/Cargo.toml"
printf '[package]\nname = "built"\n' >"$rs/ws/target/x/Cargo.toml"
git -C "$rs" add -A
: >"$out"; (cd "$rs" && GITHUB_OUTPUT=$out "$scripts/detect.sh" >/dev/null 2>&1)
expect "rust: workspace roots and standalone crates, not members or target/" "$(value rust | jq -c '[.[].dir]')" '["tools/cli","ws"]'
rm -rf "$mono" "$py" "$rs" "$out"
if command -v cargo >/dev/null; then
  fixture=$root/tests/fixtures/rust
  if (cd "$fixture" && CARGO_TARGET_DIR=$(mktemp -d) RUST_CHECKS="fmt clippy test" "$scripts/rust-checks.sh" >/dev/null 2>&1); then
    ok "rust-checks.sh on the fixture workspace"
  else
    bad "rust-checks.sh on the fixture workspace"
  fi
  if command -v cargo-llvm-cov >/dev/null; then
    if (cd "$fixture" && CARGO_TARGET_DIR=$(mktemp -d) RUST_CHECKS=coverage GITHUB_STEP_SUMMARY=/dev/null "$scripts/rust-checks.sh" >/dev/null 2>&1); then
      ok "coverage check passes at 100% on the fixture"
    else
      bad "coverage check passes at 100% on the fixture"
    fi
  fi
fi
if (cd "$root" && RUST_CHECKS=bogus "$scripts/rust-checks.sh" >/dev/null 2>&1); then bad "unknown Rust check fails"; else ok "unknown Rust check fails"; fi

echo "project-info.sh"
info() { (cd "$root" && out=$(mktemp) && GITHUB_OUTPUT=$out "$scripts/project-info.sh" "$1" >/dev/null 2>&1 && awk -v k="$2" '$0 ~ "^"k"<<" { getline; print; exit }' "$out"); }
expect "npm detected" "$(info tests/fixtures/node-npm pm)" npm
expect "bun detected" "$(info tests/fixtures/node-bun pm)" bun
expect "bun version from packageManager" "$(info tests/fixtures/node-bun bun-version)" 1.4.2
expect "pnpm detected" "$(info tests/fixtures/node-pnpm pm)" pnpm
expect "pnpm version file" "$(info tests/fixtures/node-pnpm pm-file)" tests/fixtures/node-pnpm/package.json
expect "node version from engines" "$(info tests/fixtures/node-npm node-version-file)" tests/fixtures/node-npm/package.json
expect "python detected" "$(info tests/fixtures/python-uv python)" true
expect "go detected" "$(info tests/fixtures/go go)" true
# mise.toml pins: the nearest config wins, and packageManager beats mise for the package manager.
mise_repo=$(mktemp -d)
mkdir -p "$mise_repo/app" "$mise_repo/pinned" "$mise_repo/pn"
for d in app pinned pn; do printf '{"name":"x"}\n' >"$mise_repo/$d/package.json"; done
: >"$mise_repo/app/bun.lock"; : >"$mise_repo/pinned/bun.lock"; : >"$mise_repo/pn/pnpm-lock.yaml"
printf '[tools]\nnode = "26"\nbun = "1.4.5"\npnpm = { version = "10.4.1" }\n' >"$mise_repo/mise.toml"
printf '[tools]\nnode = ["24", "22"]\n' >"$mise_repo/pinned/mise.toml"
printf '{"name":"x","packageManager":"bun@1.3.0"}\n' >"$mise_repo/pinned/package.json"
minfo() { (cd "$mise_repo" && out=$(mktemp) && GITHUB_OUTPUT=$out "$scripts/project-info.sh" "$1" >/dev/null 2>&1 && awk -v k="$2" '$0 ~ "^"k"<<" { getline; print; exit }' "$out"); }
expect "node version from the root mise.toml" "$(minfo app node-version)" 26
expect "no node version file with mise.toml" "$(minfo app node-version-file)" ""
expect "bun version from the root mise.toml" "$(minfo app bun-version)" 1.4.5
expect "project mise.toml beats the root (first of a list)" "$(minfo pinned node-version)" 24
expect "packageManager beats mise.toml for bun" "$(minfo pinned bun-version)" 1.3.0
expect "pnpm version from a mise.toml table" "$(minfo pn pnpm-version)" 10.4.1
printf '[tools]\nnode = "lts"\n' >"$mise_repo/mise.toml"
expect "mise lts means the latest LTS" "$(minfo app node-version)" "lts/*"
printf '26\n' >"$mise_repo/app/.nvmrc"
expect ".nvmrc in the project beats the root mise.toml" "$(minfo app node-version-file)" app/.nvmrc
rm -rf "$mise_repo"

echo "export-env.sh"
envfile=$(mktemp)
GITHUB_ENV=$envfile VARS_JSON='{"SITE_URL":"https://x","PATH":"bad"}' SECRETS_JSON='{"TOKEN":"s3cr3t","OTHER":"o"}' \
  SECRET_NAMES=TOKEN OPTIONAL_SECRET_NAMES="MISSING OTHER" "$scripts/export-env.sh" >/dev/null 2>&1
if grep -q '^SITE_URL<<' "$envfile" && grep -q '^TOKEN<<' "$envfile" && grep -q '^OTHER<<' "$envfile"; then ok "exports variables and named secrets"; else bad "exports variables and named secrets"; fi
if grep -q '^PATH<<' "$envfile"; then bad "skips reserved names"; else ok "skips reserved names"; fi
if GITHUB_ENV=$envfile SECRETS_JSON='{}' SECRET_NAMES=NOPE "$scripts/export-env.sh" >/dev/null 2>&1; then bad "missing secret fails"; else ok "missing secret fails"; fi
rm -f "$envfile"

echo "plan.sh"
plan_out=$(mktemp)
plan() { : >"$plan_out"; GITHUB_OUTPUT=$plan_out GITHUB_STEP_SUMMARY=/dev/null REPOSITORY=o/r "$scripts/plan.sh" >"$plan_out.err" 2>&1; }
planned() { awk -v k="$1" '$0 ~ "^"k"<<" { getline; print; exit }' "$plan_out"; }
DEPLOY='
- target: vercel
- target: aws-sam
  path: infra/api/
- target: cloudflare-workers
  name: worker
  neon-branch: true
- target: github-pages
  output-dir: _site' PR_NUMBER=7 plan
expect "deployments named after path or target" "$(planned production | jq -c 'map(.name)')" '["vercel","api","worker","github-pages"]'
expect "previews default per target" "$(planned preview | jq -c 'map(.name)')" '["vercel","worker"]'
expect "neon branches are cleaned up" "$(planned cleanup | jq -c 'map(.name)')" '["worker"]'
expect "defaults filled in" "$(planned production | jq -r '.[] | select(.name == "api") | .template')" template.yaml
expect "target settings fixed" "$(planned production | jq -c '.[] | select(.name == "api") | [.toolchain, .aws, .install]')" '["sam",true,false]'
expect "pages uses its environment" "$(planned production | jq -r '.[] | select(.target == "github-pages") | .environment')" github-pages
expect "per-PR preview concurrency" "$(planned preview | jq -r '.[0].concurrency')" deploy-o/r-preview-vercel-pr-7
expect "required secrets" "$(planned production | jq -r '.[0].secrets')" VERCEL_TOKEN
DEPLOY=$'- target: cloudflare-workers\n  secret-env: DB_ADMIN' PR_NUMBER=7 plan
expect "secret-env required in production" "$(planned production | jq -r '.[0].secrets')" "CLOUDFLARE_API_TOKEN DB_ADMIN"
expect "secret-env optional on previews" "$(planned preview | jq -c '.[0] | [.secrets, ."optional-secrets"]')" '["CLOUDFLARE_API_TOKEN","DB_ADMIN"]'
DEPLOY=$'- target: cloudflare-workers\n  secret-env: A B\n  sync-secrets: B C' plan
expect "lists each secret once" "$(planned production | jq -r '.[0].secrets')" "CLOUDFLARE_API_TOKEN A B C"
DEPLOY=$'- target: script\n  command: ./deploy.sh\n  preview: true\n  neon-branch: true\n  neon-role: app_owner' PR_NUMBER=9 plan
expect "a Neon branch makes previews per pull request" "$(planned preview | jq -r '.[0].concurrency')" deploy-o/r-preview-script-pr-9
expect "Neon options reach any target" "$(planned cleanup | jq -c 'map([.target, ."neon-role"])')" '[["script","app_owner"]]'
DEPLOY='' plan
expect "no deploy input → no deployments" "$(planned production)" '[]'
expect "single release component by default" "$(planned components)" '[{"name":"","path":"."}]'
COMPONENTS='
- name: www
  path: apps/www
- name: db
  path: supabase' plan
expect "release components" "$(planned components | jq -c 'map(.name)')" '["www","db"]'
bad_plan() { # $1 = description, $2 = expected error text; DEPLOY/COMPONENTS set by the caller
  if plan; then bad "rejects $1"; elif grep -qF -- "$2" "$plan_out.err"; then ok "rejects $1"; else bad "rejects $1 (got: $(cat "$plan_out.err"))"; fi
}
DEPLOY='- target: vercle' bad_plan "unknown target" 'unknown target "vercle"'
DEPLOY=$'- target: vercel\n  bukket: x' bad_plan "unknown option" 'unknown option "bukket"'
DEPLOY='- target: script' bad_plan "missing required option" 'command is required'
DEPLOY=$'- target: aws-s3-site\n  delete: "yes"' bad_plan "wrong type" 'delete must be true or false'
DEPLOY=$'- target: github-pages\n  preview: true' bad_plan "preview where unsupported" 'github-pages has no previews'
DEPLOY=$'- target: vercel\n- target: vercel' bad_plan "duplicate names" 'Two deployments are named "vercel"'
DEPLOY=$'- target: script\n  command: x\n  toolchain: rust' bad_plan "a value that isn't allowed" 'toolchain must be one of project, sam'
DEPLOY='target: vercel' bad_plan "a map instead of a list" 'deploy must be a YAML list'
DEPLOY='- [' bad_plan "invalid YAML" "deploy isn't valid YAML"
COMPONENTS='- name: WWW' bad_plan "bad component name" 'name must be lowercase'
# The template's deploy input and its commented examples must be valid configurations.
DEPLOY=$(yq '.jobs.pipeline.with.deploy' "$root/templates/pipeline.yml") plan && ok "template deploy input" || bad "template deploy input: $(cat "$plan_out.err")"
DEPLOY=$(sed -n '/# Several deployments/,/# Files attached/p' "$root/templates/pipeline.yml" | sed -n 's/^      #   //p') plan &&
  ok "template examples" || bad "template examples: $(cat "$plan_out.err")"
rm -f "$plan_out" "$plan_out.err"

echo "release.sh"
repo=$(mktemp -d) bin=$(mktemp -d)
printf '#!/usr/bin/env bash\necho "gh $*" >>"$GH_LOG"\n[[ $1 == release && $2 == view ]] && exit 1\n[[ $1 == api && $2 == repos/* ]] && exit 1\nexit 0\n' >"$bin/gh" && chmod +x "$bin/gh"
git -C "$repo" init -q && git -C "$repo" config user.email t@t && git -C "$repo" config user.name t
git -C "$repo" commit -q --allow-empty -m "feat: first"
sha=$(git -C "$repo" rev-parse HEAD)
rel_out=$(mktemp) && export GH_LOG=$repo.log
(cd "$repo" && PATH="$bin:$PATH" GITHUB_OUTPUT=$rel_out GITHUB_REPOSITORY=o/r GITHUB_SHA=$sha MAJOR_TAG=true "$scripts/release.sh" >/dev/null)
released() { awk -v k="$1" '$0 ~ "^"k"<<" { getline; print; exit }' "$rel_out"; }
expect "creates the release" "$(released releases)" '[{"component":"","tag":"v1.0.0","version":"1.0.0","previous-tag":""}]'
if grep -q "^gh release create v1.0.0 --target $sha " "$GH_LOG"; then ok "release targets the commit"; else bad "release targets the commit"; fi
if grep -q "^gh api --method POST repos/o/r/git/refs -f ref=refs/tags/v1 -f sha=$sha" "$GH_LOG"; then ok "creates the major tag"; else bad "creates the major tag"; fi
: >"$rel_out" && : >"$GH_LOG" && mkdir -p "$repo/www" && touch "$repo/www/x" && git -C "$repo" add -A && git -C "$repo" commit -qm "fix(www): y"
(cd "$repo" && PATH="$bin:$PATH" GITHUB_OUTPUT=$rel_out GITHUB_REPOSITORY=o/r GITHUB_SHA=$sha DRAFT=true \
  COMPONENTS='[{"name":"www","path":"www"},{"name":"db","path":"db"}]' "$scripts/release.sh" >/dev/null)
expect "only changed components release" "$(released releases | jq -c 'map(.tag)')" '["www-v1.0.0"]'
if grep -q -- "--draft --latest=false" "$GH_LOG"; then ok "component drafts aren't latest"; else bad "component drafts aren't latest"; fi
: >"$rel_out" && : >"$GH_LOG" && mkdir -p "$repo/db" && touch "$repo/db/m.sql" && git -C "$repo" add -A && git -C "$repo" commit -qm "fix(db): z"
(cd "$repo" && PATH="$bin:$PATH" GITHUB_OUTPUT=$rel_out GITHUB_REPOSITORY=o/r GITHUB_SHA=$sha \
  COMPONENTS='[{"name":"app","path":". :!db"}]' "$scripts/release.sh" >/dev/null)
expect "path exclusions" "$(released releases | jq -c 'map(.tag)')" '["app-v1.0.0"]'
rm -rf "$repo" "$repo.log" "$bin" "$rel_out"; unset GH_LOG

echo "release-version.sh"
relver() { local env; env=$(mktemp); RELEASES=$1 NAME=$2 REF=${3:-} GITHUB_ENV=$env "$scripts/release-version.sh" >/dev/null 2>&1; awk '/<<EOF_/ { split($0, a, "<<"); getline v; printf "%s=%s ", a[1], v }' "$env"; rm -f "$env"; }
two='[{"component":"www","tag":"www-v0.4.10","version":"0.4.10"},{"component":"db","tag":"db-v0.1.3","version":"0.1.3"}]'
expect "a component's own release" "$(relver "$two" db)" "RELEASE_TAG=db-v0.1.3 RELEASE_VERSION=0.1.3 "
expect "the repository's single release" "$(relver '[{"component":"","tag":"v1.2.0","version":"1.2.0"}]' site)" "RELEASE_TAG=v1.2.0 RELEASE_VERSION=1.2.0 "
expect "a manual redeploy of a tag" "$(relver '[]' www www-v0.4.9)" "RELEASE_TAG=www-v0.4.9 RELEASE_VERSION=0.4.9 "
expect "not a release" "$(relver '[]' www 0123abc)" ""

echo "auto-merge.sh (merge mode)"
bin=$(mktemp -d) && export GH_QUEUE=$bin/queue
# Each gh call answers with the next queued line: "ok" or an API error message (exit 1).
printf '#!/usr/bin/env bash\nline=$(head -n1 "$GH_QUEUE"); sed -i.bak 1d "$GH_QUEUE"\n[[ $line == ok ]] && { echo "{\\"merged\\":true}"; exit 0; }\necho "{\\"message\\":\\"$line\\"}"; echo "gh: $line (HTTP 405)" >&2; exit 1\n' >"$bin/gh" && chmod +x "$bin/gh"
merge() { printf '%s\n' "$@" >"$GH_QUEUE"; PATH="$bin:$PATH" MODE=merge REPO=o/r GH_TOKEN=t PR=7 SHA=abc TITLE="fix: x" RETRY_DELAY=0 "$scripts/auto-merge.sh" 2>&1; }
out=$(merge ok) && [[ $out == *"Merged #7"* ]] && ok "merges" || bad "merges: $out"
out=$(merge "Pull Request has merge conflicts") && [[ $out == *"conflicts with the base branch"* ]] && ok "conflicts are a notice, not a failure" || bad "conflicts are a notice: $out"
out=$(merge "Head branch was modified. Review and try the merge again.") && [[ $out == *"newer commit"* ]] && ok "a newer head commit is a notice" || bad "a newer head commit is a notice: $out"
out=$(merge "Base branch was modified. Review and try the merge again." ok) && [[ $out == *"Merged #7"* ]] && ok "retries when the base branch moved" || bad "retries when the base branch moved: $out"
if out=$(merge "Base branch was modified." "Base branch was modified." "Base branch was modified."); then bad "gives up after three attempts"; else ok "gives up after three attempts"; fi
if out=$(merge "Resource not accessible by integration"); then bad "other errors fail"; else ok "other errors fail"; fi
rm -rf "$bin"; unset GH_QUEUE

echo "deploy/build.sh"
proj=$(mktemp -d)
echo '{"scripts":{"build":"x"}}' >"$proj/package.json"
build() { (cd "$proj" && DEPLOYMENT=$1 RUN="echo ran" "$scripts/deploy/build.sh" 2>&1); }
expect "runs the build script" "$(build '{"build":"build","build-command":""}')" "ran build"
expect "build-command wins" "$(build '{"build":"build","build-command":"echo custom"}')" custom
expect "skips a missing script" "$(build '{"build":"bundle"}')" 'Nothing to build (no "bundle" script in package.json).'
rm -rf "$proj"

echo "deploy/cloudflare-workers.sh"
cw=$(mktemp -d)
# A stand-in package runner: logs each CLI call, keeps a copy of any secrets file and writes the
# JSON records cf and wrangler write, so the script's choices and its URL handling are visible.
cat >"$cw/run" <<'EOF'
#!/usr/bin/env bash
[[ $2 == --version ]] && exit 0
echo "$*" >>"$CW_LOG"
args=("$@")
for i in "${!args[@]}"; do [[ ${args[$i]} == --secrets-file ]] && cat "${args[$((i + 1))]}" >>"$CW_LOG"; done
[[ "$2 $3" == "secret bulk" ]] && cat "$4" >>"$CW_LOG"
case "$*" in
  *"versions upload"* | *"versions create"*) echo '{"type":"version-upload","version_id":"v1","preview_alias_url":"https://pr-7-site.example.workers.dev"}' >>"$WRANGLER_OUTPUT_FILE_PATH" ;;
  *" deploy "* | *" deploy") echo '{"type":"deploy","version_id":"v1","targets":["site.example.workers.dev"]}' >>"$WRANGLER_OUTPUT_FILE_PATH" ;;
esac
EOF
chmod +x "$cw/run"
cfw() { # cfw STAGE DEPLOYMENT [cf]: runs the target; prints its CLI calls, then "url=<url>"
  local dir=$cw/proj out=$cw/out
  rm -rf "$dir" && mkdir -p "$dir" && : >"$cw/log" && : >"$out"
  [[ ${3:-} == cf ]] && touch "$dir/cloudflare.config.ts"
  (cd "$dir" && CW_LOG=$cw/log EXEC="$cw/run" RUNNER_TEMP=$cw GITHUB_OUTPUT=$out GITHUB_SHA=abcdef1 GITHUB_RUN_ID=9 \
    GITHUB_REPOSITORY=o/r STAGE=$1 PR=7 NEON_URL=${NEON:-} API_KEY=k DEPLOYMENT=$2 \
    "$scripts/deploy/cloudflare-workers.sh" >/dev/null 2>&1) || { echo "failed"; return; }
  cat "$cw/log"; awk '/^url<</ { getline v; print "url=" v }' "$out"
}
opts='{"neon-database-var":"DATABASE_URL","cf-mode":"production","sync-secrets":"API_KEY","url":""}'
expect "cf preview: a version with the PR alias, the Neon URL as a declared secret" "$(NEON=postgres://x cfw preview "$opts" cf)" \
'cf workers versions create --prebuilt --mode production --preview-alias pr-7 --message o/r abcdef1 (run 9) --secrets-file '"$cw"'/worker-secrets.json
{
  "DATABASE_URL": "postgres://x"
}
url=https://pr-7-site.example.workers.dev'
expect "cf production: deploys the build with the synced secrets" "$(cfw production "$opts" cf)" \
'cf deploy --prebuilt --mode production --message o/r abcdef1 (run 9) --secrets-file '"$cw"'/worker-secrets.json
{
  "API_KEY": "k"
}
url=https://site.example.workers.dev'
expect "cf refuses wrangler-only options" "$(cfw production '{"cf-mode":"production","wrangler-config":"w.json"}' cf)" failed
expect "wrangler preview is unchanged" "$(NEON=postgres://x cfw preview "$opts")" \
'wrangler versions upload --preview-alias pr-7 --message o/r abcdef1 (run 9) --var DATABASE_URL:postgres://x
url=https://pr-7-site.example.workers.dev'
expect "wrangler production is unchanged" "$(cfw production '{"sync-secrets":"API_KEY","d1-database":"db","url":"https://example.com"}')" \
'wrangler secret bulk '"$cw"'/worker-secrets.json
{
  "API_KEY": "k"
}
wrangler d1 migrations apply db --remote
wrangler deploy --message o/r abcdef1 (run 9)
url=https://example.com'
rm -rf "$cw"

echo "pipeline.yml"
pipeline=$root/.github/workflows/pipeline.yml ci=$root/.github/workflows/ci.yml
if [[ $(yq -o=json '.on.workflow_call.inputs' "$ci") == "$(yq -o=json '.on.workflow_call.inputs | with_entries(select(.key as $k | load("'"$ci"'").on.workflow_call.inputs | has($k)))' "$pipeline")" ]]; then
  ok "declares ci.yml's inputs unchanged"; else bad "declares ci.yml's inputs unchanged"; fi
missing=$(yq -r '.on.workflow_call.inputs | keys | .[]' "$ci" | while read -r k; do
  [[ $(yq ".jobs.ci.with[\"$k\"]" "$pipeline") == "\${{ inputs.$k }}" ]] || echo "$k"; done)
expect "passes every CI input through" "$missing" ""
targets=$(yq -r '.targets | keys | .[]' "$root/scripts/deploy/targets.yml" | grep -v '^github-pages$' | sort | tr '\n' ' ')
scripts_present=$(find "$scripts/deploy" -name '*.sh' ! -name build.sh ! -name aws.sh ! -name post-deploy.sh -exec basename {} .sh \; | sort | tr '\n' ' ')
expect "a script per deployment target" "$scripts_present" "$targets"

echo "bootstrap/setup.sh"
toolkit_root=$root
SETUP_LIB=1 source "$root/bootstrap/setup.sh"
root=$toolkit_root
tmp=$(mktemp -d)
printf 'multi\nline' >"$tmp/secret.txt"
cat >"$tmp/values" <<EOF
# shared values only go where a deployment needs them
[*]
var VERCEL_ORG_ID=team_shared
secret VERCEL_TOKEN=shared
[site*]
var AWS_REGION=us-west-2
[site]
secret VERCEL_TOKEN=specific
[site:production]
secret CERT=@$tmp/secret.txt
var EMPTY=
EOF
vals=$(parse_values "$tmp/values" site)
expect "values: matching sections, empty ones skipped" "$(jq -c 'map([.exact, .env, .kind, .name])' <<<"$vals")" \
  '[[false,"","var","VERCEL_ORG_ID"],[false,"","secret","VERCEL_TOKEN"],[false,"","var","AWS_REGION"],[true,"","secret","VERCEL_TOKEN"],[true,"production","secret","CERT"]]'
expect "values: @file reads the file" "$(jq -r '.[] | select(.name == "CERT") | .value' <<<"$vals")" $'multi\nline'
expect "values: other repositories only get [*]" "$(parse_values "$tmp/values" other | jq -c 'map(.name)')" '["VERCEL_ORG_ID","VERCEL_TOKEN"]'
printf '[*]\nvariable X=1\n' >"$tmp/bad"
if parse_values "$tmp/bad" x >/dev/null 2>&1; then bad "values: rejects a malformed line"; else ok "values: rejects a malformed line"; fi
deployments='{"preview":[{"name":"vercel","target":"vercel","aws":false,"project-id":"","secrets":"VERCEL_TOKEN","optional-secrets":""},
  {"name":"api","target":"cloudflare-workers","aws":false,"neon":true,"secrets":"CLOUDFLARE_API_TOKEN","optional-secrets":""}],
  "production":[{"name":"vercel","target":"vercel","aws":false,"project-id":"","secrets":"VERCEL_TOKEN API_KEY","optional-secrets":"DB"},
  {"name":"site","target":"aws-s3-site","aws":true,"aws-role":"SITE_ROLE","stack-template":"infra/site.yml","secrets":"","optional-secrets":""}]}'
needs=$(jq -c "$needs_filter" <<<"$deployments")
expect "needs: per environment, from each target" "$(jq -r 'map("\(.env)/\(.kind)/\(.name)/\(.required)") | join(" ")' <<<"$needs")" \
  "preview/var/CLOUDFLARE_ACCOUNT_ID/true preview/secret/CLOUDFLARE_API_TOKEN/true preview/secret/NEON_API_KEY/true preview/var/NEON_PROJECT_ID/true preview/var/VERCEL_ORG_ID/true preview/var/VERCEL_PROJECT_ID/true preview/secret/VERCEL_TOKEN/true production/secret/API_KEY/true production/var/AWS_REGION/false production/secret/DB/false production/var/SITE_ROLE/true production/var/VERCEL_ORG_ID/true production/var/VERCEL_PROJECT_ID/true production/secret/VERCEL_TOKEN/true"
status=$(jq -n --argjson needs "$needs" '{name: "site", empty: false, default_branch: "main", has_main: true, default_ahead: null,
  settings_ok: true, envs_missing: [], label_ok: true, rulesets_missing: [], other_rulesets: [], classic_protection: false,
  app: {configured: false}, pages: {wanted: false, ok: true}, deploy_error: "", needs: $needs,
  workflows: {pipeline: true, merge_when_green: true, dependabot: true, open_pr: null, others: []},
  inventory: {repo: {vars: ["VERCEL_ORG_ID"], secrets: []}, env: {preview: {vars: [], secrets: ["CLOUDFLARE_API_TOKEN"]}, production: {vars: [], secrets: []}}}}')
setup_plan() { jq -c --argjson vals "$1" --argjson reapply false "$plan_filter" <<<"$2"; }
p=$(setup_plan "$(jq -c 'map(del(.value))' <<<"$vals")" "$status")
expect "plan: only values to do" "$(jq -c .tasks <<<"$p")" '["values"]'
expect "plan: the repository's own value wins; shared ones fill what's needed and missing" \
  "$(jq -c '[.set[] | "\(.kind) \(.name) \(.env) \(.exact)"]' <<<"$p")" '["secret VERCEL_TOKEN  true","var AWS_REGION production false","secret CERT production true"]'
expect "plan: still missing; both environments → one repository-level value" \
  "$(jq -c '[.missing[] | "\(.name) \(.env)"]' <<<"$p")" '["API_KEY production","CLOUDFLARE_ACCOUNT_ID preview","NEON_API_KEY preview","NEON_PROJECT_ID preview","SITE_ROLE production","VERCEL_PROJECT_ID "]'
p=$(setup_plan '[]' "$(jq '.default_branch = "master" | .has_main = false | .needs = [] | .label_ok = false | .workflows.dependabot = false' <<<"$status")")
expect "plan: rename master, settings, workflow files" "$(jq -c '[.tasks, .branch, .settings_why]' <<<"$p")" '[["branch","settings","workflows"],"rename",["no-auto-merge label"]]'
p=$(jq -c --argjson vals '[]' --argjson reapply false --argjson can_add_workflows false "$plan_filter" <<<"$(jq '.workflows.pipeline = false' <<<"$status")")
expect "plan: workflow files wait for gh's workflow scope" "$(jq -c '[(.tasks | index("workflows")), (.notes | map(test("workflow scope")) | any)]' <<<"$p")" '[null,true]'
p=$(setup_plan '[]' "$(jq '.default_branch = "dev" | .default_ahead = 2 | .needs = [] | .workflows.pipeline = false' <<<"$status")")
expect "plan: no branch switch while the default branch is ahead of main" "$(jq -c '[.tasks, (.notes | length)]' <<<"$p")" '[[],1]'
printf '%s\n' package.json web/package.json node_modules/a/package.json uv.lock pyproject.toml tools/requirements.txt \
  go.mod Dockerfile .devcontainer/Dockerfile infra/main.tf | dependabot_yml >"$tmp/dependabot.yml"
expect "dependabot.yml: ecosystems and directories" \
  "$(yq -o=json -I=0 '[.updates[] | ."package-ecosystem" + ":" + ((.directory // (.directories | join(","))))]' "$tmp/dependabot.yml")" \
  '["npm:/,/web","pip:/tools","uv:/","gomod:/","docker:/","terraform:/infra","github-actions:/"]'
printf '%s\n' bun.lock package.json web/package.json db/package.json db/bun.lock | dependabot_yml >"$tmp/dependabot.yml"
expect "dependabot.yml: Bun projects use the bun ecosystem" \
  "$(yq -o=json -I=0 '[.updates[] | ."package-ecosystem" + ":" + ((.directory // (.directories | join(",")))) + ":" + (.commit-message.prefix-development // "")]' "$tmp/dependabot.yml")" \
  '["npm:/web:chore","bun:/,/db:chore","github-actions:/:"]'
ci_pipeline_yml "$root/templates/pipeline.yml" >"$tmp/ci-pipeline.yml"
expect "CI-only pipeline.yml has no with:" "$(yq '.jobs.pipeline | has("with")' "$tmp/ci-pipeline.yml")" false

echo "shellcheck"
if command -v shellcheck >/dev/null; then
  if shellcheck --severity=warning -x "$scripts"/*.sh "$scripts"/deploy/*.sh "$scripts"/tests/*.sh "$root"/bootstrap/*.sh; then ok "scripts"; else bad "scripts"; fi
fi

echo "docs/reference.md"
ref=$(mktemp)
"$scripts/gen-reference.sh" "$ref"
if cmp -s "$ref" "$root/docs/reference.md"; then ok "up to date"; else bad "stale: run scripts/gen-reference.sh"; fi
rm -f "$ref"

echo "templates"
mapfile -t templates < <(find "$root/templates" -name '*.yml' ! -name dependabot.yml | sort)
if ! command -v actionlint >/dev/null && [[ $(uname -s) == Linux ]]; then "$scripts/install-tool.sh" actionlint >/dev/null; export PATH="${RUNNER_TOOL_CACHE:-${RUNNER_TEMP:-/tmp}}/gha-toolkit/bin:$PATH"; fi
if actionlint "${templates[@]}" "$tmp/ci-pipeline.yml"; then ok "actionlint"; else bad "actionlint"; fi
# shellcheck source=../tool-versions.env
source "$scripts/tool-versions.env"
if command -v uvx >/dev/null; then zizmor=(uvx "zizmor@$ZIZMOR_VERSION"); else zizmor=(pipx run "zizmor==$ZIZMOR_VERSION"); fi
if "${zizmor[@]}" --offline --quiet --config "$scripts/zizmor.yml" "${templates[@]}"; then ok "zizmor"; else bad "zizmor"; fi

rm -rf "$tmp"
echo "$pass passed, $fail failed"
((fail == 0))
