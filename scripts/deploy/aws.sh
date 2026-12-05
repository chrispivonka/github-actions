# shellcheck shell=bash
# Helpers shared by the AWS targets. Source after ../lib.sh.

# default_stack_name — <repository>-<environment>, with -<name> after the repository unless
# the deployment is the unnamed one at the repository root.
default_stack_name() {
  local name=${GITHUB_REPOSITORY#*/}
  if [[ $(opt name) != "$(opt target)" || $(opt path) != . ]]; then name+="-$(opt name)"; fi
  tr -c 'A-Za-z0-9-\n' '-' <<<"$name-${ENVIRONMENT:?}"
}

# parameter_overrides OPTION — fills the array `overrides` from a newline-separated Key=Value
# option, expanding ${VAR} from the environment's variables and exported secrets.
parameter_overrides() {
  overrides=()
  local line
  while IFS= read -r line; do
    if [[ -n ${line// /} ]]; then overrides+=("$(envsubst <<<"$line")"); fi
  done <<<"$(opt "$1")"
}

# stack_outputs STACK — the stack's outputs as one JSON object.
stack_outputs() {
  aws cloudformation describe-stacks --stack-name "$1" --query 'Stacks[0].Outputs' --output json |
    jq -c 'map({(.OutputKey): .OutputValue}) | add // {}'
}

# shellcheck disable=SC2034  # used by the scripts that source this file
stack_tags=(--tags "github-repository=${GITHUB_REPOSITORY:-}" "environment=${ENVIRONMENT:-}")
