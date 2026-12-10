#!/usr/bin/env bash
# Sets up every repository for the shared workflows, and keeps them that way. Run it after
# creating a repository (or any time): it checks each repository, shows what's missing and
# fixes it. Safe to re-run; it only changes what isn't set up yet.
#
#   bootstrap/setup.sh                    interactive (needs gum: brew install gum)
#   bootstrap/setup.sh --dry-run          show each repository's status and what would change
#   bootstrap/setup.sh --yes [REPO ...]   set up what's missing without asking
#
# For each repository:
#   branch     default branch `main` (switches to an existing `main`, or renames the default)
#   settings   squash merges, merged-branch clean-up, Actions permissions, the no-auto-merge
#              label, environments (production and automation, main only), security
#              features and GitHub Pages from Actions where it deploys there (bootstrap-repo.sh)
#   rules      main: CI must pass and review required (you and the app exempt); release tags
#              immutable; older rulesets and classic branch protection removed (saved first)
#   app        the automation app's ID and private key (auto-merge, task pull requests)
#   values     the variables and secrets its deployments need, worked out from its pipeline.yml,
#              taken from your values file or asked for (bootstrap/values.example)
#   workflows  a pull request adding pipeline.yml, merge-when-green.yml and dependabot.yml when
#              they're missing
#
# Options:
#   --owner NAME          account whose repositories to set up (default: you)
#   --app-id ID           the automation app's ID
#   --app-key-file PATH   the app's private key (.pem); read when needed, never copied or printed
#   --values-file PATH    variables and secrets to set (default ~/.config/github-actions-setup/values)
#   --include-forks       forks too (skipped by default; archived repositories always are)
#   --reapply             re-apply settings and values even where they look right (after rotating
#                         a token in the values file, or to undo manual changes)
#   --merge               with --yes: wait for new setup pull requests' checks, then merge them
#   --yes                 don't ask: set up what's missing in every repository (or each REPO)
#   --dry-run             change nothing; print the status and the plan
#   REPO ...              only these repositories
#
# --owner, --app-id, --app-key-file and --values-file are remembered in
# ~/.config/github-actions-setup/config for the next run. Logs go to
# ~/.local/state/github-actions-setup/.
#
# Requires: gh (signed in as the repositories' admin, with the `workflow` scope), jq, yq,
# openssl, curl; gum for the interactive mode.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/.." && pwd)
config_dir=${XDG_CONFIG_HOME:-$HOME/.config}/github-actions-setup
config_file=$config_dir/config
state_dir=${XDG_STATE_HOME:-$HOME/.local/state}/github-actions-setup
setup_branch=ci/shared-pipeline
setup_title="ci: set up the shared pipeline"

# ---------------------------------------------------------------------------------------------
# Pure functions (tested in scripts/tests/run.sh, which sources this file with SETUP_LIB=1)
# ---------------------------------------------------------------------------------------------

