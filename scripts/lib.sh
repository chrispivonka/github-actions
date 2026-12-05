# shellcheck shell=bash
# Shared helpers for toolkit scripts. Source it; don't execute it.
#
# Every toolkit script runs inside a GitHub Actions job (or a local test harness that
# fakes the few environment variables used here), so output goes through the workflow
# command syntax: ::error::, ::warning::, ::notice::, ::group::.

set -euo pipefail

log()    { printf '%s\n' "$*" >&2; }
notice() { printf '::notice::%s\n' "$*"; }
warn()   { printf '::warning::%s\n' "$*"; }
error()  { printf '::error::%s\n' "$*"; }
die()    { error "$*"; exit 1; }
group()  { printf '::group::%s\n' "$*"; }
endgroup() { printf '::endgroup::\n'; }

# set_output NAME VALUE — writes a (possibly multi-line) step output.
set_output() {
  local name=$1 value=$2 out=${GITHUB_OUTPUT:-/dev/stdout} delim
  delim="EOF_$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  { printf '%s<<%s\n' "$name" "$delim"; printf '%s\n' "$value"; printf '%s\n' "$delim"; } >>"$out"
}

# set_env NAME VALUE — exports a (possibly multi-line) variable to later steps.
set_env() {
  local name=$1 value=$2 out=${GITHUB_ENV:-/dev/null} delim
  delim="EOF_$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  { printf '%s<<%s\n' "$name" "$delim"; printf '%s\n' "$value"; printf '%s\n' "$delim"; } >>"$out"
}

# summary MARKDOWN — appends to the job summary.
summary() { printf '%s\n' "$*" >>"${GITHUB_STEP_SUMMARY:-/dev/null}"; }

# words STRING — splits a space/newline/comma separated list into one item per line.
words() { tr ',\n\t' '   ' <<<"${1:-}" | xargs -n1 2>/dev/null || true; }

# is_valid_env_name NAME — true for names usable as environment variables.
is_valid_env_name() { [[ $1 =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; }

# opt NAME — an option of the deployment in $DEPLOYMENT (resolved by plan.sh), as a string.
opt() { jq -r --arg k "$1" 'if has($k) then .[$k] | tostring else "" end' <<<"${DEPLOYMENT:?}"; }

# expose_neon — exports a preview's Neon connection string (NEON_URL) under the deployment's
# neon-database-var name, for builds, migrations and deploy commands.
expose_neon() { if [[ -n ${NEON_URL:-} ]]; then export "$(opt neon-database-var)=$NEON_URL"; fi; }
