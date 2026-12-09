#!/usr/bin/env bash
# Finds what a repository contains so ci.yml only runs the checks that apply.
#
# Environment:
#   EXCLUDE   newline-separated globs (matched against repo-relative paths) to ignore
#   BASE_SHA  on pull requests, the base commit; projects the PR didn't touch are skipped
#
# Outputs (JSON unless noted):
#   node, python, go, rust   arrays of {"dir": "..."} for affected projects (rust: Cargo
#                       workspace roots, and crates outside any workspace)
#   docker              array of {"file": "...", "context": "..."} for affected Dockerfiles
#   compose, shell, cloudformation   arrays of file paths (all of them, not only affected)
#   workflows           "true" when .github/workflows has files
#   summary             human-readable one-liner
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

mapfile -t excludes < <(words "${EXCLUDE:-}")
# Never treat vendored or generated trees as projects.
excludes+=("node_modules/*" "*/node_modules/*" "vendor/*" "*/vendor/*" ".aws-sam/*" "*/.aws-sam/*" "target/*" "*/target/*")

excluded() {
  local path=$1 pattern
  for pattern in "${excludes[@]}"; do
    # shellcheck disable=SC2053  # pattern match is intended
    [[ $path == $pattern || $path == "$pattern"/* ]] && return 0
  done
  return 1
}

mapfile -t all_files < <(git ls-files)
files=()
for f in "${all_files[@]}"; do excluded "$f" || files+=("$f"); done

dir_of() { local d; d=$(dirname "$1"); printf '%s' "${d:-.}"; }
has() { [[ -f $1 ]]; }

node_dirs=() python_dirs=() go_dirs=() cargo_tomls=() dockerfiles=() compose=() shell=() cfn=()
workflows=false

for f in "${files[@]}"; do
  base=${f##*/}
  case $base in
    package.json)
      d=$(dir_of "$f")
      for lock in package-lock.json npm-shrinkwrap.json bun.lock bun.lockb pnpm-lock.yaml yarn.lock; do
        if has "$d/$lock"; then node_dirs+=("$d"); break; fi
      done ;;
    pyproject.toml | requirements.txt) python_dirs+=("$(dir_of "$f")") ;;
    go.mod) go_dirs+=("$(dir_of "$f")") ;;
    Cargo.toml) cargo_tomls+=("$f") ;;
    Dockerfile | Dockerfile.* | *.Dockerfile | *.dockerfile)
      [[ $f == .devcontainer/* || $f == */.devcontainer/* ]] || dockerfiles+=("$f") ;;
    compose.yml | compose.yaml | compose.*.yml | compose.*.yaml | docker-compose.yml | docker-compose.yaml | docker-compose.*.yml | docker-compose.*.yaml)
      [[ $f == .devcontainer/* || $f == */.devcontainer/* ]] || compose+=("$f") ;;
    *.sh | *.bash) shell+=("$f") ;;
  esac
  case $f in
    .github/workflows/*.yml | .github/workflows/*.yaml) workflows=true ;;
    .github/*) ;;
    *.yml | *.yaml | *.template | *.json)
      if [[ $base != package*.json && $base != *lock* && $base != tsconfig*.json && $base != *compose*.y*ml ]] &&
        grep -qsE '^(AWSTemplateFormatVersion|Transform:[[:space:]]*(\[?[[:space:]]*)?AWS::Serverless|"AWSTemplateFormatVersion")' "$f"; then
        cfn+=("$f")
      fi ;;
  esac
done

# Extensionless executables with a shell shebang count as shell scripts too.
while IFS= read -r f; do
  [[ $f == *.* ]] && continue
  excluded "$f" && continue
  head -c 64 "$f" 2>/dev/null | head -n1 | grep -qE '^#!.*\b(ba)?sh\b' && shell+=("$f")
done < <(git ls-files -s | awk '$1 == "100755" { $1=$2=$3=""; sub(/^ +/, ""); print }')

# --- Pull requests: keep only the projects the change touches -------------------------
changed=()
if [[ -n ${BASE_SHA:-} ]]; then
  # --no-renames: names are all this needs (both sides of a move), and rename detection would
  # fetch file contents, which a partial clone of a private repository has no credentials for.
  mapfile -t changed < <(git diff --name-only --no-renames "$BASE_SHA" HEAD)
fi

project_dirs=()
for d in "${node_dirs[@]}" "${python_dirs[@]}" "${go_dirs[@]}"; do [[ $d != . ]] && project_dirs+=("$d"); done
for f in "${dockerfiles[@]}"; do d=$(dir_of "$f"); [[ $d != . ]] && project_dirs+=("$d"); done

under() { [[ $2 == . || $1 == "$2"/* ]]; }

# Rust: each Cargo workspace root, plus any crate that isn't inside a workspace (a workspace's
# member crates are checked through their workspace).
workspaces=() rust_dirs=()
for f in "${cargo_tomls[@]}"; do grep -qE '^\[workspace\]' "$f" && workspaces+=("$(dir_of "$f")"); done
for f in "${cargo_tomls[@]}"; do
  d=$(dir_of "$f") member=false
  for w in "${workspaces[@]}"; do
    if [[ $d != "$w" ]] && under "$d" "$w"; then member=true; break; fi
  done
  $member || rust_dirs+=("$d")
done
for d in "${rust_dirs[@]}"; do [[ $d != . ]] && project_dirs+=("$d"); done

# A change outside every sub-project (root config, lockfiles, CI files...) affects them all.
everything=true
if [[ -n ${BASE_SHA:-} ]]; then
  everything=false
  for c in "${changed[@]}"; do
    inside=false
    for d in "${project_dirs[@]}"; do if under "$c" "$d"; then inside=true; break; fi; done
    if ! $inside; then everything=true; break; fi
  done
fi

affected() {
  $everything && return 0
  local c
  for c in "${changed[@]}"; do under "$c" "$1" && return 0; done
  return 1
}

json_dirs() {
  local d
  # `if`, not `affected && printf`: an unaffected last entry would end the loop with status 1,
  # which pipefail turns into a failed assignment and set -e into a failed job.
  for d in "$@"; do if affected "$d"; then printf '%s\n' "$d"; fi; done | sort -u | jq -R . | jq -sc 'map({dir: .})'
}
json_list() { printf '%s\n' "$@" | sed '/^$/d' | sort -u | jq -R . | jq -sc .; }

node=$(json_dirs "${node_dirs[@]}")
python=$(json_dirs "${python_dirs[@]}")
go=$(json_dirs "${go_dirs[@]}")
rust=$(json_dirs "${rust_dirs[@]}")
docker=$(for f in "${dockerfiles[@]}"; do d=$(dir_of "$f"); if affected "$d"; then printf '%s\n' "$f"; fi; done |
  sort -u | jq -R . | jq -sc 'map({file: ., context: (split("/")[:-1] | join("/") | if . == "" then "." else . end)})')

set_output node "$node"
set_output python "$python"
set_output go "$go"
set_output rust "$rust"
set_output docker "$docker"
set_output compose "$(json_list "${compose[@]}")"
set_output shell "$(json_list "${shell[@]}")"
set_output cloudformation "$(json_list "${cfn[@]}")"
set_output workflows "$workflows"

count() { jq length <<<"$1"; }
line="node: $(count "$node"), python: $(count "$python"), go: $(count "$go"), rust: $(count "$rust"), docker: $(count "$docker"), compose: ${#compose[@]}, shell: ${#shell[@]}, cloudformation: ${#cfn[@]}, workflows: $workflows"
[[ -n ${BASE_SHA:-} ]] && ! $everything && line+=" (limited to what this PR touches)"
set_output summary "$line"
log "$line"
