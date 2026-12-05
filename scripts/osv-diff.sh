#!/usr/bin/env bash
# Dependency vulnerability check with OSV-Scanner across every lockfile in the repo.
#
# Pull requests fail only on vulnerabilities the PR *introduces* at or above
# THRESHOLD (CVSS score), so an old advisory never blocks unrelated work. Pushes to the
# default branch report what's outstanding without failing.
#
# Environment:
#   BASE_SHA   base commit on pull requests (empty on push)
#   THRESHOLD  minimum CVSS score that fails a PR (default 7.0 = high)
# Repo config is respected: osv-scanner.toml in any scanned directory.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

threshold=${THRESHOLD:-7.0}
tmp=$(mktemp -d)

scan() { # scan DIR OUT — 0 = scanned, 2 = nothing to scan
  local code=0
  osv-scanner scan source --recursive --allow-no-lockfiles --format json --output-file "$2" "$1" >/dev/null 2>"$tmp/stderr" || code=$?
  case $code in
    0 | 1) return 0 ;;
    128) return 2 ;;
    *) cat "$tmp/stderr" >&2; die "osv-scanner exited with $code" ;;
  esac
}

# One line per (advisory, package): "id|ecosystem/package|severity"
flatten() {
  jq -r '[.results[]?.packages[]? | . as $p | $p.groups[]? |
    "\(.ids[0])|\($p.package.ecosystem)/\($p.package.name)|\(.max_severity // "")"] | unique[]' "$1"
}

if ! scan . "$tmp/head.json" || [[ ! -s $tmp/head.json ]]; then
  notice "No lockfiles to scan."
  exit 0
fi
flatten "$tmp/head.json" >"$tmp/head.txt"

if [[ -z ${BASE_SHA:-} ]]; then
  n=$(wc -l <"$tmp/head.txt" | tr -d ' ')
  if ((n > 0)); then
    warn "$n known vulnerabilities in dependencies (not blocking on pushes). Details in the job summary."
    summary "### Known dependency vulnerabilities"
    summary ""
    summary "| Advisory | Package | Severity |"
    summary "|---|---|---|"
    while IFS='|' read -r id pkg sev; do summary "| $id | $pkg | ${sev:-unknown} |"; done <"$tmp/head.txt"
  else
    notice "No known vulnerabilities in dependencies."
  fi
  exit 0
fi

git worktree add --quiet --detach "$tmp/base" "$BASE_SHA"
if scan "$tmp/base" "$tmp/base.json" && [[ -s $tmp/base.json ]]; then
  flatten "$tmp/base.json" | cut -d'|' -f1,2 | sort -u >"$tmp/base-keys.txt"
else
  : >"$tmp/base-keys.txt"
fi
git worktree remove --force "$tmp/base"

new=$(while IFS= read -r line; do
  key=$(cut -d'|' -f1,2 <<<"$line")
  grep -qxF "$key" "$tmp/base-keys.txt" || printf '%s\n' "$line"
done <"$tmp/head.txt")

if [[ -z $new ]]; then
  notice "This PR adds no known vulnerabilities."
  exit 0
fi

blocking=0
summary "### Vulnerabilities this PR introduces"
summary ""
summary "| Advisory | Package | Severity | Blocks merge |"
summary "|---|---|---|---|"
while IFS='|' read -r id pkg sev; do
  blocks=no
  if [[ -n $sev ]] && awk -v s="$sev" -v t="$threshold" 'BEGIN { exit !(s + 0 >= t + 0) }'; then
    blocks=yes; blocking=$((blocking + 1))
    error "$id in $pkg (severity $sev) — https://osv.dev/$id"
  else
    warn "$id in $pkg (severity ${sev:-unknown}) — https://osv.dev/$id"
  fi
  summary "| [$id](https://osv.dev/$id) | $pkg | ${sev:-unknown} | $blocks |"
done <<<"$new"

if ((blocking)); then
  die "$blocking new vulnerabilities at or above severity $threshold. Upgrade the package, or record an accepted risk in osv-scanner.toml."
fi
