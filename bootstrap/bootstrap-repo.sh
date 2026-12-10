#!/usr/bin/env bash
# Applies the standard repository setup that the reusable workflows assume. Safe to re-run:
# every step converges to the same state.
#
#   bootstrap/bootstrap-repo.sh OWNER/REPO [options]
#
# Options:
#   --app-id ID            automation GitHub App's ID (enables auto-merge and bot PRs)
#   --app-key-file PATH    the App's private key (.pem); stored as a secret, never printed
#   --required-check NAME  required status check (default "pipeline / ci / CI passed")
#   --pages                set GitHub Pages to deploy from GitHub Actions
#   --replace-rulesets     delete the repository's other branch and tag rulesets and the default
#                          branch's classic branch protection (older setups that require checks
#                          the pipeline no longer produces), after saving each as JSON in --backup-dir
#   --backup-dir DIR       where --replace-rulesets saves them (default ./ruleset-backups)
#   --dry-run              print what would change without changing anything
#
# What it does:
#   settings     squash merges only (PR title + body as the commit), delete merged branches
#   releases     immutable releases on
#   actions      Actions on; workflows' GITHUB_TOKEN read-only unless a workflow asks for more,
#                and unable to approve pull requests; first-time contributors' runs need approval
#   labels       no-auto-merge (keeps merge-when-green away from a pull request)
#   environments production and automation (default branch only). No preview environment: GitHub
#                creates it on a repository's first preview deploy, and setup.sh when it sets
#                preview values, so production-only repositories never have one
#   app          AUTOMATION_APP_ID variable; AUTOMATION_APP_PRIVATE_KEY in the automation
#                environment and in Dependabot's secrets (Dependabot-triggered runs only see those)
#   rulesets     main: CI must pass; main: review required (owner and the app exempt);
#                release tags can't be moved or deleted
#   security     Dependabot alerts and security updates; on public repositories also secret
#                scanning with push protection and CodeQL default setup
#
# bootstrap/setup.sh runs this for every repository (and does the rest: default branch,
# variables and secrets, the workflow files).
#
# Requires: gh (authenticated as the repository admin), jq.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo="" app_id="" app_key="" required_check="pipeline / ci / CI passed" pages=false dry=false
replace=false backup_dir=./ruleset-backups
while (($#)); do
  case $1 in
    --app-id) app_id=$2; shift 2 ;;
    --app-key-file) app_key=$2; shift 2 ;;
    --required-check) required_check=$2; shift 2 ;;
    --pages) pages=true; shift ;;
    --replace-rulesets) replace=true; shift ;;
    --backup-dir) backup_dir=$2; shift 2 ;;
    --dry-run) dry=true; shift ;;
    -h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) repo=$1; shift ;;
  esac
