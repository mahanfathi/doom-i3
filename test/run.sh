#!/usr/bin/env bash
# test/run.sh: run the spark-desktop test harness in Docker (host side).
#
# usage: test/run.sh [-o OUTDIR] [--lint-only|--scenario-only] [--rebuild] [--keep] [--shell] [--mod MOD]
#   -o OUTDIR         results directory (default: a new directory from mktemp -d)
#   --lint-only       run only test/lint.sh
#   --scenario-only   run only test/scenario.sh
#   --rebuild         rebuild the spark-desktop-test image first
#   --keep            keep the temporary repo copy (its path is printed)
#   --shell           open an interactive shell in the container instead (debugging)
#   --mod MOD         the scenario walks the keymap with MOD=super (default) or alt
#                     (the same as SPARK_TEST_MOD=MOD; lint checks both anyway)
#
# Everything runs on a temporary copy of the repo (without .git, backups/ and generated
# wallpapers), so this checkout is never modified. The container sees exactly three
# mounts: that copy (~/spark-desktop), a copy of the JetBrainsMono Nerd Font (read-only)
# and OUTDIR (/out). It gets no network and no access to the host's X server or $HOME.
# Exit status: 0 all passed, 1 lint failures, 2 scenario failures, 3 both, 4 harness error.

set -u -o pipefail

IMAGE="${SPARK_TEST_IMAGE:-spark-desktop-test}"   # another tag: a derived image to try out
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="" MODE=all REBUILD=0 KEEP=0 SHELL_MODE=0

usage() { sed -n '4,12s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; }
die() { printf 'run.sh: %s\n' "$*" >&2; exit 4; }
warn() { printf 'run.sh: warning: %s\n' "$*" >&2; }

while [ $# -gt 0 ]; do
  case "$1" in
    -o) [ $# -ge 2 ] || die "-o needs a directory"; OUT="$2"; shift 2 ;;
    --lint-only) MODE=lint; shift ;;
    --scenario-only) MODE=scenario; shift ;;
    --rebuild) REBUILD=1; shift ;;
    --keep) KEEP=1; shift ;;
    --shell) SHELL_MODE=1; shift ;;
    --mod) [ $# -ge 2 ] || die "--mod needs super or alt"; export SPARK_TEST_MOD="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 4 ;;
  esac
done
case "${SPARK_TEST_MOD:-super}" in
  super|alt) ;;
  *) die "SPARK_TEST_MOD (--mod) must be super or alt, not '$SPARK_TEST_MOD'" ;;
esac

if [ -t 1 ]; then
  C_RED=$'\e[31m' C_GREEN=$'\e[32m' C_YELLOW=$'\e[33m' C_BOLD=$'\e[1m' C_OFF=$'\e[0m'
else
  C_RED="" C_GREEN="" C_YELLOW="" C_BOLD="" C_OFF=""
fi
colorize() {  # colour the verdict word of PASS/FAIL/SKIP lines (unbuffered: output is live)
  sed -u -e "s/^PASS/${C_GREEN}PASS${C_OFF}/" -e "s/^FAIL/${C_RED}FAIL${C_OFF}/" \
         -e "s/^SKIP/${C_YELLOW}SKIP${C_OFF}/" -e "s/^== .*/${C_BOLD}&${C_OFF}/"
}

# ------------------------------------------------------------------ docker and the image
command -v docker >/dev/null 2>&1 || die "docker is not installed"
if ! docker_err=$(docker info 2>&1 >/dev/null); then
  case "$docker_err" in
    *ermission*) die "this shell may not use Docker (it predates joining the docker group).
Run it as:  sg docker -c '$0 $*'   (or log in again)" ;;
    *) die "the Docker daemon is not reachable: ${docker_err%%$'\n'*}" ;;
  esac
fi

