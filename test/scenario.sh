#!/usr/bin/env bash
# test/scenario.sh: drive a real spark-desktop session on Xvfb and record it.
#
# usage: test/scenario.sh [-o OUTDIR] [-s WxHxD] [-h]
#   -o OUTDIR   results directory (default /out): shots/, logs/, scenario-summary.txt
#   -s WxHxD    screen geometry (default 3440x1440x24, the Dell ultrawide)
#
# Runs inside the test image (test/run.sh starts it in a fresh container): installs into
# this container's $HOME with ./install.sh --no-fonts, starts Xvfb, runs bin/spark-session
# (i3 + autostart) and walks through the keymap with xdotool. Each step is judged from
# what is really there (i3 tree and binding state, X windows, processes, D-Bus), never
# from the screenshot alone; screenshots go to OUTDIR/shots/NN-name.png, logs to
# OUTDIR/logs/ and the verdicts to OUTDIR/scenario-summary.txt.
# Exit status = number of FAILs (capped at 125).
#
# The whole script runs inside one dbus-run-session, so i3, the autostarted daemons and
# this driver (notify-send, copyq, dunstctl) share a session bus as in a real login.
#
# SPARK_TEST_MOD=alt walks the same keymap with Alt as the main modifier: it sets MOD=alt
# in the repo copy's spark.conf before the install, presses Alt where the default walk
# presses Super, and adds a few checks of its own (the X resources, the welcome card,
# Super+Return doing nothing, Alt+;, Super+PrtSc). Without it the walk pins MOD=super, so
# a spark.conf that says alt (it is copied from yours) does not change the default walk.

# shellcheck disable=SC2317  # the probes are called indirectly (wait_until "$@", traps)
set -u -o pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -z "${SPARK_SCENARIO_BUS:-}" ] && command -v dbus-run-session >/dev/null 2>&1; then
  export SPARK_SCENARIO_BUS=1
  # The bus daemon and every service it activates (at-spi, …) write to dbus-run-session's
  # stdout and stderr: send both to a file (copied to logs/dbus-session.txt) and hand the
  # console to the second stage on fd 3, so the summary stays readable.
  export SPARK_SCENARIO_BUSLOG="${TMPDIR:-/tmp}/scenario-dbus.$$.log"
  exec 3>&1
  exec dbus-run-session -- bash "$HERE/scenario.sh" "$@" >"$SPARK_SCENARIO_BUSLOG" 2>&1
fi
# Second stage (inside the bus): this script's own output goes back to the console.
if { true >&3; } 2>/dev/null; then exec 1>&3 3>&-; fi
exec 2>&1

SPARK="$(dirname "$HERE")"
export SPARK_HOME="$SPARK"
OUT=/out
GEOM=3440x1440x24

usage() { sed -n '4,6s/^# \{0,1\}//p' "$HERE/scenario.sh"; }
while [ $# -gt 0 ]; do
  case "$1" in
    -o) OUT="${2:?-o needs a directory}"; shift 2 ;;
    -s) GEOM="${2:?-s needs WxHxD}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

# The main modifier of this walk: M is xdotool's name for it, MN the cheatsheet's.
TEST_MOD="${SPARK_TEST_MOD:-super}"
case "$TEST_MOD" in
  super) M=super MN=Super ;;
  alt) M=alt MN=Alt ;;
  *) echo "scenario: SPARK_TEST_MOD must be super or alt, not '$TEST_MOD'" >&2; exit 125 ;;
esac

SHOTS="$OUT/shots"
LOGS="$OUT/logs"
SUMMARY="$OUT/scenario-summary.txt"
mkdir -p "$SHOTS" "$LOGS" || { echo "scenario: cannot write to $OUT" >&2; exit 125; }
rm -f "$SHOTS"/[0-9][0-9]-*.png
: >"$SUMMARY"
export SPARK_TEST_LOG="$LOGS"
export SPARK_DAYLIGHT_TICK=1   # spark-daylight looks at the time every second, not every minute
SPARK_STATE="${XDG_STATE_HOME:-$HOME/.local/state}/spark-desktop"
# Shims (container only): systemctl (no systemd user manager here), a rofi wrapper that
# records every call (argv, exit status, stderr) in logs/rofi.log, picom (the apt one, with
# the xrender backend) and wpctl (a fake sink for the volume card).
export PATH="$HERE/shims:$PATH"
# spark-compositor runs the vendored picom v13 directly (not through shims/picom), so it
# takes the test backend from this variable; xrender for the reasons in shims/picom.
export SPARK_TEST_PICOM_BACKEND="${SPARK_TEST_PICOM_BACKEND:-xrender}"
export XDG_SESSION_TYPE=x11
SC_TMP="$(mktemp -d)"   # scratch for probe screenshots
cd "$SPARK" || exit 125

# ------------------------------------------------------------------ bookkeeping
N_PASS=0 N_FAIL=0 N_SKIP=0 SHOT_NO=0
verdict() {  # verdict PASS|FAIL|SKIP STEP DETAIL...
  local status="$1" name="$2" line
  shift 2
  line=$(printf '%-4s  %-22s %s' "$status" "$name" "$*")
  printf '%s\n' "${line%"${line##*[![:space:]]}"}" | tee -a "$SUMMARY"
  case "$status" in
    PASS) N_PASS=$((N_PASS + 1)) ;;
    FAIL) N_FAIL=$((N_FAIL + 1)) ;;
    *) N_SKIP=$((N_SKIP + 1)) ;;
  esac
}
note() { printf '      %s\n' "$*" | tee -a "$SUMMARY"; }
say() { printf '\n-- %s\n' "$*"; }
need() {  # need FILE... → true if every FILE exists in the repo (else the step is a SKIP)
  local f
  for f in "$@"; do [ -e "$SPARK/$f" ] || { MISSING="$f"; return 1; }; done
  return 0
}

shot() {  # shot NAME → OUT/shots/NN-NAME.png (sequential NN)
  SHOT_NO=$((SHOT_NO + 1))
  local f
  f=$(printf '%s/%02d-%s.png' "$SHOTS" "$SHOT_NO" "$1")
  import -window root "$f" >/dev/null 2>&1 || maim "$f" >/dev/null 2>&1
}
pause() { sleep "${1:-0.8}"; }
key() { xdotool key "$@" 2>>"$LOGS/xdotool.txt"; }

# CMD is re-run on every try, so probes must be commands or functions, never "$(...)"
# arguments (those would be expanded once, before the first try).
wait_until() {  # wait_until SECONDS CMD... → 0 as soon as CMD succeeds, 1 after SECONDS
  local tries=$(($1 * 10))
  shift
  while [ "$tries" -gt 0 ]; do
    "$@" >/dev/null 2>&1 && return 0
    sleep 0.1
    tries=$((tries - 1))
  done
  return 1
}
wait_stable() {  # wait_stable SECONDS HOLD CMD... → 0 once CMD has held for HOLD seconds in a row
  local tries=$(($1 * 10)) need=$(($2 * 10)) held=0
  shift 2
  while [ "$tries" -gt 0 ]; do
    if "$@" >/dev/null 2>&1; then
      held=$((held + 1))
      [ "$held" -ge "$need" ] && return 0
    else
      held=0
    fi
    sleep 0.1
    tries=$((tries - 1))
  done
  return 1
}

