#!/usr/bin/env bash
# Creates the GitHub Releases for what merged since the last ones. For each component (a single
# unnamed one unless the repository releases parts separately), next-release.sh decides the
# version and writes the notes, then `gh release create` makes the tag and the release.
#
# Environment:
#   COMPONENTS       JSON list of {name, path} (plan.sh's `components`)
#   DRAFT            "true": create drafts, which publish-release-assets.yml finishes
#   MAJOR_TAG        "true": also point the major tag (e.g. v1) at the new release
#   INITIAL_VERSION  version of a component's first release (default 1.0.0)
#   GH_TOKEN, GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_SERVER_URL
# Outputs: created ("true"/"false"), releases (JSON list of {component, tag, version,
# previous-tag}), and tag, version, previous-tag of the first release.
here=$(dirname "${BASH_SOURCE[0]}")
source "$here/lib.sh"

: "${GITHUB_REPOSITORY:?}" "${GITHUB_SHA:?}"
export GH_REPO=$GITHUB_REPOSITORY
components=${COMPONENTS:-}
[[ -n $components ]] || components='[{"name":"","path":"."}]'
releases='[]'
work=$(mktemp -d)

while IFS= read -r component; do
  name=$(jq -r .name <<<"$component")
  : >"$work/out"
  COMPONENT=$name PATH_FILTER=$(jq -r .path <<<"$component") NOTES_FILE="$work/notes" GITHUB_OUTPUT="$work/out" \
    REPO_URL="${GITHUB_SERVER_URL:-https://github.com}/$GITHUB_REPOSITORY" "$here/next-release.sh"
  get() { awk -v k="$1" '$0 ~ "^"k"<<" { getline; print; exit }' "$work/out"; }
  [[ $(get release) == true ]] || continue
  tag=$(get tag) version=$(get version) previous=$(get previous-tag)

  # A draft left behind by a run that failed before publishing is safe to replace.
  if [[ $(gh release view "$tag" --json isDraft --jq .isDraft 2>/dev/null) == true ]]; then
    gh release delete "$tag" --yes
  fi
  args=(--target "$GITHUB_SHA" --title "$tag" --notes-file "$work/notes")
  if [[ ${DRAFT:-false} == true ]]; then args+=(--draft); fi
  if [[ -n $name ]]; then args+=(--latest=false); fi
  gh release create "$tag" "${args[@]}"
  summary "### Released $tag"
  summary ""
  summary "$(cat "$work/notes")"

  if [[ ${MAJOR_TAG:-false} == true && -z $name ]]; then
    major="v${version%%.*}"
    if gh api "repos/$GITHUB_REPOSITORY/git/ref/tags/$major" >/dev/null 2>&1; then
      gh api --method PATCH "repos/$GITHUB_REPOSITORY/git/refs/tags/$major" -f sha="$GITHUB_SHA" -F force=true >/dev/null
    else
      gh api --method POST "repos/$GITHUB_REPOSITORY/git/refs" -f ref="refs/tags/$major" -f sha="$GITHUB_SHA" >/dev/null
    fi
    notice "$major now points at $tag."
  fi
  releases=$(jq -c --arg c "$name" --arg t "$tag" --arg v "$version" --arg p "$previous" \
    '. + [{component: $c, tag: $t, version: $v, "previous-tag": $p}]' <<<"$releases")
done < <(jq -c '.[]' <<<"$components")
rm -rf "$work"

set_output releases "$releases"
set_output created "$(jq 'length > 0' <<<"$releases")"
set_output tag "$(jq -r '.[0].tag // ""' <<<"$releases")"
set_output version "$(jq -r '.[0].version // ""' <<<"$releases")"
set_output previous-tag "$(jq -r '.[0]["previous-tag"] // ""' <<<"$releases")"
