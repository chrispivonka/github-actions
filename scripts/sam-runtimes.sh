#!/usr/bin/env bash
# Reads a SAM/CloudFormation template and reports which language toolchains `sam build`
# will need, so the workflow installs exactly those.
#
# Environment: TEMPLATE — path to the template.
# Outputs: python (e.g. "3.13" or ""), node (e.g. "22" or ""), go ("true"/"false")
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

template=${TEMPLATE:?}
[[ -f $template ]] || die "Template not found: $template"

python=$(grep -oE 'python3\.[0-9]+' "$template" | sed 's/^python//' | sort -t. -k2,2n | tail -n1 || true)
node=$(grep -oE 'nodejs[0-9]+\.x' "$template" | grep -oE '[0-9]+' | sort -n | tail -n1 || true)
go=false
grep -qE 'BuildMethod:[[:space:]]*go|Runtime:[[:space:]]*go1\.x' "$template" && go=true

set_output python "$python"
set_output node "$node"
set_output go "$go"
log "runtimes: python=${python:-none} node=${node:-none} go=$go"
