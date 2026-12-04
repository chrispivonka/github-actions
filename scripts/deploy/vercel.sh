#!/usr/bin/env bash
# Deploy target vercel (scripts/deploy/targets.yml): copies sync-env into the Vercel project,
# then `vercel pull` → `vercel build` → `vercel deploy --prebuilt`. Previews get their own URL.
#
# Environment: DEPLOYMENT, STAGE, VARS_JSON (to tell variables from secrets when syncing),
# VERCEL_TOKEN, VERCEL_ORG_ID, VERCEL_PROJECT_ID. Outputs: url. Runs in the deployment's path.
here=$(dirname "${BASH_SOURCE[0]}")
source "$here/../lib.sh"
source "$here/../tool-versions.env"

if [[ -n $(opt project-id) ]]; then export VERCEL_PROJECT_ID; VERCEL_PROJECT_ID=$(opt project-id); fi
[[ -n ${VERCEL_ORG_ID:-} && -n ${VERCEL_PROJECT_ID:-} ]] || die "Set the environment variables VERCEL_ORG_ID and VERCEL_PROJECT_ID (or the project-id option)."
if [[ ${STAGE:?} == preview ]]; then target=preview prod=(); else target=production prod=(--prod); fi

if [[ -n $(opt sync-env) ]]; then
  NAMES=$(opt sync-env) TARGET=$target "$here/../sync-vercel-env.sh"
fi
vercel() { npx --yes "vercel@$VERCEL_VERSION" "$@" --token "${VERCEL_TOKEN:?}"; }
vercel pull --yes --environment="$target"
vercel build "${prod[@]}"
deployment=$(vercel deploy --prebuilt "${prod[@]}" | tail -n1)
notice "Deployed $deployment"
url=$(opt url)
if [[ $target == preview || -z $url ]]; then url=$deployment; fi
set_output url "$url"
