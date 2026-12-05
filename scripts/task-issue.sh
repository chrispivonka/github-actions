#!/usr/bin/env bash
# Keeps one issue per scheduled task in sync with the task's health: opens (or comments
# on) it when the task fails, and closes it when the task succeeds again. Failures of
# unattended jobs otherwise go unnoticed.
#
# Environment: GH_TOKEN, REPO, WORKFLOW (name), RESULT (success|failure), RUN_URL
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

: "${REPO:?}" "${WORKFLOW:?}" "${RESULT:?}" "${RUN_URL:?}"
title="Scheduled task failing: $WORKFLOW"
open=$(gh issue list --repo "$REPO" --state open --search "\"$title\" in:title" --json number,title \
  --jq "[.[] | select(.title == \"$title\")][0].number // empty")

if [[ $RESULT == success ]]; then
  if [[ -n $open ]]; then
    gh issue close "$open" --repo "$REPO" --comment "Recovered: $RUN_URL" >/dev/null
    notice "Closed #$open; the task is passing again."
  fi
  exit 0
fi

if [[ -n $open ]]; then
  gh issue comment "$open" --repo "$REPO" --body "Failed again: $RUN_URL" >/dev/null
  notice "Commented on #$open."
else
  url=$(gh issue create --repo "$REPO" --title "$title" \
    --body "The **$WORKFLOW** workflow failed: $RUN_URL

This issue closes itself the next time the task succeeds.")
  notice "Opened $url"
fi
