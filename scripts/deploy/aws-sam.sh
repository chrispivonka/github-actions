#!/usr/bin/env bash
# Deploy target aws-sam (scripts/deploy/targets.yml): `sam build`, then
# `sam deploy --resolve-s3`, then reads the stack's outputs.
#
# Environment: DEPLOYMENT, ENVIRONMENT, AWS credentials.
# Outputs: url, outputs (the stack's outputs as JSON). Runs in the deployment's path.
here=$(dirname "${BASH_SOURCE[0]}")
source "$here/../lib.sh"
# shellcheck source=scripts/deploy/aws.sh
source "$here/aws.sh"

template=$(opt template)
config=()
if [[ -n $(opt config-env) ]]; then config=(--config-env "$(opt config-env)"); fi
sam --version
group "sam build"
sam build --template-file "$template" --cached --parallel "${config[@]}"
endgroup

stack=$(opt stack-name)
if [[ -z $stack ]] && ! grep -qs 'stack_name' samconfig.toml; then stack=$(default_stack_name); fi
read -ra caps <<<"$(opt capabilities)"
args=(--no-confirm-changeset --no-fail-on-empty-changeset --resolve-s3 --capabilities "${caps[@]}" "${stack_tags[@]}")
if [[ -n $stack ]]; then args+=(--stack-name "$stack"); fi
parameter_overrides parameter-overrides
if ((${#overrides[@]})); then args+=(--parameter-overrides "${overrides[@]}"); fi
group "sam deploy"
sam deploy "${args[@]}" "${config[@]}"
endgroup

stack=${stack:-$(sed -nE 's/^[[:space:]]*stack_name[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' samconfig.toml | head -n1)}
outputs=$(stack_outputs "$stack")
url=$(opt url)
if [[ -z $url && -n $(opt url-output) ]]; then url=$(jq -r --arg k "$(opt url-output)" '.[$k] // empty' <<<"$outputs"); fi
set_output url "$url"
set_output outputs "$outputs"
