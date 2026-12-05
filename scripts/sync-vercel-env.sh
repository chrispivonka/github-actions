#!/usr/bin/env bash
# Pushes environment variables from the GitHub Environment to the Vercel project, so
# GitHub stays the single source of truth and Vercel only mirrors it. Runs before
# `vercel pull`, so the build sees the same values the deployed app will.
#
# Environment:
#   NAMES         space/newline/comma-separated variable names to sync (values come from
#                 the step's environment, i.e. export-env.sh already ran)
#   VARS_JSON     ${{ toJSON(vars) }}: names found here are plain configuration; every other
#                 name is a secret and is stored as a Vercel "sensitive" value
#   TARGET        "production" or "preview"
#   VERCEL_TOKEN, VERCEL_ORG_ID, VERCEL_PROJECT_ID
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

: "${VERCEL_TOKEN:?}" "${VERCEL_PROJECT_ID:?}" "${TARGET:?}"
query="upsert=true"
[[ ${VERCEL_ORG_ID:-} == team_* ]] && query+="&teamId=$VERCEL_ORG_ID"
vars_json=${VARS_JSON:-}
[[ -z $vars_json || $vars_json == null ]] && vars_json='{}'

synced=0
for name in $(words "${NAMES:-}"); do
  is_valid_env_name "$name" || die "not a valid variable name: $name"
  [[ -v $name ]] || die "$name isn't a variable or secret in the GitHub Environment"
  type=sensitive
  if jq -e --arg k "$name" 'has($k)' <<<"$vars_json" >/dev/null; then type=plain; fi
  body=$(jq -n --arg k "$name" --arg v "${!name}" --arg t "$type" --arg target "$TARGET" \
    '{key: $k, value: $v, type: $t, target: [$target]}')
  status=$(curl --silent --show-error --output /tmp/vercel-env.json --write-out '%{http_code}' \
    --request POST "https://api.vercel.com/v10/projects/$VERCEL_PROJECT_ID/env?$query" \
    --header "Authorization: Bearer $VERCEL_TOKEN" --header 'Content-Type: application/json' \
    --data "$body")
  if [[ $status != 2* ]]; then
    die "Vercel rejected $name (HTTP $status): $(jq -r '.error.message // .' /tmp/vercel-env.json 2>/dev/null)"
  fi
  synced=$((synced + 1))
done
rm -f /tmp/vercel-env.json
log "synced $synced variables to Vercel ($TARGET)"
