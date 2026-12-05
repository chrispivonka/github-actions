#!/usr/bin/env bash
# Deploy target script (scripts/deploy/targets.yml): runs the repository's own deploy
# command. The command may write the deployed URL to the file named by $DEPLOY_URL_FILE.
#
# Environment: DEPLOYMENT, plus whatever the command needs. Outputs: url.
# Runs in the deployment's path.
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

expose_neon
export DEPLOY_URL_FILE="${RUNNER_TEMP:-/tmp}/deploy-url"
: >"$DEPLOY_URL_FILE"
bash -euo pipefail -c "$(opt command)"
url=$(head -n1 "$DEPLOY_URL_FILE")
set_output url "${url:-$(opt url)}"
