#!/usr/bin/env bash
# setup-system.sh: the one part of spark-desktop that needs root. Run it as yourself;
# it calls sudo for exactly these steps and nothing else:
#
#   apt-get update, then apt-get install --no-install-recommends <packages.txt>
#   install system/spark-i3-session -> /usr/local/bin/spark-i3-session       (0755)
#   install system/spark-i3.desktop -> /usr/share/xsessions/spark-i3.desktop  (0644)
#
# It restarts nothing (NEEDRESTART_MODE=l makes needrestart only list services), never
# reboots or logs you out, and never touches GDM's configuration. Running it again is
# harmless: apt skips what is installed and the two files are rewritten only if changed.
# Before asking, it shows apt's own simulated summary (installing the missing packages can
# also upgrade installed ones). Afterwards it notes, without sudo, which packages it
# installed in ~/.local/state/spark-desktop/apt-installed.txt, so ./uninstall.sh can offer
# to remove those and only those.

set -Eeuo pipefail

usage() {
  cat <<'EOF'
usage: ./setup-system.sh [-y] [-n|--dry-run]

Installs spark-desktop's apt packages and the "Spark i3" login session (needs sudo).
Shows the plan and asks before running anything. Run ./install.sh (no sudo) as well.

  -y, --yes       go ahead without asking
  -n, --dry-run   print the sudo commands without running them
  -h, --help      show this help
EOF
}

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
PACKAGES_FILE="$HERE/packages.txt"
# The packages this script installed (not the ones that were there before): uninstall.sh
# offers to remove only these. Written without sudo, appended to on every run.
RECORD="${XDG_STATE_HOME:-$HOME/.local/state}/spark-desktop/apt-installed.txt"

# repo file, installed path, mode
SYSTEM_FILES=(
  "system/spark-i3-session /usr/local/bin/spark-i3-session 0755"
  "system/spark-i3.desktop /usr/share/xsessions/spark-i3.desktop 0644"
)

# Non-interactive apt that never restarts a service (needrestart only lists them), and
# that waits for a running unattended-upgrades to let go of the dpkg lock instead of failing.
APT=(sudo env NEEDRESTART_MODE=l DEBIAN_FRONTEND=noninteractive apt-get -oDPkg::Lock::Timeout=300)

DRY_RUN=0
ASSUME_YES=0
PACKAGES=()
MISSING=()

# --- output ------------------------------------------------------------------------------
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  B=$'\e[1m' D=$'\e[2m' G=$'\e[32m' Y=$'\e[33m' R=$'\e[31m' N=$'\e[0m'
else
  B='' D='' G='' Y='' R='' N=''
