#!/usr/bin/env bash
# Rust checks for one Cargo workspace or standalone crate. Runs in its directory, with the
# toolchain the repository pins (rust-toolchain.toml or rust-toolchain), else stable.
#
#   rust-checks.sh toolchain   install that toolchain with the rustfmt and clippy components
#   rust-checks.sh             run the checks
#
# Environment:
#   RUST_CHECKS  which checks to run, in order (default "fmt clippy test"):
#                fmt     cargo fmt --check
#                clippy  cargo clippy on every target, warnings as errors
#                test    cargo test
#                build   cargo build --release (the shipped binaries)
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
    build) cargo build "${workspace[@]}" --release "${locked[@]}" ;;
    *) die "unknown Rust check \"$check\" (use fmt, clippy, test, build)" ;;
  esac
done
