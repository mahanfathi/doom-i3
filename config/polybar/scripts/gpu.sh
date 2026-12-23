#!/usr/bin/env bash
# gpu.sh: polybar module (custom/script, every 3 s). Prints "util%  temp°C" for the
# first GPU, the temperature tinted warn from 80 °C and urgent from 90 °C. Prints an
# empty line (module hidden) when nvidia-smi is missing, hangs or reports nothing.
# Memory is not shown: the GB10 has unified memory, so memory.* reads N/A here.

# shellcheck source-path=SCRIPTDIR source=lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
usage_if_help "gpu.sh   (polybar module: GPU utilisation and temperature)" "$@"

have nvidia-smi || { echo; exit 0; }
line=$(timeout 1 nvidia-smi --query-gpu=utilization.gpu,temperature.gpu \
  --format=csv,noheader,nounits 2>/dev/null | head -n 1)
IFS=', ' read -r util temp _ <<<"$line"

out=""
[[ $util =~ ^[0-9]+$ ]] && out="${util}%"
if [[ $temp =~ ^[0-9]+$ ]]; then
  bar_colors
  t="${temp}°C"
  if ((temp >= 90)); then
    t=$(fg "${C_urgent:-}" "$t")
  elif ((temp >= 80)); then
    t=$(fg "${C_warn:-}" "$t")
  fi
  out="${out:+$out  }$t"
fi
echo "$out"