fi
say()  { printf '%s\n' "$*"; }
warn() { printf '%swarning:%s %s\n' "$Y" "$N" "$*" >&2; }
die()  { printf '%serror:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
keys() {  # keys TEXT → TEXT with its keys as MOD (spark.conf) has them (lib/spark.sh spark_keys)
  local out
  # a subshell, without this script's error handling, that writes nothing (lib/spark.sh
  # would create its state folders)
  # shellcheck source=lib/spark.sh
  out=$( { trap - ERR; set +eu; mkdir() { :; }; SPARK_HOME="$HERE"; . "$HERE/lib/spark.sh" && spark_keys "$1"; } 2>/dev/null ) || out=""
  printf '%s' "${out:-$1}"
}

on_error() {  # set -e stopped us: say which command and that nothing was restarted
  printf '\n%serror:%s "%s" failed (exit %s). Nothing was restarted; fix the problem above and run ./setup-system.sh again.\n' \
    "$R" "$N" "$2" "$1" >&2
}
trap 'on_error $? "$BASH_COMMAND"' ERR

show_cmd() {  # show_cmd PREFIX CMD... → the command shell-quoted (copy-pasteable), wrapped with " \"
  local prefix=$1 pad word line=""
  shift
  pad="${prefix//?/ }    "   # continuation lines sit under the command, one step in
  for word in "$@"; do
    printf -v word '%q' "$word"
    if [ -n "$line" ] && [ $(( ${#prefix} + ${#line} + 1 + ${#word} )) -gt 92 ]; then
      printf '%s%s \\\n' "$prefix" "$line"
      prefix=$pad
      line=$word
    elif [ -n "$line" ]; then
      line="$line $word"
    else
      line=$word
    fi
  done
  printf '%s%s\n' "$prefix" "$line"
}

run() {  # run CMD... → show it like `set -x` would, then run it
  show_cmd "  + " "$@"
  "$@"
}

# --- inputs ------------------------------------------------------------------------------
load_packages() {  # packages.txt → PACKAGES (one name per line, '#' starts a comment)
  local line word words
  [ -r "$PACKAGES_FILE" ] || die "cannot read $PACKAGES_FILE"
  while IFS= read -r line || [ -n "$line" ]; do
    read -ra words <<<"${line%%#*}"
    for word in "${words[@]}"; do
      # Only plain package names may reach `sudo apt-get`: a stray "-o..." or "--yes"
      # here would otherwise be taken as an apt option.
      [[ $word =~ ^[a-z0-9][a-z0-9+.-]+(:[a-z0-9-]+)?$ ]] ||
        die "packages.txt: '$word' is not a package name"
      PACKAGES+=("$word")
    done
  done <"$PACKAGES_FILE"
  [ "${#PACKAGES[@]}" -gt 0 ] || die "packages.txt lists no packages"
}

missing_packages() {  # the PACKAGES that dpkg does not report as installed (no root needed)
  local status pkg
  status=$(dpkg-query -W -f='${Package} ${db:Status-Status}\n' "${PACKAGES[@]%%:*}" 2>/dev/null) || true
  for pkg in "${PACKAGES[@]}"; do
    grep -qxF "${pkg%%:*} installed" <<<"$status" || printf '%s\n' "$pkg"
  done
}

file_state() {  # file_state SRC DST MODE → new | update | ok
  if [ ! -e "$2" ]; then
    echo new
  elif cmp -s -- "$1" "$2" && [ "$(stat -c %a -- "$2")" = "${3#0}" ]; then
    echo ok
  else
    echo update
  fi
}

simulate() {  # what apt would really change (no root needed): its summary, and the upgrades
  # The plan lists only the missing packages, but installing them also upgrades installed
  # ones they need newer versions of (libstdc++6, ...): say so before asking.
  local out
  out=$(LC_ALL=C apt-get -s install --no-install-recommends "${PACKAGES[@]}" 2>&1) || {
    say "            ${Y}apt could not work this out yet:${N} $(awk '/^E:/ { print substr($0, 1, 70); exit }' <<<"$out")"
    say "            ${D}(apt-get update runs first; apt then shows what it changes)${N}"
    return 0
  }
  say "            apt, simulated: $(awk '/^[0-9]+ upgraded, / { print; exit }' <<<"$out")"
  local upgraded
  upgraded=$(awk '/^The following packages will be upgraded:/ { on = 1; next }
                  on && /^  / { printf "%s ", substr($0, 3); next }
                  on { exit }' <<<"$out")
  if [ -n "$upgraded" ]; then
    say "            ${Y}also upgraded${N} (newer versions the new packages need):"
    printf '%s\n' "$upgraded" | fold -s -w 76 | sed 's/^/            /'
  fi
  say "            ${D}(after apt-get update the numbers can differ a little)${N}"
}

record_installed() {  # remember which of MISSING are now installed (for uninstall.sh)
  local pkg now=() status
  [ "${#MISSING[@]}" -gt 0 ] || return 0
  status=$(dpkg-query -W -f='${Package} ${db:Status-Status}\n' "${MISSING[@]%%:*}" 2>/dev/null) || true
  for pkg in "${MISSING[@]}"; do
    if grep -qxF "${pkg%%:*} installed" <<<"$status"; then now+=("${pkg%%:*}"); fi
  done
  [ "${#now[@]}" -gt 0 ] || return 0
  mkdir -p -- "$(dirname -- "$RECORD")" || return 0
  { grep -v '^#' "$RECORD" 2>/dev/null || true; printf '%s\n' "${now[@]}"; } | sed '/^$/d' | LC_ALL=C sort -u |
    { printf '# packages ./setup-system.sh installed (./uninstall.sh offers to remove only these)\n'; cat; } \
    >"$RECORD.tmp" && mv -f -- "$RECORD.tmp" "$RECORD"
  say "  ${D}recorded in $RECORD: ${now[*]}${N}"
}

user_side_installed() {  # has ./install.sh linked this checkout's configs?
  [ -L "$HOME/.config/i3" ] &&
    [ "$(readlink -f -- "$HOME/.config/i3")" = "$(readlink -f -- "$HERE/config/i3")" ]
}

# --- steps -------------------------------------------------------------------------------
print_plan() {
  local entry src dst mode state label have_n=$(( ${#PACKAGES[@]} - ${#MISSING[@]} ))
  say "${B}spark-desktop: system setup${N}  ${D}(the only step that uses sudo)${N}"
  say ""
  say "  ${B}Packages${N}  ${#PACKAGES[@]} in packages.txt: $have_n installed, ${#MISSING[@]} to install"
  if [ "${#MISSING[@]}" -gt 0 ]; then
    printf '%s ' "${MISSING[@]}" | fold -s -w 76 | sed 's/^/            /'
    say ""
  fi
  simulate
  say "  ${B}Session${N}   the \"Spark i3\" entry on the login screen"
  for entry in "${SYSTEM_FILES[@]}"; do
    read -r src dst mode <<<"$entry"
    state=$(file_state "$HERE/$src" "$dst" "$mode")
    case "$state" in
      new) label="${G}new${N}" ;;
      update) label="${Y}update${N}" ;;
      *) label="${D}up to date${N}" ;;
    esac
    printf '            %-40s %s\n' "$dst" "$label"
  done
  say ""
  say "  ${B}Commands${N}"
  show_cmd "    " "${APT[@]}" update
  show_cmd "    " "${APT[@]}" install -y --no-install-recommends "${PACKAGES[@]}"
  for entry in "${SYSTEM_FILES[@]}"; do
    read -r src dst mode <<<"$entry"
    [ "$(file_state "$HERE/$src" "$dst" "$mode")" = ok ] ||
      show_cmd "    " sudo install -D -m "$mode" "$HERE/$src" "$dst"
  done
  say ""
  say "  Nothing is restarted and nothing reboots. GDM's settings and GNOME are left alone."
}

confirm() {
  local reply=""
  [ "$ASSUME_YES" = 1 ] && return 0
  [ -t 0 ] || die "no terminal to ask for confirmation; re-run with -y to go ahead"
  say ""
  read -r -p "Continue? [y/N] " reply || true
  case "$reply" in
    y|Y|yes|Yes|YES) return 0 ;;
  esac
  say "Cancelled; nothing was changed."
  exit 1
}

apply() {
  local entry src dst mode
  say ""
  say "${B}==>${N} Packages ${D}(sudo asks for your password)${N}"
  sudo -v
  run "${APT[@]}" update
  run "${APT[@]}" install -y --no-install-recommends "${PACKAGES[@]}"
  record_installed

  say ""
  say "${B}==>${N} Login session"
  for entry in "${SYSTEM_FILES[@]}"; do
    read -r src dst mode <<<"$entry"
    if [ "$(file_state "$HERE/$src" "$dst" "$mode")" = ok ]; then
      say "  ${D}up to date: $dst${N}"
    else
      run sudo install -D -m "$mode" "$HERE/$src" "$dst"
    fi
  done
}

finish() {
  local n=1
  say ""
  say "${G}Done.${N} Nothing was restarted, and no reboot is needed."
  if [ "${#MISSING[@]}" -gt 0 ] && [ "$(missing_packages | wc -l)" -gt 0 ]; then
    warn "still not installed: $(missing_packages | tr '\n' ' ')"
  fi
  say ""
  say "${B}Next${N}"
  if ! user_side_installed; then
    say "  $n. Run ./install.sh (no sudo): it links the configs into ~/.config."
    n=$((n + 1))
  fi
  say "  $n. Log out (do not reboot). On the login screen click your name, then the gear"
  say "     in the bottom-right corner, choose \"Spark i3\" and sign in."
  say "     GNOME stays available: pick \"Ubuntu\" from the same gear to go back. GDM"
  say "     remembers the session you chose last."
  n=$((n + 1))
  say "  $n. In Spark i3, $(keys 'Super+/ lists every shortcut and Super+; opens the command palette.')"
  if [ -x "$HERE/vendor/bin/picom" ] || [ -x "$HERE/vendor/bin/i3lock-color" ]; then
    say "     The vendored picom v13 and i3lock-color (vendor/bin) can run now that their"
    say "     libraries are installed; an already running Spark i3 picks them up with"
    say "     spark-compositor reload (the lock screen uses them at the next lock)."
  else
    say "     For the animations and the lock screen clock, build the vendored programs"
    say "     once with vendor/build.sh (Docker, no sudo)."
  fi
}

main() {
  local arch codename entry src
  while [ $# -gt 0 ]; do
    case "$1" in
      -y|--yes) ASSUME_YES=1 ;;
      -n|--dry-run) DRY_RUN=1 ;;
      -h|--help) usage; exit 0 ;;
      *) printf '%serror:%s unknown option: %s\n\n' "$R" "$N" "$1" >&2; usage >&2; exit 2 ;;
    esac
    shift
  done

  [ "$(id -u)" -ne 0 ] || die "run this as your normal user, not as root: it calls sudo itself"
  { have apt-get && have dpkg-query; } || die "this needs apt and dpkg (Ubuntu 24.04)"
  [ "$DRY_RUN" = 1 ] || have sudo || die "sudo is not installed"

  arch=$(uname -m)
  [ "$arch" = aarch64 ] ||
    warn "spark-desktop targets the DGX Spark (aarch64); this machine is $arch. Continuing."
  # shellcheck source=/dev/null  # system file, only read for VERSION_CODENAME
  codename=$( (. /etc/os-release && printf '%s' "${VERSION_CODENAME:-}") 2>/dev/null || true)
  [ "$codename" = noble ] ||
    warn "packages.txt is written for Ubuntu 24.04 (noble); this is '${codename:-unknown}'. Package names may differ."

  for entry in "${SYSTEM_FILES[@]}"; do
    src=${entry%% *}
    [ -r "$HERE/$src" ] || die "missing $HERE/$src (incomplete checkout?)"
  done
  load_packages
  mapfile -t MISSING < <(missing_packages)

  print_plan
  if [ "$DRY_RUN" = 1 ]; then
    say ""
    say "${D}Dry run: nothing was run. Without --dry-run the commands above run, in that order.${N}"
    exit 0
  fi
  confirm
  apply
  finish
}

main "$@"
