#!/usr/bin/env bash
# Deploy target cloudflare-workers (scripts/deploy/targets.yml).
#   production: sync secrets → D1 migrations → migrate-command → `wrangler deploy`
#   preview:    migrate-command (against the PR's Neon branch, if any) →
#               `wrangler versions upload --preview-alias pr-<number>`
#
# Environment: DEPLOYMENT, STAGE, PR, EXEC (setup-project's package runner), NEON_URL (the
# preview's Neon branch), CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID.
# Outputs: url. Runs in the deployment's path.
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

read -ra wrangler <<<"${EXEC:?setup-project found no package manager} wrangler"
common=()
if [[ -n $(opt wrangler-config) ]]; then common+=(--config "$(opt wrangler-config)"); fi
if [[ -n $(opt wrangler-env) ]]; then common+=(--env "$(opt wrangler-env)"); fi
neon_var=$(opt neon-database-var)
export WRANGLER_OUTPUT_FILE_PATH="${RUNNER_TEMP:-/tmp}/wrangler-output.ndjson" WRANGLER_SEND_METRICS=false
"${wrangler[@]}" --version
message="${GITHUB_REPOSITORY:-} ${GITHUB_SHA::7} (run ${GITHUB_RUN_ID:-local})"

if [[ -n ${NEON_URL:-} ]]; then export "$neon_var=$NEON_URL"; fi
migrate() {
  [[ -n $(opt migrate-command) ]] || return 0
  group "migrate-command"
  bash -euo pipefail -c "$(opt migrate-command)"
  endgroup
}

if [[ ${STAGE:?} == preview ]]; then
  [[ -n ${PR:-} ]] || die "Previews only work on pull request events."
  migrate
  args=(versions upload --preview-alias "pr-$PR" --message "$message")
  if [[ -n ${NEON_URL:-} ]]; then args+=(--var "$neon_var:$NEON_URL"); fi
  "${wrangler[@]}" "${args[@]}" "${common[@]}"
  url=$(jq -rs '[.[] | select(.type == "version-upload")] | last | .preview_alias_url // .preview_url // empty' "$WRANGLER_OUTPUT_FILE_PATH")
else
  sync=$(opt sync-secrets)
  if [[ -n ${sync// /} ]]; then
    file="${RUNNER_TEMP:-/tmp}/worker-secrets.json"
    jq -n '$ENV' | jq --arg names "$sync" '($names | split(" ") | map(select(length > 0))) as $n | with_entries(select(.key as $k | $n | index($k)))' >"$file"
    "${wrangler[@]}" secret bulk "$file" "${common[@]}"
    rm -f "$file"
  fi
  if [[ -n $(opt d1-database) ]]; then "${wrangler[@]}" d1 migrations apply "$(opt d1-database)" --remote "${common[@]}"; fi
  migrate
  "${wrangler[@]}" deploy --message "$message" "${common[@]}"
  url=$(opt url)
  url=${url:-$(jq -rs '[.[] | select(.type == "deploy")] | last | .targets[0] // empty' "$WRANGLER_OUTPUT_FILE_PATH")}
  if [[ -n $url && $url != http* ]]; then url="https://${url%/\*}"; fi
fi
set_output url "$url"
notice "${url:-Deployed (wrangler reported no URL)}"
