#!/usr/bin/env bash
# Installs a pinned, checksum-verified CLI tool into $RUNNER_TOOL_CACHE/gha-toolkit/bin
# and puts that directory on PATH for later steps.
#
# Usage: install-tool.sh <actionlint|gitleaks|osv-scanner|hadolint|cargo-llvm-cov>...
#
# Versions and SHA-256 sums live in the table below and nowhere else. To bump one, change
# the version, take the sum from the tool's published checksums file for the linux x86-64
# asset, and run scripts/tests/run.sh. Python and Node CLIs (zizmor, cfn-lint, ruff, lhci,
# vercel) are pinned in scripts/tool-versions.env and run through uvx or npx instead.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# name|version|url|sha256|archive member to extract ('' when the download is the binary)
TOOLS=$(cat <<'EOF'
actionlint|1.7.12|https://github.com/rhysd/actionlint/releases/download/v1.7.12/actionlint_1.7.12_linux_amd64.tar.gz|8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8|actionlint
gitleaks|8.30.1|https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz|551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb|gitleaks
osv-scanner|2.7.1|https://github.com/google/osv-scanner/releases/download/v2.7.1/osv-scanner_linux_amd64|fb7dab19a8bd9bbe5c3189f09d4b7ee1820c9553a23bac202648a56efd2f6ee8|
hadolint|2.15.1|https://github.com/hadolint/hadolint/releases/download/v2.15.1/hadolint-linux-x86_64|c7187db94eeeeca956519a6af171adc31453941a1e777961f6e680f697c8c507|
cargo-llvm-cov|0.9.3|https://github.com/taiki-e/cargo-llvm-cov/releases/download/v0.9.3/cargo-llvm-cov-x86_64-unknown-linux-gnu.tar.gz|101c2f4e78b964ee777cec857550d8d55d317547d9b7cc9aaff2245bd2046e17|cargo-llvm-cov
EOF
)

[[ $# -gt 0 ]] || die "usage: install-tool.sh <tool>..."
[[ $(uname -s)-$(uname -m) == Linux-x86_64 ]] || die "install-tool.sh supports linux x86-64 runners only"

bin_dir="${RUNNER_TOOL_CACHE:-${RUNNER_TEMP:-/tmp}}/gha-toolkit/bin"
mkdir -p "$bin_dir"

for want in "$@"; do
  line=$(grep -E "^${want}\|" <<<"$TOOLS" || true)
  [[ -n $line ]] || die "unknown tool '$want' (known: $(cut -d'|' -f1 <<<"$TOOLS" | xargs))"
  IFS='|' read -r name version url sha member <<<"$line"
  stamp="$bin_dir/.$name-$version"
  if [[ -x $bin_dir/$name && -f $stamp ]]; then
    log "$name $version already installed"
    continue
  fi
  tmp=$(mktemp -d)
  curl --fail --silent --show-error --location --retry 3 --output "$tmp/download" "$url"
  echo "$sha  $tmp/download" | sha256sum --check --quiet - || die "checksum mismatch for $name $version"
  if [[ -n $member ]]; then
    tar -xzf "$tmp/download" -C "$tmp" "$member"
    install -m 0755 "$tmp/$member" "$bin_dir/$name"
  else
    install -m 0755 "$tmp/download" "$bin_dir/$name"
  fi
  rm -rf "$tmp"
  touch "$stamp"
  log "installed $name $version"
done

if [[ -n ${GITHUB_PATH:-} ]]; then echo "$bin_dir" >>"$GITHUB_PATH"; fi
