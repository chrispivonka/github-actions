#!/usr/bin/env bash
# Deploy target aws-s3-site (scripts/deploy/targets.yml): deploys the site's CloudFormation
# stack if it has one, uploads the build to S3 with CloudFront-safe cache headers, and
# invalidates CloudFront.
#
# Environment: DEPLOYMENT, ENVIRONMENT, AWS credentials, and the environment's S3_BUCKET,
# CLOUDFRONT_DISTRIBUTION_ID, SITE_URL when not set as options or stack outputs.
# Outputs: url, outputs (the stack's outputs as JSON). Runs in the deployment's path.
here=$(dirname "${BASH_SOURCE[0]}")
source "$here/../lib.sh"
# shellcheck source=scripts/deploy/aws.sh
source "$here/aws.sh"

outputs='{}'
template=$(opt stack-template)
if [[ -n $template ]]; then
  stack=$(opt stack-name)
  stack=${stack:-$(default_stack_name)}
  parameter_overrides stack-parameters
  args=(--stack-name "$stack" --template-file "$template" --no-fail-on-empty-changeset
    --capabilities CAPABILITY_IAM CAPABILITY_NAMED_IAM CAPABILITY_AUTO_EXPAND "${stack_tags[@]}")
  if ((${#overrides[@]})); then args+=(--parameter-overrides "${overrides[@]}"); fi
  group "aws cloudformation deploy ($stack)"
  aws cloudformation deploy "${args[@]}"
  endgroup
  outputs=$(stack_outputs "$stack")
fi
out() { jq -r --arg k "$1" '.[$k] // empty' <<<"$outputs"; }

bucket=$(opt bucket)
bucket=${bucket:-${S3_BUCKET:-$(out BucketName)}}
distribution=$(opt distribution-id)
distribution=${distribution:-${CLOUDFRONT_DISTRIBUTION_ID:-$(out DistributionId)}}
url=$(opt url)
url=${url:-${SITE_URL:-$(out SiteUrl)}}
[[ -n $bucket ]] || die "No bucket: set the bucket option, the environment's S3_BUCKET, or a BucketName stack output."

SITE_DIR=$(opt output-dir) BUCKET=$bucket PREFIX=$(opt prefix) IMMUTABLE_PATTERNS=$(opt immutable-patterns) \
  ASSET_CACHE=$(opt asset-cache-control) DEFAULT_CACHE=$(opt default-cache-control) DELETE=$(opt delete) \
  "$here/../s3-sync.sh"

if [[ -n $distribution ]]; then
  read -ra paths <<<"$(opt invalidation-paths)"
  id=$(aws cloudfront create-invalidation --distribution-id "$distribution" --paths "${paths[@]}" --query Invalidation.Id --output text)
  notice "CloudFront invalidation $id started."
else
  warn "No CloudFront distribution configured; skipped invalidation."
fi
set_output url "$url"
set_output outputs "$outputs"
