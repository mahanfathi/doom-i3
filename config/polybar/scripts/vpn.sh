#!/usr/bin/env bash
# vpn.sh: polybar module (custom/script, every 5 s). GlobalProtect status, read-only:
# "VPN" in ok while gpd0 is up; otherwise a muted shield and the text in fg-dim (text
# never goes below 4.5:1 contrast on the bar). Hidden on machines without GlobalProtect.
# Never connects or disconnects anything (DESIGN.md §2): it only reads sysfs.

# shellcheck source-path=SCRIPTDIR source=lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
usage_if_help "vpn.sh   (polybar module: GlobalProtect VPN status)" "$@"

dev=/sys/class/net/gpd0
if [ ! -e "$dev" ] && ! have globalprotect && [ ! -d /opt/paloaltonetworks/globalprotect ]; then
  echo
  exit 0
fi

bar_colors
# gpd0 exists only while connected. It is a tun device, so its operstate reads
# "unknown"; test the IFF_UP bit (0x1) of its flags instead.
flags=$(cat "$dev/flags" 2>/dev/null)
if [[ $flags =~ ^0x[0-9a-fA-F]+$ ]] && ((flags & 1)); then
  fg "${C_ok:-}" "$(icon 󰦝)VPN"
else
  fg "${C_muted:-}" "$(icon 󰒙)"
  fg "${C_fg_dim:-}" VPN
fi
echo