# What the image is built from: the Dockerfile and the package names it installs (the same
# filter as the Dockerfile's), so editing a comment in packages.txt asks for no rebuild.
inputs_hash() {
  { cat "$REPO/test/Dockerfile"; grep -vE '^\s*(#|$)' "$REPO/packages.txt" | awk '{print $1}'; } |
    sha256sum | cut -c1-16
}
build_image() {
  # The Dockerfile only COPYs packages.txt, so the build context is a temp dir holding
  # just that (never the whole repo with backups/ and wallpapers).
  local ctx rc
  ctx="$(mktemp -d -t spark-desktop-build.XXXXXX)"
  cp "$REPO/packages.txt" "$ctx/"
  printf '%s\n' "${C_BOLD}building $IMAGE (apt installs every package; takes a few minutes)${C_OFF}"
  docker build -t "$IMAGE" --label "org.spark-desktop.inputs=$(inputs_hash)" \
    -f "$REPO/test/Dockerfile" "$ctx"
  rc=$?
  rm -rf "$ctx"
  return "$rc"
}
if [ "$REBUILD" = 1 ] || ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  build_image || die "docker build failed"
else
  label="$(docker image inspect -f '{{ index .Config.Labels "org.spark-desktop.inputs" }}' "$IMAGE" 2>/dev/null)"
  if [ -n "$label" ] && [ "$label" != "<no value>" ] && [ "$label" != "$(inputs_hash)" ]; then
    warn "test/Dockerfile or packages.txt changed since $IMAGE was built; use --rebuild"
  fi
fi

# ------------------------------------------------------------------ results dir
if [ -z "$OUT" ]; then
  OUT="$(mktemp -d -t spark-desktop-results.XXXXXX)" || die "mktemp failed"
fi
mkdir -p "$OUT" || die "cannot create $OUT"
OUT="$(cd "$OUT" && pwd)"
# Only ever clean a directory this script made: refuse a non-empty one without our marker.
if [ -n "$(ls -A "$OUT")" ] && [ ! -e "$OUT/.spark-desktop-test" ]; then
  die "$OUT is not empty and was not created by test/run.sh; give a new or empty directory"
fi
touch "$OUT/.spark-desktop-test"
case "$MODE" in
  all) rm -rf "$OUT/lint" "$OUT/shots" "$OUT/logs" "$OUT/scenario-summary.txt" ;;
  lint) rm -rf "$OUT/lint" ;;
  scenario) rm -rf "$OUT/shots" "$OUT/logs" "$OUT/scenario-summary.txt" ;;
esac

# ------------------------------------------------------------------ the repo copy
T="$(mktemp -d -t spark-desktop-test.XXXXXX)" || die "mktemp failed"
NAMES=()
# shellcheck disable=SC2317  # called by the EXIT trap
cleanup() {
  local n
  for n in "${NAMES[@]}"; do docker rm -f "$n" >/dev/null 2>&1; done
  # A container killed early (timeout, Ctrl+C) never handed the files back from its
  # tester user: do it with a throwaway root container, or they could not be deleted.
  if [ -n "$(find "$T" "$OUT" -xdev ! -uid "$(id -u)" -print -quit 2>/dev/null)" ]; then
    docker run --rm --network none --user 0:0 -v "$T:/t" -v "$OUT:/out" "$IMAGE" \
      chown -R "$(id -u):$(id -g)" /t /out >/dev/null 2>&1
  fi
  if [ "$KEEP" = 1 ]; then
    printf 'kept the repo copy: %s/repo\n' "$T"
  else
    rm -rf "$T"
  fi
}
trap cleanup EXIT
trap 'exit 4' INT TERM

