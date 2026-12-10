#!/usr/bin/env bash
# Decides whether a pull request whose pipeline just went green may merge without a review,
# then (with MODE=merge) squash-merges exactly the commit that was tested.
#
# Eligible without review:
#   owner       opened by the repository owner, every commit authored by the owner, and the
#               run was started and re-run only by the owner;
#   dependabot  Dependabot updates of any size (CI is the gate: a failing check holds one);
#   automation  pull requests the automation app opened from an automation/* branch.
# Everything else waits for the owner's approval, as the branch rules require.
#
# Runs from a workflow_run event (the default-branch definition of the workflow), never
# checks out pull request code, and only reads the event payload and the GitHub API.
#
# Environment:
#   MODE             "check" (default) or "merge"
#   GH_TOKEN         check: a read token; merge: the app token
#   REPO             owner/name
#   ALLOW_DEPENDABOT "true" to merge Dependabot updates
#   SKIP_LABEL       label that opts a pull request out (default no-auto-merge)
#   APP_ID           check mode: the automation app's ID; without one nothing is merged
#   PR, SHA, TITLE   merge mode: values from check mode's outputs
#   RETRY_DELAY      merge mode: seconds between retries, times the attempt (default 5)
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

: "${REPO:?}" "${GH_TOKEN:?}"
mode=${MODE:-check}

if [[ $mode == merge ]]; then
  : "${PR:?}" "${SHA:?}" "${TITLE:?}"
  # Pull requests that go green together race: once one merges, GitHub can refuse the next.
  # "Base branch was modified" clears on a retry. Conflicts, or a newer head commit, aren't
  # failures: Dependabot rebases its own pull requests, and any push re-runs the pipeline and
  # brings the pull request back here.
  for attempt in 1 2 3; do
    if out=$(gh api --method PUT "repos/$REPO/pulls/$PR/merge" \
      -f merge_method=squash -f sha="$SHA" -f commit_title="$TITLE (#$PR)" -f commit_message="" \
      --jq '{merged, sha, message}' 2>&1); then
      printf '%s\n' "$out"
      notice "Merged #$PR at $SHA."
      exit 0
    fi
    case $out in
      *"Base branch was modified"*) if ((attempt < 3)); then sleep $((attempt * ${RETRY_DELAY:-5})); fi ;;
      *"merge conflicts"*) notice "Not merging #$PR: it conflicts with the base branch now. Dependabot rebases its own updates; rebase other pull requests."; exit 0 ;;
      *"Head branch was modified"*) notice "Not merging #$PR: it has a newer commit than the one tested, which runs the pipeline again."; exit 0 ;;
      *) break ;;
    esac
  done
  printf '%s\n' "$out" >&2
  die "Merging #$PR failed."
fi

event=${GITHUB_EVENT_PATH:?}
skip() { notice "Not auto-merging: $*"; set_output eligible false; exit 0; }

jqe() { jq -r "$1" "$event"; }
[[ $(jqe .workflow_run.event) == pull_request ]] || skip "run wasn't for a pull request"
[[ $(jqe .workflow_run.conclusion) == success ]] || skip "pipeline didn't succeed"
[[ $(jqe .workflow_run.head_repository.id) == "$(jqe .repository.id)" ]] || skip "pull request comes from a fork"

head_sha=$(jqe .workflow_run.head_sha)
owner_id=$(jqe .repository.owner.id)
default_branch=$(jqe .repository.default_branch)
actor_id=$(jqe .workflow_run.actor.id)
triggering_id=$(jqe '.workflow_run.triggering_actor.id // .workflow_run.actor.id')
[[ $head_sha =~ ^[0-9a-f]{40}$ ]] || skip "unexpected head sha"

pr_json=$(gh api "repos/$REPO/commits/$head_sha/pulls" --jq \
  "[.[] | select(.state == \"open\" and .head.sha == \"$head_sha\" and .base.ref == \"$default_branch\" and .head.repo.full_name == \"$REPO\")] | if length == 1 then .[0] else empty end")
[[ -n $pr_json ]] || skip "no single open pull request into $default_branch at $head_sha"

pr=$(jq -r .number <<<"$pr_json")
title=$(jq -r .title <<<"$pr_json")
author_id=$(jq -r .user.id <<<"$pr_json")
author_login=$(jq -r .user.login <<<"$pr_json")
author_type=$(jq -r .user.type <<<"$pr_json")
head_ref=$(jq -r .head.ref <<<"$pr_json")
[[ $(jq -r .draft <<<"$pr_json") == false ]] || skip "#$pr is a draft"
if jq -e --arg l "${SKIP_LABEL:-no-auto-merge}" '[.labels[].name] | index($l)' <<<"$pr_json" >/dev/null; then
  skip "#$pr has the ${SKIP_LABEL:-no-auto-merge} label"
fi

kind=""
if [[ $author_id == "$owner_id" ]]; then
  [[ $actor_id == "$owner_id" && $triggering_id == "$owner_id" ]] || skip "#$pr's run was started by someone other than the owner"
  others=$(gh api --paginate "repos/$REPO/pulls/$pr/commits" --jq ".[] | select((.author.id // 0) != $owner_id) | .sha[0:7]")
  [[ -z $others ]] || skip "#$pr contains commits not authored by the owner: $(xargs <<<"$others")"
  kind=owner
elif [[ $author_login == "dependabot[bot]" ]]; then
  [[ ${ALLOW_DEPENDABOT:-true} == true ]] || skip "Dependabot auto-merge is turned off"
  kind=dependabot
elif [[ $author_type == Bot && $head_ref == automation/* ]]; then
  kind=automation
else
  skip "#$pr is by $author_login; it needs the owner's approval"
fi

[[ -n ${APP_ID:-} ]] || skip "#$pr is eligible ($kind), but this repository has no automation app (AUTOMATION_APP_ID); merge it by hand"
notice "#$pr is eligible for auto-merge ($kind)."
set_output eligible true
set_output pr "$pr"
set_output sha "$head_sha"
set_output title "$title"
set_output kind "$kind"
