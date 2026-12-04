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
rm -rf "$mono" "$out"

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

echo "shellcheck"
if command -v shellcheck >/dev/null; then
  if shellcheck --severity=warning "$scripts"/*.sh "$scripts"/tests/*.sh "$root"/bootstrap/*.sh; then ok "scripts"; else bad "scripts"; fi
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