# X / i3 / process probes
n_visible_class() { xdotool search --onlyvisible --class "$1" 2>/dev/null | wc -l; }
n_visible_instance() { xdotool search --onlyvisible --classname "$1" 2>/dev/null | wc -l; }
rofi_open() { [ "$(n_visible_class '^rofi$')" -gt 0 ]; }
rofi_closed() { ! rofi_open; }
rofi_title() {
  local w
  w=$(xdotool search --onlyvisible --class '^rofi$' 2>/dev/null | head -n1)
  [ -n "$w" ] && xdotool getwindowname "$w" 2>/dev/null
}
i3_mode() { i3-msg -t get_binding_state 2>/dev/null | jq -r '.name // empty'; }
mode_is() { [[ "$(i3_mode)" == "$1"* ]]; }
running() { pgrep -u "$(id -u)" -x "$1" >/dev/null 2>&1; }
running_script() { pgrep -u "$(id -u)" -f "bin/$1( |$)" >/dev/null 2>&1; }
n_proc() {  # n_proc NAME → how many NAME processes run (CopyQ's clipboard monitor child excluded)
  pgrep -u "$(id -u)" -a -x "$1" 2>/dev/null | grep -vc -- '--clipboard-access'
}
tree_windows() {  # tree_windows CLASS → JSON array of i3 nodes whose window class is CLASS
  i3-msg -t get_tree 2>/dev/null |
    jq -c --arg c "$1" '[.. | objects | select(.window_properties?.class? == $c)]'
}
n_tree_windows() { tree_windows "$1" | jq 'length'; }
terminals_at_least() { [ "$(n_tree_windows Alacritty)" -ge "$1" ]; }
dropdown_visible() { [ "$(n_visible_instance '^spark-dropdown$')" -ge 1 ]; }
dropdown_hidden() { ! dropdown_visible; }
not_running() { ! running "$1"; }
out_rect() { i3-msg -t get_outputs 2>/dev/null | jq -c '[.[] | select(.active)][0].rect'; }
ws_rect() { i3-msg -t get_workspaces 2>/dev/null | jq -c '.[] | select(.focused) | .rect'; }
bar_visible() { [ "$(n_visible_class '^polybar$')" -gt 0 ]; }
bar_hidden() { ! bar_visible; }
# A mapped bar is not necessarily a drawn one: count the bright (label and icon) pixels
# in the bar's area of the screen. Every theme is dark, so labels are what is bright.
bar_drawn() {
  local w geo
  w=$(xdotool search --onlyvisible --class '^polybar$' 2>/dev/null | head -n1)
  [ -n "$w" ] || return 1
  geo=$(xwininfo -id "$w" 2>/dev/null | awk '/Absolute upper-left X/ { x = $NF }
    /Absolute upper-left Y/ { y = $NF } /Width:/ { w = $NF } /Height:/ { h = $NF }
    END { printf "%dx%d+%d+%d", w, h, x, y }')
  import -window root -crop "$geo" +repage "$SC_TMP/bar.png" >/dev/null 2>&1 || return 1
  python3 - "$SC_TMP/bar.png" <<'EOF'
import sys
from PIL import Image
lit = Image.open(sys.argv[1]).convert("L").point(lambda v: 255 if v > 110 else 0).histogram()[255]
sys.exit(0 if lit > 150 else 1)
EOF
}
# Does anything outline the bar, or lie over its items (DESIGN.md 17.2)? Prints "EDGE SHADE",
# in levels of 255. EDGE: the step along the bar window's lower edge where the bar shows no
# item (its own pixels tell); windows' shadows cut off there draw the bar as a strip across
# the wallpaper. SHADE: how much darker the items are near their lower edge than near their
# upper one; more than a little means the shadows fall on them.
bar_outline() {
  local w x y bw bh
  w=$(xdotool search --onlyvisible --class '^polybar$' 2>/dev/null | head -n1)
  [ -n "$w" ] || return 1
  read -r x y bw bh < <(xwininfo -id "$w" 2>/dev/null | awk '/Absolute upper-left X/ { x = $NF }
    /Absolute upper-left Y/ { y = $NF } /Width:/ { w = $NF } /Height:/ { h = $NF }
    END { print x, y, w, h }')
  import -silent -window "$w" "$SC_TMP/bar-own.png" >/dev/null 2>&1 || return 1
  import -silent -window root -crop "${bw}x$((bh + 4))+$x+$y" +repage "$SC_TMP/bar-seen.png" >/dev/null 2>&1 || return 1
  python3 - "$SC_TMP/bar-own.png" "$SC_TMP/bar-seen.png" <<'EOF'
import sys
from statistics import median
from PIL import Image
own, seen = (Image.open(path).convert("L") for path in sys.argv[1:3])
width, height = own.size
at, shown = own.load(), seen.load()
rows = [[y for y in range(height) if at[x, y] > 8] for x in range(width)]  # an item's, per column
def edge(columns):  # the two rows above the edge against the two below it
    steps = [shown[x, height - 2] + shown[x, height - 1] - shown[x, height] - shown[x, height + 1]
             for x in columns if not rows[x]]
    return abs(median(steps)) / 2 if steps else 0
halves = range(width // 2), range(width // 2, width)  # two tiled windows, two kinds of shadow
shade = median([shown[x, r[3]] - shown[x, r[-3]] for x, r in enumerate(rows) if len(r) > 20] or [0])
print(round(max(map(edge, halves))), round(shade))
EOF
}
zen_on() {  # the focused workspace fills the whole output: no gaps, no bar
  [ "$(ws_rect)" = "$(out_rect)" ] && bar_hidden
}
zen_off() { [ "$(ws_rect | jq '.y')" -gt 0 ] && bar_visible; }
bus_has_owner() {
  local reply
  reply=$(dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus \
          org.freedesktop.DBus.NameHasOwner "string:$1" 2>/dev/null)
  [[ "$reply" == *"boolean true"* ]]
}
dunst_shown() { [ "$(dunstctl count displayed 2>/dev/null || echo 0)" -gt 0 ]; }
wallpaper_set() { xprop -root _XROOTPMAP_ID 2>/dev/null | grep -q 'window id\|pixmap'; }
focused_ws() { i3-msg -t get_workspaces 2>/dev/null | jq -r ".[] | select(.focused) | .${1:-name}"; }
vendor_ok() {  # vendor_ok NAME → spark_vendor_bin accepts vendor/bin/NAME here (DESIGN.md 17.2)
  # shellcheck disable=SC2016  # expanded by the inner bash
  SPARK_HOME="$SPARK" bash -c '. "$SPARK_HOME/lib/spark.sh"; spark_vendor_bin "$1"' _ "$1" >/dev/null 2>&1
}
conf_value() {  # conf_value KEY DEFAULT → KEY's value in spark.conf (plain words only)
  local v
  v=$(sed -nE "s/^$1=\"?([A-Za-z0-9_.-]+)\"?.*/\\1/p" spark.conf | tail -n1)
  printf '%s\n' "${v:-$2}"
}

# The rofi shim appends a record to logs/rofi.log when rofi exits (argv, exit status,
# stderr of rofi and of the mode script); these look at what one step added.
ROFI_BAD='Traceback|Error|-WARNING|-CRITICAL'
rofi_mark() {
  ROFI_MARK=0
  if [ -f "$LOGS/rofi.log" ]; then ROFI_MARK=$(wc -l <"$LOGS/rofi.log"); fi
}
rofi_errors_since_mark() {  # first warning/traceback line the step's rofi calls logged
  [ -f "$LOGS/rofi.log" ] || return 0
  tail -n +"$((ROFI_MARK + 1))" "$LOGS/rofi.log" | grep -vE '^(===|---) ' |
    grep -m1 -E "$ROFI_BAD" | cut -c1-110
}
close_rofi() {  # Esc, then make sure no rofi is left grabbing the keyboard
  if rofi_open; then
    key Escape
    wait_until 3 rofi_closed || { pkill -u "$(id -u)" -x rofi; sleep 0.3; }
  fi
}

# Judge a step that should open rofi: PASS if a rofi menu is up within ROFI_WAIT seconds
# (default 6). rofi shows binding/option errors in a dialog instead of the menu, and that
# window is titled plain "rofi" (a menu is "rofi - <mode>"), which tells the two apart.
rofi_judge() {  # rofi_judge NAME SHOT_NAME WHAT → wait for rofi, screenshot, verdict
  local name="$1" shotname="$2" what="$3" title
  if wait_until "${ROFI_WAIT:-6}" rofi_open; then
    pause "${ROFI_SETTLE:-0.9}"   # its pop-in animation, and icons that load in the background
    shot "$shotname"
    title=$(rofi_title)
    if [ "$title" = rofi ]; then
      verdict FAIL "$name" "rofi shows an error dialog instead of the menu (see the screenshot)"
      close_rofi
      return 1
    fi
    verdict PASS "$name" "rofi open: '$title'"
    return 0
  fi
  shot "$shotname"
  verdict FAIL "$name" "no rofi window within ${ROFI_WAIT:-6} s after $what"
  return 1
}
rofi_step() {  # rofi_step NAME SHOT_NAME KEY... ; leaves rofi open on success
  local name="$1" shotname="$2"
  shift 2
  rofi_mark
  key "$@"
  rofi_judge "$name" "$shotname" "$*"
}
rofi_cmd_step() {  # rofi_cmd_step NAME SHOT_NAME CMD... → CMD in the background, then as rofi_step
  local name="$1" shotname="$2"
  shift 2
  rofi_mark
  printf '\n%s ---- %s\n' "$(date +%T)" "$*" >>"$LOGS/commands.txt"
  setsid "$@" >>"$LOGS/commands.txt" 2>&1 </dev/null &
  rofi_judge "$name" "$shotname" "${1##*/}"
}
ROFI_STEP_FAILS=0
rofi_stderr_check() {  # after rofi closed: did the step's rofi calls log warnings/tracebacks?
  local name="$1" err
  err=$(rofi_errors_since_mark)
  if [ -n "$err" ]; then
    ROFI_STEP_FAILS=$((ROFI_STEP_FAILS + 1))
    verdict FAIL "$name" "stderr: $err (logs/rofi.log)"
  fi
}

# ------------------------------------------------------------------ logs (also on early exit)
collect_logs() {
  [ -n "${COLLECTED:-}" ] && return
  COLLECTED=1
  mkdir -p "$LOGS/state"
  cp -a "$SPARK_STATE/." "$LOGS/state/" 2>/dev/null
  if [ -n "${DISPLAY:-}" ] && i3-msg -t get_version >/dev/null 2>&1; then
    i3-msg -t get_tree >"$LOGS/i3-tree.json" 2>&1
    i3-msg -t get_workspaces >"$LOGS/i3-workspaces.json" 2>&1
    i3-msg -t get_outputs >"$LOGS/i3-outputs.json" 2>&1
    i3-msg -t get_marks >"$LOGS/i3-marks.json" 2>&1
    i3-msg -t get_version >"$LOGS/i3-version.json" 2>&1
    i3-msg -t get_config 2>/dev/null | jq -r '.included_configs[]?.path // empty' \
      >"$LOGS/i3-loaded-configs.txt" 2>&1
  fi
  if [ -n "${DISPLAY:-}" ]; then
    xwininfo -root -tree >"$LOGS/xwininfo-tree.txt" 2>&1
    xrandr --query >"$LOGS/xrandr.txt" 2>&1
    xprop -root >"$LOGS/xprop-root.txt" 2>&1
  fi
  dunstctl history >"$LOGS/dunst-history.json" 2>/dev/null
  ps -eo pid,ppid,etime,stat,args --forest >"$LOGS/ps.txt" 2>&1
  [ -n "${SPARK_SCENARIO_BUSLOG:-}" ] && cp "$SPARK_SCENARIO_BUSLOG" "$LOGS/dbus-session.txt" 2>/dev/null
  cp "$SPARK/spark.conf" "$LOGS/spark.conf.after" 2>/dev/null
  local pid
  pid=$(pgrep -u "$(id -u)" -x i3 | head -n1)
  # i3's environment, filtered to session variables (this container holds no secrets,
  # but there is no reason to copy a whole environment around).
  [ -n "$pid" ] && tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null |
    grep -E '^(DISPLAY|XDG_[A-Z_]+|SPARK_[A-Z_]+|PATH|DESKTOP_SESSION|TERMINAL|GTK_IM_MODULE|QT_IM_MODULE|XMODIFIERS|SDL_IM_MODULE|_JAVA_AWT_WM_NONREPARENTING|DBUS_SESSION_BUS_ADDRESS|I3SOCK)=' \
    >"$LOGS/i3-env.txt"
}

finish() {
  collect_logs
  printf '\nscenario: %d PASS, %d FAIL, %d SKIP\n' "$N_PASS" "$N_FAIL" "$N_SKIP" | tee -a "$SUMMARY"
  printf 'screenshots: %s   logs: %s\n' "$SHOTS" "$LOGS" | tee -a "$SUMMARY"
  # Stopping the server ends the session too (i3 and every X client exit with it).
  if declare -F xvfb_stop >/dev/null; then xvfb_stop; fi
  rm -rf "$SC_TMP"
}
trap finish EXIT
trap 'exit 130' INT TERM

# ------------------------------------------------------------------ 0. install like a user
printf 'spark-desktop scenario  %s  (Xvfb %s, %s%s)\n' "$(date '+%F %T')" "$GEOM" "$(uname -m)" \
  "$([ "$TEST_MOD" = super ] || printf ', MOD=%s' "$TEST_MOD")" | tee -a "$SUMMARY"
# The walk's modifier, whatever the copied spark.conf (yours) says.
# shellcheck disable=SC2016  # expanded by the inner bash
if [ "$(SPARK_HOME="$SPARK" bash -c '. "$SPARK_HOME/lib/spark.sh" && spark_mod')" != "$TEST_MOD" ]; then
  SPARK_HOME="$SPARK" bash -c '. "$SPARK_HOME/lib/spark.sh" && spark_conf_set MOD "$1"' _ "$TEST_MOD"
  note "spark.conf: MOD=$(conf_value MOD super) (SPARK_TEST_MOD=$TEST_MOD)"
fi
# And dark, whatever it says: with `auto` the walk would depend on the hour. The light/dark
# step switches it by key and by the clock, then back.
# shellcheck disable=SC2016  # expanded by the inner bash
if [ "$(conf_value APPEARANCE dark)" != dark ]; then
  SPARK_HOME="$SPARK" bash -c '. "$SPARK_HOME/lib/spark.sh" && spark_conf_set APPEARANCE dark'
  note "spark.conf: APPEARANCE=dark for this walk"
fi
say "install"
if need install.sh; then
  timeout 600 bash ./install.sh --no-fonts >"$LOGS/install.txt" 2>&1 </dev/null
  rc=$?
  if [ "$rc" -eq 0 ]; then
    verdict PASS install "./install.sh --no-fonts (exit 0; log: logs/install.txt)"
  else
    verdict FAIL install "./install.sh --no-fonts exited $rc: $(tail -n1 "$LOGS/install.txt" | cut -c1-80)"
  fi
else
  # Keep going without it: render and link the way install.sh would.
  verdict SKIP install "install.sh missing; the harness rendered and linked ~/.config itself"
  bin/spark-theme render >"$LOGS/install.txt" 2>&1
  for pair in .config/i3=config/i3 .config/polybar=config/polybar .config/rofi=config/rofi \
              .config/picom=config/picom .config/dunst=config/dunst .config/alacritty=config/alacritty \
              .config/zathura=config/zathura .config/xsettingsd=config/xsettingsd; do
    if [ -e "$SPARK/${pair#*=}" ] && [ ! -e "$HOME/${pair%%=*}" ]; then
      mkdir -p "$(dirname "$HOME/${pair%%=*}")"
      ln -s "$SPARK/${pair#*=}" "$HOME/${pair%%=*}"
    fi
  done
fi

# ------------------------------------------------------------------ 1. X + session
say "Xvfb $GEOM + spark-session"
# shellcheck source=xvfb.sh
. "$HERE/xvfb.sh"
if ! xvfb_start "$GEOM" 99 2>"$LOGS/xvfb.txt"; then
  verdict FAIL xvfb "Xvfb did not start: $(head -n1 "$LOGS/xvfb.txt")"
  exit 1
fi
CONFIG_OK=1
need config/i3/config || CONFIG_OK=0
if [ "$CONFIG_OK" = 0 ]; then
  verdict SKIP session "config/i3/config missing: i3 would start its config wizard; key walk skipped"
  shot desktop
  exit "$N_FAIL"
fi
if need bin/spark-session; then
  setsid bin/spark-session >"$LOGS/spark-session.txt" 2>&1 </dev/null &
  SESSION_HOW="bin/spark-session"
else
  setsid i3 >"$LOGS/i3-direct.txt" 2>&1 </dev/null &
  SESSION_HOW="plain i3 (bin/spark-session missing)"
fi
if wait_until 20 i3-msg -t get_version; then
  verdict PASS session "$SESSION_HOW: i3 $(i3-msg -t get_version | jq -r .human_readable | cut -d' ' -f1) answers on IPC"
else
  verdict FAIL session "$SESSION_HOW: no i3 IPC after 20 s (logs/spark-session.txt)"
  shot desktop
  exit 1
fi
[ "$SESSION_HOW" = "bin/spark-session" ] || verdict SKIP spark-session "missing; started plain i3"
if [ "$TEST_MOD" = alt ]; then
  # spark-session merged MOD's X resources before i3 started, so i3's first load already
  # has Alt as $mod, and mod-Mod1.conf (GET_CONFIG: the files with variables replaced).
  xres=$(xrdb -query 2>/dev/null | awk -F':[ \t]*' '$1 == "spark.mod" || $1 == "spark.alt" { printf "%s=%s ", $1, $2 }')
  python3 - >"$LOGS/i3-loaded-bindings.txt" 2>&1 <<'PY'
import json, os, socket, struct, subprocess
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(subprocess.run(["i3", "--get-socketpath"], capture_output=True, text=True).stdout.strip())
s.sendall(b"i3-ipc" + struct.pack("=II", 0, 9))
buf = b""
while len(buf) < 14 or len(buf) < 14 + struct.unpack("=II", buf[6:14])[0]:
    chunk = s.recv(65536)
    if not chunk:
        break
    buf += chunk
for conf in json.loads(buf[14:]).get("included_configs") or []:
    for line in (conf.get("variable_replaced_contents") or "").splitlines():
        if line.startswith("bindsym"):
            print(f"{os.path.basename(conf['path'])}: {' '.join(line.split())}")
PY
  # (spark-session logs its merge in spark.log; autostart's reload, had it been needed, is
  # checked once autostart is done, at "auto: MOD kept")
  if [ "$xres" = "spark.alt=Mod4 spark.mod=Mod1 " ] &&
     grep -qs "\[spark-session\] MOD=alt: i3's" "$HOME/.local/state/spark-desktop/spark.log" &&
     grep -q '^config: bindsym Mod1+Return ' "$LOGS/i3-loaded-bindings.txt" &&
     grep -q '^mod-Mod1.conf: bindsym Mod4+Return nop' "$LOGS/i3-loaded-bindings.txt"; then
    verdict PASS "MOD=alt resources" "${xres% } merged by spark-session before i3 started: Mod1 bindings and mod-Mod1.conf loaded"
  else
    verdict FAIL "MOD=alt resources" "X resources '${xres% }'; i3 loaded: $(grep -m1 'Return ' "$LOGS/i3-loaded-bindings.txt" | cut -c1-60)"
  fi
fi
# i3's window events from here on: autostart starts the CopyQ server seconds later, and
# a server start must not map CopyQ's window (hide_main_window, DESIGN.md section 9).
i3-msg -t subscribe -m '["window"]' >"$LOGS/i3-window-events.json" 2>/dev/null &
WINDOW_EVENTS_PID=$!

# ------------------------------------------------------------------ 2. autostart settles
say "autostart"
if need bin/spark-autostart; then
  AUTOSTART=1
  wait_stable 30 2 bar_visible   # stable: spark-display may relaunch the bar once at start
  wait_until 30 wallpaper_set
  sleep 2   # let the last daemons (copyq, autotile, hotplug) come up
else
  AUTOSTART=0
  verdict SKIP autostart "bin/spark-autostart missing: no bar, wallpaper or daemons expected"
  sleep 2
fi
COMPOSITOR=$(sed -nE 's/^COMPOSITOR=([a-z]+).*/\1/p' spark.conf | tail -n1)
autostart_item() {  # autostart_item NAME FILE-NEEDED PROBE... → one verdict
  local name="$1" file="$2"
  shift 2
  if [ "$AUTOSTART" = 0 ]; then return; fi
  if [ -n "$file" ] && ! need "$file"; then
    verdict SKIP "auto: $name" "$MISSING missing"
  elif "$@"; then
    verdict PASS "auto: $name" "running"
  else
    verdict FAIL "auto: $name" "not running after autostart"
  fi
}
autostart_item polybar config/polybar/launch.sh bar_visible
if [ "$AUTOSTART" = 1 ] && need config/polybar/launch.sh && bar_visible; then
  if wait_until 10 bar_drawn; then
    verdict PASS "auto: bar drawn" "labels and icons are on screen"
  else
    verdict FAIL "auto: bar drawn" "bar window is mapped but nothing is drawn on it after 10 s (shots/01-desktop.png)"
  fi
fi
autostart_item wallpaper bin/spark-wallpaper wallpaper_set
autostart_item dunst "" running dunst
if [ "${COMPOSITOR:-on}" = on ]; then
  autostart_item picom config/picom/picom.conf running picom
fi
autostart_item xsettingsd config/xsettingsd/xsettingsd.conf running xsettingsd
autostart_item copyq "" running copyq
# The first login configures CopyQ, then restarts its server once (copyq_job): wait for
# that, then no CopyQ window may have been mapped (with disable_tray alone, every server
# start mapped and focused it for a moment).
if [ "$AUTOSTART" = 1 ] && command -v copyq >/dev/null 2>&1; then
  cq_restarted() { grep -qs 'configured; server restarted' "$HOME/.local/state/spark-desktop/copyq.log"; }
  wait_until 30 cq_restarted
  sleep 0.5
  kill "$WINDOW_EVENTS_PID" 2>/dev/null
  cq_maps=$(jq -r 'select(.change == "new") | .container.window_properties.class // ""' \
              "$LOGS/i3-window-events.json" 2>/dev/null | grep -ci '^copyq$')
  if ! cq_restarted; then
    verdict FAIL "auto: copyq hidden" "CopyQ was not configured and restarted within 30 s (logs: copyq.log)"
  elif [ "${cq_maps:-0}" -eq 0 ]; then
    verdict PASS "auto: copyq hidden" "its server starts (with the restart) mapped no window"
  else
    verdict FAIL "auto: copyq hidden" "CopyQ mapped its main window $cq_maps time(s) during autostart (hide_main_window)"
  fi
else
  kill "$WINDOW_EVENTS_PID" 2>/dev/null
fi
autostart_item spark-autotile bin/spark-autotile running_script spark-autotile
autostart_item spark-hotplug bin/spark-hotplug running_script spark-hotplug
WS_ICONS=$(conf_value WS_ICONS on)
if [ "$WS_ICONS" = on ]; then
  autostart_item spark-wsnames bin/spark-wsnames running_script spark-wsnames
fi
# The compositor (DESIGN.md 17.2/17.4): the vendored picom v13 whenever it runs here.
if [ "$AUTOSTART" = 1 ] && [ "${COMPOSITOR:-on}" = on ] && need bin/spark-compositor && running picom; then
  cstatus=$(bin/spark-compositor status 2>/dev/null)
  if ! vendor_ok picom; then
    verdict SKIP "auto: picom v13" "vendor/bin/picom is not usable here; spark-compositor runs: $cstatus"
  elif [[ "$cstatus" == *"(vendored)"* ]]; then
    verdict PASS "auto: picom v13" "spark-compositor status: $cstatus"
  else
    verdict FAIL "auto: picom v13" "vendor/bin/picom is usable, but spark-compositor status says: ${cstatus:-nothing}"
  fi
fi
if running picom; then
  if [ "${SPARK_TEST_PICOM_BACKEND:-xrender}" = xrender ]; then
    note "picom runs with --backend xrender here (SPARK_TEST_PICOM_BACKEND; shims/picom for the"
    note "apt one): on Xvfb's Mesa llvmpipe its glx backend swaps rofi's red/blue and blanks"
    note "relaunched bars, which NVIDIA's GLX does not. Blur is off with xrender."
  else
    note "picom runs its raw $SPARK_TEST_PICOM_BACKEND backend: on Xvfb expect rofi in swapped"
    note "red/blue and blank relaunched bars (Mesa llvmpipe artifacts, see test/README.md)."
  fi
fi
if [ "$AUTOSTART" = 1 ]; then
  if grep -q 'spark-i3-session.target' "$LOGS/systemctl.log" 2>/dev/null; then
    verdict PASS "session target" "spark-session asked systemd to start spark-i3-session.target"
  elif [ "$SESSION_HOW" = "bin/spark-session" ]; then
    verdict FAIL "session target" "no systemctl call for spark-i3-session.target (DESIGN.md section 9)"
  fi
  if dunst_shown || grep -q "$MN+/" < <(dunstctl history 2>/dev/null); then
    verdict PASS "auto: welcome" "first-login notification shown"
  else
    verdict FAIL "auto: welcome" "no welcome notification (\"$MN+/ shows every shortcut\")"
  fi
fi
shot desktop
dunstctl close-all >/dev/null 2>&1
if [ "$TEST_MOD" = alt ] && [ "$AUTOSTART" = 1 ]; then
  # The welcome card names the keys as MOD has them (closing it put it in dunst's history).
  welcome_text() {
    dunstctl history 2>/dev/null |
      jq -r '.data[0][] | select(.summary.data == "Welcome to Spark i3") | .body.data' 2>/dev/null
  }
  welcome_in_history() { dunstctl close-all >/dev/null 2>&1; [ -n "$(welcome_text)" ]; }
  wait_until 10 welcome_in_history
  welcome=$(welcome_text | sed 's/<[^>]*>//g' | tr -s ' \n' ' ')
  if [[ "$welcome" == *"Alt+/ "* && "$welcome" == *"Alt+; "* && "$welcome" == *"Alt+Enter "* && "$welcome" != *Super* ]]; then
    verdict PASS "  welcome says Alt" "the card: ${welcome:0:90}"
  else
    verdict FAIL "  welcome says Alt" "the card: '${welcome:0:90}'"
  fi
  # Autostart is past its xrdb step by now, and it found MOD's resources in place.
  if grep -qs 'modifier changed; reloading i3' "$HOME/.local/state/spark-desktop/autostart.log"; then
    verdict FAIL "auto: MOD kept" "spark-autostart had to merge MOD's resources and reload i3 (spark-session did not)"
  else
    verdict PASS "auto: MOD kept" "spark-autostart found spark.mod and spark.alt in place: no extra i3 reload"
  fi
fi

# ------------------------------------------------------------------ 3. the key walk
say "terminals"
if need bin/spark-launch; then
  key "$M+Return"
  if wait_until 10 terminals_at_least 1; then
    pause 1.2
    shot terminal
    verdict PASS "$MN+Return" "terminal open ($(n_tree_windows Alacritty) Alacritty window)"
    # Ultrawide centring: a lone tiled window spans CENTER_SINGLE of the output width.
    center=$(sed -nE 's/^CENTER_SINGLE=([0-9.]+).*/\1/p' spark.conf | tail -n1)
    center="${center:-0.62}"
    centred() {
      local w ow
      w=$(tree_windows Alacritty | jq '.[0].rect.width')
      ow=$(out_rect | jq '.width')
      awk -v w="$w" -v ow="$ow" -v c="$center" 'BEGIN { r = w / ow; exit !(r > c - 0.05 && r < c + 0.05) }'
    }
    # spark-autotile centres only on outputs of aspect 2.0 or more (21:9 and wider)
    ultrawide() { out_rect | jq -e '.width / .height >= 2.0' >/dev/null; }
    full_width() {
      local w ow
      w=$(tree_windows Alacritty | jq '.[0].rect.width')
      ow=$(out_rect | jq '.width')
      [ "$w" -gt $((ow * 9 / 10)) ]
    }
    if ! need bin/spark-autotile; then
      verdict SKIP "ultrawide centring" "bin/spark-autotile missing"
    elif ! ultrawide; then
      if wait_stable 3 1 full_width; then
        verdict PASS "ultrawide centring" "not an ultrawide ($(out_rect | jq -r '"\(.width)x\(.height)"')): the lone window keeps the full width ($(tree_windows Alacritty | jq '.[0].rect.width') px)"
      else
        verdict FAIL "ultrawide centring" "not an ultrawide, yet the lone window is $(tree_windows Alacritty | jq '.[0].rect.width') of $(out_rect | jq '.width') px"
      fi
    elif awk -v c="$center" 'BEGIN { exit !(c > 0) }' && wait_until 4 centred; then
      verdict PASS "ultrawide centring" "lone window is $(tree_windows Alacritty | jq '.[0].rect.width') of $(out_rect | jq '.width') px (CENTER_SINGLE=$center)"
    else
      verdict FAIL "ultrawide centring" "lone window is $(tree_windows Alacritty | jq '.[0].rect.width') of $(out_rect | jq '.width') px, want about $center of it"
    fi
    # App icons in the workspace name (DESIGN.md 17.4): "1 <icon>", still number 1, so
    # `workspace number 1` and every binding keep finding it.
    ws_has_icons() {
      i3-msg -t get_workspaces 2>/dev/null |
        jq -e '.[] | select(.focused) | (.num == 1) and (.name | test("^1 \\S"))' >/dev/null
    }
    if [ "$WS_ICONS" != on ] || ! need bin/spark-wsnames; then
      verdict SKIP "workspace icons" "WS_ICONS=$WS_ICONS or bin/spark-wsnames missing"
    elif wait_until 5 ws_has_icons; then
      verdict PASS "workspace icons" "workspace 1 is named '$(focused_ws name)' (number $(focused_ws num))"
    else
      verdict FAIL "workspace icons" "workspace is named '$(focused_ws name)' (number $(focused_ws num)), want '1 <icon>'"
    fi
  else
    shot terminal
    verdict FAIL "$MN+Return" "no Alacritty window within 10 s"
  fi
  pause
  key "$M+Return"
  if wait_until 10 terminals_at_least 2; then
    pause 2.0   # a new terminal's first frame takes a moment on llvmpipe
    shot two-terminals
    # Two tiled windows: centring must be released, so each gets about half the width.
    halves() {
      tree_windows Alacritty |
        jq -e --argjson ow "$(out_rect | jq '.width')" '[.[].rect.width / $ow] | all(. > 0.4 and . < 0.6)'
    }
    widths=$(tree_windows Alacritty | jq -c '[.[].rect.width]')
    if wait_until 3 halves; then
      verdict PASS "$MN+Return (2nd)" "two terminals side by side, widths $widths"
    else
      verdict FAIL "$MN+Return (2nd)" "widths $widths of $(out_rect | jq '.width') px: not two halves (centring kept?)"
    fi
    if [ "$TEST_MOD" = alt ]; then
      # The old habit does nothing (mod-Mod1.conf): it must not reach the focused terminal as
      # Enter and run what was typed there.
      ran="$HOME/super-return-ran"
      rm -f "$ran"
      xdotool type --delay 40 "touch $ran"
      pause 0.4
      key super+Return
      pause 1.5
      if [ -e "$ran" ]; then
        verdict FAIL "  Super+Return (MOD=alt)" "reached the terminal as Enter: the typed command ran"
      elif [ "$(n_tree_windows Alacritty)" -ne 2 ]; then
        verdict FAIL "  Super+Return (MOD=alt)" "$(n_tree_windows Alacritty) Alacritty windows now, want 2"
      else
        verdict PASS "  Super+Return (MOD=alt)" "does nothing: the typed command did not run, no terminal opened"
      fi
      key ctrl+u   # drop the typed line
    fi
  else
    shot two-terminals
    verdict FAIL "$MN+Return (2nd)" "second terminal did not appear"
  fi
else
  verdict SKIP "$MN+Return" "bin/spark-launch missing"
fi

say "cheatsheet"
pause
if need bin/spark-keys; then
  if rofi_step "$MN+/ cheatsheet" cheatsheet "$M+slash"; then
    xdotool type --delay 60 split
    pause 0.9
    shot cheatsheet-search-split
    if rofi_open; then verdict PASS "  type 'split'" "rofi still open while searching"
    else verdict FAIL "  type 'split'" "rofi closed while typing"; fi
    before=$(rofi_title)
    key ctrl+l
    pause 0.9
    shot cheatsheet-next-page
    after=$(rofi_title)
    if rofi_open && [ "$before" != "$after" ]; then
      verdict PASS "  Ctrl+l next page" "'$before' -> '$after'"
    elif rofi_open; then
      verdict FAIL "  Ctrl+l next page" "still on '$after' (Ctrl+l did not switch page)"
    else
      verdict FAIL "  Ctrl+l next page" "rofi closed"
    fi
    key Escape
    if wait_until 3 rofi_closed; then verdict PASS "  Esc" "cheatsheet closed"
    else verdict FAIL "  Esc" "rofi still open after Escape"; close_rofi; fi
    # Enter runs the first match, and matches keep the cheatsheet's order: "fullscreen"
    # must run Super+F, not land on a zathura row further down.
    fullscreen_on() { i3-msg -t get_tree 2>/dev/null | jq -e '[.. | objects | select(.fullscreen_mode? == 1)] | length > 0' >/dev/null; }
    pause
    key "$M+slash"
    if wait_until 6 rofi_open; then
      pause 0.6
      xdotool type --delay 40 fullscreen
      pause 0.6
      key Return
      if wait_until 4 fullscreen_on; then
        verdict PASS "  'fullscreen' + Enter" "ran $MN+F (fullscreen toggle)"
        i3-msg fullscreen disable >/dev/null 2>&1
      else
        verdict FAIL "  'fullscreen' + Enter" "no window went fullscreen (another row ran, or nothing)"
      fi
      wait_until 3 rofi_closed || close_rofi
    else
      verdict FAIL "  'fullscreen' + Enter" "cheatsheet did not open"
    fi
    pause
    key "$M+slash"
    if wait_until 6 rofi_open; then
      pause 0.6
      key "$M+slash"
      if wait_until 3 rofi_closed; then verdict PASS "  $MN+/ again" "closes the cheatsheet"
      else verdict FAIL "  $MN+/ again" "still open (typed a / instead)"; close_rofi; fi
    fi
  fi
  rofi_stderr_check "$MN+/ cheatsheet"
else
  verdict SKIP "$MN+/ cheatsheet" "bin/spark-keys missing"
fi

say "palette"
pause
if need bin/spark-palette; then
  if rofi_step "$MN+; palette" palette "$M+semicolon"; then
    xdotool type --delay 60 theme
    pause 0.9
    shot palette-theme
    if rofi_open; then verdict PASS "  type 'theme'" "palette filtered, still open"
    else verdict FAIL "  type 'theme'" "palette closed while typing"; fi
    close_rofi
    # An i3 command typed in full runs as typed (no row may match its words), and a bare
    # workspace number means `workspace number N` (the names carry app icons).
    pause
    key "$M+semicolon"
    if wait_until 6 rofi_open; then
      pause 0.6
      xdotool type --delay 40 "workspace 2"
      pause 0.6
      key Return
      on_ws() { [ "$(focused_ws num)" = "$1" ]; }
      if wait_until 5 on_ws 2; then
        verdict PASS "  'workspace 2' + Enter" "ran as typed: on workspace '$(focused_ws name)' (number 2)"
      else
        verdict FAIL "  'workspace 2' + Enter" "on workspace '$(focused_ws name)', not number 2 (a palette row ran instead?)"
      fi
      wait_until 3 rofi_closed || close_rofi
      i3-msg 'workspace number 1' >/dev/null 2>&1
      wait_until 3 on_ws 1
    else
      verdict FAIL "  'workspace 2' + Enter" "palette did not open"
    fi
    if [ "$TEST_MOD" = alt ]; then   # the palette's own key closes it (rofi -kb-cancel)
      pause
      key "$M+semicolon"
      if wait_until 6 rofi_open; then
        pause 0.6
        key "$M+semicolon"
        if wait_until 3 rofi_closed; then verdict PASS "  $MN+; again" "closes the palette"
        else verdict FAIL "  $MN+; again" "still open (typed a ; instead)"; close_rofi; fi
      else
        verdict FAIL "  $MN+; again" "palette did not open"
      fi
    fi
  fi
  rofi_stderr_check "$MN+; palette"
else
  verdict SKIP "$MN+; palette" "bin/spark-palette missing"
fi

say "launcher"
pause
# The launcher's image panel shows ~/.cache/spark-desktop/panel.png (spark-wallpaper writes
# it with every wallpaper); without it rofi draws the gradient fallback.
panel="${XDG_CACHE_HOME:-$HOME/.cache}/spark-desktop/panel.png"
if need bin/spark-wallpaper; then wait_until 10 test -s "$panel"; fi
if [ -s "$panel" ]; then note "image panel: $panel ($(identify -format '%wx%h' "$panel" 2>/dev/null))"
else note "image panel: no panel.png, so the launcher shows its gradient fallback"; fi
if ROFI_SETTLE=1.4 rofi_step "$MN+d launcher" launcher "$M+d"; then
  close_rofi
fi
rofi_stderr_check "$MN+d launcher"

say "modes"
for m in "r:RESIZE:resize-mode" "o:OPEN:open-mode"; do
  pause
  IFS=: read -r k want shotname <<<"$m"
  key "$M+$k"
  if wait_until 3 mode_is "$want"; then
    pause 0.6
    shot "$shotname"
    verdict PASS "$MN+$k $want mode" "bar hint: '$(i3_mode | cut -c1-60)…'"
  else
    shot "$shotname"
    verdict FAIL "$MN+$k $want mode" "binding state is '$(i3_mode)'"
  fi
  key Escape
  if wait_until 3 mode_is default; then verdict PASS "  Esc" "back to default mode"
  else verdict FAIL "  Esc" "still in '$(i3_mode)'"; i3-msg 'mode "default"' >/dev/null 2>&1; fi
done

say "dropdown"
pause
if need bin/spark-dropdown; then
  key "$M+grave"
  if wait_until 10 dropdown_visible; then
    pause 1.0
    shot dropdown
    floating=$(i3-msg -t get_tree | jq -r '[.. | objects | select(.window_properties?.instance? == "spark-dropdown")][0].floating')
    if [[ "$floating" == *_on ]]; then
      verdict PASS "$MN+\` dropdown" "visible and floating ($floating)"
    else
      verdict FAIL "$MN+\` dropdown" "visible but not floating ($floating)"
    fi
    pause
    key "$M+grave"
    if wait_until 4 dropdown_hidden; then
      pause 0.6
      shot dropdown-hidden
      verdict PASS "$MN+\` again" "dropdown hidden (scratchpad)"
    else
      shot dropdown-hidden
      verdict FAIL "$MN+\` again" "dropdown still visible"
    fi
  else
    shot dropdown
    verdict FAIL "$MN+\` dropdown" "no spark-dropdown window within 10 s"
  fi
else
  verdict SKIP "$MN+\` dropdown" "bin/spark-dropdown missing"
fi

say "notification"
pause
dunstctl close-all >/dev/null 2>&1
if bus_has_owner org.freedesktop.Notifications; then
  notify-send -a spark-test "Scenario notification" "Sent by test/scenario.sh: frame, font and icon come from the generated dunstrc" 2>>"$LOGS/notify-send.txt"
  if wait_until 3 dunst_shown; then
    pause 0.8
    shot notification
    verdict PASS "notify-send" "dunst shows it ($(dunstctl count displayed) displayed)"
  else
    shot notification
    verdict FAIL "notify-send" "nothing displayed by dunst"
  fi
  dunstctl close-all >/dev/null 2>&1
else
  verdict FAIL "notify-send" "no notification daemon on the session bus (dunst not started)"
fi

say "volume card (OSD)"
pause
# Super+F12 = volume up, through bin/spark-osd. The container has no PipeWire: shims/wpctl
# plays one fake sink (lint checks the real no-audio case: spark-osd stays quiet).
dunstctl close-all >/dev/null 2>&1
osd_called() { grep -q 'set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+' "$LOGS/wpctl.log" 2>/dev/null; }
if ! need bin/spark-osd; then
  verdict SKIP "$MN+F12 volume card" "bin/spark-osd missing"
elif [ "$(command -v wpctl)" != "$HERE/shims/wpctl" ]; then
  verdict SKIP "$MN+F12 volume card" "wpctl is not the test shim here"
else
  key "$M+F12"
  if wait_until 4 dunst_shown && osd_called; then
    pause 0.45   # dunst's slide-in; the card stays up 1.2 s
    shot osd
    verdict PASS "$MN+F12 volume card" "spark-osd raised the fake sink to $(wpctl get-volume @DEFAULT_AUDIO_SINK@ | cut -d' ' -f2) and dunst shows its card"
  else
    shot osd
    verdict FAIL "$MN+F12 volume card" "no card within 4 s (wpctl called: $(osd_called && echo yes || echo no))"
  fi
  dunstctl close-all >/dev/null 2>&1
fi

say "showcase"
pause
# spark-showcase: fetch, cava, vim (here: the cheatsheet, no vim in the image) and btop
# tiled on the first empty workspace. cava exits at once here (no sound server), and its
# empty placeholder is closed after 10 s, so 3 panes are normal.
showcase_panes() {
  i3-msg -t get_tree 2>/dev/null |
    jq '[.. | objects | select(.window_properties?.instance? // "" | startswith("spark-showcase-"))] | length'
}
showcase_waiting() {  # placeholders that still wait for their window
  i3-msg -t get_tree 2>/dev/null |
    jq -e '[.. | objects | select((.swallows? // []) | any(.instance? // "" | startswith("^spark-showcase-")))] | length > 0' >/dev/null
}
showcase_ready() { [ "$(showcase_panes)" -ge 3 ] && ! showcase_waiting; }
showcase_gone() { [ "$(showcase_panes)" -eq 0 ] && ! showcase_waiting; }
if need bin/spark-showcase; then
  printf '\n%s ---- spark-showcase\n' "$(date +%T)" >>"$LOGS/commands.txt"
  bin/spark-showcase >>"$LOGS/commands.txt" 2>&1 </dev/null &
  if wait_until 16 showcase_ready; then
    pause 2.0   # btop's and the fetch's first frames
    shot showcase
    n1=$(showcase_panes)
    verdict PASS "spark-showcase" "$n1 panes on workspace $(focused_ws num) (logs/commands.txt)"
    bin/spark-showcase >>"$LOGS/commands.txt" 2>&1 </dev/null
    sleep 1
    n2=$(showcase_panes)
    if [ "$n2" -eq "$n1" ]; then verdict PASS "  again" "a second run went to it and opened nothing ($n2 panes)"
    else verdict FAIL "  again" "a second run changed the panes from $n1 to $n2"; fi
    bin/spark-showcase close >>"$LOGS/commands.txt" 2>&1 </dev/null
    if wait_until 8 showcase_gone; then verdict PASS "  close" "every showcase window closed"
    else verdict FAIL "  close" "$(showcase_panes) showcase window(s) left"; fi
  else
    shot showcase
    verdict FAIL "spark-showcase" "$(showcase_panes) pane(s) after 16 s$(showcase_waiting && echo ', placeholders still waiting')"
    bin/spark-showcase close >/dev/null 2>&1 </dev/null
  fi
  i3-msg 'workspace --no-auto-back-and-forth number 1' >/dev/null 2>&1
else
  verdict SKIP "spark-showcase" "bin/spark-showcase missing"
fi

say "power menu"
pause
if need bin/spark-power; then
  if rofi_cmd_step "power menu" power-menu bin/spark-power menu; then
    close_rofi
  fi
  rofi_stderr_check "power menu"
else
  verdict SKIP "power menu" "bin/spark-power missing"
fi

say "wallpaper picker"
pause
# The first run draws a preview card per style (~/.cache/spark-desktop/thumbs).
if need bin/spark-wallpaper; then
  if ROFI_WAIT=20 ROFI_SETTLE=1.5 rofi_step "$MN+Shift+w wallpaper" wallpaper-picker "$M+shift+w"; then
    close_rofi
  fi
  rofi_stderr_check "$MN+Shift+w wallpaper"
else
  verdict SKIP "$MN+Shift+w wallpaper" "bin/spark-wallpaper missing"
fi

say "theme picker"
pause
# spark-theme with no arguments: a card per theme (drawn once into ~/.cache/spark-desktop/swatches)
if need bin/spark-theme; then
  theme_before=$(conf_value THEME midnight)
  if ROFI_WAIT=15 ROFI_SETTLE=1.5 rofi_cmd_step "theme picker" theme-picker bin/spark-theme; then
    close_rofi
    sleep 0.5
    if [ "$(conf_value THEME midnight)" = "$theme_before" ]; then
      verdict PASS "  Esc" "picker closed, theme unchanged ($theme_before)"
    else
      verdict FAIL "  Esc" "THEME changed from $theme_before to $(conf_value THEME midnight)"
    fi
  fi
  rofi_stderr_check "theme picker"
else
  verdict SKIP "theme picker" "bin/spark-theme missing"
fi

say "clipboard"
pause
if need bin/spark-clip; then
  if copyq count >/dev/null 2>&1; then
    copyq add "first clipboard item" >/dev/null 2>&1
    copyq add "second item: spark-desktop scenario" >/dev/null 2>&1
    note "copyq server up; added two items (history: $(copyq count 2>/dev/null))"
  else
    note "copyq server not reachable before $MN+c (spark-clip should start it)"
  fi
  if rofi_step "$MN+c clipboard" clipboard "$M+c"; then
    close_rofi
  fi
  rofi_stderr_check "$MN+c clipboard"
else
  verdict SKIP "$MN+c clipboard" "bin/spark-clip missing"
fi

say "theme"
pause
SPARK_ACCENT=$(sed -nE 's/^accent=#?([0-9A-Fa-f]{6}).*/\1/p' themes/spark.theme)
theme_applied() {
  grep -qiE '^THEME="?spark"?' spark.conf &&
    { [ ! -f config/i3/theme.conf ] || grep -qi "$SPARK_ACCENT" config/i3/theme.conf; }
}
bin/spark-theme apply spark >"$LOGS/theme-apply.txt" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && wait_until 5 theme_applied; then
  if need bin/spark-wallpaper; then   # the spark wallpaper at this size is generated now
    wait_until 30 compgen -G "wallpapers/spark-*.png"
  fi
  # spark-theme relaunches the bar, and so does the i3 reload it triggers (spark-autostart
  # re-applies on reload): wait for a bar that stays up.
  bar_back=0
  if wait_stable 30 2 bar_visible; then
    bar_back=1
    wait_until 10 bar_drawn && bar_back=2
  fi
  pause 1.0
  shot theme-spark
  verdict PASS "spark-theme apply spark" "THEME=spark, i3 colours re-rendered (logs/theme-apply.txt)"
  case "$bar_back" in
    2) verdict PASS "  bar after apply" "polybar relaunched, stayed up and drew its modules" ;;
    1) verdict FAIL "  bar after apply" "bar window is back but nothing is drawn on it (shots: theme-spark)" ;;
    *) verdict FAIL "  bar after apply" "no bar that stays up for 2 s within 30 s of the theme switch" ;;
  esac
  # spark-theme apply re-renders picom.conf and runs `spark-compositor reload`: picom must
  # survive that, still the vendored one
  if [ "${COMPOSITOR:-on}" = on ] && need bin/spark-compositor; then
    cstatus=$(bin/spark-compositor status 2>/dev/null)
    if [[ "$cstatus" == on* ]] && { ! vendor_ok picom || [[ "$cstatus" == *"(vendored)"* ]]; }; then
      verdict PASS "  picom after apply" "$cstatus"
    else
      verdict FAIL "  picom after apply" "spark-compositor status: ${cstatus:-nothing} (logs/state/picom.log)"
    fi
  fi
