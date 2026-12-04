#!/usr/bin/env bash
# Turns a task's file changes into a pull request from the automation app, or updates the
# one already open for the same branch. The pipeline then runs on it like any other PR,
# and auto-merge.yml merges it once green.
#
# Environment:
#   GH_TOKEN   automation app token (contents + pull-requests write)
#   APP_SLUG   the app's slug (from actions/create-github-app-token)
#   REPO       owner/name
#   BASE       branch to target (the default branch)
#   BRANCH     head branch, e.g. automation/refresh-data
#   TITLE      Conventional Commit title for the PR and commit
#   BODY       PR description
#   PATCH      path to the binary patch produced by the task job
# Working directory: a fresh checkout of BASE.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

: "${GH_TOKEN:?}" "${APP_SLUG:?}" "${REPO:?}" "${BASE:?}" "${BRANCH:?}" "${TITLE:?}" "${PATCH:?}"
[[ $BRANCH == automation/* ]] || die "BRANCH must start with automation/ (auto-merge relies on it)"
[[ -s $PATCH ]] || { notice "No changes; nothing to propose."; exit 0; }

bot_id=$(gh api "users/${APP_SLUG}%5Bbot%5D" --jq .id)
git config user.name "${APP_SLUG}[bot]"
git config user.email "${bot_id}+${APP_SLUG}[bot]@users.noreply.github.com"
gh auth setup-git

git checkout -B "$BRANCH"
git apply --index --binary "$PATCH"
git commit --quiet -m "$TITLE"
git push --force --quiet origin "HEAD:refs/heads/$BRANCH"

existing=$(gh pr list --repo "$REPO" --head "$BRANCH" --state open --json number --jq '.[0].number // empty')
if [[ -n $existing ]]; then
  gh pr edit "$existing" --repo "$REPO" --title "$TITLE" --body "${BODY:-}" >/dev/null
  notice "Updated #$existing."
else
  url=$(gh pr create --repo "$REPO" --base "$BASE" --head "$BRANCH" --title "$TITLE" --body "${BODY:-}")
  notice "Opened $url"
fi
