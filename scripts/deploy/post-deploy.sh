#!/usr/bin/env bash
# Runs a deployment's post-deploy commands (smoke tests, extra publishing) in its path.
#
# Environment: DEPLOYMENT, STAGE (preview or production), DEPLOY_URL, STACK_OUTPUTS, and the
# preview's NEON_* values.
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

expose_neon
bash -euo pipefail -c "$(opt post-deploy)"