else
  shot theme-spark
  verdict FAIL "spark-theme apply spark" "exit $rc: $(tail -n1 "$LOGS/theme-apply.txt" | cut -c1-80)"
fi

say "zen"
pause
if need bin/spark-zen; then
  key "$M+z"
  if wait_until 4 zen_on; then
    pause 0.8
    shot zen
    verdict PASS "$MN+z zen" "bar hidden, workspace fills the output $(out_rect)"
  else
    shot zen
    verdict FAIL "$MN+z zen" "workspace $(ws_rect) vs output $(out_rect), bar visible: $(bar_visible && echo yes || echo no)"
  fi
  pause
  key "$M+z"
  if wait_until 4 zen_off; then
    pause 0.8
    shot zen-off
    verdict PASS "$MN+z again" "bar and gaps back, workspace $(ws_rect)"
  else
    shot zen-off
    verdict FAIL "$MN+z again" "workspace $(ws_rect), bar visible: $(bar_visible && echo yes || echo no)"
  fi
else
  verdict SKIP "$MN+z zen" "bin/spark-zen missing"
fi

say "system mode"
pause
key "$M+x"
if wait_until 3 mode_is SYSTEM; then
  pause 0.6
  shot system-mode
  verdict PASS "$MN+x SYSTEM mode" "bar hint: '$(i3_mode | cut -c1-60)…'"
