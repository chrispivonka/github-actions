#!/usr/bin/env bash
# Decides whether the commits since the last release warrant a new one, computes the next
# SemVer version from Conventional Commit subjects, and writes release notes.
#
#   feat                                   → minor
#   fix, perf, refactor, revert, Revert "…" → patch
#   any type with "!" or a BREAKING CHANGE footer → major (minor while still 0.x)
#   docs, chore, ci, test, style, build    → no release on their own
#
# Tags are vX.Y.Z (or <component>-vX.Y.Z). Tags with a major version of 1000 or more
# (old CalVer tags like v2026.12.01) are ignored, so a repo can switch to SemVer cleanly.
#
# Environment:
#   COMPONENT        optional component name for monorepos (tag prefix "<component>-v")
#   PATH_FILTER      only count commits touching these space-separated git pathspecs, e.g.
#                    "db" or ". :!db :!*.md" (default ".")
#   INITIAL_VERSION  version of the first release (default 1.0.0)
#   NOTES_FILE       where to write the release notes markdown
#   REPO_URL         https://github.com/owner/repo, for the compare link
# Outputs: release (true/false), version, tag, previous-tag, bump
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

component=${COMPONENT:-}
path=${PATH_FILTER:-.}
initial=${INITIAL_VERSION:-1.0.0}
notes_file=${NOTES_FILE:?NOTES_FILE is required}
prefix=${component:+$component-}v

semver_re="^${prefix//./\\.}(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$"
last=$(git tag --merged HEAD --list "${prefix}*" | grep -E "$semver_re" | sed "s/^${prefix}//" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n1 || true)
last_tag=${last:+$prefix$last}

range=HEAD
[[ -n $last_tag ]] && range="$last_tag..HEAD"
# PATH_FILTER may hold several git pathspecs, including exclusions (". :!db").
pathspec=()
if [[ $path != . ]]; then read -ra parts <<<"$path"; pathspec=(-- "${parts[@]}"); fi

declare -a breaking=() features=() fixes=() perf=() refactors=() reverts=() deps=() other=()
bump=none
rank() { case $1 in major) echo 3 ;; minor) echo 2 ;; patch) echo 1 ;; *) echo 0 ;; esac; }
raise() { (($(rank "$1") > $(rank "$bump"))) && bump=$1; return 0; }

subject_re='^([a-z]+)(\(([^)]*)\))?(!)?: (.+)$'
while IFS=$'\x1f' read -r -d $'\x1e' sha subject body; do
  sha=${sha//[$'\n']/}
  [[ -z $sha ]] && continue
  type="" scope="" bang="" desc=$subject
  if [[ $subject =~ $subject_re ]]; then
    type=${BASH_REMATCH[1]} scope=${BASH_REMATCH[3]} bang=${BASH_REMATCH[4]} desc=${BASH_REMATCH[5]}
  elif [[ $subject =~ ^Revert\ \" ]]; then
    type=revert
  fi
  item="- ${scope:+**$scope:** }$desc"
  [[ $desc =~ \(#[0-9]+\)$ ]] || item+=" (${sha:0:7})"

  if [[ -n $bang ]] || grep -qE '^BREAKING[ -]CHANGE:' <<<"$body"; then
    breaking+=("$item"); raise major
  fi
  case $type in
    feat) features+=("$item"); raise minor ;;
    fix) if [[ $scope == deps ]]; then deps+=("$item"); else fixes+=("$item"); fi; raise patch ;;
    perf) perf+=("$item"); raise patch ;;
    refactor) refactors+=("$item"); raise patch ;;
    revert) reverts+=("$item"); raise patch ;;
    *) if [[ $scope == deps ]]; then deps+=("$item"); else other+=("$item"); fi ;;
  esac
done < <(git log --no-merges --format='%H%x1f%s%x1f%b%x1e' "$range" "${pathspec[@]}")

set_output previous-tag "$last_tag"
set_output bump "$bump"

if [[ $bump == none ]]; then
  set_output release false
  set_output version ""
  set_output tag ""
  notice "Nothing to release since ${last_tag:-the beginning} (no feat/fix/perf/refactor/revert or breaking commits)."
  exit 0
fi

if [[ -z $last ]]; then
  version=$initial
else
  IFS=. read -r major minor patch <<<"$last"
  if [[ $bump == major && $major == 0 ]]; then bump=minor; fi
  case $bump in
    major) version="$((major + 1)).0.0" ;;
    minor) version="$major.$((minor + 1)).0" ;;
    patch) version="$major.$minor.$((patch + 1))" ;;
  esac
fi
tag="$prefix$version"

section() {
  local title=$1; shift
  (($#)) || return 0
  printf '### %s\n\n' "$title"
  printf '%s\n' "$@"
  printf '\n'
}
if [[ -z $last_tag ]]; then
  # A repository's first release: its whole history isn't useful as release notes.
  printf 'First release.\n' >"$notes_file"
else {
  section "⚠️ Breaking changes" "${breaking[@]}"
  section "Features" "${features[@]}"
  section "Fixes" "${fixes[@]}"
  section "Performance" "${perf[@]}"
  section "Refactors" "${refactors[@]}"
  section "Reverts" "${reverts[@]}"
  section "Dependencies" "${deps[@]}"
  section "Other changes" "${other[@]}"
  if [[ -n ${REPO_URL:-} ]]; then
    printf '**Full changelog:** %s/compare/%s...%s\n' "$REPO_URL" "$last_tag" "$tag"
  fi
} >"$notes_file"; fi

set_output release true
set_output version "$version"
set_output tag "$tag"
notice "Next release: $tag ($bump, previous: ${last_tag:-none})"
