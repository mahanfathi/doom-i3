#!/usr/bin/env bash
# launch.sh: (re)start polybar, one bar per monitor, the tray on the primary one.
# Called by spark-autostart (start and i3 reload), spark-theme, spark-display and
# spark-compositor. Safe to run repeatedly or concurrently: calls are serialised with
# flock, and each one leaves exactly one fresh bar per monitor.
#
# With picom running the bar is [bar/main]: floating translucent islands on a fully
# transparent window. Without a compositor there is no alpha, so it is [bar/solid]:
# the same modules on one opaque strip. It also starts the helpers the bar relies on:
# scripts/modewatch.sh (room for i3 mode hints) and, with WS_ICONS=on, bin/spark-wsnames
# (app icons in the workspace names); WS_ICONS=off puts the plain names back.
#
# Exits quietly when polybar is not installed, there is no X display, or i3 does not run
# the display (its X server has no i3 socket: GNOME's, e.g. from a tmux pane that still says
# XDG_CURRENT_DESKTOP=i3; --force starts the bars anyway). Bars start without polybar's
# --reload file watcher (its inotify instance could end the bar when the user's ran out):
# spark-theme, spark-display and spark-compositor relaunch it after their changes, and
# Super+Shift+R does after a hand edit of config.ini.
# Logs: $SPARK_STATE/polybar-<monitor>.log (rewritten on every launch).

SPARK="${SPARK_HOME:-$HOME/spark-desktop}"
# shellcheck source-path=SCRIPTDIR source=../../lib/spark.sh
. "$SPARK/lib/spark.sh"
# bar_colors, bar_labels, bar_mode_pill
# shellcheck source-path=SCRIPTDIR source=scripts/lib.sh
. "$SPARK/config/polybar/scripts/lib.sh"
set -u -o pipefail

case "${1:-}" in
  -h | --help)
    echo "usage: launch.sh [--force]   (re)start one polybar per monitor (islands with picom, else a solid strip); tray on the primary"
    exit 0
    ;;
esac

have polybar || exit 0
[ -n "${DISPLAY:-}" ] || exit 0
# Never start bars over another desktop: the X server says whether i3 runs it.
spark_on_i3 || [ "${1:-}" = --force ] || exit 0

config="$SPARK/config/polybar/config.ini"
uid=$(id -u)

# Bar commands call spark-* by name (see config.ini); a plain "i3" login without
# spark-session would not have $SPARK/bin on PATH yet.
case ":$PATH:" in *":$SPARK/bin:"*) ;; *) export PATH="$SPARK/bin:$PATH" ;; esac

# One launch at a time. A concurrent caller waits here, then relaunches with its own,
# newer view of the monitors and the compositor. The bars must not inherit fd 9, or
# they would hold the lock for as long as they run. (An unwritable run dir only costs
# the lock, never the bar.)
if { exec 9>"$SPARK_RUN/polybar-launch.lock"; } 2>/dev/null; then
  flock -w 20 9 || exit 0
fi

bars_running() { spark_pgrep -x polybar >/dev/null 2>&1; }   # this session's (not a container's)

wait_bars_gone() {  # wait_bars_gone TENTHS → true once no bar is left
  local i
  for ((i = 0; i < $1; i++)); do
    bars_running || return 0
    sleep 0.1
  done
  ! bars_running
}

# --- stop the running bars: ask over IPC, then insist ---------------------------
if bars_running; then
  have polybar-msg && polybar-msg cmd quit >/dev/null 2>&1
  if ! wait_bars_gone 20; then
    spark_pkill polybar 2>/dev/null
    wait_bars_gone 20 || { spark_pkill -KILL polybar 2>/dev/null; wait_bars_gone 10; }
  fi
fi

# --- islands or solid ------------------------------------------------------------
# Transparency needs a compositor: without one the transparent margins and island
# corners would be painted black, so the bar becomes one opaque strip instead.
if spark_running picom; then
  bar=main look=islands
else
  bar=solid look=solid
fi

