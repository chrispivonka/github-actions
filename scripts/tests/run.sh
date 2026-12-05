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
echo "x" >"$mono/README.md" && git -C "$mono" add -A && git -C "$mono" commit -qm "shared"
: >"$out"; (cd "$mono" && GITHUB_OUTPUT=$out BASE_SHA=$base "$scripts/detect.sh" >/dev/null 2>&1)
expect "PR touching a shared file" "$(value node | jq -c '[.[].dir]')" '["api","web"]'
py=$(mktemp -d)
git -C "$py" init -q && mkdir -p "$py/svc" && echo requests >"$py/svc/requirements.txt" && touch "$py/svc/pyproject.toml" && git -C "$py" add -A
: >"$out"; (cd "$py" && GITHUB_OUTPUT=$out "$scripts/detect.sh" >/dev/null 2>&1)
expect "requirements.txt projects, once" "$(value python | jq -c '[.[].dir]')" '["svc"]'
rm -rf "$mono" "$py" "$out"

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

echo "deploy/build.sh"
proj=$(mktemp -d)
echo '{"scripts":{"build":"x"}}' >"$proj/package.json"
build() { (cd "$proj" && DEPLOYMENT=$1 RUN="echo ran" "$scripts/deploy/build.sh" 2>&1); }
expect "runs the build script" "$(build '{"build":"build","build-command":""}')" "ran build"
expect "build-command wins" "$(build '{"build":"build","build-command":"echo custom"}')" custom
expect "skips a missing script" "$(build '{"build":"bundle"}')" 'Nothing to build (no "bundle" script in package.json).'
rm -rf "$proj"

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
if actionlint "${templates[@]}"; then ok "actionlint"; else bad "actionlint"; fi
# shellcheck source=../tool-versions.env
source "$scripts/tool-versions.env"
if command -v uvx >/dev/null; then zizmor=(uvx "zizmor@$ZIZMOR_VERSION"); else zizmor=(pipx run "zizmor==$ZIZMOR_VERSION"); fi
if "${zizmor[@]}" --offline --quiet --config "$scripts/zizmor.yml" "${templates[@]}"; then ok "zizmor"; else bad "zizmor"; fi

echo "$pass passed, $fail failed"
((fail == 0))
