#!/usr/bin/env bash
# Makes a GitHub Environment's configuration available to later steps (build, deploy,
# migrations) as ordinary environment variables:
#   - every configuration variable (repo + environment level) is exported;
#   - only the secrets named in SECRET_NAMES are exported, and they stay masked;
#   - OPTIONAL_SECRET_NAMES are exported the same way when they exist (no error if not).
#
# Environment:
#   VARS_JSON     ${{ toJSON(vars) }}
#   SECRETS_JSON  ${{ toJSON(secrets) }}
#   SECRET_NAMES           space/newline/comma-separated secret names to export
#   OPTIONAL_SECRET_NAMES  names to export only if such a secret exists
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

vars_json=${VARS_JSON:-}
[[ -z $vars_json || $vars_json == null ]] && vars_json='{}'
secrets_json=${SECRETS_JSON:-}
[[ -z $secrets_json || $secrets_json == null ]] && secrets_json='{}'

count=0
while IFS= read -r name; do
  [[ -n $name ]] || continue
  is_valid_env_name "$name" || { warn "skipping variable with unusable name: $name"; continue; }
  case $name in
    PATH | HOME | SHELL | GITHUB_* | RUNNER_* | ACTIONS_* | CI) warn "skipping reserved name: $name"; continue ;;
  esac
  set_env "$name" "$(jq -r --arg k "$name" '.[$k]' <<<"$vars_json")"
  count=$((count + 1))
done < <(jq -r 'keys[]' <<<"$vars_json")
log "exported $count configuration variables"

export_secret() {
  local name=$1 value line
  value=$(jq -r --arg k "$name" '.[$k]' <<<"$secrets_json")
  # Mask every line so multi-line secrets (keys, certificates) never print.
  while IFS= read -r line; do
    if [[ -n $line ]]; then printf '::add-mask::%s\n' "$line"; fi
  done <<<"$value"
  set_env "$name" "$value"
}
has_secret() { jq -e --arg k "$1" 'has($k)' <<<"$secrets_json" >/dev/null; }

missing=()
for name in $(words "${SECRET_NAMES:-}"); do
  is_valid_env_name "$name" || die "not a valid secret name: $name"
  if has_secret "$name"; then export_secret "$name"; else missing+=("$name"); fi
done
for name in $(words "${OPTIONAL_SECRET_NAMES:-}"); do
  if is_valid_env_name "$name" && has_secret "$name"; then export_secret "$name"; fi
done
if ((${#missing[@]})); then
  die "Secrets not found (add them to the environment or repository): ${missing[*]}"
fi