else
  shot system-mode
  verdict FAIL "$MN+x SYSTEM mode" "binding state is '$(i3_mode)'"
fi
key Escape
if wait_until 3 mode_is default; then verdict PASS "  Esc" "cancelled, nothing else happened"
else verdict FAIL "  Esc" "still in '$(i3_mode)'"; i3-msg 'mode "default"' >/dev/null 2>&1; fi

if need bin/spark-input; then
  say "main key toggle"
  # System mode's m runs `spark-input mod-toggle`: spark.conf, the X resources and i3's
  # bindings switch to the other key at once (one reload), and the other key's System mode
  # switches back the same way (DESIGN.md 19.5). The walk goes on with its own key.
  case "$TEST_MOD" in
    alt) OM=super OMN=Super ;;
    *) OM=alt OMN=Alt ;;
  esac
  mod_x() { if [ "$1" = alt ]; then echo Mod1; else echo Mod4; fi; }   # i3's name for a MOD value
  i3_terminal_mod() {  # the modifier of the terminal binding i3 loaded last
    i3-msg -r -t get_config 2>/dev/null | jq -r '.included_configs[]?.variable_replaced_contents' |
      sed -nE 's/^bindsym (Mod[14])\+Return +exec .*spark-launch terminal.*/\1/p' | head -n1
  }
  main_key_is() {  # main_key_is super|alt → spark.conf, the X resources and i3 all say so
    [ "$(conf_value MOD super)" = "$1" ] &&
      [ "$(xrdb -query 2>/dev/null | awk -F':[ \t]*' '$1 == "spark.mod" { print $2 }')" = "$(mod_x "$1")" ] &&
      [ "$(i3_terminal_mod)" = "$(mod_x "$1")" ]
  }
  main_key_card() {  # the body of the toggle's notification for KEY (closing it put it in history)
    dunstctl close-all >/dev/null 2>&1
    dunstctl history 2>/dev/null |   # the newest such card, whole (its body has two lines)
      jq -r --arg s "Main key: $1" '[.data[0][] | select(.summary.data == $s) | .body.data][0] // empty' 2>/dev/null |
      sed 's/<[^>]*>//g' | tr -s ' \n' ' '
  }
  card_says() { [ -n "$(main_key_card "$1")" ]; }
  pause
  key "$M+x"
  wait_until 3 mode_is SYSTEM
  key m
  if wait_until 10 main_key_is "$OM"; then
    wait_stable 30 2 bar_visible   # the reload watcher relaunches the bar
    wait_until 5 card_says "$OMN"
    card=$(main_key_card "$OMN")
    if [[ "$card" == *"$OMN+Enter "* && "$card" == *"$OMN+X then M"* ]]; then
      verdict PASS "$MN+x ▸ m main key" "MOD=$OM in spark.conf, spark.mod=$(mod_x "$OM"), i3 binds $OMN+Return; card: ${card:0:60}"
    else
      verdict FAIL "$MN+x ▸ m main key" "switched, but the notification says '${card:0:90}'"
    fi
  else
    verdict FAIL "$MN+x ▸ m main key" "spark.conf MOD=$(conf_value MOD super), i3's terminal key on '$(i3_terminal_mod)', not $(mod_x "$OM")"
  fi
  dunstctl close-all >/dev/null 2>&1
  pause
  key "$OM+x"
  if wait_until 3 mode_is SYSTEM; then
    key m
    if wait_until 10 main_key_is "$TEST_MOD"; then
      wait_stable 30 2 bar_visible
      verdict PASS "  $OMN+x ▸ m back" "the other key opened System mode; MOD=$TEST_MOD and $MN+Return again"
    else
      verdict FAIL "  $OMN+x ▸ m back" "after the second m: MOD=$(conf_value MOD super), i3's terminal key on '$(i3_terminal_mod)'"
    fi
  else
    verdict FAIL "  $OMN+x ▸ m back" "$OMN+x did not open System mode (binding state '$(i3_mode)')"
    i3-msg 'mode "default"' >/dev/null 2>&1
  fi
  if ! main_key_is "$TEST_MOD"; then   # whatever happened, the rest of the walk uses its own key
    bin/spark-input mod "$TEST_MOD" >>"$LOGS/mod-toggle.txt" 2>&1
    wait_until 10 main_key_is "$TEST_MOD"
    wait_stable 30 2 bar_visible
  fi
  dunstctl close-all >/dev/null 2>&1