# The variables and secrets a repository's deployments need, from plan.sh's output
# ({"preview": [...], "production": [...]}): [{name, kind, env, required, for}].
# Variables can also be stored as secrets (export-env.sh exposes both by name).
needs_filter='
  def needs_of($env):
    .[] as $d
    | ( if $d.aws then {name: $d["aws-role"], kind: "var", required: true},
                       {name: "AWS_REGION", kind: "var", required: false} else empty end ),
      ( if $d.target == "cloudflare-workers" then {name: "CLOUDFLARE_ACCOUNT_ID", kind: "var", required: true} else empty end ),
      ( if $d.target == "vercel" then {name: "VERCEL_ORG_ID", kind: "var", required: true},
          (if ($d["project-id"] // "") == "" then {name: "VERCEL_PROJECT_ID", kind: "var", required: true} else empty end)
        else empty end ),
      ( if $d.target == "aws-s3-site" and ($d["stack-template"] // "") == "" then
          (if ($d.bucket // "") == "" then {name: "S3_BUCKET", kind: "var", required: true} else empty end),
          (if ($d["distribution-id"] // "") == "" then {name: "CLOUDFRONT_DISTRIBUTION_ID", kind: "var", required: true} else empty end)
        else empty end ),
      ( if $d.neon then {name: "NEON_PROJECT_ID", kind: "var", required: true},
                        {name: "NEON_API_KEY", kind: "secret", required: true} else empty end ),
      ( ($d.secrets // "") | split(" ")[] | select(. != "") | {name: ., kind: "secret", required: true} ),
      ( ($d["optional-secrets"] // "") | split(" ")[] | select(. != "") | {name: ., kind: "secret", required: false} )
    | . + {env: $env, for: $d.name};
  [ (.preview // [] | needs_of("preview")), (.production // [] | needs_of("production")) ]
  | group_by([.env, .name])
  | map(.[0] + {
      kind: (if any(.[]; .kind == "secret") then "secret" else "var" end),
      required: any(.[]; .required),
      for: (map(.for) | unique | join(", "))
    })'

# parse_values FILE REPO: the values file's entries that apply to REPO, as a JSON array of
# {exact, env, kind, name, value, idx}. Sections: [pattern] or [pattern:environment], where
# pattern is a repository name or a glob (*, pivonka.*). Lines: `var NAME=value` or
# `secret NAME=value`; a value of @PATH reads that file. Fails on malformed lines.
parse_values() {
  local file=$1 repo=$2 line n=0 pattern="" env="" in_section=false exact kind name value
  local entries=()
  while IFS= read -r line || [[ -n $line ]]; do
    n=$((n + 1))
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    [[ -z $line || $line == \#* ]] && continue
    if [[ $line =~ ^\[([^]:]+)(:([A-Za-z0-9_.-]+))?\]$ ]]; then
      pattern=${BASH_REMATCH[1]} env=${BASH_REMATCH[3]} in_section=true
      continue
    fi
    if [[ ! $line =~ ^(var|secret)[[:space:]]+([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      echo "$file:$n: expected \`var NAME=value\`, \`secret NAME=value\` or a [section]" >&2
      return 1
    fi
    $in_section || { echo "$file:$n: put values under a [section] first ([*] for every repository)" >&2; return 1; }
    kind=${BASH_REMATCH[1]} name=${BASH_REMATCH[2]} value=${BASH_REMATCH[3]}
    # shellcheck disable=SC2053  # the section name is a glob on purpose
    [[ $repo == $pattern ]] || continue
    [[ $pattern == *[\*\?\[]* ]] && exact=false || exact=true
    if [[ $value == @* ]]; then
      value=${value#@}
      value=${value/#\~/$HOME}
      [[ -r $value ]] || { echo "$file:$n: can't read $value" >&2; return 1; }
      value=$(<"$value")
    fi
    [[ -n $value ]] || continue
    entries+=("$(jq -cn --argjson exact "$exact" --arg env "$env" --arg kind "$kind" --arg name "$name" \
      --arg value "$value" --argjson idx "$n" '{$exact, $env, $kind, $name, $value, $idx}')")
  done <"$file"
  printf '%s\n' "${entries[@]}" | jq -sc 'map(select(. != null))'
}

# The plan for one repository: jq over its status (see scan_one) with the values file's entries
# (without their values) as $vals and --reapply as $reapply.
plan_filter='
  def has_at($env; $name; $kind):
    (if $env == "" then .inventory.repo else (.inventory.env[$env] // {vars: [], secrets: []}) end) as $i
    | ($i.secrets | any(. == $name)) or ($kind == "var" and ($i.vars | any(. == $name)));
  def satisfied($need): has_at(""; $need.name; $need.kind) or has_at($need.env; $need.name; $need.kind);
  . as $s
  | [ $vals[] | . as $v
      | if .exact then {kind, name, env, idx, exact}
        else ([$s.needs[] | select(.name == $v.name)]) as $n
          | if ($n | length) == 0 then empty
            elif $v.env != "" then (if any($n[]; .env == $v.env) then {kind, name, env, idx, exact} else empty end)
            elif ($n | map(.env) | unique | length) > 1 then {kind, name, env: "", idx, exact}
            else {kind, name, env: $n[0].env, idx, exact} end
        end ]
  | group_by([.env, .name]) | map(sort_by([.exact, .idx]) | last)
  | map(. as $e | . + {there: (if $e.exact then ($s | has_at($e.env; $e.name; $e.kind))
                              else all($s.needs[] | select(.name == $e.name); . as $n | $s | satisfied($n)) end)})
  | (map(select($reapply or (.there | not)) | del(.there))) as $set
  | [ $s.needs[] | select(.required) | . as $n | select(($s | satisfied($n)) | not)
      | select(any($set[]; .name == $n.name and (.env == "" or .env == $n.env)) | not) ]
  # Missing in both environments: one repository-level value covers them.
  | (group_by(.name) | map(if length > 1
        then .[0] + {env: "", kind: (if any(.[]; .kind == "secret") then "secret" else "var" end),
                     for: (map(.for) | unique | join(", "))}
        else .[0] end)) as $missing
  | ($s.default_branch != "main") as $branch
  | ($branch and $s.has_main and ($s.default_ahead // 0) > 0) as $branch_blocked
  | ( ($s.settings_ok | not) or ($s.envs_missing | length) > 0 or ($s.label_ok | not)
      or ($s.rulesets_missing | length) > 0 or ($s.other_rulesets | length) > 0 or $s.classic_protection
      or ($s.app.configured and ($s.app.var_ok and $s.app.env_secret_ok and $s.app.dependabot_secret_ok | not))
      or ($s.pages.wanted and ($s.pages.ok | not)) or $reapply ) as $settings
  | ( ($s.empty | not) and $s.workflows.open_pr == null and ($branch_blocked | not)
      and (($s.workflows.pipeline and $s.workflows.merge_when_green and $s.workflows.dependabot) | not) ) as $workflows
  | (if $ARGS.named | has("can_add_workflows") then $ARGS.named.can_add_workflows else true end) as $can_add_workflows
  | {
      name: $s.name,
      tasks: ([ (if $branch and ($branch_blocked | not) and ($s.empty | not) then "branch" else empty end),
                (if $settings then "settings" else empty end),
                (if ($set | length) > 0 or ($missing | length) > 0 then "values" else empty end),
                (if $workflows and $can_add_workflows then "workflows" else empty end) ]),
      branch: (if $branch then (if $s.has_main then "switch" else "rename" end) else null end),
      settings_why: [
        (if $s.settings_ok | not then "merge settings" else empty end),
        (if ($s.envs_missing | length) > 0 then "environments \($s.envs_missing | join(", "))" else empty end),
        (if $s.label_ok | not then "no-auto-merge label" else empty end),
        (if ($s.rulesets_missing | length) > 0 then "rulesets" else empty end),
        (if ($s.other_rulesets | length) > 0 or $s.classic_protection then "older rules" else empty end),
        (if $s.app.configured and ($s.app.var_ok and $s.app.env_secret_ok and $s.app.dependabot_secret_ok | not) then "app ID and key" else empty end),
        (if $s.pages.wanted and ($s.pages.ok | not) then "Pages source" else empty end),
        (if $reapply then "re-applying" else empty end)
      ],
      replace: ((($s.other_rulesets | length) > 0) or $s.classic_protection),
      pages: ($s.pages.wanted and ($s.pages.ok | not)),
      set: $set,
      missing: $missing,
      optional_missing: [ $s.needs[] | select(.required | not) | . as $n | select(($s | satisfied($n)) | not)
                          | select(any($set[]; .name == $n.name) | not) ],
      notes: ([
        (if $branch_blocked then "default branch \($s.default_branch) has \($s.default_ahead) commit(s) that main doesn'\''t; merge them into main, then re-run" else empty end),
        (if $s.empty then "empty repository: push a first commit, then re-run" else empty end),
        (if $s.deploy_error != "" then "pipeline.yml'\''s deploy input doesn'\''t resolve: \($s.deploy_error)" else empty end),
        (if $s.workflows.open_pr != null then "setup pull request waiting to be merged: \($s.workflows.open_pr)" else empty end),
        (if $workflows and ($can_add_workflows | not) then "workflow files missing: adding them needs gh'\''s workflow scope (gh auth refresh -s workflow), then re-run" else empty end),
        (if ($s.other_rulesets | length) > 0 then "older rulesets to replace: \($s.other_rulesets | join(", "))" else empty end),
        (if $s.classic_protection then "classic branch protection on \($s.default_branch) to replace" else empty end)
      ])
    }'

# ci_pipeline_yml TEMPLATE: templates/pipeline.yml for a repository that doesn't deploy yet
# (CI and releases), with a pointer to the template's examples instead of its `with:` block.
ci_pipeline_yml() {
  awk '
    /^    # Delete `with:` entirely/ {
      print "    # CI and releases only. To deploy, or for CI extras, add a `with:` block here: every"
      print "    # target with an example is in templates/pipeline.yml of chrispivonka/github-actions."
      exit
    }
    { print }' "$1"
}

# dependabot_yml: .github/dependabot.yml for the files listed on stdin (repository-relative
# paths), following templates/dependabot.yml: runtime updates are fix(deps) (they release),
# dev-only and CI ones chore/ci (they don't); every update merges itself once green.
dependabot_yml() {
  local -A dirs=() bun=()
  local path dir base eco d rest
  while IFS= read -r path; do
    [[ $path == */node_modules/* || $path == node_modules/* || $path == */vendor/* || $path == vendor/* ||
      $path == .devcontainer/* || $path == */.devcontainer/* ]] && continue
    dir=/${path%/*}; [[ $path == */* ]] || dir=/
    base=${path##*/}
    case $base in
      package.json) eco=npm ;;
      bun.lock | bun.lockb) bun[$dir]=1; continue ;;
      uv.lock) eco=uv ;;
      requirements*.txt | pyproject.toml | Pipfile) eco=pip ;;
      go.mod) eco=gomod ;;
      Dockerfile | Dockerfile.* | *.Dockerfile) eco=docker ;;
      compose.yml | compose.yaml | docker-compose.yml | docker-compose.yaml) eco=docker-compose ;;
      Gemfile) eco=bundler ;;
      Cargo.toml) eco=cargo ;;
      *.tf) eco=terraform ;;
      composer.json) eco=composer ;;
      *) continue ;;
    esac
    dirs[$eco]+="$dir"$'\n'
  done
  # Dependabot's npm ecosystem refuses a directory that Bun manages (bun.lock); bun covers it.
  if [[ -n ${dirs[npm]:-} ]] && ((${#bun[@]})); then
    rest=""
    while IFS= read -r d; do
      [[ -n $d ]] || continue
      if [[ -n ${bun[$d]:-} ]]; then dirs[bun]+="$d"$'\n'; else rest+="$d"$'\n'; fi
    done <<<"${dirs[npm]}"
    if [[ -n $rest ]]; then dirs[npm]=$rest; else unset 'dirs[npm]'; fi
  fi
  # uv manages a directory's pyproject.toml; pip covers the rest.
  if [[ -n ${dirs[uv]:-} && -n ${dirs[pip]:-} ]]; then
    dirs[pip]=$(grep -vxF -f <(printf '%s' "${dirs[uv]}") <<<"${dirs[pip]}" || true)
    if [[ -n ${dirs[pip]//[[:space:]]/} ]]; then dirs[pip]+=$'\n'; else unset 'dirs[pip]'; fi
  fi
  cat <<'EOF'
# Weekly dependency updates. Runtime updates are `fix(deps)`, so merging one releases (and
# deploys) a patch; dev-only and CI updates are `chore`/`ci`, so they don't. Every update,
# major ones too, merges itself once green (merge-when-green.yml); a failing check holds it.
version: 2
updates:
EOF
  for eco in npm bun bundler pip composer uv gomod cargo docker docker-compose terraform; do
    [[ -n ${dirs[$eco]:-} ]] || continue
    mapfile -t list < <(printf '%s' "${dirs[$eco]}" | sed '/^$/d' | sort -u)
    printf '  - package-ecosystem: %s\n' "$eco"
    if ((${#list[@]} == 1)); then
      printf '    directory: %s\n' "${list[0]}"
    else
      printf '    directories:\n'
      printf '      - %s\n' "${list[@]}"
    fi
    printf '    schedule:\n      interval: weekly\n    cooldown:\n      default-days: 7\n    groups:\n'
    case $eco in
      npm | bun | bundler | pip | composer)
        printf '      dependencies:\n        dependency-type: production\n        update-types: [minor, patch]\n'
        printf '      dev-dependencies:\n        dependency-type: development\n        update-types: [minor, patch]\n'
        printf '    commit-message:\n      prefix: fix\n      prefix-development: chore\n      include: scope\n\n' ;;
      *)
        printf '      dependencies:\n        update-types: [minor, patch]\n'
        printf '    commit-message:\n      prefix: fix\n      include: scope\n\n' ;;
    esac
  done
  cat <<'EOF'
  - package-ecosystem: github-actions
    directory: /
    schedule:
      interval: weekly
    cooldown:
      default-days: 7
    groups:
      actions:
        patterns: ["*"]
    commit-message:
      prefix: ci
      include: scope
EOF
}

[[ ${SETUP_LIB:-} == 1 ]] && return 0

# ---------------------------------------------------------------------------------------------
# Options and configuration
# ---------------------------------------------------------------------------------------------

owner="" app_id="" app_key="" values_file="" forks=false reapply=false merge=false yes=false dry=false
repos=() flags_given=false
while (($#)); do
  case $1 in
    --owner) owner=$2; flags_given=true; shift 2 ;;
    --app-id) app_id=$2; flags_given=true; shift 2 ;;
    --app-key-file) app_key=$2; flags_given=true; shift 2 ;;
    --values-file) values_file=$2; flags_given=true; shift 2 ;;
    --include-forks) forks=true; shift ;;
    --reapply) reapply=true; shift ;;
    --merge) merge=true; shift ;;
    --yes | -y) yes=true; shift ;;
    --dry-run) dry=true; shift ;;
    -h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unknown option $1 (see --help)" >&2; exit 2 ;;
    *) repos+=("${1#*/}"); shift ;;
  esac
done

expand() { printf '%s' "${1/#\~/$HOME}"; }

load_config() {
  [[ -f $config_file ]] || return 0
  local k v
  while IFS='=' read -r k v; do
    case $k in
      owner) [[ -n $owner ]] || owner=$v ;;
      app_id) [[ -n $app_id ]] || app_id=$v ;;
      app_key_file) [[ -n $app_key ]] || app_key=$v ;;
      values_file) [[ -n $values_file ]] || values_file=$v ;;
    esac
  done <"$config_file"
}
save_config() {
  mkdir -p "$config_dir"
  (umask 077 && printf 'owner=%s\napp_id=%s\napp_key_file=%s\nvalues_file=%s\n' \
    "$owner" "$app_id" "$app_key" "$values_file" >"$config_file")
}

# Interactive when there's a terminal, gum, and no --yes/--dry-run.
tui=false
if ! $yes && ! $dry && [[ -t 0 && -t 1 ]]; then
  if command -v gum >/dev/null; then
    tui=true
  else
    echo "The interactive mode needs gum (brew install gum). Without it: --dry-run to see the plan, --yes to apply it." >&2
    exit 2
  fi
fi

if [[ -t 1 ]]; then
  green=$'\e[32m' red=$'\e[31m' yellow=$'\e[33m' dim=$'\e[2m' bold=$'\e[1m' reset=$'\e[0m'
else
  green="" red="" yellow="" dim="" bold="" reset=""
fi
say() { printf '%s\n' "$*"; }
warn() { printf '%s%s%s\n' "$yellow" "$*" "$reset" >&2; }
die() { printf '%s%s%s\n' "$red" "$*" "$reset" >&2; exit 1; }
heading() {
  if $tui; then gum style --bold --foreground 212 --margin "1 0 0 0" "$*"; else printf '\n%s%s%s\n' "$bold" "$*" "$reset"; fi
}
confirm() { # confirm QUESTION: yes under --yes, asks in the TUI
  if $tui; then gum confirm "$1"; else $yes; fi
}

work=$(mktemp -d)
chmod 700 "$work"
cleanup() {
  local pids
  pids=$(jobs -pr)
  # shellcheck disable=SC2086  # one PID per word
  [[ -z $pids ]] || kill $pids 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$work"/{nodes,status,values,plan,prompted}
log_dir=$state_dir/$(date +%Y%m%d-%H%M%S)

# spin TITLE LOGFILE -- command...: runs it with its output in LOGFILE, a spinner in the TUI.
spin() {
  local title=$1 log=$2 pid; shift 2; [[ $1 == -- ]] && shift
  if $tui; then
    "$@" >"$log" 2>&1 &
    pid=$!
    gum spin --title "$title" -- bash -c "while kill -0 $pid 2>/dev/null; do sleep 0.2; done" || true
    wait "$pid"
  else
    "$@" >"$log" 2>&1
  fi
}

# ---------------------------------------------------------------------------------------------
# Checks: tools, GitHub sign-in, the app
# ---------------------------------------------------------------------------------------------

preflight() {
  local tool scopes
  for tool in gh jq yq openssl curl; do
    command -v "$tool" >/dev/null || die "$tool is required (brew install $tool)"
  done
  gh auth status >/dev/null 2>&1 || die "gh isn't signed in: run gh auth login"
  scopes=$(grep -m1 'Token scopes' <<<"$(gh auth status 2>&1)" || true)
  if [[ -n $scopes && $scopes != *workflow* ]]; then
    workflow_scope=false
    warn "gh's token lacks the workflow scope, which adding workflow files needs: gh auth refresh -s workflow"
  fi
  [[ -n $owner ]] || owner=$(gh api user --jq .login)
  toolkit=$(git -C "$root" remote get-url origin 2>/dev/null | sed -E 's#^(git@github\.com:|https://github\.com/)##; s#\.git$##' || true)
  [[ $toolkit == */* ]] || toolkit=$owner/github-actions
}

# A short-lived JWT signed with the app's key, to read the app's own settings.
b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
jwt() {
  local now header payload
  now=$(date +%s)
  header=$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)
  payload=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' $((now - 60)) $((now + 540)) "$app_id" | b64url)
  printf '%s.%s.%s' "$header" "$payload" "$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign "$(expand "$app_key")" | b64url)"
}
as_app() { # as_app [--method M] PATH
  local method=GET
  if [[ $1 == --method ]]; then method=$2; shift 2; fi
  curl -fsS -X "$method" -H "Authorization: Bearer $(jwt)" -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" "https://api.github.com$1"
}

app_ok=false app_installation="" workflow_scope=true
warn_app_reach() { # after a scan: repositories a "selected repositories" installation leaves out
  [[ -f $work/app-repos ]] || return 0
  local missing
  missing=$(printf '%s\n' "${selected[@]}" | grep -vxF -f "$work/app-repos" || true)
  [[ -z $missing ]] || warn "The app can't reach: $(paste -sd, - <<<"$missing" | sed 's/,/, /g'). Add them (or choose \"All repositories\") at https://github.com/settings/installations/$app_installation"
}
check_app() {
  app_ok=false
  if [[ -z $app_id ]]; then
    say "${dim}No automation app configured: repositories get everything except auto-merge and task pull requests.${reset}"
    return 0
  fi
  [[ $app_id =~ ^[0-9]+$ ]] || die "The app ID must be numeric (Settings → Developer settings → GitHub Apps → the app)."
  [[ -r $(expand "$app_key") ]] || die "Can't read the app's private key at $app_key."
  local app level perm installation selection token problems=0
  app=$(as_app /app) || die "GitHub rejected the key for app $app_id (wrong key, or the key was revoked)."
  say "App: $(jq -r .name <<<"$app") (id $app_id)"
  for perm in contents pull_requests; do
    level=$(jq -r --arg p "$perm" '.permissions[$p] // "none"' <<<"$app")
    if [[ $level != write ]]; then
      warn "  the app needs repository permission ${perm/_/ }: read & write (has: $level)"
      problems=$((problems + 1))
    fi
  done
  if [[ $(jq -r '.permissions.workflows // "none"' <<<"$app") != write ]]; then
    say "${dim}  without Workflows: read & write its pull requests can't change workflow files${reset}"
  fi
  installation=$(as_app /app/installations | jq -c --arg o "$owner" '[.[] | select(.account.login == $o)] | first // empty')
  if [[ -z $installation ]]; then
    warn "  not installed on $owner: https://github.com/apps/$(jq -r .slug <<<"$app")/installations/new"
    return 0
  fi
  selection=$(jq -r .repository_selection <<<"$installation")
  app_installation=$(jq -r .id <<<"$installation")
  say "  installed on $owner: $selection repositories"
  rm -f "$work/app-repos"
  if [[ $selection != all ]]; then
    token=$(as_app --method POST "/app/installations/$app_installation/access_tokens" | jq -r .token)
    GH_TOKEN=$token gh api --paginate /installation/repositories --jq '.repositories[].name' >"$work/app-repos"
  fi
  ((problems == 0)) && app_ok=true
  return 0
}

# ---------------------------------------------------------------------------------------------
# Scan: what each repository has
# ---------------------------------------------------------------------------------------------

scan_query='query($owner: String!, $endCursor: String) {
  repositoryOwner(login: $owner) {
    repositories(first: 15, after: $endCursor, ownerAffiliations: OWNER, orderBy: {field: NAME, direction: ASC}) {
      pageInfo { hasNextPage endCursor }
      nodes {
        name isFork isArchived isEmpty visibility
        defaultBranchRef { name branchProtectionRule { id } }
        main: ref(qualifiedName: "refs/heads/main") { name }
        squashMergeAllowed mergeCommitAllowed rebaseMergeAllowed deleteBranchOnMerge
        label(name: "no-auto-merge") { id }
        rulesets(first: 50) { nodes { name target } }
        environments(first: 50) { nodes { name } }
        dependabot: object(expression: "HEAD:.github/dependabot.yml") { id }
        workflows: object(expression: "HEAD:.github/workflows") { ... on Tree { entries { name object { ... on Blob { text } } } } }
        setupPr: pullRequests(states: OPEN, headRefName: "ci/shared-pipeline", first: 1) { nodes { number url } }
      }
    }
  }
}'

names() { # names API-PATH JQ-ARRAY: newline-separated names, empty when the path doesn't exist
  gh api --paginate "$1" --jq "$2" 2>/dev/null || true
}

scan_one() { # scan_one REPO: writes $work/status/REPO.json
  local r=$1 node default has_main ahead=null wf_json pipeline_text deploy plan_out deployments needs
  local deploy_error="" pages_wanted=false pages_ok=true inv envs e app_var="" ours
  node=$(<"$work/nodes/$r.json")
  default=$(jq -r '.defaultBranchRef.name // "main"' <<<"$node")
  has_main=$(jq '.main != null' <<<"$node")
  if [[ $default != main && $has_main == true ]]; then
    ahead=$(gh api "repos/$owner/$r/compare/main...$default" --jq .ahead_by 2>/dev/null || echo null)
  fi

  # Workflows: does one call the shared pipeline (and which deployments does it declare)?
  wf_json=$(jq -c '[.workflows.entries // [] | .[] | {name, text: (.object.text // "")}]' <<<"$node")
  pipeline_text=$(jq -r --arg t "$toolkit" '
    [.[] | select(.text | test("uses:\\s*(" + ($t | gsub("\\."; "\\.")) + "/\\.github/workflows/pipeline\\.yml@|\\./\\.github/workflows/pipeline\\.yml)"))] | first | .text // ""' <<<"$wf_json")
  deployments='{"preview":[],"production":[]}'
  if [[ -n $pipeline_text ]]; then
    deploy=$(yq '[.jobs[] | select(.uses // "" | test("pipeline\.yml")) | .with.deploy // ""] | .[0] // ""' <<<"$pipeline_text" 2>/dev/null || true)
    if [[ -n ${deploy//[[:space:]]/} ]]; then
      plan_out=$(mktemp "$work/plan-XXXX")
      if DEPLOY=$deploy REPOSITORY=$owner/$r PR_NUMBER=1 GITHUB_OUTPUT=$plan_out "$root/scripts/plan.sh" >/dev/null 2>"$plan_out.err"; then
        output() { awk -v k="$1" '$0 ~ "^"k"<<" { getline; print; exit }' "$plan_out"; }
        deployments=$(jq -cn --argjson p "$(output preview | grep . || echo '[]')" \
          --argjson q "$(output production | grep . || echo '[]')" '{preview: $p, production: $q}')
      else
        deploy_error=$(sed -n 's/^::error[^:]*:://p' "$plan_out.err" | head -n1)
        [[ -n $deploy_error ]] || deploy_error=$(head -n1 "$plan_out.err")
      fi
    fi
  fi
  needs=$(jq -c "$needs_filter" <<<"$deployments")
  if jq -e '[.preview[], .production[]] | any(.target == "github-pages")' <<<"$deployments" >/dev/null; then
    pages_wanted=true
    [[ $(gh api "repos/$owner/$r/pages" --jq .build_type 2>/dev/null || true) == workflow ]] || pages_ok=false
  fi

  # Variables and secrets that exist (names only; values are never read).
  envs=$(jq -r '[.environments.nodes[].name | ascii_downcase] | join(" ")' <<<"$node")
  inv=$(jq -n \
    --arg rv "$(names "repos/$owner/$r/actions/variables" '.variables[].name')" \
    --arg rs "$(names "repos/$owner/$r/actions/secrets" '.secrets[].name')" \
    --arg ds "$(names "repos/$owner/$r/dependabot/secrets" '.secrets[].name')" \
    '{repo: {vars: ($rv | split("\n") | map(select(. != ""))), secrets: ($rs | split("\n") | map(select(. != "")))},
      dependabot: ($ds | split("\n") | map(select(. != ""))), env: {}}')
  for e in preview production automation; do
    [[ " $envs " == *" $e "* ]] || continue
    inv=$(jq --arg e "$e" \
      --arg v "$(names "repos/$owner/$r/environments/$e/variables" '.variables[].name')" \
      --arg s "$(names "repos/$owner/$r/environments/$e/secrets" '.secrets[].name')" \
      '.env[$e] = {vars: ($v | split("\n") | map(select(. != ""))), secrets: ($s | split("\n") | map(select(. != "")))}' <<<"$inv")
  done
  if [[ -n $app_id ]]; then
    app_var=$(gh api "repos/$owner/$r/actions/variables/AUTOMATION_APP_ID" --jq .value 2>/dev/null || true)
  fi

  ours=$(jq -sc 'map(.name)' "$here"/rulesets/*.json)
  jq -n --argjson node "$node" --argjson ours "$ours" --argjson needs "$needs" --argjson inv "$inv" \
    --argjson wf "$wf_json" --arg toolkit "$toolkit" --arg default "$default" --argjson has_main "$has_main" \
    --argjson ahead "${ahead:-null}" --arg deploy_error "$deploy_error" --argjson pages_wanted "$pages_wanted" \
    --argjson pages_ok "$pages_ok" --arg app_id "$app_id" --arg app_var "$app_var" --arg envs "$envs" \
    --argjson has_pipeline "$([[ -n $pipeline_text ]] && echo true || echo false)" '
    ($node.rulesets.nodes | map(select(.target == "BRANCH" or .target == "TAG") | .name)) as $rulesets
    | {
        name: $node.name, visibility: ($node.visibility | ascii_downcase), empty: $node.isEmpty,
        default_branch: $default, has_main: $has_main, default_ahead: $ahead,
        settings_ok: ($node.squashMergeAllowed and ($node.mergeCommitAllowed | not)
                      and ($node.rebaseMergeAllowed | not) and $node.deleteBranchOnMerge),
        envs_missing: (["production", "automation"] - ($envs | split(" "))),
        label_ok: ($node.label != null),
        rulesets_missing: ($ours - $rulesets), other_rulesets: ($rulesets - $ours),
        classic_protection: ($node.defaultBranchRef.branchProtectionRule != null),
        app: {configured: ($app_id != ""), var_ok: ($app_var == $app_id),
              env_secret_ok: (($inv.env.automation.secrets // []) | any(. == "AUTOMATION_APP_PRIVATE_KEY")),
              dependabot_secret_ok: ($inv.dependabot | any(. == "AUTOMATION_APP_PRIVATE_KEY"))},
        pages: {wanted: $pages_wanted, ok: $pages_ok},
        workflows: {
          pipeline: $has_pipeline,
          merge_when_green: any($wf[]; .text | test("workflows/auto-merge\\.yml")),
          dependabot: ($node.dependabot != null),
          open_pr: ($node.setupPr.nodes[0].url // null),
          others: [$wf[] | select(.text | test("workflows/(pipeline|auto-merge|run-task)\\.yml") | not) | .name]
        },
        deploy_error: $deploy_error, needs: $needs, inventory: $inv
      }' >"$work/status/$r.json"
}

scan_all() {
  local r pids=0
  rm -f "$work"/nodes/*.json "$work"/status/*.json "$work"/plan/*.json "$work"/values/*.json
  gh api graphql --paginate -F owner="$owner" -f query="$scan_query" \
    --jq '.data.repositoryOwner.repositories.nodes[]' >"$work/nodes.jsonl"
  mapfile -t all < <(jq -r --argjson forks "$forks" 'select((.isArchived | not) and ($forks or (.isFork | not))) | .name' "$work/nodes.jsonl")
  if ((${#repos[@]})); then
    for r in "${repos[@]}"; do
      grep -qxF -- "$r" < <(printf '%s\n' "${all[@]}") || die "No repository $owner/$r (or it's archived, or a fork without --include-forks)."
    done
    selected=("${repos[@]}")
  else
    selected=("${all[@]}")
  fi
  for r in "${selected[@]}"; do
    jq -c --arg r "$r" 'select(.name == $r)' "$work/nodes.jsonl" >"$work/nodes/$r.json"
  done
  for r in "${selected[@]}"; do
    (scan_one "$r" 2>"$work/status/$r.err" || jq -n --arg r "$r" '{name: $r, scan_error: true}' >"$work/status/$r.json") &
    pids=$((pids + 1))
    if ((pids >= 8)); then wait -n || true; pids=$((pids - 1)); fi
  done
  wait || true
  load_values
  for r in "${selected[@]}"; do make_plan "$r"; done
}

load_values() {
  local vf r
  vf=$(expand "${values_file:-$config_dir/values}")
  for r in "${selected[@]}"; do
    if [[ -f $vf ]]; then
      (umask 077 && parse_values "$vf" "$r" >"$work/values/$r.json") || die "Fix the values file ($vf) and re-run."
    else
      echo '[]' >"$work/values/$r.json"
    fi
  done
}

make_plan() { # make_plan REPO: writes $work/plan/REPO.json
  local r=$1
  if jq -e '.scan_error' "$work/status/$r.json" >/dev/null 2>&1; then
    jq -n --arg r "$r" --arg e "$(head -n3 "$work/status/$r.err" 2>/dev/null)" \
      '{name: $r, tasks: [], set: [], missing: [], optional_missing: [], notes: ["couldn'\''t check this repository: \($e)"], error: true}' >"$work/plan/$r.json"
    return
  fi
  jq --argjson vals "$(jq -c 'map(del(.value))' "$work/values/$r.json")" --argjson reapply "$reapply" --argjson can_add_workflows "$workflow_scope" \
    "$plan_filter" "$work/status/$r.json" >"$work/plan/$r.json"
}

# ---------------------------------------------------------------------------------------------
# Showing it
# ---------------------------------------------------------------------------------------------

mark() { if [[ $1 == true ]]; then printf '%s✓%s' "$green" "$reset"; else printf '%s✗%s' "$red" "$reset"; fi; }
cell() { # cell WIDTH TEXT-WITH-COLOURS VISIBLE-LENGTH
  printf '%s%*s' "$2" $(($1 - $3)) ""
}

print_table() {
  local r s p name branch settings rules app values wf txt
  printf '%s%-34s %-8s %-9s %-6s %-5s %-12s %s%s\n' "$bold" REPOSITORY BRANCH SETTINGS RULES APP VALUES WORKFLOWS "$reset"
  for r in "${selected[@]}"; do
    s=$work/status/$r.json p=$work/plan/$r.json
    if jq -e '.error' "$p" >/dev/null 2>&1; then
      printf '%-34s %scouldn'\''t check it (see details)%s\n' "$r" "$red" "$reset"
      continue
    fi
    name=$r; ((${#name} > 33)) && name=${name:0:32}…
    if [[ $(jq -r .default_branch "$s") == main ]]; then branch=$(cell 8 "$(mark true)" 1)
    else txt=$(jq -r .default_branch "$s"); txt=${txt:0:7}; branch=$(cell 8 "$yellow$txt$reset" ${#txt}); fi
    settings=$(cell 9 "$(mark "$(jq '.settings_ok and (.envs_missing == []) and .label_ok and (.pages.ok or (.pages.wanted | not))' "$s")")" 1)
    rules=$(cell 6 "$(mark "$(jq '(.rulesets_missing == []) and (.other_rulesets == []) and (.classic_protection | not)' "$s")")" 1)
    if [[ $(jq .app.configured "$s") == true ]]; then
      app=$(cell 5 "$(mark "$(jq '.app.var_ok and .app.env_secret_ok and .app.dependabot_secret_ok' "$s")")" 1)
    else app=$(cell 5 "$dim–$reset" 1); fi
    if [[ $(jq '.needs | length' "$s") == 0 && $(jq '.set | length' "$p") == 0 ]]; then
      values=$(cell 12 "$dim–$reset" 1)
    else
      txt=$(jq -r '[(if (.missing | length) > 0 then "\(.missing | length) missing" else empty end),
                    (if (.set | length) > 0 then "\(.set | length) to set" else empty end)] | join(", ") | if . == "" then "✓" else . end' "$p")
      if [[ $txt == ✓ ]]; then values=$(cell 12 "$(mark true)" 1)
      elif [[ $txt == *missing* ]]; then values=$(cell 12 "$red$txt$reset" ${#txt})
      else values=$(cell 12 "$yellow$txt$reset" ${#txt}); fi
    fi
    txt=$(jq -r 'if .empty then "empty repo" elif .workflows.open_pr then "PR #" + (.workflows.open_pr | split("/") | last)
                 elif .workflows.pipeline and .workflows.merge_when_green and .workflows.dependabot then "✓"
                 else [(if .workflows.pipeline then empty else "pipeline" end), (if .workflows.merge_when_green then empty else "merge-when-green" end),
                       (if .workflows.dependabot then empty else "dependabot" end)] | "missing: " + join(", ") end' "$s")
    case $txt in
      ✓) wf=$(mark true) ;;
      PR*) wf="$yellow$txt$reset" ;;
      *) wf="$red$txt$reset" ;;
    esac
    printf '%-34s %s %s %s %s %s %s\n' "$name" "$branch" "$settings" "$rules" "$app" "$values" "$wf"
  done
}

describe() { # describe REPO: what's off and what would happen
  local r=$1 s=$work/status/$1.json p=$work/plan/$1.json
  printf '%s%s/%s%s\n' "$bold" "$owner" "$r" "$reset"
  jq -r '.notes[] | "  ! " + .' "$p"
  jq -r --arg y "$yellow" --arg z "$reset" '
    . as $p
    | if $p.tasks == [] then "  nothing to do" else
      ($p.tasks[] as $t
       | if $t == "branch" then "  • branch: " + (if $p.branch == "switch" then "make main the default branch" else "rename the default branch to main" end)
         elif $t == "settings" then "  • settings, rules, app (bootstrap-repo.sh): " + ($p.settings_why | join(", "))
           + (if $p.replace then "; older rulesets and branch protection are saved, then removed" else "" end)
         elif $t == "values" then
           "  • values:",
           ($p.set[] | "      set \(.kind) \(.name)" + (if .env == "" then " (repository)" else " (\(.env))" end) + " from the values file"),
           ($p.missing[] | "      \($y)missing\($z) \(.kind) \(.name) (\(if .env == "" then "repository" else .env end); for \(.for))")
         elif $t == "workflows" then "  • workflows: open a pull request adding the missing workflow files"
         else empty end),
      ($p.optional_missing[] | "  · optional, not set: \(.kind) \(.name) (\(.env); for \(.for))")
    end' "$p"
  if [[ -s $work/status/$r.err ]]; then sed 's/^/  (scan) /' "$work/status/$r.err" | head -n3; fi
}

attention() { # notes for repositories that have nothing to do but need you
  local r
  for r in "${selected[@]}"; do
    jq -r --arg y "$yellow" --arg z "$reset" 'select((.tasks | length) == 0) | .name as $n | .notes[] | "\($y)!\($z) \($n): " + .' "$work/plan/$r.json"
  done
}


pending() { # repositories with something to do
  local r
  for r in "${selected[@]}"; do
    [[ $(jq '.tasks | length' "$work/plan/$r.json") -gt 0 ]] && printf '%s\n' "$r"
  done
  return 0
}

# ---------------------------------------------------------------------------------------------
# Doing it
# ---------------------------------------------------------------------------------------------

do_branch() { # do_branch REPO
  local r=$1 default
  default=$(jq -r .default_branch "$work/status/$r.json")
  if [[ $(jq -r .branch "$work/plan/$r.json") == switch ]]; then
    gh api --method PATCH "repos/$owner/$r" -f default_branch=main --jq '"default branch: " + .default_branch'
  else
    gh api --method POST "repos/$owner/$r/branches/$default/rename" -f new_name=main --jq '"renamed to " + .name'
    echo "Local clones: git branch -m $default main && git fetch origin && git branch -u origin/main main && git remote set-head origin -a"
  fi
}

do_settings() { # do_settings REPO REPLACE(true/false)
  local r=$1 args
  args=("$owner/$r")
  if [[ -n $app_id ]] && $app_ok; then args+=(--app-id "$app_id" --app-key-file "$(expand "$app_key")"); fi
  [[ $(jq -r .pages "$work/plan/$r.json") == true ]] && args+=(--pages)
  [[ $2 == true ]] && args+=(--replace-rulesets --backup-dir "$state_dir/backups")
  $dry && args+=(--dry-run)
  "$here/bootstrap-repo.sh" "${args[@]}"
}

set_value() { # set_value REPO KIND NAME ENV(empty: repository) VALUE
  local r=$1 kind=$2 name=$3 env=$4 value=$5 where=() label
  [[ -n $env ]] && where=(--env "$env")
  label="$kind $name ${env:-(repository)}"
  if $dry; then echo "would set $label"; return 0; fi
  # Only repositories with preview deployments get a preview environment; create it (and only
  # it: a bare PUT on an existing environment would reset its branch policy) before its first value.
  if [[ -n $env ]] && ! gh api "repos/$owner/$r/environments/$env" >/dev/null 2>&1; then
    gh api --method PUT "repos/$owner/$r/environments/$env" >/dev/null
  fi
  if [[ $kind == var ]]; then
    gh variable set "$name" --repo "$owner/$r" "${where[@]}" --body "$value" >/dev/null
  else
    printf '%s' "$value" | gh secret set "$name" --repo "$owner/$r" "${where[@]}" >/dev/null
  fi
  echo "set $label"
}

do_values() { # do_values REPO: from the values file, then what was typed in
  local r=$1 entry idx
  while IFS= read -r entry; do
    [[ -n $entry ]] || continue
    idx=$(jq -r .idx <<<"$entry")
    set_value "$r" "$(jq -r .kind <<<"$entry")" "$(jq -r .name <<<"$entry")" "$(jq -r .env <<<"$entry")" \
      "$(jq -r --argjson i "$idx" '.[] | select(.idx == $i) | .value' "$work/values/$r.json")"
  done < <(jq -c '.set[]' "$work/plan/$r.json")
  if [[ -f $work/prompted/$r.json ]]; then
    while IFS= read -r entry; do
      set_value "$r" "$(jq -r .kind <<<"$entry")" "$(jq -r .name <<<"$entry")" "$(jq -r .env <<<"$entry")" "$(jq -r .value <<<"$entry")"
    done < <(jq -c '.[]' "$work/prompted/$r.json")
  fi
}

do_workflows() { # do_workflows REPO: a pull request with the missing workflow files
  local r=$1 s=$work/status/$1.json sha branch tmp added=() replaced=() others body url
  if $dry; then echo "would open a pull request adding the missing workflow files"; return 0; fi
  tmp=$(mktemp -d "$work/wf-XXXX")
  sha=$(gh api "repos/$owner/$r/git/ref/heads/main" --jq .object.sha)
  branch=$setup_branch
  if gh api "repos/$owner/$r/git/ref/heads/$branch" >/dev/null 2>&1; then branch=$setup_branch-$(date +%Y%m%d%H%M%S); fi
  gh api --method POST "repos/$owner/$r/git/refs" -f ref="refs/heads/$branch" -f sha="$sha" >/dev/null
  put() { # put PATH SOURCE MESSAGE (replaces a same-named file that doesn't use the toolkit)
    local existing args=()
    existing=$(gh api "repos/$owner/$r/contents/$1?ref=$branch" --jq .sha 2>/dev/null || true)
    [[ -z $existing ]] || { args=(-f sha="$existing"); replaced+=("$1"); }
    gh api --method PUT "repos/$owner/$r/contents/$1" -f message="$3" -f branch="$branch" \
      -f content="$(base64 <"$2" | tr -d '\n')" "${args[@]}" >/dev/null
    added+=("$1")
  }
  if [[ $(jq .workflows.pipeline "$s") != true ]]; then
    ci_pipeline_yml "$root/templates/pipeline.yml" >"$tmp/pipeline.yml"
    put .github/workflows/pipeline.yml "$tmp/pipeline.yml" "ci: add the shared pipeline"
  fi
  if [[ $(jq .workflows.merge_when_green "$s") != true ]]; then
    put .github/workflows/merge-when-green.yml "$root/templates/merge-when-green.yml" "ci: merge pull requests once they're green"
  fi
  if [[ $(jq .workflows.dependabot "$s") != true ]]; then
    gh api "repos/$owner/$r/git/trees/$sha?recursive=1" --jq '.tree[] | select(.type == "blob") | .path' | dependabot_yml >"$tmp/dependabot.yml"
    put .github/dependabot.yml "$tmp/dependabot.yml" "ci: keep dependencies up to date with Dependabot"
  fi
  others=$(jq -r '.workflows.others | join(", ")' "$s")
  body=$(
    printf 'Sets this repository up for the shared pipeline from [%s](https://github.com/%s), opened by `bootstrap/setup.sh`.\n\n' "$toolkit" "$toolkit"
    for f in "${added[@]}"; do
      case $f in
        */pipeline.yml) echo "- \`$f\`: CI on every pull request, releases on merge. CI detects what to check; to deploy, add a \`with:\` block (examples in the toolkit's \`templates/pipeline.yml\`)." ;;
        */merge-when-green.yml) echo "- \`$f\`: merges your pull requests, and Dependabot's updates, once the pipeline passes." ;;
        */dependabot.yml) echo "- \`$f\`: weekly updates for $(grep -oE 'package-ecosystem: [a-z-]+' "$tmp/dependabot.yml" | cut -d' ' -f2 | paste -sd, - | sed 's/,/, /g')." ;;
      esac
    done
    ((${#replaced[@]} == 0)) || printf '\n**Replaces** the existing %s, which didn'\''t use the shared workflows; check nothing in them is lost.\n' "${replaced[*]}"
    [[ -z $others ]] || printf '\nOther workflows here: %s. Delete any the pipeline replaces.\n' "$others"
    [[ $(jq .workflows.merge_when_green "$s") == true ]] || printf '\nMerge this one yourself (merge-when-green only works once it is on main).\n'
  )
  url=$(gh pr create --repo "$owner/$r" --base main --head "$branch" --title "$setup_title" --body "$body")
  echo "$url"
  echo "$url" >>"$work/new-prs"
}

apply_repo() { # apply_repo REPO REPLACE ALLOW_BRANCH: runs its tasks in order, logging each
  local r=$1 replace=$2 allow_branch=$3 task log status=0 summary=()
  mkdir -p "$log_dir"
  for task in $(jq -r '.tasks[]' "$work/plan/$r.json"); do
    log=$log_dir/$r.$task.log
    case $task in
      branch)
        if [[ $allow_branch != true ]]; then summary+=("${yellow}branch skipped$reset"); continue; fi
        if $dry || spin "$r: default branch → main" "$log" -- do_branch "$r"; then
          summary+=("${green}branch$reset"); jq '.default_branch = "main"' "$work/status/$r.json" >"$log.tmp" && mv "$log.tmp" "$work/status/$r.json"
        else summary+=("${red}branch failed$reset"); status=1; break; fi ;;
      settings)
        if spin "$r: settings, rules, app" "$log" -- do_settings "$r" "$replace"; then summary+=("${green}settings$reset")
        else summary+=("${red}settings failed$reset"); status=1; fi ;;
      values)
        if spin "$r: variables and secrets" "$log" -- do_values "$r"; then
          summary+=("${green}values$reset")
          [[ $(jq '.missing | length' "$work/plan/$r.json") -gt $(jq 'length' "$work/prompted/$r.json" 2>/dev/null || echo 0) ]] &&
            summary+=("${yellow}some values still missing$reset")
        else summary+=("${red}values failed$reset"); status=1; fi ;;
      workflows)
        if [[ $(jq -r .default_branch "$work/status/$r.json") != main ]]; then summary+=("${yellow}workflows skipped (default branch isn't main)$reset"); continue; fi
        if spin "$r: workflow pull request" "$log" -- do_workflows "$r"; then summary+=("${green}workflows$reset $(tail -n1 "$log")")
        else summary+=("${red}workflows failed$reset"); status=1; fi ;;
    esac
  done
  printf '  %-34s %s\n' "$r" "$(IFS=' · '; echo "${summary[*]}")"
  ((status == 0)) || printf '  %s%s%s\n' "$dim" "logs: $log_dir/$r.*.log" "$reset"
  return "$status"
}

ask_values() { # ask_values REPO...: prompts for required values nothing provides (TUI only)
  local r need name kind env used_by value header
  for r in "$@"; do
    [[ $(jq '.missing | length' "$work/plan/$r.json") -gt 0 ]] || continue
    echo '[]' >"$work/prompted/$r.json"
    while IFS= read -r need; do
      name=$(jq -r .name <<<"$need") kind=$(jq -r .kind <<<"$need") env=$(jq -r .env <<<"$need") used_by=$(jq -r .for <<<"$need")
      header="$r · ${env:-repository} · $kind $name (for $used_by)"
      if [[ $kind == secret ]]; then
        value=$(gum input --password --header "$header" --placeholder "paste it (empty to skip)" --width 80) || value=""
      else
        value=$(gum input --header "$header" --placeholder "value (empty to skip)" --width 80) || value=""
      fi
      [[ -n $value ]] || continue
      (umask 077 && jq --arg k "$kind" --arg n "$name" --arg e "$env" --arg v "$value" '. + [{kind: $k, name: $n, env: $e, value: $v}]' \
        "$work/prompted/$r.json" >"$work/prompted/$r.tmp" && mv "$work/prompted/$r.tmp" "$work/prompted/$r.json")
    done < <(jq -c '.missing[]' "$work/plan/$r.json")
  done
}

merge_when_checks_pass() { # merge_when_checks_pass URL: waits for its required checks, then merges
  local url=$1 out tries
  for tries in {1..30}; do # the checks take a moment to register on a new pull request
    if out=$(gh pr checks "$url" --required 2>&1); then break; fi
    case $out in
      *"no required checks"* | *"no checks reported"*) sleep 10 ;;
      *) gh pr checks "$url" --required --watch --interval 15 || { echo "$out"; return 1; }; break ;;
    esac
  done
  echo "checks passed after $tries look(s)"
  gh pr merge "$url" --squash --admin
}

run_repos() { # run_repos REPO...: confirm the risky parts, collect values, apply, report
  local r replace_ok=true branch_ok=true risky failed=() log
  (($#)) || { say "Nothing to do."; return 0; }
  heading "Plan"
  for r in "$@"; do describe "$r"; done

  risky=$(for r in "$@"; do jq -r 'select(.replace and (.tasks | index("settings"))) | .name' "$work/plan/$r.json"; done)
  if [[ -n $risky ]] && ! $dry; then
    say ""
    confirm "Replace older rulesets / classic branch protection in: $(paste -sd, - <<<"$risky" | sed 's/,/, /g')? (each is saved first)" || replace_ok=false
  fi
  risky=$(for r in "$@"; do jq -r 'select(.tasks | index("branch")) | "\(.name) (\(.branch))"' "$work/plan/$r.json"; done)
  if [[ -n $risky ]] && ! $dry; then
    confirm "Change the default branch to main in: $(paste -sd, - <<<"$risky" | sed 's/,/, /g')? (local clones need updating)" || branch_ok=false
  fi
  if $tui && ! $dry; then
    ask_values "$@"
    confirm "Apply this to $# repositor$( (($# == 1)) && echo y || echo ies)?" || return 0
  elif ! $yes && ! $dry; then
    return 0
  fi

  heading "$($dry && echo "Dry run" || echo "Applying")"
  rm -f "$work/new-prs"
  for r in "$@"; do apply_repo "$r" "$replace_ok" "$branch_ok" || failed+=("$r"); done
  ((${#failed[@]} == 0)) || warn "Failed: ${failed[*]} (logs in $log_dir; re-running is safe)"

  if [[ -s $work/new-prs ]]; then
    say ""
    say "New setup pull requests:"
    sed 's/^/  /' "$work/new-prs"
    if { $tui && confirm "Wait for their checks and merge them now? (as the owner, past the review rule)"; } || { $yes && $merge; }; then
      while IFS= read -r url; do
        log=$log_dir/merge-$(basename "$(dirname "$(dirname "$url")")").log
        if spin "waiting for the checks on $url" "$log" -- merge_when_checks_pass "$url"; then
          say "  ${green}merged$reset $url"
        else
          say "  ${red}not merged$reset $url (see $log)"
        fi
      done <"$work/new-prs"
    fi
  fi
}

# ---------------------------------------------------------------------------------------------
# Interactive mode
# ---------------------------------------------------------------------------------------------

configure() { # asks for owner, app and values file; remembers them
  local v
  heading "Settings"
  v=$(gum input --header "GitHub account whose repositories to set up" --value "${owner:-$(gh api user --jq .login)}") || return 1
  owner=$v
  v=$(gum input --header "Automation app ID (empty: no app, so no auto-merge)" --value "$app_id" --placeholder "e.g. 1234567") || return 1
  app_id=$v
  if [[ -n $app_id ]]; then
    v=$(gum input --header "Path to the app's private key (.pem)" --value "$app_key" --placeholder "$HOME/Downloads/your-app.private-key.pem") || return 1
    app_key=$v
  fi
  v=$(gum input --header "Values file (variables and secrets to set)" --value "${values_file:-$config_dir/values}") || return 1
  values_file=$v
  if [[ ! -f $(expand "$values_file") ]] && gum confirm "No values file at $values_file yet. Create it from the example?"; then
    mkdir -p "$(dirname "$(expand "$values_file")")"
    (umask 077 && command cp "$here/values.example" "$(expand "$values_file")")
    say "Created $values_file. Edit it, then choose Rescan."
  fi
  save_config
  say "${dim}Saved to $config_file${reset}"
}

check_values_file_mode() {
  local vf mode
  vf=$(expand "${values_file:-$config_dir/values}")
  [[ -f $vf ]] || return 0
  mode=$(stat -f %Lp "$vf" 2>/dev/null || stat -c %a "$vf")
  if [[ $mode != 600 && $mode != 400 ]]; then
    warn "$vf is readable by other users (mode $mode); it may hold secrets."
    if confirm "Make it private (chmod 600)?"; then chmod 600 "$vf"; fi
  fi
}

interactive() {
  local choice r todo picked items=()
  gum style --border rounded --padding "0 2" --border-foreground 212 \
    "Repository setup" "Checks every repository and sets up what's missing."
  if [[ ! -f $config_file ]] || [[ -z $owner ]]; then configure || exit 0; fi
  preflight
  check_values_file_mode
  check_app
  while true; do
    spin "Checking $owner's repositories" "$work/scan.log" -- scan_all || { cat "$work/scan.log" >&2; die "Couldn't check the repositories."; }
    # scan_all ran in a subshell under the spinner: rebuild what it set here.
    mapfile -t selected < <(for f in "$work"/plan/*.json; do jq -r .name "$f"; done | sort -f)
    warn_app_reach
    while true; do
      heading "Status"
      print_table
      attention
      mapfile -t todo < <(pending)
      choice=$(gum choose --header "What now?" \
        "Set up what's missing (${#todo[@]} repositor$( ((${#todo[@]} == 1)) && echo y || echo ies))" \
        "Choose repositories…" \
        "Details for a repository…" \
        "Re-apply everything to chosen repositories…" \
        "Settings (owner, app, values file)" \
        "Check again" \
        "Quit") || exit 0
      case $choice in
        Set\ up*) run_repos "${todo[@]}"; break ;;
        Choose*)
          items=()
          for r in "${selected[@]}"; do items+=("$r"); done
          picked=$(gum choose --no-limit --header "Space to toggle, enter to continue" \
            --selected="$(IFS=,; echo "${todo[*]}")" "${items[@]}") || continue
          [[ -n $picked ]] || continue
          mapfile -t items <<<"$picked"
          run_repos "${items[@]}"; break ;;
        Details*)
          r=$(gum filter --header "Which repository?" "${selected[@]}") || continue
          describe "$r" | gum pager 2>/dev/null || describe "$r"
          ;;
        Re-apply*)
          picked=$(gum choose --no-limit --header "Re-apply settings and values (space to toggle)" "${selected[@]}") || continue
          [[ -n $picked ]] || continue
          mapfile -t items <<<"$picked"
          reapply=true
          for r in "${items[@]}"; do make_plan "$r"; done
          run_repos "${items[@]}"
          reapply=false; break ;;
        Settings*) configure; check_values_file_mode; check_app; break ;;
        Check*) break ;;
        Quit) exit 0 ;;
      esac
    done
  done
}

# ---------------------------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------------------------

load_config
$flags_given && save_config
if $tui; then
  interactive
  exit 0
fi

preflight
check_values_file_mode
check_app
if [[ -n $app_id ]] && ! $app_ok; then warn "Continuing without the app; fix the above to set it up."; fi
say "Checking $owner's repositories…"
scan_all
warn_app_reach
heading "Status"
print_table
attention
mapfile -t todo < <(pending)
if ! $yes && ! $dry; then
  say ""
  for r in "${todo[@]}"; do describe "$r"; done
  say ""
  say "Run with --yes to apply this, or without arguments in a terminal for the interactive mode."
  exit 0
fi
run_repos "${todo[@]}"
