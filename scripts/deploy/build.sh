#!/usr/bin/env bash
# The build step every deployment shares: `build-command` if set, otherwise the package.json
# script named by `build` when the project defines it, otherwise nothing.
#
# Environment: DEPLOYMENT (resolved by plan.sh), RUN (setup-project's script runner, e.g. "pnpm run").
# Runs in the deployment's path.
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

expose_neon
command=$(opt build-command)
script=$(opt build)
if [[ -n $command ]]; then
  bash -euo pipefail -c "$command"
elif [[ -n $script && -f package.json ]] && jq -e --arg s "$script" '.scripts[$s]' package.json >/dev/null; then
  read -ra run <<<"${RUN:?setup-project found no package manager}"
  "${run[@]}" "$script"
else
  log "Nothing to build${script:+ (no \"$script\" script in package.json)}."
fi
