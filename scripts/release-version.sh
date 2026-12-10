#!/usr/bin/env bash
# Tells a deployment which release it's shipping: sets RELEASE_TAG and RELEASE_VERSION for the
# steps after it (build, deploy, post-deploy), so an app can stamp its real version at build time
# instead of the one in its package file.
#
# Environment:
#   RELEASES  the release job's releases output: JSON list of {component, tag, version}
#   NAME      the deployment's name; a release whose component matches it wins, then the
#             repository's single unnamed release
#   REF       the ref being deployed; a manual run of a release tag (v1.2.3, www-v1.2.3) gives its
#             version when RELEASES is empty
# Sets nothing for a preview or any deploy that isn't a release.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

releases=${RELEASES:-}
[[ -n $releases && $releases != null ]] || releases='[]'
release=$(jq -c --arg name "${NAME:-}" '
  (map(select(.component == $name)) | first) // (map(select((.component // "") == "")) | first)
  // (if length == 1 then .[0] else empty end)' <<<"$releases")

if [[ -n $release ]]; then
  tag=$(jq -r .tag <<<"$release") version=$(jq -r .version <<<"$release")
elif [[ ${REF:-} =~ ^([A-Za-z0-9._-]+-)?v[0-9]+\.[0-9]+\.[0-9]+ ]]; then
  tag=$REF version=${REF##*v}
else
  log "Not a release deploy; RELEASE_TAG and RELEASE_VERSION are not set."
  exit 0
fi
set_env RELEASE_TAG "$tag"
set_env RELEASE_VERSION "$version"
notice "Deploying ${NAME:+$NAME }$tag (RELEASE_VERSION=$version)."
