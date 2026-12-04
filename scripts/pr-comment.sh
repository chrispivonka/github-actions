#!/usr/bin/env bash
# Creates or updates one comment per (pull request, MARKER), so repeated pushes edit the
# same comment instead of stacking new ones.
#
# Environment: GH_TOKEN, REPO (owner/name), PR (number), MARKER (unique id), BODY (markdown)
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

: "${REPO:?}" "${PR:?}" "${MARKER:?}" "${BODY:?}"
tag="<!-- gha-toolkit:$MARKER -->"
text=$(printf '%s\n%s\n' "$tag" "$BODY")

existing=$(gh api --paginate "repos/$REPO/issues/$PR/comments" \
  --jq ".[] | select(.user.type == \"Bot\" and (.body | startswith(\"$tag\"))) | .id" | head -n1)

if [[ -n $existing ]]; then
  gh api --method PATCH "repos/$REPO/issues/comments/$existing" -f body="$text" >/dev/null
  log "updated comment $existing"
else
  gh api --method POST "repos/$REPO/issues/$PR/comments" -f body="$text" >/dev/null
  log "created comment"
fi
