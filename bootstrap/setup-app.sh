#!/usr/bin/env bash
# Connects the automation GitHub App to every repository: checks the app, its permissions and
# which repositories its installation can reach, then runs bootstrap-repo.sh on each repository
# with the app, which sets AUTOMATION_APP_ID, stores the private key (in the `automation`
# environment and for Dependabot) and lets the app through the review rule. Safe to re-run.
#
#   bootstrap/setup-app.sh --app-id ID --app-key-file key.pem [options] [REPO ...]
#
# Options:
#   --owner NAME        account whose repositories to set up (default chrispivonka)
#   --include-forks     forks too (they're skipped by default; archived ones always are)
#   --dry-run           show what would change without changing anything
#   REPO ...            only these repositories (names or OWNER/NAME), instead of all of them
#
# The app needs repository permissions Contents: read & write and Pull requests: read & write
# (Workflows: read & write too if its pull requests may change workflow files), and must be
# installed on the account. Choosing "All repositories" for the installation means new
# repositories are covered without coming back here.
#
# Requires: gh (authenticated as the repositories' admin), jq, openssl, curl. The private key is only
# read from the file: it's never printed or passed on the command line.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
owner=chrispivonka app_id="" key="" forks=false dry=false repos=()
while (($#)); do
  case $1 in
    --app-id) app_id=$2; shift 2 ;;
    --app-key-file) key=$2; shift 2 ;;
    --owner) owner=$2; shift 2 ;;
    --include-forks) forks=true; shift ;;
    --dry-run) dry=true; shift ;;
    -h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) repos+=("${1#*/}"); shift ;;
  esac
done
[[ $app_id =~ ^[0-9]+$ ]] || { echo "--app-id must be the app's numeric ID (Settings → Developer settings → GitHub Apps → the app)" >&2; exit 2; }
[[ -f $key ]] || { echo "--app-key-file must be the app's private key (.pem)" >&2; exit 2; }
for tool in gh jq openssl curl; do command -v "$tool" >/dev/null || { echo "$tool is required" >&2; exit 2; }; done

# A short-lived JWT signed with the app's key: lets this script read the app's own settings.
b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
jwt() {
  local now header payload
  now=$(date +%s)
  header=$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)
  payload=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' $((now - 60)) $((now + 540)) "$app_id" | b64url)
  printf '%s.%s.%s' "$header" "$payload" "$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign "$key" | b64url)"
}
as_app() { # as_app [--method M] PATH
  local method=GET
  if [[ $1 == --method ]]; then method=$2; shift 2; fi
  curl -fsS -X "$method" -H "Authorization: Bearer $(jwt)" -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" "https://api.github.com$1"
}

app=$(as_app /app) || { echo "The key doesn't belong to app $app_id (or GitHub rejected it)." >&2; exit 1; }
echo "App: $(jq -r .name <<<"$app") ($(jq -r .slug <<<"$app"), id $app_id)"
problems=0
for perm in contents pull_requests; do
  level=$(jq -r --arg p "$perm" '.permissions[$p] // "none"' <<<"$app")
  if [[ $level != write ]]; then
    echo "  ✗ needs repository permission ${perm/_/ }: read & write (has: $level)"
    problems=$((problems + 1))
  fi
done
if [[ $(jq -r '.permissions.workflows // "none"' <<<"$app") != write ]]; then
  echo "  note: without Workflows: read & write its pull requests can't change workflow files"
fi

installation=$(as_app /app/installations | jq -c --arg o "$owner" '[.[] | select(.account.login == $o)] | first // empty')
if [[ -z $installation ]]; then
  echo "  ✗ not installed on $owner: https://github.com/apps/$(jq -r .slug <<<"$app")/installations/new"
  exit 1
fi
installation_id=$(jq -r .id <<<"$installation")
selection=$(jq -r .repository_selection <<<"$installation")
echo "Installation $installation_id on $owner: $selection repositories"

if ((${#repos[@]} == 0)); then
  filter='.[] | select(.isArchived | not)'
  $forks || filter+=' | select(.isFork | not)'
  mapfile -t repos < <(gh repo list "$owner" --limit 1000 --json name,isArchived,isFork --jq "$filter | .name" | sort)
fi
echo "Repositories: ${#repos[@]}"

# Which of them the installation can't reach yet (only matters for "selected" installations).
if [[ $selection != all ]]; then
  token=$(as_app --method POST "/app/installations/$installation_id/access_tokens" | jq -r .token)
  reachable=$(GH_TOKEN=$token gh api --paginate /installation/repositories --jq '.repositories[].name')
  missing=()
  for r in "${repos[@]}"; do grep -qxF -- "$r" <<<"$reachable" || missing+=("$r"); done
  if ((${#missing[@]})); then
    echo
    echo "The installation can't reach ${#missing[@]} of them: ${missing[*]}"
    echo "Add them (or switch to \"All repositories\") at:"
    echo "  https://github.com/settings/installations/$installation_id"
    problems=$((problems + 1))
  fi
fi

if ((problems)) && ! $dry; then
  echo
  echo "Fix the above first (or re-run with --dry-run to see the rest)."
  exit 1
fi

echo
failed=()
for r in "${repos[@]}"; do
  echo "──── $owner/$r"
  args=("$owner/$r" --app-id "$app_id" --app-key-file "$key")
  $dry && args+=(--dry-run)
  if ! "$here/bootstrap-repo.sh" "${args[@]}"; then failed+=("$r"); fi
done

echo
if ((${#failed[@]})); then
  echo "Done, except: ${failed[*]} (see their output above; re-running is safe)."
  exit 1
fi
echo "Done: the app can now merge eligible pull requests and open task pull requests in ${#repos[@]} repositories."
