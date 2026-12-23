#!/usr/bin/env bash
# dnd.sh: hook-0 of the polybar dnd module (custom/ipc). spark-dnd re-runs it after
# every change (polybar-msg action "#dnd.hook.0"). Prints a bell while notifications
# show, a crossed-out bell in warn while do-not-disturb is on, and nothing (module
# hidden) when there is no notification daemon to ask.

# shellcheck source-path=SCRIPTDIR source=lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
usage_if_help "dnd.sh   (polybar module: do-not-disturb state)" "$@"

state=""
if [ -x "$SPARK/bin/spark-dnd" ]; then
  state=$(timeout 1 "$SPARK/bin/spark-dnd" status 2>/dev/null)
elif have dunstctl; then
  # No spark-dnd (partial install): ask dunst directly.
  case "$(timeout 1 dunstctl is-paused 2>/dev/null)" in
    true) state=on ;;
    false) state=off ;;
  esac
fi

case "$state" in
  on) bar_colors; fg "${C_warn:-}" "$(icon 󰂛)" ;;
  off) icon 󰂚 ;;
esac
echo
