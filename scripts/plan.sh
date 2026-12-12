#!/usr/bin/env bash
# Resolves pipeline.yml's `deploy` and `release-components` inputs into the JSON the release
# and deploy jobs run from. Runs first in every pipeline, so a mistake in either input fails
# the pull request that introduces it instead of the deploy after it merges.
#
# Each deployment comes out fully resolved: the target's defaults and fixed settings
# (scripts/deploy/targets.yml) merged with what the repository set, plus the environment,
# stage and concurrency group for the list it's in.
#
# Environment:
#   DEPLOY       the `deploy` input: a YAML list of deployments
#   COMPONENTS   the `release-components` input: a YAML list of {name, path}
#   REPOSITORY   owner/name
#   PR_NUMBER    the pull request number, on pull_request events
# Outputs (JSON lists):
#   preview      deployments for the `preview` environment
#   production   deployments for production
#   cleanup      preview deployments to clean up when the pull request closes
#   components   release components (one unnamed component when the repository isn't split)
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

repo=${REPOSITORY:?}
pr=${PR_NUMBER:-}
schema=$(yq -o=json -I=0 '.' "$(dirname "${BASH_SOURCE[0]}")/deploy/targets.yml")

yaml_list() { # $1 = input name, $2 = value, $3 = variable to set to its JSON (empty → [])
  local json='[]'
  if [[ -n ${2//[[:space:]]/} ]] && ! json=$(yq -o=json -I=0 '.' <<<"$2" 2>/dev/null); then
    die "$1 isn't valid YAML."
  fi
  printf -v "$3" '%s' "$json"
}
fail_on() { # prints each error from a JSON list of messages; exits if there were any
  local errors=$1
  [[ $(jq length <<<"$errors") == 0 ]] && return 0
  jq -r '.[]' <<<"$errors" | while IFS= read -r e; do error "$e"; done
  exit 1
}

# ── Deployments ──────────────────────────────────────────────────────────────────────────────
deploy='[]'
yaml_list deploy "${DEPLOY:-}" deploy

fail_on "$(jq -c --argjson s "$schema" '
  def targets: $s.targets | keys | join(", ");
  if type != "array" then ["deploy must be a YAML list, e.g. \"- target: vercel\"."] else
  [ to_entries[] | .key as $i | .value as $d | "deploy[\($i)]" as $at
    | if ($d | type) != "object" then "\($at) must be a map with a target."
      elif ($d.target | type) != "string" then "\($at) needs a target: \(targets)."
      elif ($s.targets | has($d.target) | not) then "\($at): unknown target \"\($d.target)\"; targets: \(targets)."
      else
        ($s.common + $s.targets[$d.target].options) as $opts
        | "\($at) (\($d.target))" as $at
        | ( $d | keys[] | . as $k | select($opts | has($k) | not)
            | "\($at): unknown option \"\(.)\"; options: \($opts | keys | join(", "))." ),
          ( $opts | to_entries[] | . as $o | select($o.value.required == true and ($d | has($o.key) | not))
            | "\($at): \(.key) is required." ),
          ( $d | to_entries[] | . as $e | select($opts | has($e.key))
            | if ($e.value | type) == "object" or ($e.value | type) == "array" then "\($at): \($e.key) must be a single value, not a list or map."
              elif (($opts[$e.key].default | type) == "boolean" or $e.key == "preview") and ($e.value | type) != "boolean" then "\($at): \($e.key) must be true or false."
              elif ($opts[$e.key].allowed // null) != null and (($opts[$e.key].allowed | index($e.value)) == null) then "\($at): \($e.key) must be one of \($opts[$e.key].allowed | join(", "))."
              elif $e.key == "name" and (($e.value | tostring) | test("^[A-Za-z0-9][A-Za-z0-9._-]*$") | not) then "\($at): name may only use letters, digits, \".\", \"_\" and \"-\"."
              else empty end ),
          ( if $d.preview == true and $s.targets[$d.target].preview == "unsupported" then "\($at): \($d.target) has no previews." else empty end )
      end ]
  end' <<<"$deploy")"

resolved=$(jq -c --argjson s "$schema" '
  [ .[] | . as $d | $s.targets[$d.target] as $t
    | ([$s.common, $t.options] | add | with_entries(select(.value | has("default"))) | map_values(.default)) as $defaults
    | $s.fixed + ($t.fixed // {}) + $defaults + {preview: ($t.preview == true)}
      + ($d | map_values(if type == "number" then tostring else . end))
    | .name = (if .name != "" then .name
               elif .path != "." then (.path | rtrimstr("/") | split("/") | last)
               else .target end)
    | ."per-pr-preview" = (."per-pr-preview" or ."neon-branch")
    | .secrets = ([.secrets, ."secret-env", (."sync-secrets" // "")] | join(" ") | split(" ") | map(select(. != ""))
                | reduce .[] as $n ([]; if index([$n]) then . else . + [$n] end) | join(" "))
    | ."optional-secrets" = (."sync-env" // "")
  ]' <<<"$deploy")

fail_on "$(jq -c 'group_by(.name) | map(select(length > 1)
  | "Two deployments are named \"\(.[0].name)\"; give each a unique name.")' <<<"$resolved")"

production=$(jq -c --arg repo "$repo" '[ .[]
  | .stage = "production"
  | .environment = (if .environment != "" then .environment else "production" end)
  | .neon = false
  | .concurrency = "deploy-\($repo)-production-\(.name)" ]' <<<"$resolved")

# On previews only the target's own secrets are required: secrets the deployment names may live
# in the production environment alone, which keeps production credentials out of previews.
preview=$(jq -c --arg repo "$repo" --arg pr "$pr" --argjson s "$schema" '[ .[] | select(.preview)
  | ($s.fixed.secrets as $base | ($s.targets[.target].fixed.secrets // $base)) as $own
  | ."optional-secrets" = ([(.secrets | split(" ") - ($own | split(" ")) | join(" ")), ."optional-secrets"] | map(select(. != "")) | join(" "))
  | .secrets = $own
  | .stage = "preview"
  | .environment = "preview"
  | .neon = ."neon-branch"
  | .concurrency = "deploy-\($repo)-preview-\(.name)\(if ."per-pr-preview" and $pr != "" then "-pr-\($pr)" else "" end)" ]' <<<"$resolved")

cleanup=$(jq -c '[ .[] | select(.neon) ]' <<<"$preview")

# ── Release components ───────────────────────────────────────────────────────────────────────
components='[]'
yaml_list release-components "${COMPONENTS:-}" components
fail_on "$(jq -c '
  if type != "array" then ["release-components must be a YAML list of {name, path}."] else
  [ to_entries[] | .key as $i | .value as $c | "release-components[\($i)]" as $at
    | if ($c | type) != "object" then "\($at) must be a map with a name and a path."
      else
        ( $c | keys[] | select(. != "name" and . != "path") | "\($at): unknown key \"\(.)\" (name, path)." ),
        ( if (($c.name // "") | tostring | test("^[a-z0-9][a-z0-9._-]*$") | not) then "\($at): name must be lowercase letters, digits, \".\", \"_\" or \"-\"." else empty end )
      end ]
    + (map(select(type == "object")) | group_by(.name) | map(select(length > 1) | "Two release components are named \"\(.[0].name)\"."))
  end' <<<"$components")"
components=$(jq -c 'if length == 0 then [{name: "", path: "."}] else map({name: (.name | tostring), path: (.path // "." | tostring)}) end' <<<"$components")

set_output preview "$preview"
set_output production "$production"
set_output cleanup "$cleanup"
set_output components "$components"

if [[ $(jq length <<<"$resolved") -gt 0 ]]; then
  summary "### Deployments"
  summary ""
  summary "| Name | Target | Path | Preview |"
  summary "|---|---|---|---|"
  jq -r '.[] | "| \(.name) | \(.target) | `\(.path)` | \(if .preview then (if ."per-pr-preview" then "per pull request" else "shared" end) else "no" end) |"' <<<"$resolved" |
    while IFS= read -r row; do summary "$row"; done
fi
log "deployments: $(jq -r 'map(.name) | join(", ") | if . == "" then "none" else . end' <<<"$resolved")"
