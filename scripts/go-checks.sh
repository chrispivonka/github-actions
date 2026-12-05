#!/usr/bin/env bash
# Go module checks: gofmt, go vet, go test with the race detector.
# golangci-lint runs separately (as its own action) when the module has a config file.
# Working directory: the module.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

failed=()
group "gofmt"
unformatted=$(gofmt -l . 2>&1 || true)
endgroup
if [[ -n $unformatted ]]; then
  while IFS= read -r f; do error "not gofmt-formatted: $f"; done <<<"$unformatted"
  failed+=(gofmt)
fi

group "go vet"
go vet ./... || failed+=("go vet")
endgroup

group "go test"
go test -race -count=1 ./... || failed+=("go test")
endgroup

if ((${#failed[@]})); then die "Failed: ${failed[*]}"; fi
