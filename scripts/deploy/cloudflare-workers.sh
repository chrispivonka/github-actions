#!/usr/bin/env bash
# Deploy target cloudflare-workers (scripts/deploy/targets.yml).
#   production: sync secrets → D1 migrations → migrate-command → deploy
#   preview:    migrate-command (against the PR's Neon branch, if any) → upload a version with
#               the alias pr-<number>
# A project with cloudflare.config.ts (Cloudflare Vite plugin 2 and later) deploys its Build Output
# (.cloudflare/output) with its own `cf` CLI; any other project with its own wrangler.
#
# Environment: DEPLOYMENT, STAGE, PR, EXEC (setup-project's package runner), NEON_URL (the
# preview's Neon branch), CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID.
# Outputs: url. Runs in the deployment's path.
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

[[ -n ${EXEC:-} ]] || die "setup-project found no package manager"
neon_var=$(opt neon-database-var)
# Both CLIs write a JSON record of each upload and deploy here (version ID, URLs).
export WRANGLER_OUTPUT_FILE_PATH="${RUNNER_TEMP:-/tmp}/wrangler-output.ndjson" WRANGLER_SEND_METRICS=false CF_SEND_TELEMETRY=false
rm -f "$WRANGLER_OUTPUT_FILE_PATH"
secrets_file="${RUNNER_TEMP:-/tmp}/worker-secrets.json"
trap 'rm -f "$secrets_file"' EXIT
message="${GITHUB_REPOSITORY:-} ${GITHUB_SHA::7} (run ${GITHUB_RUN_ID:-local})"

expose_neon
migrate() {
  [[ -n $(opt migrate-command) ]] || return 0
  group "migrate-command"
  bash -euo pipefail -c "$(opt migrate-command)"
  endgroup
}
# secrets_json NAME... — the named environment variables as a JSON object, written to $secrets_file.
secrets_json() {
  (umask 077 && jq -n '$ENV' | jq --arg names "$*" '($names | split(" ") | map(select(length > 0))) as $n | with_entries(select(.key as $k | $n | index($k)))' >"$secrets_file")
}
sync=$(opt sync-secrets)

if [[ -f cloudflare.config.ts ]]; then
  [[ -z $(opt wrangler-config)$(opt wrangler-env) ]] ||
    die "wrangler-config and wrangler-env don't apply to a cf project (cloudflare.config.ts). Remove them; cf-mode selects the mode the build recorded."
  [[ -z $(opt d1-database) ]] ||
    die "d1-database isn't supported for cf projects yet. Run \`cf d1 migrations apply <DATABASE_ID> --dir <dir>\` in migrate-command instead."
  read -ra cli <<<"$EXEC cf"
  built=(--prebuilt --mode "$(opt cf-mode)")
  "${cli[@]}" --version
  if [[ ${STAGE:?} == preview ]]; then
    [[ -n ${PR:-} ]] || die "Previews only work on pull request events."
    migrate
    args=(workers versions create "${built[@]}" --preview-alias "pr-$PR" --message "$message")
    # cf has no --var: the preview's database URL goes in as a secret, which the project must
    # declare in cloudflare.config.ts (bindings.secret()), since cf only uploads declared keys.
    if [[ -n ${NEON_URL:-} ]]; then
      (umask 077 && jq -n --arg k "$neon_var" --arg v "$NEON_URL" '{($k): $v}' >"$secrets_file")
      args+=(--secrets-file "$secrets_file")
    fi
    "${cli[@]}" "${args[@]}"
  else
    args=(deploy "${built[@]}" --message "$message")
    if [[ -n ${sync// /} ]]; then secrets_json "$sync" && args+=(--secrets-file "$secrets_file"); fi
    migrate
    "${cli[@]}" "${args[@]}"
  fi
else
  read -ra cli <<<"$EXEC wrangler"
  common=()
  if [[ -n $(opt wrangler-config) ]]; then common+=(--config "$(opt wrangler-config)"); fi
  if [[ -n $(opt wrangler-env) ]]; then common+=(--env "$(opt wrangler-env)"); fi
  "${cli[@]}" --version
  if [[ ${STAGE:?} == preview ]]; then
    [[ -n ${PR:-} ]] || die "Previews only work on pull request events."
    migrate
    args=(versions upload --preview-alias "pr-$PR" --message "$message")
    if [[ -n ${NEON_URL:-} ]]; then args+=(--var "$neon_var:$NEON_URL"); fi
    "${cli[@]}" "${args[@]}" "${common[@]}"
  else
    if [[ -n ${sync// /} ]]; then
      secrets_json "$sync"
      "${cli[@]}" secret bulk "$secrets_file" "${common[@]}"
      rm -f "$secrets_file"
    fi
    if [[ -n $(opt d1-database) ]]; then "${cli[@]}" d1 migrations apply "$(opt d1-database)" --remote "${common[@]}"; fi
    migrate
    "${cli[@]}" deploy --message "$message" "${common[@]}"
  fi
fi
rm -f "$secrets_file"
touch "$WRANGLER_OUTPUT_FILE_PATH" # an empty record file means "no URL", not a failed deploy

if [[ $STAGE == preview ]]; then
  url=$(jq -rs '[.[] | select(.type == "version-upload")] | last | .preview_alias_url // .preview_url // empty' "$WRANGLER_OUTPUT_FILE_PATH")
else
  url=$(opt url)
  url=${url:-$(jq -rs '[.[] | select(.type == "deploy")] | last | .targets[0] // empty' "$WRANGLER_OUTPUT_FILE_PATH")}
  if [[ -n $url && $url != http* ]]; then url="https://${url%/\*}"; fi
fi
set_output url "$url"
notice "${url:-Deployed (Cloudflare reported no URL)}"