fi

if need bin/spark-daylight; then
  say "light and dark"
  # System mode's d runs `spark-theme toggle`: spark.conf, every themed program, the wallpaper
  # and what apps are told (gsettings, a shim here) change at once. With APPEARANCE=auto
  # spark-daylight does the same by the clock; here DAYLIGHT moves instead of the clock, and
  # spark-daylight looks every second (SPARK_DAYLIGHT_TICK, set at the top).
  THEME_NOW=$(conf_value THEME midnight)
  paper_of() { sed -nE 's/^bg=#?([0-9A-Fa-f]{6}).*/\1/p' "themes/$THEME_NOW$([ "$1" = light ] && echo -light).theme"; }
  scheme() { gsettings get org.gnome.desktop.interface color-scheme 2>/dev/null | tr -d "'"; }
  shows() {  # shows light|dark → the state file, i3, the terminal, the bar's colours and apps agree
    local bg; bg=$(paper_of "$1")
    [ "$(cut -d' ' -f1 "$SPARK_STATE/appearance" 2>/dev/null)" = "$1" ] && [ "$(scheme)" = "prefer-$1" ] &&
      grep -qi "$bg" config/i3/theme.conf && grep -qi "$bg" config/alacritty/theme.toml &&
      grep -qi "$bg" config/polybar/colors.ini
  }
  brightness() { import -silent -window root -resize 5% -colorspace Gray -format '%[fx:round(100*mean)]' info: 2>/dev/null; }
  is_bright() { [ "$(brightness)" -ge 55 ]; }
  is_dim() { [ "$(brightness)" -le 35 ]; }
  day_card() {  # the body of the newest "Light mode" or "Auto: …" card (closing it put it in history)
    dunstctl close-all >/dev/null 2>&1
    dunstctl history 2>/dev/null |
      jq -r --arg s "$1" '[.data[0][] | select(.summary.data | startswith($s)) | .summary.data + ". " + .body.data][0] // empty' 2>/dev/null
  }
  has_day_card() { [ -n "$(day_card "$1")" ]; }
  before=$(brightness)
  pause
  key "$M+x"
  wait_until 3 mode_is SYSTEM
  key d
  if wait_until 10 shows light && [ "$(conf_value APPEARANCE dark)" = light ]; then
    wait_until 5 has_day_card "Light mode"   # dunst restarts in the new colours, then shows it
    card=$(day_card "Light mode")
    wait_stable 30 2 bar_visible             # the reload watcher relaunches the bar
    if wait_until 30 is_bright; then         # the day wallpaper of this theme is rendered now
      pause 1.0
      shot light
      if [[ "$card" == *"$MN+X then D"* ]]; then
        verdict PASS "$MN+x ▸ d light" "APPEARANCE=light, i3, terminal, bar and apps (prefer-light) follow; the screen's brightness went from $before to $(brightness) %"
      else
        verdict FAIL "$MN+x ▸ d light" "switched, but the notification says '${card:0:90}'"
      fi
      # Two tiled windows lie under the bar here, and by day their shadows show most.
      read -r edge shade < <(bar_outline)
      if [ -z "$shade" ] || ! running picom; then
        verdict SKIP "  nothing outlines the bar" "no bar or no compositor to look at"
      elif [ "$edge" -gt 10 ]; then   # 4-5 is the shadows' own slope; cut off, it was 19-24
        verdict FAIL "  nothing outlines the bar" "a step of $edge levels along the bar's lower edge: the windows' shadows are cut there"
      elif [ "$shade" -gt 4 ] && vendor_ok picom; then   # 1; with the shadows on them, 7-9
        verdict FAIL "  nothing outlines the bar" "the items are $shade levels darker at the bottom: the windows' shadows fall on them"
      else
        verdict PASS "  nothing outlines the bar" "the windows' shadows fade out behind it: $edge levels at its edge, $shade on its items"
      fi
    else
      shot light
      verdict FAIL "$MN+x ▸ d light" "the colours changed, but the screen is still dark (brightness $(brightness) %, before $before %)"
    fi
  else
    shot light
    verdict FAIL "$MN+x ▸ d light" "APPEARANCE=$(conf_value APPEARANCE dark), shown: $(cat "$SPARK_STATE/appearance" 2>/dev/null), apps told '$(scheme)'"
    i3-msg 'mode "default"' >/dev/null 2>&1
  fi
  dunstctl close-all >/dev/null 2>&1

  # auto: light while DAYLIGHT's hours are around now, dark by itself once they are not.
  daylight_hours() {  # daylight_hours FROM TO → save DAYLIGHT, in hours relative to this one
    local h; h=$(date +%-H)
    SPARK_HOME="$SPARK" bash -c '. "$SPARK_HOME/lib/spark.sh" && spark_conf_set DAYLIGHT "$1"' _ \
      "$(printf '%02d:00-%02d:00' $(((h + 24 + $1) % 24)) $(((h + 24 + $2) % 24)))"
  }
  daylight_hours -2 3
  bin/spark-theme auto >"$LOGS/daylight.txt" 2>&1
  if wait_until 10 shows light && wait_until 5 running_script spark-daylight; then
    daylight_hours 6 9                       # and now it is night
    if wait_until 15 shows dark && wait_stable 30 2 bar_visible && wait_until 30 is_dim; then
      verdict PASS "  auto: dark by itself" "APPEARANCE=auto: spark-daylight switched every part when DAYLIGHT's hours ended ($(conf_value APPEARANCE dark), brightness $(brightness) %)"
    else
      verdict FAIL "  auto: dark by itself" "shown: $(cat "$SPARK_STATE/appearance" 2>/dev/null), apps told '$(scheme)', brightness $(brightness) % (logs/state/spark.log)"
    fi
  else
    verdict FAIL "  auto: dark by itself" "spark-theme auto by day: shown $(cat "$SPARK_STATE/appearance" 2>/dev/null), spark-daylight $(running_script spark-daylight && echo runs || echo 'does not run') (logs/daylight.txt)"
  fi
  bin/spark-theme dark >>"$LOGS/daylight.txt" 2>&1
  wait_until 10 shows dark
  wait_stable 30 2 bar_visible

  # The palette finds the switch by its own name: every row used to match "light" (the word
  # was in the markup), and Enter ran the first row of all, the cheatsheet.
  if need bin/spark-palette; then
    pause
    key "$M+semicolon"
    if wait_until 6 rofi_open; then
      pause 0.6
      xdotool type --delay 40 light
      pause 0.9
      shot palette-light
      key Return
      if wait_until 10 shows light; then
        verdict PASS "  palette: 'light' + Enter" "finds the switch: the desktop is light (APPEARANCE=$(conf_value APPEARANCE dark))"
      else
        verdict FAIL "  palette: 'light' + Enter" "still $(cat "$SPARK_STATE/appearance" 2>/dev/null): another row ran?"
      fi
      wait_until 3 rofi_closed || close_rofi
    else
      verdict FAIL "  palette: 'light' + Enter" "palette did not open"
    fi
  fi
  bin/spark-theme dark >>"$LOGS/daylight.txt" 2>&1   # the rest of the walk is dark, whatever happened
  wait_until 10 shows dark
  wait_stable 30 2 bar_visible
  pause
  dunstctl close-all >/dev/null 2>&1