# Island caps, workspace and mode pills, the clock label (see bar_labels in
# scripts/lib.sh). Built from colors.ini on every launch, so `spark-theme apply`
# recolours them too.
unset BAR_CAP_L BAR_CAP_R BAR_WS_FOCUSED BAR_WS_VISIBLE BAR_WS_URGENT BAR_WS_UNFOCUSED \
  BAR_MODE BAR_DATE_LABEL
bar_labels "$look" || spark_log "polybar: no colors.ini yet (run spark-theme render); plain labels"

# --- what this machine can show (the config hides the rest) ----------------------
# Wi-Fi: the first interface with a wireless/ dir, the same test polybar uses.
wlan=""
for dev in /sys/class/net/*/wireless; do
  [ -d "$dev" ] || continue
  dev=${dev%/wireless}
  wlan=${dev##*/}
  break
done
if [ -n "$wlan" ]; then
  export BAR_WLAN="$wlan" BAR_NET_TYPE=internal/network
else
  export BAR_WLAN="" BAR_NET_TYPE=custom/text
fi

# PulseAudio API (pipewire-pulse here): without its socket the module would log an
# error on every start.
if [ -n "${PULSE_SERVER:-}" ] || [ -S "${XDG_RUNTIME_DIR:-/run/user/$uid}/pulse/native" ]; then
  pulse=1
  export BAR_PULSE_TYPE=internal/pulseaudio
else
  pulse=0
  export BAR_PULSE_TYPE=custom/text
fi

# Group separators: a label only when the group after it can show something (an empty
# label hides the module). The control group always has the tray on the primary monitor.
sep="│" sep_net="" sep_ctl=""
if [ -n "$wlan" ] || have tailscale || have globalprotect || [ -e /sys/class/net/gpd0 ] ||
  [ -d /opt/paloaltonetworks/globalprotect ]; then
  sep_net=$sep
fi
if [ "$pulse" = 1 ] || have ibus || have dunstctl || [ -x "$SPARK/bin/spark-dnd" ]; then
  sep_ctl=$sep
fi

# --- one bar per monitor ----------------------------------------------------------
# `polybar --list-monitors` prints "NAME: WxH+X+Y" plus " (primary)" for the primary.
listing=$(timeout 5 polybar --list-monitors 2>/dev/null)
monitors=() widths=() primary=""
while IFS= read -r line; do
  name=${line%%:*}
  [ -n "$name" ] || continue
  geom=${line#*: }
  monitors+=("$name")
  widths+=("${geom%%x*}")
  case "$line" in *"(primary)"*) [ -n "$primary" ] || primary=$name ;; esac
