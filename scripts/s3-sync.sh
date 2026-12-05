#!/usr/bin/env bash
# Uploads a built static site to S3 with cache headers that are safe for CloudFront:
#   - fingerprinted assets (IMMUTABLE_PATTERNS) are cached for a year and never revalidated;
#   - everything else (HTML, feeds, manifests, unhashed files) is revalidated every time.
# Files no longer in the build are deleted last, after the new site is fully in place.
#
# Environment:
#   SITE_DIR            directory to upload
#   BUCKET              S3 bucket name
#   PREFIX              optional key prefix inside the bucket (no leading or trailing slash)
#   IMMUTABLE_PATTERNS  space-separated globs relative to SITE_DIR (e.g. "assets/* _astro/*")
#   ASSET_CACHE         Cache-Control for immutable assets
#   DEFAULT_CACHE       Cache-Control for everything else
#   DELETE              "true" to remove files that are no longer part of the site
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

site=${SITE_DIR:?}
bucket=${BUCKET:?}
dest="s3://$bucket/${PREFIX:+$PREFIX/}"
[[ -d $site ]] || die "Build output '$site' doesn't exist. Set output-dir to where the build writes files."

includes=()
for p in $(words "${IMMUTABLE_PATTERNS:-}"); do includes+=(--include "$p"); done

if ((${#includes[@]})); then
  group "Upload fingerprinted assets (immutable)"
  aws s3 sync "$site" "$dest" --no-progress --only-show-errors --exclude '*' "${includes[@]}" \
    --cache-control "${ASSET_CACHE:-public, max-age=31536000, immutable}"
  endgroup
fi

excludes=()
for p in $(words "${IMMUTABLE_PATTERNS:-}"); do excludes+=(--exclude "$p"); done
group "Upload pages and other files (revalidate)"
aws s3 sync "$site" "$dest" --no-progress --only-show-errors "${excludes[@]}" \
  --cache-control "${DEFAULT_CACHE:-public, max-age=0, must-revalidate}"
endgroup

if [[ ${DELETE:-true} == true ]]; then
  group "Remove files that are no longer part of the site"
  aws s3 sync "$site" "$dest" --no-progress --only-show-errors --delete --size-only
  endgroup
fi
