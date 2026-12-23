#!/usr/bin/env bash
# test/xvfb.sh: run a command on a private Xvfb display, optionally with its own D-Bus
# session bus. lint.sh and scenario.sh also source it for xvfb_start / xvfb_stop.
#
# usage: test/xvfb.sh [-s WxHxD] [-n NUM] [--dbus] [--] CMD [ARGS...]
#   -s WxHxD   screen geometry (default 1920x1080x24)
#   -n NUM     display number to try first (default 99; the next free one is used)
#   --dbus     run CMD under dbus-run-session (a private session bus)
# Exit status is CMD's, or 3 when Xvfb does not come up.
#
# Xvfb gets GLX (Mesa llvmpipe renders it, enough for alacritty and picom's glx backend),
# RANDR (polybar and spark-display list outputs through it) and 96 DPI like the real box.
# Never point this at a real display: it only ever starts its own server.

XVFB_PID=""
XVFB_LOG=""

xvfb_start() {  # xvfb_start [WxHxD] [NUM] → exports DISPLAY; returns 0 once the server answers
  local geom="${1:-1920x1080x24}" n="${2:-99}" i
  if ! command -v Xvfb >/dev/null 2>&1; then
    echo "xvfb: Xvfb is not installed" >&2
    return 1
  fi
  # Next free display: a lock file or socket means another server owns that number.
  while [ -e "/tmp/.X$n-lock" ] || [ -e "/tmp/.X11-unix/X$n" ]; do n=$((n + 1)); done
  XVFB_LOG="${TMPDIR:-/tmp}/xvfb-$n.log"
  # -nolisten tcp: unix socket only. -noreset: keep running when the last client leaves
  # (lint starts and stops many short-lived clients).
  Xvfb ":$n" -screen 0 "$geom" +extension GLX +extension RANDR -dpi 96 \
    -nolisten tcp -noreset >"$XVFB_LOG" 2>&1 &
  XVFB_PID=$!
  export DISPLAY=":$n"
  for i in $(seq 1 100); do
    if xdpyinfo >/dev/null 2>&1 || xset q >/dev/null 2>&1; then
      return 0
    fi
    kill -0 "$XVFB_PID" 2>/dev/null || break   # it died: no point waiting
    sleep 0.1
  done
  echo "xvfb: Xvfb :$n did not come up after ${i}x0.1 s; log follows:" >&2
  cat "$XVFB_LOG" >&2 2>/dev/null
  xvfb_stop
  return 1
}

xvfb_stop() {  # xvfb_stop → stop the server started by xvfb_start (safe to call twice)
  if [ -n "$XVFB_PID" ]; then
    kill "$XVFB_PID" 2>/dev/null
    wait "$XVFB_PID" 2>/dev/null
    XVFB_PID=""
  fi
  return 0
}

_xvfb_usage() {
  sed -n '5,9s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"
}

# Executed directly (not sourced): parse options, start the server, run the command.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -u
  geom=1920x1080x24 num=99 dbus=0
  while [ $# -gt 0 ]; do
    case "$1" in
      -s) geom="${2:?-s needs WxHxD}"; shift 2 ;;
      -n) num="${2:?-n needs a number}"; shift 2 ;;
      --dbus) dbus=1; shift ;;
      -h|--help) _xvfb_usage; exit 0 ;;
      --) shift; break ;;
      -*) _xvfb_usage >&2; exit 2 ;;
      *) break ;;
    esac
  done
  if [ $# -eq 0 ]; then _xvfb_usage >&2; exit 2; fi
  xvfb_start "$geom" "$num" || exit 3
  trap xvfb_stop EXIT
  trap 'exit 130' INT TERM   # turn signals into a normal exit so the EXIT trap runs
  if [ "$dbus" = 1 ]; then
    dbus-run-session -- "$@"
  else
    "$@"
  fi
  exit $?
fi
