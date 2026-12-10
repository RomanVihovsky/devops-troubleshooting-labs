# shellcheck shell=bash disable=SC2034
# Shared helpers for ./lab and the scenario scripts (setup/verify/solve), same contract as the sibling labs.
# Everything runs on the HOST (Linux, or Git Bash on Windows); Azure is reached only through az (lib/az.sh).

LAB_DIR="${LAB_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SCEN_DIR="$LAB_DIR/scenarios"
LEARN_DIR="$LAB_DIR/learn"
STATE_DIR="$LAB_DIR/.state"
CACHE_DIR="$LAB_DIR/cache"
WS="$LAB_DIR/workspace"          # the course repo clone (Azure Repos azlab-platform)
# shellcheck source=versions.env source-path=SCRIPTDIR/..
source "$LAB_DIR/versions.env"

mkdir -p "$STATE_DIR"

# ---------------------------------------------------------------- output ----
if [ -t 1 ]; then
  C_R=$'\e[31m' C_G=$'\e[32m' C_Y=$'\e[33m' C_B=$'\e[34m' C_C=$'\e[36m' C_BOLD=$'\e[1m' C_0=$'\e[0m'
else
  C_R='' C_G='' C_Y='' C_B='' C_C='' C_BOLD='' C_0=''
fi
info() { echo "${C_B}==>${C_0} $*"; }
ok()   { echo "${C_G}✔${C_0} $*"; }
warn() { echo "${C_Y}!${C_0} $*" >&2; }
die()  { echo "${C_R}✘ $*${C_0}" >&2; exit 1; }

# md <file>: render the bit of markdown we use (headings, **bold**, `code`)
md() {
  sed -e "s/^#\{1,3\} \(.*\)/${C_BOLD}${C_C}\1${C_0}/" \
      -e "s/\*\*\([^*]*\)\*\*/${C_BOLD}\1${C_0}/g" \
      -e "s/\`\([^\`]*\)\`/${C_C}\1${C_0}/g" \
      -e '/^```/d' "$@"
}

# retry <timeout_s> <cmd...>   re-run cmd every 5s until it succeeds or time runs out (cloud pace)
retry() {
  local deadline=$((SECONDS + $1)); shift
  until "$@" >/dev/null 2>&1; do
    [ $SECONDS -ge $deadline ] && return 1
    sleep 5
  done
}

# confirm <question>: yes/no on a tty; LAB_YES=1 (or -y on the command line) answers yes
confirm() {
  local a
  [ -n "${LAB_YES:-}" ] && return 0
  [ -t 0 ] || die "$1 - needs confirmation: re-run with -y"
  read -r -p "$1 [y/N] " a
  [[ $a =~ ^[yY] ]]
}

# save / load small facts between setup and verify (kept in .state, never in the workspace)
remember() { printf '%s' "$2" > "$STATE_DIR/scenario.$1"; }
recall()   { cat "$STATE_DIR/scenario.$1" 2>/dev/null; }

# utc_in <hours>: an ISO-8601 UTC time N hours from now (negative = past); utc_now
utc_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
utc_in()  { date -u -d "$1 hours" +%Y-%m-%dT%H:%M:%SZ; }
dur()     { printf '%dm%02ds' $(( $1 / 60 )) $(( $1 % 60 )); }

# ---------------------------------------------------------------- checks ----
CHECKS_FAILED=0
check() {
  local desc=$1; shift
  if "$@" >/dev/null 2>&1; then
    echo "  ${C_G}✔${C_0} $desc"
  else
    echo "  ${C_R}✘${C_0} $desc"
    CHECKS_FAILED=$((CHECKS_FAILED + 1))
  fi
}
not() { ! "$@"; }
# check_eventually <timeout_s> <desc> <cmd...>: for eventually consistent Azure state (bounded wait)
check_eventually() {
  local t=$1 desc=$2; shift 2
  [ -n "${LAB_EXPECT_FAIL:-}" ] && t=10   # selftest: don't wait long for a known-broken state
  check "$desc" retry "$t" "$@"
}
verdict() {
  local t0 el=""
  t0=$(recall started)
  [ -n "$t0" ] && el=" (time since start: $(( ($(date +%s) - t0) / 60 )) min)"
  echo
  if [ "$CHECKS_FAILED" -eq 0 ]; then
    echo "${C_G}${C_BOLD}PASS${C_0} - done$el."
    return 0
  fi
  echo "${C_R}${C_BOLD}FAIL${C_0} - $CHECKS_FAILED check(s) failing$el. Keep digging (./lab hint)."
  return 1
}

# run_lab_script <script> <dir> [bash flags]: a scenario script in a NEW bash process with the libraries
# loaded (bash ignores `set -e` inside `if`/`||`, which would swallow a failing setup).
run_lab_script() {
  local script=$1 dir=$2 flags=${3:--euo pipefail}
  # shellcheck disable=SC2016,SC2086
  SCN="$(dirname "$(dirname "$script")")" LAB_DIR="$LAB_DIR" bash $flags -c '
    source "$LAB_DIR/lib/common.sh"; source "$LAB_DIR/lib/az.sh"; azlab_env
    cd "$2" && source "$1"' _ "$script" "$dir"
}