fi

if [ "$TEST_MOD" = alt ] && need bin/spark-shot; then
  say "Super+PrtSc (MOD=alt)"
  pause
  # The window screenshot stays Super+PrtSc: Alt+PrtSc is the kernel's SysRq chord (Xvfb has
  # no kernel keyboard, so only the binding itself can be checked here).
  shots_dir=$(conf_value SCREENSHOT_DIR "")
  shots_dir="${shots_dir:-$HOME/Pictures/Screenshots}"
  n_shots() { find "$shots_dir" -name 'Screenshot_*.png' 2>/dev/null | wc -l; }
  shots_before=$(n_shots)
  new_shot() { [ "$(n_shots)" -gt "$shots_before" ]; }
  key super+Print
  if wait_until 8 new_shot; then
    verdict PASS "Super+PrtSc window shot" "with MOD=alt too, it ran spark-shot window: $(find "$shots_dir" -name 'Screenshot_*.png' -newer "$LOGS/install.txt" | head -n1 | xargs -r basename)"
  else
    verdict FAIL "Super+PrtSc window shot" "no new screenshot in $shots_dir within 8 s"
  fi
  dunstctl close-all >/dev/null 2>&1
fi

say "lock"
pause
# spark-lock runs the vendored i3lock-color when it is usable here and /etc/pam.d/i3lock
# exists (DESIGN.md 17.4), else the apt i3lock.
locker_running() { running i3lock || running i3lock-color; }
no_locker() { ! locker_running; }
want_locker=i3lock
vendor_ok i3lock-color && [ -e /etc/pam.d/i3lock ] && want_locker=i3lock-color
if need bin/spark-lock; then
  key "$M+shift+x"
  if wait_until 12 locker_running; then
    pause 1.5
    shot lock
    paused=$(dunstctl is-paused 2>/dev/null)
    locker=i3lock
    running i3lock-color && locker=i3lock-color
    if [ "$locker" = "$want_locker" ]; then
      verdict PASS "$MN+Shift+x lock" "$locker running (dunst paused: ${paused:-?})"
    else
      verdict FAIL "$MN+Shift+x lock" "$locker running, but $want_locker should lock here (logs/state/spark.log)"
    fi
    pkill -u "$(id -u)" -x 'i3lock(-color)?'
    wait_until 5 no_locker
    sleep 1.5
    if [ "$(dunstctl is-paused 2>/dev/null)" = false ]; then
      verdict PASS "  unlock" "$locker gone, dunst un-paused again"
    else
      verdict FAIL "  unlock" "dunst still paused after $locker exited"
    fi
  else
    shot lock
    verdict FAIL "$MN+Shift+x lock" "no i3lock or i3lock-color within 12 s"
  fi
