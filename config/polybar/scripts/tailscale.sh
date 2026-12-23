#!/usr/bin/env bash
# tailscale.sh: polybar module (custom/script, every 10 s). Tailscale status, read-only
# (`tailscale status --json`, never up/down/set; DESIGN.md §2):
#   Running and online      "TS" in ok
#   Running, control lost   "TS" in warn
#   NeedsLogin/MachineAuth  "TS" in warn (the user has to act)
#   Stopped, daemon down    "TS" dim (muted icon, fg-dim text: text stays >= 4.5:1)
# Hidden when tailscale is not installed.

# shellcheck source-path=SCRIPTDIR source=lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
usage_if_help "tailscale.sh   (polybar module: Tailscale status)" "$@"

have tailscale || { echo; exit 0; }
json=$(timeout 1 tailscale status --json --peers=false 2>/dev/null)

state="" online=false
if have jq; then
  read -r state online < <(jq -r '"\(.BackendState // "") \(.Self.Online // false)"' \
    <<<"$json" 2>/dev/null)
else
  # Fallback without jq: the JSON is pretty-printed one key per line, and with
  # --peers=false the only "Online" key is the one of this node.
  [[ $json =~ \"BackendState\":\ *\"([A-Za-z]+)\" ]] && state=${BASH_REMATCH[1]}
  [[ $json =~ \"Online\":\ *true ]] && online=true
fi

bar_colors
case "$state" in
  Running) [ "$online" = true ] && colour=${C_ok:-} || colour=${C_warn:-} ;;
  NeedsLogin | NeedsMachineAuth) colour=${C_warn:-} ;;
  *) colour="" ;;
esac
if [ -n "$colour" ]; then
  fg "$colour" "$(icon 󱗼)TS"
else
  fg "${C_muted:-}" "$(icon 󱗼)"
  fg "${C_fg_dim:-}" TS
fi
echo
