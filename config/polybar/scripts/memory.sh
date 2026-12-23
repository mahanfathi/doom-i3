#!/usr/bin/env bash
# memory.sh: polybar module (custom/script, every 3 s). Prints used/total GiB with one
# decimal, e.g. "48.2/121.7 GiB", from /proc/meminfo (used = total - available, the
# same as `free`). The GB10's memory is unified, so this is also what the GPU draws
# from. Tinted warn from 90 % used. polybar's internal/memory only offers two decimals.

# shellcheck source-path=SCRIPTDIR source=lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
usage_if_help "memory.sh   (polybar module: used/total memory in GiB)" "$@"

bar_colors
awk -v warn="${C_warn:-}" '
  /^MemTotal:/     { total = $2 }
  /^MemAvailable:/ { avail = $2 }
  END {
    if (total <= 0) { print ""; exit }
    used = total - avail
    text = sprintf("%.1f/%.1f GiB", used / 1048576, total / 1048576)
    if (warn != "" && used / total >= 0.90) text = "%{F" warn "}" text "%{F-}"
    print text
  }' /proc/meminfo 2>/dev/null || echo
