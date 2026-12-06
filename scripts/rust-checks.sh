#!/usr/bin/env bash
# Rust checks for one Cargo workspace or standalone crate. Runs in its directory, with the
# toolchain the repository pins (rust-toolchain.toml or rust-toolchain), else stable.
#
#   rust-checks.sh toolchain   install that toolchain with rustfmt and clippy (and, for the
#                              coverage check, llvm-tools and cargo-llvm-cov)
#   rust-checks.sh             run the checks
#
# Environment:
#   RUST_CHECKS    which checks to run, in order (default "fmt clippy test"):
#                  fmt       cargo fmt --check
#                  clippy    cargo clippy on every target, warnings as errors
#                  test      cargo test
#                  coverage  cargo test under cargo-llvm-cov, failing below RUST_COVERAGE
#                            (instead of test: it runs the same tests)
#                  build     cargo build --release (the shipped binaries)
#   RUST_COVERAGE  minimum line, function and region coverage in percent (default 100)
# Every cargo command uses --locked when Cargo.lock is committed, so CI never changes it.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

if [[ ${1:-} == toolchain ]]; then
  # With a pinned toolchain file, `rustup toolchain install` installs exactly that one.
  if [[ -f rust-toolchain.toml || -f rust-toolchain ]]; then
    rustup toolchain install
  else
    rustup toolchain install stable --profile minimal
    rustup default stable
  fi
  rustup component add rustfmt clippy
  if [[ " ${RUST_CHECKS:-} " == *" coverage "* ]]; then
    rustup component add llvm-tools-preview
    command -v cargo-llvm-cov >/dev/null || "$(dirname "${BASH_SOURCE[0]}")/install-tool.sh" cargo-llvm-cov
  fi
  rustc --version
  exit 0
fi

locked=()
[[ -f Cargo.lock ]] && locked=(--locked)
workspace=(--workspace)
grep -qE '^\[workspace\]' Cargo.toml || workspace=()

for check in ${RUST_CHECKS:-fmt clippy test}; do
  log "cargo $check"
  case $check in
    fmt) cargo fmt --all --check ;;
    clippy) cargo clippy "${workspace[@]}" --all-targets "${locked[@]}" -- -D warnings ;;
    test) cargo test "${workspace[@]}" "${locked[@]}" ;;
    coverage)
      command -v cargo-llvm-cov >/dev/null || die "the coverage check needs cargo-llvm-cov (cargo install cargo-llvm-cov)"
      min=${RUST_COVERAGE:-100}
      cargo llvm-cov "${workspace[@]}" "${locked[@]}" \
        --fail-under-lines "$min" --fail-under-functions "$min" --fail-under-regions "$min" \
        --show-missing-lines
      {
        echo "**Rust coverage** (minimum $min%)"
        echo '```'
        cargo llvm-cov report --summary-only
        echo '```'
      } >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
      ;;
    build) cargo build "${workspace[@]}" --release "${locked[@]}" ;;
    *) die "unknown Rust check \"$check\" (use fmt, clippy, test, coverage, build)" ;;
  esac
done