done <<<"$listing"
if ((${#monitors[@]} == 0)); then
  # No lit monitor (or no X): a bar would only log errors. spark-display runs this
  # script again after the next layout change.
  spark_log "polybar: no monitors listed; no bar started"
  exit 0
fi
[ -n "$primary" ] || primary=${monitors[0]}

for i in "${!monitors[@]}"; do
  mon=${monitors[i]} width=${widths[i]}
  tray=custom/text ctl=$sep_ctl
  if [ "$mon" = "$primary" ]; then
    tray=internal/tray ctl=$sep
  fi
  # Mode hints: modewatch.sh clears the title, the clock and if needed the right
  # island's system group out of their way; on a narrow monitor also cut them to what
  # still fits (about 1100 px for the rest: margins, launcher, six workspace pills and
  # the right island without its system group; 8.8 px per character).
  extra=()
  if [ -n "${BAR_MODE:-}" ] && [[ $width =~ ^[0-9]+$ ]]; then
    max=$(((width - 1100) * 10 / 88))
    ((max < 40)) && max=40
    extra+=("BAR_MODE=$(bar_mode_pill "$max")")
  fi
  # A log that cannot be opened would make bash skip the command, so fall back.
  log="$SPARK_STATE/polybar-$mon.log"
  { : >"$log"; } 2>/dev/null || log=/dev/null
  # BAR_WIDTH and BAR_WS_ICONS are for scripts/title.py, which keeps the title clear of
  # the clock.
  env "${extra[@]}" MONITOR="$mon" BAR_WIDTH="$width" BAR_WS_ICONS="${WS_ICONS:-on}" \
    BAR_TRAY_TYPE="$tray" BAR_SEP_NET="$sep_net" BAR_SEP_CTL="$ctl" \
    setsid -f polybar --config="$config" "$bar" >"$log" 2>&1 </dev/null 9>&-
done

spark_log "polybar: ${#monitors[@]} $bar bar(s) on ${monitors[*]} (tray on $primary)"

# The custom/ipc modules (ime, dnd) run their first hook while the bar starts, and
# polybar 3.7 can draw before that output lands, leaving a literal "%output%" until the
# next hook run. So once each bar answers on IPC, run their hooks again, and once more
# about 2 s later for every bar: under heavy load a bar can answer IPC before its
# modules act on it, and that first nudge is lost (seen in one of three loaded runs).
# In the background, without the launch lock: it must not hold up the next launch.
nudge_hooks() {  # nudge_hooks PID → true once that bar took the actions
  polybar-msg -p "$1" action "#ime.hook.0" >/dev/null 2>&1 &&
    polybar-msg -p "$1" action "#dnd.hook.0" >/dev/null 2>&1
}
if have polybar-msg; then
  (
    nudged=" "
    for ((i = 0; i < 40; i++)); do
      sleep 0.25
      for pid in $(spark_pgrep -x polybar); do
        case "$nudged" in *" $pid "*) continue ;; esac
        nudge_hooks "$pid" && nudged+="$pid "
      done
      (($(wc -w <<<"$nudged") >= ${#monitors[@]})) && break
    done
    sleep 2
    for pid in $(spark_pgrep -x polybar); do nudge_hooks "$pid"; done
  ) >/dev/null 2>&1 </dev/null 9>&- &
fi

# --- helpers that follow i3 (single-instance, so starting them on every launch is
# harmless). modewatch hides the window title (and the clock where needed) while an i3
# mode shows its hint; it reads the monitor widths saved here.
{ printf '%s\n' "$listing" >"$SPARK_RUN/polybar-monitors"; } 2>/dev/null
if have i3-msg && i3-msg -t get_version >/dev/null 2>&1; then
  watch="$SPARK/config/polybar/scripts/modewatch.sh"
  [ -x "$watch" ] && setsid -f "$watch" >/dev/null 2>&1 </dev/null 9>&-
  # App icons in the workspace names. With WS_ICONS=off, --restore stops a running
  # daemon (which puts the plain names back) and cleans up after one that died.
  wsnames="$SPARK/bin/spark-wsnames"
  if [ -x "$wsnames" ]; then
    wslog="$SPARK_STATE/wsnames.log"
    { : >>"$wslog"; } 2>/dev/null || wslog=/dev/null
    if [ "${WS_ICONS:-on}" = on ]; then
      spark_running spark-wsnames || setsid -f "$wsnames" >>"$wslog" 2>&1 </dev/null 9>&-
    else
      setsid -f "$wsnames" --restore >>"$wslog" 2>&1 </dev/null 9>&-
    fi
  fi
fi

# --- zen mode (spark-zen) hides the bar; keep it hidden across a relaunch ------------
# New bars always map visible, so hide each one as soon as its IPC socket answers.
# spark-zen status also checks the gaps, so a stale "on" (after an i3 reload) is ignored.
if [ "$(cat "$SPARK_RUN/zen" 2>/dev/null)" = on ] && have polybar-msg &&
  [ "$(timeout 2 "$SPARK/bin/spark-zen" status 2>/dev/null)" = on ]; then
  hidden=" "
  for ((i = 0; i < 50; i++)); do
    for pid in $(spark_pgrep -x polybar); do
      case "$hidden" in *" $pid "*) continue ;; esac
      polybar-msg -p "$pid" cmd hide >/dev/null 2>&1 && hidden+="$pid "
    done
    hidden_count=$(wc -w <<<"$hidden")
    ((hidden_count >= ${#monitors[@]})) && break
    sleep 0.1
  done
fi
exit 0
