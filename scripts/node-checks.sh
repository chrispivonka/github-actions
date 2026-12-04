#!/usr/bin/env bash
# Runs the package.json scripts named in CHECKS, in order, skipping any the project
# doesn't define. Keeps going after a failure so one run reports every problem.
#
# Environment:
#   CHECKS  space-separated script names, e.g. "format:check lint typecheck test build"
#   RUN     the package manager's run command from setup-project, e.g. "npm run"
# Working directory: the project.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

[[ -n ${RUN:-} ]] || die "RUN is empty (setup-project didn't detect a Node project?)"
failed=() ran=0
for script in $(words "${CHECKS:-}"); do
  if ! jq -e --arg s "$script" '.scripts[$s] // empty' package.json >/dev/null; then
    log "skip: no \"$script\" script"
    continue
  fi
  ran=$((ran + 1))
  group "$RUN $script"
  # shellcheck disable=SC2086  # RUN is a command plus subcommand
  if $RUN "$script"; then endgroup; else endgroup; error "\"$script\" failed"; failed+=("$script"); fi
done

if ((ran == 0)); then warn "None of these scripts exist in package.json: ${CHECKS:-}"; fi
if ((${#failed[@]})); then die "Failed: ${failed[*]}"; fi
