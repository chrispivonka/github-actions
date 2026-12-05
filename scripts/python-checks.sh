#!/usr/bin/env bash
# Python project checks, using the project's own tool versions when it pins them:
#   ruff format --check, ruff check            always
#   mypy                                       when the project configures it
#   pytest                                     when the project has tests
#
# Environment: RUFF_VERSION — fallback when ruff isn't a project dependency.
# Working directory: the project (setup-project already ran `uv sync`).
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

in_env() { uv run --no-sync "$1" --version >/dev/null 2>&1; }
failed=()
step() {
  local name=$1; shift
  group "$name"
  if "$@"; then endgroup; else endgroup; error "$name failed"; failed+=("$name"); fi
}

if in_env ruff; then ruff=(uv run --no-sync ruff); else ruff=(uvx "ruff@${RUFF_VERSION:?}"); fi
step "ruff format --check" "${ruff[@]}" format --check .
step "ruff check" "${ruff[@]}" check --output-format=github .

# mypy exits with an error when there's nothing to check, so a project without Python files
# yet (only tooling config) skips it.
has_py=$(git ls-files -- '*.py' '*.pyi' 2>/dev/null | head -n1)
if [[ -n $has_py ]] && { [[ -f mypy.ini || -f .mypy.ini ]] || grep -qs '^\[tool\.mypy\]' pyproject.toml || grep -qs '^\[mypy' setup.cfg; }; then
  # The project's own `files` setting decides what mypy checks; otherwise everything.
  targets=(.)
  if grep -qsE '^[[:space:]]*files[[:space:]]*=' mypy.ini .mypy.ini setup.cfg ||
    awk '/^\[tool\.mypy\]/ { on = 1; next } /^\[/ { on = 0 } on && /^[[:space:]]*files[[:space:]]*=/ { found = 1 } END { exit !found }' pyproject.toml 2>/dev/null; then
    targets=()
  fi
  if in_env mypy; then step "mypy" uv run --no-sync mypy "${targets[@]}"; else warn "mypy is configured but not installed; add it to the dev dependencies"; fi
fi

if [[ -d tests || -d test ]] || grep -qs '^\[tool\.pytest' pyproject.toml || [[ -f pytest.ini ]]; then
  if in_env pytest; then
    group "pytest"
    set +e; uv run --no-sync pytest; code=$?; set -e
    endgroup
    # 5 = no tests collected; not a failure for a project that hasn't written any yet.
    if [[ $code -ne 0 && $code -ne 5 ]]; then error "pytest failed"; failed+=(pytest); fi
  else
    warn "tests exist but pytest isn't installed; add it to the dev dependencies"
  fi
fi

if ((${#failed[@]})); then die "Failed: ${failed[*]}"; fi