done
[[ $repo == */* ]] || { echo "usage: $0 OWNER/REPO [options] (see --help)" >&2; exit 2; }
[[ -z $app_key || -f $app_key ]] || { echo "key file not found: $app_key" >&2; exit 2; }

step() { printf '\n▸ %s\n' "$*"; }
run() { # run DESCRIPTION -- command...
  local what=$1; shift; [[ $1 == -- ]] && shift
  if $dry; then printf '  would: %s\n' "$what"; return 0; fi
  if "$@" >/dev/null; then printf '  done:  %s\n' "$what"; else printf '  FAILED: %s\n' "$what" >&2; return 1; fi
}
try() { run "$@" || printf '  (continuing; this setting may not be available for this repository or plan)\n'; }

visibility=$(gh api "repos/$repo" --jq .visibility)
default_branch=$(gh api "repos/$repo" --jq .default_branch)
echo "Bootstrapping $repo ($visibility, default branch $default_branch)"

step "Repository settings"
run "squash-only merges using the PR title and body, delete merged branches" -- \
  gh api --method PATCH "repos/$repo" \
    -F allow_squash_merge=true -F allow_merge_commit=false -F allow_rebase_merge=false \
    -f squash_merge_commit_title=PR_TITLE -f squash_merge_commit_message=PR_BODY \
    -F delete_branch_on_merge=true -F allow_update_branch=true -F allow_auto_merge=true
try "immutable releases" -- gh api --method PUT "repos/$repo/immutable-releases"

step "GitHub Actions"
run "Actions on, any action allowed (third-party ones are pinned by SHA)" -- \
  gh api --method PUT "repos/$repo/actions/permissions" -F enabled=true -f allowed_actions=all
# A read-only default token is right for workflows that declare their permissions (every
# template does). An older workflow without a `permissions:` block may rely on write access,
# so the default only changes once none is left.
undeclared=()
while IFS= read -r wf; do
  [[ -n $wf ]] || continue
  grep -qE '^permissions:' <<<"$(gh api "repos/$repo/contents/.github/workflows/$wf?ref=$default_branch" --jq .content | base64 -d)" ||
    undeclared+=("$wf")
done < <(gh api "repos/$repo/contents/.github/workflows?ref=$default_branch" \
  --jq '.[] | select(.type == "file" and (.name | test("\\.ya?ml$"))) | .name' 2>/dev/null || true)
if ((${#undeclared[@]})); then
  echo "  note: GITHUB_TOKEN default left as is: ${undeclared[*]} declare no permissions and may need write access"
  try "workflows can't approve pull requests" -- \
    gh api --method PUT "repos/$repo/actions/permissions/workflow" -F can_approve_pull_request_reviews=false \
      -f default_workflow_permissions="$(gh api "repos/$repo/actions/permissions/workflow" --jq .default_workflow_permissions)"
else
  try "workflows' GITHUB_TOKEN read-only by default and can't approve pull requests" -- \
    gh api --method PUT "repos/$repo/actions/permissions/workflow" -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false
fi
if [[ $visibility == public ]]; then
  try "first-time contributors' workflow runs wait for approval" -- \
    gh api --method PUT "repos/$repo/actions/permissions/fork-pr-contributor-approval" -f approval_policy=first_time_contributors
fi

step "Labels"
run "no-auto-merge (keeps merge-when-green away from a pull request)" -- \
  gh label create no-auto-merge --repo "$repo" --force --color D93F0B \
    --description "Merge when green won't merge this pull request"

step "Environments"
env_main_only() { # env_main_only NAME
  gh api --method PUT "repos/$repo/environments/$1" --input - <<<'{"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}' &&
    { grep -qx "$default_branch" <<<"$(gh api "repos/$repo/environments/$1/deployment-branch-policies" --jq '.branch_policies[].name')" ||
      gh api --method POST "repos/$repo/environments/$1/deployment-branch-policies" -f name="$default_branch" -f type=branch; }
}
run "production ($default_branch only)" -- env_main_only production
run "automation ($default_branch only)" -- env_main_only automation

if [[ -n $app_id ]]; then
  step "Automation app"
  run "variable AUTOMATION_APP_ID" -- gh variable set AUTOMATION_APP_ID --repo "$repo" --body "$app_id"
  if [[ -n $app_key ]]; then
    run "secret AUTOMATION_APP_PRIVATE_KEY (automation environment)" -- \
      gh secret set AUTOMATION_APP_PRIVATE_KEY --repo "$repo" --env automation <"$app_key"
    run "secret AUTOMATION_APP_PRIVATE_KEY (Dependabot)" -- \
      gh secret set AUTOMATION_APP_PRIVATE_KEY --repo "$repo" --app dependabot <"$app_key"
  else
    echo "  (no --app-key-file: leaving the private key secrets as they are)"
  fi
fi

step "Rulesets"
apply_ruleset() { # apply_ruleset FILE
  local body name id
  body=$(jq --arg check "$required_check" --arg app "${app_id:-0}" '
    (.. | strings) |= sub("__REQUIRED_CHECK__"; $check)
    | .bypass_actors |= map(if .actor_id == "__APP_ID__" then .actor_id = ($app | tonumber) else . end)
    | .bypass_actors |= map(select(.actor_id != 0))' "$1")
  name=$(jq -r .name <<<"$body")
  id=$(gh api "repos/$repo/rulesets" --jq ".[] | select(.name == \"$name\") | .id" | head -n1)
  if [[ -n $id ]]; then
    gh api --method PUT "repos/$repo/rulesets/$id" --input - <<<"$body"
  else
    gh api --method POST "repos/$repo/rulesets" --input - <<<"$body"
  fi
}
run "main: CI must pass (\"$required_check\")" -- apply_ruleset "$here/rulesets/main-checks.json"
if [[ -z $app_id ]]; then
  echo "  note: without --app-id only you (admin bypass) can merge without a review"
fi
run "main: review required (owner and automation app exempt)" -- apply_ruleset "$here/rulesets/main-review.json"
run "release tags can't be moved or deleted" -- apply_ruleset "$here/rulesets/version-tags.json"

ours=$(jq -rs 'map(.name) | join("\n")' "$here"/rulesets/*.json)
while IFS=$'\t' read -r id name; do
  [[ -n $id ]] || continue
  grep -qxF -- "$name" <<<"$ours" && continue
  if ! $replace; then
    echo "  note: another ruleset, \"$name\", also applies; --replace-rulesets removes it"
    continue
  fi
  backup() {
    mkdir -p "$backup_dir/${repo//\//_}" &&
      gh api "repos/$repo/rulesets/$1" >"$backup_dir/${repo//\//_}/$(tr -c 'A-Za-z0-9._-' '_' <<<"$2").json" &&
      gh api --method DELETE "repos/$repo/rulesets/$1"
  }
  run "remove older ruleset \"$name\" (saved in $backup_dir)" -- backup "$id" "$name"
done < <(gh api "repos/$repo/rulesets" --jq '.[] | select(.source_type == "Repository" and (.target == "branch" or .target == "tag")) | [.id, .name] | @tsv')

# Classic branch protection on top of the rulesets usually requires checks that no longer run.
if gh api "repos/$repo/branches/$default_branch/protection" >/dev/null 2>&1; then
  if $replace; then
    unprotect() {
      mkdir -p "$backup_dir/${repo//\//_}" &&
        gh api "repos/$repo/branches/$default_branch/protection" >"$backup_dir/${repo//\//_}/classic-branch-protection-$default_branch.json" &&
        gh api --method DELETE "repos/$repo/branches/$default_branch/protection"
    }
    run "remove $default_branch's classic branch protection (saved in $backup_dir; the rulesets replace it)" -- unprotect
  else
    echo "  note: $default_branch also has classic branch protection; --replace-rulesets removes it"
  fi
fi

step "Security"
try "Dependabot alerts" -- gh api --method PUT "repos/$repo/vulnerability-alerts"
try "Dependabot security updates" -- gh api --method PUT "repos/$repo/automated-security-fixes"
if [[ $visibility == public ]]; then
  try "secret scanning with push protection" -- gh api --method PATCH "repos/$repo" --input - <<<'{"security_and_analysis":{"secret_scanning":{"status":"enabled"},"secret_scanning_push_protection":{"status":"enabled"}}}'
  try "CodeQL default setup" -- gh api --method PATCH "repos/$repo/code-scanning/default-setup" -f state=configured -f query_suite=default
else
  echo "  (private repository: secret scanning and CodeQL need a paid plan; CI's gitleaks and OSV-Scanner checks cover the basics)"
fi

if $pages; then
  step "GitHub Pages"
  if gh api "repos/$repo/pages" >/dev/null 2>&1; then
    try "Pages source: GitHub Actions" -- gh api --method PUT "repos/$repo/pages" -f build_type=workflow
  else
    try "Pages source: GitHub Actions" -- gh api --method POST "repos/$repo/pages" -f build_type=workflow
  fi
fi

if ! gh api "repos/$repo/contents/.github/workflows/pipeline.yml?ref=$default_branch" >/dev/null 2>&1; then
  cat <<EOF

Next steps for $repo (bootstrap/setup.sh does these too):
  1. Copy templates/pipeline.yml to .github/workflows/pipeline.yml (set its "with:"), plus
     templates/merge-when-green.yml and templates/dependabot.yml.
  2. Put deploy settings on the environments (variables) and secrets (see docs/onboarding.md).
EOF
fi
