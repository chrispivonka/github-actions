#!/usr/bin/env bash
# Works out how to set up a project directory: which toolchains it needs, which version
# files pin them, which package manager owns the lockfile, and how to install.
# Used by actions/setup-project; prints step outputs.
#
# Arguments: DIR [NODE PYTHON GO RUBY] — each toggle is auto|true|false (default auto)
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

dir=${1:-.}
want_node=${2:-auto} want_python=${3:-auto} want_go=${4:-auto} want_ruby=${5:-auto}
[[ -d $dir ]] || die "Directory not found: $dir"

on() { [[ $1 == true || ($1 == auto && $2 == yes) ]]; }
first_file() { local f; for f in "$@"; do [[ -f $f ]] && { printf '%s' "$f"; return 0; }; done; return 1; }

# mise_version DIR TOOL... — the version a mise config file in DIR (mise.toml, .mise.toml,
# .config/mise.toml or mise/config.toml) pins for the first TOOL name it lists under [tools].
# Accepts `node = "26"`, `node = ["26", "24"]` (the first wins) and `node = { version = "26" }`;
# "prefix:26" pins "26". Prints nothing when no config names the tool.
mise_version() {
  local d=$1 f; shift
  for f in "$d/mise.toml" "$d/.mise.toml" "$d/.config/mise.toml" "$d/mise/config.toml"; do
    [[ -f $f ]] || continue
    python3 -I - "$f" "$@" <<'PY' && return 0
import sys, tomllib
with open(sys.argv[1], "rb") as fh:
    tools = tomllib.load(fh).get("tools", {})
for name in sys.argv[2:]:
    v = tools.get(name)
    if isinstance(v, list):
        v = v[0] if v else None
    if isinstance(v, dict):
        v = v.get("version")
    if isinstance(v, (str, int, float)) and str(v):
        v = str(v)
        print(v.removeprefix("prefix:"))
        sys.exit(0)
sys.exit(1)
PY
  done
  return 1
}

# --- Node -----------------------------------------------------------------------------
node=false pm="" lock="" lockdir="" run="" exec="" node_file="" node_version=""
pm_file="" pm_version="" bun_file="" bun_version="" pnpm_version=""
if on "$want_node" "$([[ -f $dir/package.json ]] && echo yes)"; then
  node=true
  for candidate in "$dir" .; do
    if lock=$(first_file "$candidate/bun.lock" "$candidate/bun.lockb" "$candidate/pnpm-lock.yaml" \
      "$candidate/yarn.lock" "$candidate/package-lock.json" "$candidate/npm-shrinkwrap.json"); then
      lockdir=$candidate; break
    fi
  done
  case ${lock##*/} in
    bun.lock | bun.lockb) pm=bun run="bun run" exec="bunx" ;;
    pnpm-lock.yaml) pm=pnpm run="pnpm run" exec="pnpm exec" ;;
    package-lock.json | npm-shrinkwrap.json) pm=npm run="npm run" exec="npx --no-install" ;;
    yarn.lock) die "Yarn isn't supported yet. Add it to actions/setup-project (see docs/maintaining.md) or switch to npm, pnpm or bun." ;;
    *) die "No lockfile for $dir. Commit one (npm install / pnpm install / bun install) so installs are reproducible." ;;
  esac

  # The nearest pin wins: the project directory, then the repository root; in each, a mise
  # config first, then .nvmrc / .node-version. engines.node and friends come last.
  for candidate in "$dir" .; do
    if node_version=$(mise_version "$candidate" node nodejs core:node); then
      [[ $node_version == lts ]] && node_version="lts/*"
      break
    fi
    if node_file=$(first_file "$candidate/.nvmrc" "$candidate/.node-version"); then break; fi
    [[ $candidate == . ]] && break
  done
  if [[ -n $node_version || -n $node_file ]]; then :
  elif jq -e '.engines.node // .volta.node // .devEngines.runtime // empty' "$dir/package.json" >/dev/null 2>&1; then
    node_file="$dir/package.json"
  else
    node_file="" node_version="lts/*"
    warn "No Node version pinned for $dir (mise.toml, .nvmrc, .node-version or engines.node); using the latest LTS."
  fi

  # packageManager ("pnpm@10.4.1+sha512...") in the project's or the root package.json.
  pm_file=""
  for f in "$dir/package.json" ./package.json; do
    package_manager=$(jq -r '.packageManager // empty' "$f" 2>/dev/null || true)
    if [[ $package_manager == "$pm@"* ]]; then pm_file=$f; break; fi
  done
  pm_version=""
  if [[ -n $pm_file ]]; then pm_version=${package_manager#"$pm"@}; pm_version=${pm_version%%+*}; fi
  # packageManager first, then mise configs (project directory, then root), then .bun-version.
  mise_pm() { mise_version "$dir" "$@" || { [[ $dir != . ]] && mise_version . "$@"; }; }
  if [[ $pm == bun ]]; then
    if [[ -n $pm_version ]]; then bun_version=$pm_version
    elif bun_version=$(mise_pm bun core:bun); then :
    else
      bun_file=$(first_file "$dir/.bun-version" ./.bun-version || true)
      [[ -z $bun_file ]] && bun_version=latest && warn "No Bun version pinned (packageManager, mise.toml or .bun-version); using the latest."
    fi
  fi
  if [[ $pm == pnpm && -z $pm_file ]]; then
    if ! pnpm_version=$(mise_pm pnpm npm:pnpm aqua:pnpm/pnpm); then
      pnpm_version=latest
      warn "No pnpm version pinned (packageManager in package.json or mise.toml); using the latest."
    fi
  fi
fi

# --- Python ---------------------------------------------------------------------------
python=false python_lock=""
has_python=$([[ -f $dir/pyproject.toml || -f $dir/uv.lock || -f $dir/requirements.txt ]] && echo yes || true)
if on "$want_python" "$has_python"; then
  python=true
  if [[ -f $dir/uv.lock ]]; then python_lock="$dir/uv.lock"
  elif [[ -f $dir/requirements.txt ]]; then python_lock="$dir/requirements*.txt"
    warn "$dir has no uv.lock; installing from requirements files. Run 'uv lock' to pin the full dependency tree."
  else
    die "$dir has a pyproject.toml but no uv.lock. Run 'uv lock' and commit it."
  fi
fi

# --- Go and Ruby ----------------------------------------------------------------------
go=false
on "$want_go" "$([[ -f $dir/go.mod ]] && echo yes)" && go=true
ruby=false
on "$want_ruby" "$([[ -f $dir/Gemfile ]] && echo yes)" && ruby=true

for kv in "node=$node" "pm=$pm" "lockdir=$lockdir" "run=$run" "exec=$exec" "node-version-file=$node_file" \
  "node-version=$node_version" "pm-file=${pm_file:-}" "bun-version=$bun_version" "bun-version-file=$bun_file" \
  "pnpm-version=$pnpm_version" \
  "lockfile=$lock" "python=$python" "python-lock=$python_lock" "go=$go" "ruby=$ruby"; do
  set_output "${kv%%=*}" "${kv#*=}"
done
log "setup for $dir: node=$node${pm:+ ($pm)} python=$python go=$go ruby=$ruby"