else
  verdict SKIP "$MN+Shift+x lock" "bin/spark-lock missing"
fi
pause 1.0
shot final

# ------------------------------------------------------------------ 4. health at the end
say "health"
if i3-msg -t get_version >/dev/null 2>&1; then
  verdict PASS "i3 alive" "still answering after the walk"
else
  verdict FAIL "i3 alive" "i3 is gone (crashed or exited)"
fi
# One of each daemon: a second copy means a start race (e.g. launch.sh run twice).
dupes=""
for p in polybar dunst picom copyq xsettingsd; do
  n=$(n_proc "$p")
  [ "$n" -gt 1 ] && [ "$p" != polybar ] && dupes+=" $p×$n"
done
nbars=$(n_proc polybar)
nmon=$(i3-msg -t get_outputs 2>/dev/null | jq '[.[] | select(.active)] | length')
[ "$nbars" -gt "${nmon:-1}" ] && dupes+=" polybar×$nbars(for ${nmon:-1} monitor)"
for s in spark-autotile spark-hotplug spark-wsnames spark-daylight; do
  n=$(pgrep -u "$(id -u)" -f "bin/$s( |$)" | wc -l)
  [ "$n" -gt 1 ] && dupes+=" $s×$n"
done
if [ -z "$dupes" ]; then
  verdict PASS "single instances" "no duplicated daemons"
