#!/usr/bin/env bash
# modewatch.sh: gives an i3 binding mode's hint the room it needs. The hint is a pill at
# the end of the left island (the OPEN hint lists 13 keys and is about 1370 px wide), so
# while a mode is active the window title (module xwindow) is hidden on every bar, and on
# bars where the hint would still run into something, also the clock (module date), then
# the right island's system group (gpu cpu memory fs) and then its network group (net
# vpn tailscale), each with its separator. Leaving the mode brings everything back.
#
# Polybar keeps a hidden centre module's width in its layout and pushes the right block
# off the screen when the three blocks no longer fit side by side, so the clock's width
# always counts, hidden or not; only the right island can really give room back.
#
# Started by launch.sh; one instance per login. Event-driven (an i3 IPC subscription),
# no polling. Reconnects when i3 restarts in place and exits once i3 is gone.

# shellcheck source-path=SCRIPTDIR source=lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
usage_if_help "modewatch.sh   (run by launch.sh: makes room for i3 mode hints on the bar)" "$@"

have i3-msg && have polybar-msg || exit 0
spark_single_instance polybar-modewatch

monitors="$SPARK_RUN/polybar-monitors"   # `polybar --list-monitors`, saved by launch.sh
SYSTEM_GROUP=(gpu cpu memory fs sep-net)
NETWORK_GROUP=(net vpn tailscale sep-ctl)

msg() { polybar-msg "$@" >/dev/null 2>&1 9>&-; }

# width MONITOR → its width in px (from "NAME: WxH+X+Y"), or nothing.
width() {
  awk -F': ' -v m="$1" '$1 == m { split($2, a, "x"); print a[1]; exit }' "$monitors" 2>/dev/null
}

# pills_width OUTPUT → the px the workspace pills take on that output (see _bar_pill in
# lib.sh: 22 px of caps and 6 px of lead around each name; with WS_ICONS=on the name is
# 13 pt, 10 px a character plus a 10 px trailing space, otherwise 11 pt, 9 px a
# character plus 6 px). Unknown (no jq): six pills with two icons each.
pills_width() {
  local per=10 extra=10 total=0 name
  [ "${WS_ICONS:-on}" = on ] || per=9 extra=6
  if ! have jq; then
    echo 480
    return
  fi
  while IFS= read -r name; do
    total=$((total + 28 + extra + ${#name} * per))
  done < <(i3-msg -t get_workspaces 2>/dev/null 9>&- |
    jq -r --arg o "$1" '.[] | select(.output == $o) | .name' 2>/dev/null)
  # No workspace on that output: the bar's monitor name and i3's output name differ.
  ((total > 0)) || total=480
  echo "$total"
}

show_all() {
  local m
  msg action "#xwindow.module_show"
  msg action "#date.module_show"
  for m in "${SYSTEM_GROUP[@]}" "${NETWORK_GROUP[@]}"; do msg action "#$m.module_show"; done
}

group() {  # group PID show|hide MODULES...
  local pid=$1 how=$2 m
  shift 2
  for m in "$@"; do msg -p "$pid" action "#$m.module_$how"; done
}

on_mode() {  # on_mode NAME
  local name=$1 pid mon w left need
  if [ "$name" = default ]; then
    show_all
    return
  fi
  spark_conf_load 2>/dev/null   # WS_ICONS may have changed since we started
  msg action "#xwindow.module_hide"
  for pid in $(spark_pgrep -x polybar); do
    mon=$(tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null | sed -n 's/^MONITOR=//p')
    w=$(width "$mon")
    [[ $w =~ ^[0-9]+$ ]] || w=0
    # The left island: cap 15, launcher 22, the pills, the hint pill (34 px + 9 px a
    # character, JetBrains Mono 11 pt), cap 15. Polybar puts 20 px between blocks, the
    # clock island is about 200 px wide, the bar's side margins take 32 px, and the right
    # island is about 900 px wide: 490 without the system group, 170 without the network
    # group too.
    left=$((15 + 22 + $(pills_width "$mon") + 34 + ${#name} * 9 + 15))
    need=$((left + 20 + 200 + 20 + 32))
    if ((w == 0 || 16 + left + 10 > w / 2 - 100)); then
      msg -p "$pid" action "#date.module_hide"
    else
      msg -p "$pid" action "#date.module_show"
    fi
    if ((w == 0 || need + 900 > w)); then
      group "$pid" hide "${SYSTEM_GROUP[@]}"
    else
      group "$pid" show "${SYSTEM_GROUP[@]}"
    fi
    if ((w == 0 || need + 490 > w)); then
      group "$pid" hide "${NETWORK_GROUP[@]}"
    else
      group "$pid" show "${NETWORK_GROUP[@]}"
    fi
  done
}

tries=0
while ((tries < 5)); do
  started=$SECONDS
  # One JSON object per mode change: {"change":"NAME", "pango_markup":false}
  while IFS= read -r event; do
    [[ $event =~ \"change\":\ *\"(([^\"\\]|\\.)*)\" ]] || continue
    on_mode "${BASH_REMATCH[1]}"
  done < <(i3-msg -t subscribe -m '[ "mode" ]' 2>/dev/null 9>&-)
  # The stream ended: i3 restarted in place (reconnect) or quit (give up after 5 tries).
  # Never leave anything hidden in between.
  on_mode default
  if ((SECONDS - started > 10)); then tries=0; else tries=$((tries + 1)); fi
  sleep 1
done