mkdir -p "$T/repo" "$T/fonts"
excludes=(--exclude=./.git --exclude=./backups --exclude='./wallpapers/*.png' --exclude=./.harness)
case "$OUT/" in "$REPO"/*) excludes+=("--exclude=./${OUT#"$REPO"/}") ;; esac
tar -C "$REPO" "${excludes[@]}" -cf - . | tar -C "$T/repo" -xf - || die "copying the repo failed"

font_dir="${XDG_DATA_HOME:-$HOME/.local/share}/fonts/JetBrainsMonoNerdFont"
if [ -d "$font_dir" ]; then
  cp -a "$font_dir" "$T/fonts/"
else
  warn "no $font_dir: bar and menu icons will be missing from the screenshots"
fi
# ~/.tmux.conf (key bindings only, no secrets) feeds spark-keys' live tmux page.
if [ -f "$HOME/.tmux.conf" ]; then
  mkdir -p "$T/repo/.harness/home"
  cp "$HOME/.tmux.conf" "$T/repo/.harness/home/.tmux.conf"
fi
container_args() {  # container_args NAME → DARGS = `docker run` arguments up to the image
  # --user 0:0 only for entry.sh's first lines: it fixes the two directories Docker made
  # for the fonts mount, hands the repo copy and /out to tester (a uid the host user does
  # not have), then drops to tester for everything else, and afterwards gives both back
  # to SPARK_HOST_UID:SPARK_HOST_GID.
  NAMES+=("$1")
  DARGS=(run --rm --init --name "$1" --network none --shm-size 512m --user 0:0
         -e "SPARK_HOST_UID=$(id -u)" -e "SPARK_HOST_GID=$(id -g)" -e SPARK_TEST_MOD
         -v "$T/repo:/home/tester/spark-desktop"
         -v "$T/fonts:/home/tester/.local/share/fonts:ro"
         -v "$OUT:/out")
}
run_part() {  # run_part lint|scenario → run it in a fresh container, output shown live
  container_args "spark-desktop-$1-$$"
  timeout -k 20 1500 docker "${DARGS[@]}" "$IMAGE" /home/tester/spark-desktop/test/entry.sh "$1" 2>&1 |
    colorize
}

if [ "$SHELL_MODE" = 1 ]; then
  printf 'interactive container: repo copy at ~/spark-desktop, results at /out (%s)\n' "$OUT"
  container_args "spark-desktop-shell-$$"
  docker "${DARGS[@]}" -it "$IMAGE" /home/tester/spark-desktop/test/entry.sh shell
  exit $?
fi

# ------------------------------------------------------------------ run
printf '%s\n' "${C_BOLD}spark-desktop tests${C_OFF}: repo copy $T/repo -> results $OUT"
if [ "$MODE" != scenario ]; then
  printf '\n%s\n' "${C_BOLD}=== lint (test/lint.sh)${C_OFF}"
  run_part lint
fi
if [ "$MODE" != lint ]; then
  printf '\n%s\n' "${C_BOLD}=== scenario (test/scenario.sh)${C_OFF}"
  run_part scenario
fi

# ------------------------------------------------------------------ summary
status=0
printf '\n%s\n' "${C_BOLD}=== summary${C_OFF}  ($OUT)"
report() {  # report NAME SUMMARY-FILE TOTALS-REGEX BIT
  local name="$1" file="$2" totals_re="$3" bit="$4" totals fails
  if [ ! -f "$file" ] || ! totals="$(grep -E "$totals_re" "$file" | tail -n1)" || [ -z "$totals" ]; then
    printf '%s: %sdid not finish%s (no totals in %s)\n' "$name" "$C_RED" "$C_OFF" "$file"
    status=4
    return
  fi
  fails="$(grep -c '^FAIL' "$file")"
  printf '%s   (%s)\n' "$totals" "${file#"$OUT"/}"
  if [ "$fails" -gt 0 ]; then
    grep '^FAIL' "$file" | sed 's/^/  /' | colorize
    [ "$status" -ne 4 ] && status=$((status | bit))
  fi
}
[ "$MODE" != scenario ] && report lint "$OUT/lint/summary.txt" '^lint: [0-9]+ PASS' 1
if [ "$MODE" != lint ]; then
  report scenario "$OUT/scenario-summary.txt" '^scenario: [0-9]+ PASS' 2
  n_shots=$(find "$OUT/shots" -name '*.png' 2>/dev/null | wc -l)
  printf 'screenshots: %s (%s files)   logs: %s\n' "$OUT/shots" "$n_shots" "$OUT/logs"
fi
exit "$status"