else
  verdict FAIL "single instances" "duplicates:$dupes"
fi
# Without xss-lock the screen never locks on idle: the reload watcher runs
# `spark-autostart --idle-guard` after each quiet minute; here it runs at once.
if need bin/spark-autostart && command -v xss-lock >/dev/null 2>&1 && running xss-lock; then
  pkill -u "$(id -u)" -x xss-lock 2>/dev/null
  wait_until 3 not_running xss-lock
  bin/spark-autostart --idle-guard >>"$LOGS/commands.txt" 2>&1
  if wait_until 5 running xss-lock; then
    verdict PASS "idle lock guard" "xss-lock killed; spark-autostart --idle-guard started it again"
  else
    verdict FAIL "idle lock guard" "xss-lock is gone and --idle-guard did not start it"
  fi
fi
i3log="$SPARK_STATE/i3.log"
[ -f "$i3log" ] || i3log="$LOGS/i3-direct.txt"
if [ -f "$i3log" ]; then
  errs=$(grep -E 'ERROR' "$i3log" | grep -vE 'Could not get output|_NET_WM_' | head -n 3)
  if [ -z "$errs" ]; then
    verdict PASS "i3 log" "no ERROR lines ($i3log)"
  else
    verdict FAIL "i3 log" "$(head -n1 <<<"$errs" | sed 's/^.* - //' | cut -c1-100)"
  fi
fi
# polybar: container-only notices (no Wi-Fi, no PulseAudio) are expected here.
shopt -s nullglob
pblogs=("$SPARK_STATE"/polybar*.log)
shopt -u nullglob
if [ "${#pblogs[@]}" -gt 0 ]; then
  # Allowed: container-only notices, and the i3 module's complaint while a bar shuts down.
  errs=$(cat "${pblogs[@]}" | grep -E '\|(error|warn):' |
         grep -vE 'Invalid network interface|No interface found for type|Could not connect pulseaudio|Failed to query interface|reconnect socket|Unexpected EOF' |
         head -n 3)
  if [ -z "$errs" ]; then
    verdict PASS "polybar logs" "no errors besides container-only ones (${#pblogs[@]} log file(s))"
  else
    verdict FAIL "polybar logs" "$(head -n1 <<<"$errs" | cut -c1-100)"
  fi
fi
# Hard rule 7: missing nvidia-smi/tailscale/ibus/audio must not pop up errors.
dunstctl close-all >/dev/null 2>&1
dunstctl history 2>/dev/null |
  jq -r '.data[0][]? | "\(.appname.data)\t\(.urgency.data)\t\(.summary.data)\t\(.body.data)"' \
  >"$LOGS/notifications.tsv" 2>/dev/null
total=$(wc -l <"$LOGS/notifications.tsv")
bad=$(awk -F'\t' '$1 != "spark-test" && $1 != "spark-lint" && (toupper($2) == "CRITICAL" || tolower($3 " " $4) ~ /error|fail|missing|not found|cannot|could not|traceback/)' \
      "$LOGS/notifications.tsv")
if [ -n "$bad" ]; then
  verdict FAIL "no error popups" "$(wc -l <<<"$bad") error-looking notification(s), e.g. '$(head -n1 <<<"$bad" | cut -f1,3 | tr '\t' ':' | cut -c1-80)'"
elif [ "$total" -gt 25 ]; then
  verdict FAIL "no error popups" "$total notifications in one short session (a loop?)"
else
  verdict PASS "no error popups" "$total notification(s), none look like errors (logs/notifications.tsv)"
fi
if [ -f "$LOGS/rofi.log" ]; then
  calls=$(grep -c '^=== ' "$LOGS/rofi.log")
  nbad=$(grep -vE '^(===|---) ' "$LOGS/rofi.log" | grep -cE "$ROFI_BAD")
  if [ "$nbad" -eq 0 ]; then
    verdict PASS "rofi calls" "$calls call(s), no warnings or tracebacks on stderr (logs/rofi.log)"
  elif [ "$ROFI_STEP_FAILS" -gt 0 ]; then
    note "rofi calls: $nbad warning/traceback line(s) in logs/rofi.log, reported with the steps above"
  else
    verdict FAIL "rofi calls" "$nbad warning/traceback line(s) in logs/rofi.log, e.g. $(grep -vE '^(===|---) ' "$LOGS/rofi.log" | grep -m1 -E "$ROFI_BAD" | cut -c1-80)"
  fi
fi
# The session's end, last of all: apps go back to the light or dark that GNOME itself has set
# (the gsettings shim started with 'default'; the session told apps prefer-dark or -light).
if need bin/spark-daylight; then
  collect_logs   # while i3 still answers
  told=$(gsettings get org.gnome.desktop.interface color-scheme 2>/dev/null | tr -d "'")
  scheme_back() { [ "$(gsettings get org.gnome.desktop.interface color-scheme 2>/dev/null)" = "'default'" ]; }
  daylight_gone() { ! running_script spark-daylight; }
  i3-msg exit >/dev/null 2>&1
  if wait_until 20 scheme_back && wait_until 20 daylight_gone; then
    verdict PASS "logout" "GNOME's color-scheme is back to 'default' (the session had set $told); spark-daylight is gone"
  else
    verdict FAIL "logout" "color-scheme is $(gsettings get org.gnome.desktop.interface color-scheme), not 'default'; spark-daylight $(running_script spark-daylight && echo 'still runs' || echo 'is gone')"
  fi
fi
exit_code=$N_FAIL
[ "$exit_code" -gt 125 ] && exit_code=125
exit "$exit_code"
