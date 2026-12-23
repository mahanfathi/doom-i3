#!/usr/bin/env bash
# test/lint.sh: static and smoke checks for spark-desktop, run inside the test image.
#
# usage: test/lint.sh [-o OUTDIR] [--no-x] [-h]
#   -o OUTDIR   results directory (default /out); logs go to OUTDIR/lint/
#   --no-x      skip the checks that need an X server
#
# Prints one line per check: PASS, FAIL or SKIP (SKIP = the file under test does not exist
# yet, or a tool is missing) and keeps them in OUTDIR/lint/summary.txt. Exit status = the
# number of FAILs (capped at 125). test/run.sh runs this in a fresh container.
#
# It works on a throwaway copy of the repo: it renders the theme templates into it and
# links this container's ~/.config at it the way install.sh does, so every config is
# checked from the path it is really loaded from. It never touches a real display: the
# X checks run on a private Xvfb with a private D-Bus session.

set -u -o pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SPARK="$(dirname "$HERE")"
export SPARK_HOME="$SPARK"
OUT=/out
WANT_X=1

usage() { sed -n '4,6s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; }
while [ $# -gt 0 ]; do
  case "$1" in
    -o) OUT="${2:?-o needs a directory}"; shift 2 ;;
    --no-x) WANT_X=0; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

LOG="$OUT/lint"
mkdir -p "$LOG" || { echo "lint: cannot create $LOG" >&2; exit 125; }
SUMMARY="$LOG/summary.txt"
: >"$SUMMARY"
TMP="$(mktemp -d)"
CHECKS="$HERE/checks.py"
export SPARK_TEST_LOG="$LOG"
# Only the systemctl shim here (no systemd user manager in a container); the rofi shim
# would swallow the stderr these checks read.
mkdir -p "$TMP/shims"
ln -s "$HERE/shims/systemctl" "$TMP/shims/systemctl"
export PATH="$TMP/shims:$PATH"
unset DISPLAY WAYLAND_DISPLAY
cd "$SPARK" || exit 125

# ------------------------------------------------------------------ result bookkeeping
N_PASS=0 N_FAIL=0 N_SKIP=0
result() {  # result PASS|FAIL|SKIP CHECK SUBJECT [DETAIL...]
  local status="$1" check="$2" subject="$3" line
  shift 3
  line=$(printf '%-4s  %-10s %-40s %s' "$status" "$check" "$subject" "$*")
  printf '%s\n' "${line%"${line##*[![:space:]]}"}" | tee -a "$SUMMARY"
  case "$status" in
    PASS) N_PASS=$((N_PASS + 1)) ;;
    FAIL) N_FAIL=$((N_FAIL + 1)) ;;
    *) N_SKIP=$((N_SKIP + 1)) ;;
  esac
}
section() { printf '\n== %s\n' "$*" | tee -a "$SUMMARY"; }
info() { printf 'INFO  %s\n' "$*" | tee -a "$SUMMARY"; }
first() {  # first FILE [N] → first meaningful line of FILE, cut to N chars (default 110)
  grep -m1 -vE '^[[:space:]]*$|^note:' "$1" 2>/dev/null | cut -c1-"${2:-110}"
}
count_lines() {  # count_lines FILE → number of meaningful lines (0 if FILE is missing)
  local n
  n=$(grep -cvE '^[[:space:]]*$|^note:' "$1" 2>/dev/null)
  echo "${n:-0}"
}
# Note: `cmd | grep -q` is avoided on purpose. With pipefail, grep -q exiting at the
# first match can kill the writer with SIGPIPE and turn a match into a failure.
slug() { local s="${1//\//_}"; printf '%s' "${s#.}"; }
have() { command -v "$1" >/dev/null 2>&1; }
now_ms() { echo $(($(date +%s%N) / 1000000)); }
bus_has_owner() {  # bus_has_owner NAME → true if NAME is owned on the session bus (no activation)
  local reply
  reply=$(dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus \
          org.freedesktop.DBus.NameHasOwner "string:$1" 2>/dev/null)
  [[ "$reply" == *"boolean true"* ]]
}

# ------------------------------------------------------------------ the contract's files
# owner:path for every hand-written file DESIGN.md sections 3 and 17.3 assign (inventory
# only, not pass/fail). Generated files are checked through REGISTRY below.
EXPECTED=(
  packaging:README.md packaging:install.sh packaging:uninstall.sh packaging:setup-system.sh
  packaging:system/spark-i3.desktop packaging:system/spark-i3-session
  i3-config:config/i3/config i3-config:config/i3/config.d/README i3-config:templates/i3-theme.conf
  session:bin/spark-session session:bin/spark-autostart session:bin/spark-input
  session:bin/spark-display session:bin/spark-hotplug session:bin/spark-ime
  session:config/systemd/user/spark-i3-session.target
  session:config/xresources/Xresources session:config/xdg-desktop-portal/i3-portals.conf
  session:config/i3-mimeapps.list
  helpers:bin/spark-launch helpers:bin/spark-autotile helpers:bin/spark-dropdown
  helpers:bin/spark-mark helpers:bin/spark-zen helpers:bin/spark-shot helpers:bin/spark-lock
  helpers:bin/spark-dnd helpers:bin/spark-compositor
  polybar:config/polybar/config.ini polybar:config/polybar/launch.sh
  polybar:templates/polybar-colors.ini
  rofi-ui:config/rofi/config.rasi rofi-ui:config/rofi/spark.rasi rofi-ui:config/rofi/palette.rasi
  rofi-ui:config/rofi/menu.rasi rofi-ui:config/rofi/clip.rasi rofi-ui:templates/rofi-colors.rasi
  rofi-ui:bin/spark-palette rofi-ui:bin/spark-power rofi-ui:bin/spark-clip
  cheatsheet:bin/spark-keys cheatsheet:config/rofi/keys.rasi cheatsheet:cheatsheets/terminal.tsv
  cheatsheet:cheatsheets/zsh.tsv cheatsheet:cheatsheets/apps.tsv cheatsheet:cheatsheets/tmux.tsv
  theming:templates/alacritty-theme.toml theming:templates/dunstrc theming:templates/zathura-theme
  theming:templates/btop.theme theming:templates/xresources-colors
  theming:config/alacritty/alacritty.toml
  theming:config/zathura/zathurarc theming:config/ranger/rc.conf theming:config/btop/btop.conf
  theming:bin/spark-wallpaper theming:bin/spark-wallpaper-gen.py
  # the visual pass (section 17.3); config/picom/picom.conf is now generated
  fx:templates/picom.conf fx:config/picom/animations.conf fx:config/picom/picom-legacy.conf
  bar:bin/spark-wsnames bar:config/polybar/scripts/lib.sh
  menus:config/rofi/launcher.rasi menus:config/rofi/power.rasi menus:config/rofi/confirm.rasi
  wall:config/rofi/wallpaper.rasi wall:wallpapers/README.md
  themegen:bin/spark-theme themegen:templates/xsettingsd.conf themegen:config/rofi/themes.rasi
  extras:bin/spark-fetch extras:bin/spark-osd extras:bin/spark-showcase extras:templates/cava
  # the third pass (section 18): editor cohesion (vim and tmux), the mark prompt, D-Bus
  vim:config/vim/vimrc vim:templates/vim-colors.vim vim:templates/tmux-theme.conf vim:cheatsheets/vim.tsv
  visual:config/rofi/mark.rasi codefix:config/dbus/org.freedesktop.Notifications.service
)
# template → generated file (DESIGN.md sections 6 and 17.4)
REGISTRY=(
  i3-theme.conf=config/i3/theme.conf
  polybar-colors.ini=config/polybar/colors.ini
  rofi-colors.rasi=config/rofi/colors.rasi
  alacritty-theme.toml=config/alacritty/theme.toml
  dunstrc=config/dunst/dunstrc
  zathura-theme=config/zathura/theme
  btop.theme=config/btop/themes/spark.theme
  xresources-colors=config/xresources/colors
  picom.conf=config/picom/picom.conf
  xsettingsd.conf=config/xsettingsd/xsettingsd.conf
  cava=config/cava/config
  vim-colors.vim=config/vim/colors/spark.vim
  tmux-theme.conf=config/tmux/spark-theme.conf
)
# ~/<link> = <repo path> (DESIGN.md section 8)
LINKS=(
  .config/i3=config/i3
  .config/polybar=config/polybar
  .config/rofi=config/rofi
  .config/picom=config/picom
  .config/dunst=config/dunst
  .config/alacritty=config/alacritty
  .config/zathura=config/zathura
  .config/ranger=config/ranger
  .config/xsettingsd=config/xsettingsd
  .config/cava=config/cava
  .config/btop/themes/spark.theme=config/btop/themes/spark.theme
  .config/xdg-desktop-portal/i3-portals.conf=config/xdg-desktop-portal/i3-portals.conf
  .config/i3-mimeapps.list=config/i3-mimeapps.list
  .config/systemd/user/spark-i3-session.target=config/systemd/user/spark-i3-session.target
  .local/share/dbus-1/services/org.freedesktop.Notifications.service=config/dbus/org.freedesktop.Notifications.service
)
# The 16 contract colours (DESIGN.md section 6), then the menu family's v2 tokens
ROFI_VARS=(bg bg-dark bg-alt bg-hl border-col fg fg-dim muted accent accent2 on-accent urgent
  warn ok info bg-trans accent-soft fg-soft bg-sheen panel-fallback panel-glow panel-scrim)

link_home() {  # link this container's ~/.config at the repo copy, as install.sh would
  local pair link target
  for pair in "${LINKS[@]}"; do
    link="$HOME/${pair%%=*}" target="$SPARK/${pair#*=}"
    if [ ! -e "$target" ] || [ -e "$link" ] || [ -L "$link" ]; then continue; fi
    mkdir -p "$(dirname "$link")" && ln -s "$target" "$link"
  done
}

# ------------------------------------------------------------------ static checks
check_inventory() {
  section "inventory (DESIGN.md section 3)"
  local entry owner path present=0 total=0
  local -A missing=()
  for entry in "${EXPECTED[@]}"; do
    owner="${entry%%:*}" path="${entry#*:}"
    total=$((total + 1))
    if [ -e "$path" ]; then present=$((present + 1)); else missing[$owner]+=" $path"; fi
  done
  info "$present/$total contract files present"
  for owner in packaging i3-config session helpers polybar rofi-ui cheatsheet theming \
               fx bar menus wall themegen extras vim visual codefix; do
    if [ -n "${missing[$owner]:-}" ]; then info "missing ($owner):${missing[$owner]}"; fi
  done
  # The vendored builds (section 17.2), by spark_vendor_bin's own rule
  local name verdicts=()
  # shellcheck disable=SC2016  # expanded by the inner bash
  local probe='. "$SPARK_HOME/lib/spark.sh"; spark_vendor_bin "$1"'
  for name in picom i3lock-color; do
    if [ ! -e "vendor/bin/$name" ]; then
      verdicts+=("$name not built")
    elif SPARK_HOME="$SPARK" bash -c "$probe" _ "$name" >/dev/null 2>&1; then
      verdicts+=("$name usable")
    else
      verdicts+=("$name NOT usable (libraries?)")
    fi
  done
  info "vendor/bin: ${verdicts[*]}"
}

check_exec_bits() {
  section "executable bits"
  local f first n=0
  local -a noexec=()
  for f in bin/* config/polybar/launch.sh config/polybar/scripts/* install.sh uninstall.sh \
           setup-system.sh system/spark-i3-session test/*.sh test/checks.py test/shims/*; do
    [ -f "$f" ] || continue
    # Every bin/ file must be executable (DESIGN.md section 4); elsewhere only files with a
    # shebang are run directly (a sourced helper library needs no x bit).
    IFS= read -r first <"$f" 2>/dev/null || first=""
    case "$f" in bin/*) ;; *) [[ "$first" == '#!'* ]] || continue ;; esac
    n=$((n + 1))
    [ -x "$f" ] || noexec+=("$f")
  done
  if [ "$n" -eq 0 ]; then
    result SKIP exec-bits "bin/ and scripts" "no files yet"
  elif [ "${#noexec[@]}" -eq 0 ]; then
    result PASS exec-bits "bin/ and scripts" "$n files executable"
  else
    result FAIL exec-bits "bin/ and scripts" "not executable: ${noexec[*]}"
  fi
}

list_scripts() {  # → "sh PATH" / "py PATH" / "zsh PATH" for every script in the repo
  local f first
  while IFS= read -r -d '' f; do
    f="${f#./}"
    case "$f" in
      *.sh) echo "sh $f"; continue ;;
      *.py) echo "py $f"; continue ;;
    esac
    IFS= read -r first <"$f" 2>/dev/null || first=""
    if [[ "$first" =~ ^\#!.*python ]]; then
      echo "py $f"
    elif [[ "$first" =~ ^\#!.*(/|env[[:space:]]+)(ba|da)?sh([[:space:]]|$) ]]; then
      echo "sh $f"
    elif [[ "$first" =~ ^\#!.*zsh ]]; then
      echo "zsh $f"
    fi
  done < <(find . \( -name .git -o -name backups -o -name .harness -o -name wallpapers \
                     -o -name docs -o -name themes -o -name __pycache__ \) -prune \
                  -o -type f -print0 | sort -z)
}

check_scripts() {
  section "shellcheck (default severity, -x -P SCRIPTDIR) and python (py_compile + imports)"
  local kind f log n_sh=0 n_py=0
  mkdir -p "$LOG/shellcheck" "$LOG/python"
  while read -r kind f; do
    case "$kind" in
      sh)
        n_sh=$((n_sh + 1))
        if ! have shellcheck; then result SKIP shellcheck "$f" "shellcheck not installed"; continue; fi
        log="$LOG/shellcheck/$(slug "$f").txt"
        if shellcheck -x -P SCRIPTDIR -f gcc "$f" >"$log" 2>&1; then
          result PASS shellcheck "$f"
        else
          result FAIL shellcheck "$f" "$(count_lines "$log") issue(s): $(first "$log" 100)"
        fi ;;
      py)
        n_py=$((n_py + 1))
        log="$LOG/python/$(slug "$f").txt"
        if python3 "$CHECKS" pyfile "$f" >"$log" 2>&1; then
          result PASS python "$f"
        else
          result FAIL python "$f" "$(first "$log" 110)"
        fi ;;
      zsh) result SKIP shellcheck "$f" "zsh script (shellcheck cannot check zsh)" ;;
    esac
  done < <(list_scripts)
  [ "$n_sh" -gt 0 ] || result SKIP shellcheck "*" "no shell scripts found"
  [ "$n_py" -gt 0 ] || result SKIP python "*" "no python scripts found"
}

check_help() {
  section "every bin/ command answers -h (exit 0, prints usage; no X, no D-Bus)"
  local f out rc home="$TMP/help-home" n=0
  mkdir -p "$home"
  for f in bin/*; do
    [ -f "$f" ] || continue
    n=$((n + 1))
    if [ ! -x "$f" ]; then result SKIP help "$f" "not executable"; continue; fi
    out=$(cd "$home" && env -u DBUS_SESSION_BUS_ADDRESS HOME="$home" SPARK_HOME="$SPARK" \
          timeout -k 2 10 "$SPARK/$f" -h 2>&1 </dev/null)
    rc=$?
    printf '%s\n' "$out" >"$LOG/help-$(slug "${f#bin/}").txt"
    if [ "$rc" -eq 0 ] && [ -n "$out" ]; then
      result PASS help "$f" "$(printf '%s\n' "$out" | grep -m1 -v '^[[:space:]]*$' | cut -c1-70)"
    else
      result FAIL help "$f" "exit $rc$([ -z "$out" ] && echo ', no output')"
    fi
  done
  [ "$n" -gt 0 ] || result SKIP help "bin/*" "no commands yet"
}

check_theme() {
  section "themes and templates (DESIGN.md section 6)"
  local pair tpl gen rendered=0 log theme_name
  if python3 "$CHECKS" theme-keys themes/*.theme >"$LOG/theme-keys.txt" 2>&1; then
    result PASS theme "themes/*.theme" "$(find themes -name '*.theme' | wc -l) themes define every key"
  else
    result FAIL theme "themes/*.theme" "$(first "$LOG/theme-keys.txt")"
  fi
  if [ ! -x bin/spark-theme ]; then
    result SKIP theme "bin/spark-theme" "missing or not executable"
    return
  fi
  if bin/spark-theme check >"$LOG/theme-check.txt" 2>&1; then
    result PASS theme "spark-theme check" "$(grep -c '^ok' "$LOG/theme-check.txt") themes render"
  else
    result FAIL theme "spark-theme check" "$(grep -m1 '^FAIL' "$LOG/theme-check.txt" | cut -c1-110)"
  fi
  log="$LOG/theme-render.txt"
  if bin/spark-theme render >"$log" 2>&1; then
    rendered=$(grep -c '^rendered' "$log")
    result PASS theme "spark-theme render" "$rendered/${#REGISTRY[@]} generated files written"
  else
    result FAIL theme "spark-theme render" "$(first "$log")"
  fi
  # A malformed colour is refused before anything is written: most colours are only used
  # as {{key}}, so one typo would reach colors.rasi and rofi would refuse every menu.
  local typo="$TMP/theme-typo"
  mkdir -p "$typo/bin" && cp -a lib templates themes "$typo/" && cp bin/spark-theme "$typo/bin/"
  sed 's/^urgent=.*/urgent=#f7768/' themes/midnight.theme >"$typo/themes/typo.theme"
  if SPARK_HOME="$typo" "$typo/bin/spark-theme" render typo >"$LOG/theme-typo.txt" 2>&1; then
    result FAIL theme "a malformed colour" "spark-theme render accepted urgent=#f7768"
  elif [ -e "$typo/config" ]; then
    result FAIL theme "a malformed colour" "refused, but generated files were written anyway"
  else
    result PASS theme "a malformed colour" "refused, nothing written: $(first "$LOG/theme-typo.txt" 60)"
  fi
  for pair in "${REGISTRY[@]}"; do
    tpl="${pair%%=*}" gen="${pair#*=}"
    if [ ! -f "templates/$tpl" ]; then
      result SKIP template "templates/$tpl" "missing, so $gen is not generated"
    elif [ ! -f "$gen" ]; then
      result FAIL template "templates/$tpl" "$gen was not rendered"
    elif ! grep -q "templates/$tpl" < <(head -n 5 "$gen"); then
      result FAIL template "templates/$tpl" "no 'generated from templates/$tpl' comment in the first lines"
    elif grep -q '{{' "$gen"; then
      result FAIL template "templates/$tpl" "unrendered placeholder: $(grep -m1 -o '{{[^}]*}}' "$gen")"
    else
      result PASS template "templates/$tpl" "-> $gen"
    fi
  done
  if [ -f config/rofi/colors.rasi ]; then
    if python3 "$CHECKS" rasi-vars config/rofi/colors.rasi "${ROFI_VARS[@]}" >"$LOG/rofi-colors-vars.txt" 2>&1; then
      result PASS theme "config/rofi/colors.rasi" "defines exactly the ${#ROFI_VARS[@]} contract variables (16 colours + 6 menu tokens)"
    else
      result FAIL theme "config/rofi/colors.rasi" "$(first "$LOG/rofi-colors-vars.txt")"
    fi
    # Values must be the theme's colours in rofi's #rrggbb[aa] order (not polybar's argb).
    theme_name="$(PYTHONPATH="$SPARK/lib" python3 -c 'import sparklib; print(sparklib.load_conf()["THEME"])' 2>/dev/null)"
    if python3 "$CHECKS" rofi-colors config/rofi/colors.rasi "themes/${theme_name:-midnight}.theme" \
         >"$LOG/rofi-colors-values.txt" 2>&1; then
      result PASS theme "config/rofi/colors.rasi values" "match themes/${theme_name:-midnight}.theme in rofi's #rrggbbaa order"
    else
      result FAIL theme "config/rofi/colors.rasi values" "$(first "$LOG/rofi-colors-values.txt")"
    fi
  else
    result SKIP theme "config/rofi/colors.rasi" "not generated (templates/rofi-colors.rasi missing)"
  fi
}

check_conf() {
  section "spark.conf"
  if python3 "$CHECKS" conf-agree "$SPARK" >"$LOG/conf-agree.txt" 2>&1; then
    result PASS conf "spark.conf" "lib/spark.sh and lib/sparklib.py read the same values"
  else
    result FAIL conf "spark.conf" "$(first "$LOG/conf-agree.txt")"
  fi
}

check_i3() {
  section "i3 config"
  local cfg=config/i3/config log rc
  if [ ! -f "$cfg" ]; then
    result SKIP i3 "$cfg" "missing (i3 -C, includes and keymap not checked)"
    return
  fi
  log="$LOG/i3-validate.txt"
  i3 -C -c "$SPARK/$cfg" >"$log" 2>&1
  rc=$?
  if [ "$rc" -eq 0 ] && ! grep -qE 'ERROR|WARN' "$log"; then
    result PASS i3 "i3 -C -c $cfg"
  else
    result FAIL i3 "i3 -C -c $cfg" "exit $rc: $(grep -m1 -E 'ERROR|WARN' "$log" | sed 's/^.* - //' | cut -c1-100)"
  fi
  log="$LOG/i3-includes.txt"
  if python3 "$CHECKS" i3-includes "$SPARK/$cfg" >"$log" 2>&1; then
    result PASS i3 "includes" "every include resolves; theme.conf is included"
  else
    result FAIL i3 "includes" "$(first "$log")"
  fi
  log="$LOG/keymap.txt"
  if python3 "$CHECKS" keymap "$SPARK/$cfg" "$HERE/fixtures/keymap.txt" >"$log" 2>&1; then
    result PASS keymap "$cfg vs DESIGN.md section 7" "$(grep -m1 '^note:' "$log" | cut -c7-90)"
  else
    result FAIL keymap "$cfg vs DESIGN.md section 7" "$(count_lines "$log") difference(s): $(first "$log" 90)"
  fi
}

check_keys() {
  section "spark-keys --print (no X)"
  local page out err rc rows t0 times=() i home
  if [ ! -f bin/spark-keys ]; then
    result SKIP keys "bin/spark-keys" "missing"
    return
  fi
  for page in all i3 terminal tmux vim zsh apps; do
    out="$LOG/keys-$page.txt" err="$LOG/keys-$page.err"
    t0=$(now_ms)
    timeout 20 bin/spark-keys --print "$page" >"$out" 2>"$err"
    rc=$?
    rows=$(count_lines "$out")
    if [ "$rc" -eq 0 ] && [ "$rows" -gt 0 ] && ! grep -q Traceback "$err"; then
      result PASS keys "--print $page" "$rows lines, $(($(now_ms) - t0)) ms"
    else
      result FAIL keys "--print $page" "exit $rc, $rows lines$(grep -q Traceback "$err" && echo ', Python traceback') $(tail -n1 "$err" | cut -c1-60)"
    fi
  done
  for i in 1 2 3 4 5; do  # median of 5: DESIGN.md section 11 wants < 150 ms on this machine
    t0=$(now_ms)
    bin/spark-keys --print all >/dev/null 2>&1
    times+=($(($(now_ms) - t0)))
  done
  mapfile -t times < <(printf '%s\n' "${times[@]}" | sort -n)
  if [ "${times[2]}" -lt 150 ]; then
    result PASS keys "speed (--print all)" "median ${times[2]} ms of 5 runs (limit 150 ms)"
  else
    result FAIL keys "speed (--print all)" "median ${times[2]} ms of 5 runs (DESIGN.md section 11: under 150 ms)"
  fi
  # Odd configs: never crash (scratch HOME with the fixtures, plus bytes that are not UTF-8).
  home="$TMP/keys-odd"
  mkdir -p "$home/.config/i3"
  cp "$HERE/fixtures/i3-odd.conf" "$home/.config/i3/config"
  # shellcheck disable=SC2016  # a literal i3 line: $mod is for spark-keys, not bash
  printf 'bindsym $mod+F8 exec echo \xff\xfe broken bytes\n' >>"$home/.config/i3/config"
  cp "$HERE/fixtures/tmux-odd.conf" "$home/.tmux.conf"
  HOME="$home" SPARK_HOME="$SPARK" timeout 20 bin/spark-keys --print all \
    >"$LOG/keys-odd.txt" 2>"$LOG/keys-odd.err"
  rc=$?
  if [ "$rc" -eq 0 ] && ! grep -q Traceback "$LOG/keys-odd.err"; then
    result PASS keys "odd i3/tmux configs" "$(count_lines "$LOG/keys-odd.txt") lines, no crash"
  else
    result FAIL keys "odd i3/tmux configs" "exit $rc$(grep -q Traceback "$LOG/keys-odd.err" && echo ', traceback:') $(tail -n1 "$LOG/keys-odd.err" | cut -c1-70)"
  fi
  # No ~/.tmux.conf and no i3 config: tmux falls back to cheatsheets/tmux.tsv, nothing crashes.
  home="$TMP/keys-empty"
  mkdir -p "$home"
  HOME="$home" SPARK_HOME="$SPARK" timeout 20 bin/spark-keys --print tmux \
    >"$LOG/keys-fallback-tmux.txt" 2>"$LOG/keys-fallback.err"
  rc=$?
  HOME="$home" SPARK_HOME="$SPARK" timeout 20 bin/spark-keys --print i3 \
    >/dev/null 2>>"$LOG/keys-fallback.err"
  rows=$(count_lines "$LOG/keys-fallback-tmux.txt")
  if [ "$rc" -eq 0 ] && [ "$rows" -gt 0 ] && ! grep -q Traceback "$LOG/keys-fallback.err"; then
    result PASS keys "no ~/.tmux.conf, no i3 config" "tmux page from cheatsheets/tmux.tsv: $rows lines"
  else
    result FAIL keys "no ~/.tmux.conf, no i3 config" "exit $rc, $rows tmux lines$(grep -q Traceback "$LOG/keys-fallback.err" && echo ', traceback')"
  fi
}

check_search() {  # what a search in the cheatsheet and the palette can match (rofi 1.7.5
  # matches the raw row, markup included, word by word)
  local log="$LOG/search.txt"
  if [ ! -x bin/spark-keys ] || [ ! -x bin/spark-palette ]; then
    result SKIP search "spark-keys, spark-palette" "missing"
    return
  fi
  if SPARK_KEYS_I3_CONFIG="$SPARK/config/i3/config" python3 - "$SPARK" >"$log" 2>&1 <<'PY'
import importlib.machinery, importlib.util, re, sys
spark = sys.argv[1]
def load(name):
    loader = importlib.machinery.SourceFileLoader(name.replace("-", "_"), f"{spark}/bin/{name}")
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod
bad = []
keys = load("spark-keys")
# K11: the user's own spellings of Super+Enter find it
rows = [r for _, rs in keys.build("i3")[0] for r in rs]
enter = next((r for r in rows if r.keys == "Super+Enter"), None)
for word in ("mod+enter", "win+enter", "super+return", "$mod+return"):
    if enter is None or word not in enter.meta.lower():
        bad.append(f"cheatsheet: '{word}' does not find Super+Enter")
# K2: a section header never matches (a WORD JOINER between its letters), so with matches
# in cheatsheet order the first match is a row Enter can run
for line in keys.rofi_page("all").splitlines():
    if "nonselectable" in line:
        text = re.sub(r"<[^>]*>|&\w+;", "", line.split("\0")[0])   # tags and &amp; aside
        if re.search(r"[A-Za-z]{2}", text):
            bad.append(f"cheatsheet header can match a search: {text[:40]!r}")
            break
if '"-no-sort"' not in open(f"{spark}/bin/spark-keys").read():
    bad.append("spark-keys: rofi sorts the matches (fzf favours the category column)")
# K1: no digit in the palette's markup ("workspace 2" matched alpha="72%" and ran a row)
pal = load("spark-palette")
for row in pal.all_rows():
    tags = "".join(re.findall(r"<[^>]*>", pal.render(row).split("\0")[0]))
    if re.search(r"\d", tags):
        bad.append(f"palette row {row.id}: digits in its markup {tags[:60]!r}")
        break
# ... and no word a row is found by (weight="light" matched "light" in every row, so the
# light mode could not be found by its own name)
rows = pal.all_rows()
tags = {t.lower() for r in rows for t in re.findall(r"<[^>]*>", pal.render(r).split("\0")[0])}
words = {w for r in rows for w in re.findall(r"[a-z]{2,}", f"{r.title} {r.meta} {r.hint}".lower())}
hidden = sorted(w for w in words if any(w in t for t in tags))
if hidden:
    bad.append(f"palette markup holds search words that then match every row: {' '.join(hidden)}")
def found(word):   # the rows rofi keeps for one typed word: the raw text or the meta words
    return [r.id for r in rows if word in pal.render(r).split("\0")[0].lower() or word in r.meta.lower()]
for word, want in (("light", "toggle.appearance"), ("dark", "toggle.appearance"),
                   ("day", "toggle.appearance"), ("night", "toggle.appearance"), ("auto", "appearance:auto")):
    ids = found(word)
    if want not in ids or len(ids) > 10:
        bad.append(f"palette: '{word}' keeps {len(ids)} rows{'' if want in ids else f', without {want}'}")
# a title over 40 characters pushes the key hint past the menu's edge: it ends in "…"
import html
for r in rows:
    left, hint = html.unescape(re.sub(r"<[^>]*>", "", pal.render(r).split("\0")[0])).split("\t")
    cols = (len(left) // 8 + 1) * 8 + len(hint)   # the tab goes to the next multiple of 8
    if cols > 69:                                 # palette.rasi: 800 px wide, 696 for text
        bad.append(f"palette row too long, its key hint is cut off: {left.strip()!r}")
# B9: a bare workspace number is turned into `workspace number N`
for given, want in (("workspace 3", "workspace number 3"),
                    ("move container to workspace 3", "move container to workspace number 3"),
                    ("workspace 3:www", "workspace 3:www"),
                    ("move workspace to output right", "move workspace to output right")):
    if pal.numbered(given) != want:
        bad.append(f"palette: {given!r} -> {pal.numbered(given)!r}, want {want!r}")
print("\n".join(bad) or "ok")
sys.exit(1 if bad else 0)
PY
  then
    result PASS search "cheatsheet and palette rows" "mod+enter finds Super+Enter; headers and palette markup never match a search"
  else
    result FAIL search "cheatsheet and palette rows" "$(first "$log")"
  fi
}

check_mod() {  # MOD=alt in spark.conf: Alt drives i3, and every key the desktop shows says so
  section "MOD=alt: Alt as the main modifier (spark.conf MOD; DESIGN.md section 19)"
  local alt="$TMP/mod-alt" state="$TMP/mod-state" cfg log got rc kb t
  if ! grep -q '^spark_mod_apply()' lib/spark.sh || [ ! -f config/i3/config ]; then
    result SKIP mod "lib/spark.sh" "no spark_mod_apply (or no i3 config)"
    return
  fi
  # A copy of the repo whose spark.conf says MOD=alt (spark_conf_set adds the line). It is
  # rendered already (check_theme), so the i3 config's includes resolve there too.
  mkdir -p "$alt" "$state"
  cp -a bin lib config cheatsheets themes templates spark.conf "$alt/"
  # shellcheck disable=SC2016  # expanded by the inner bash
  SPARK_HOME="$alt" bash -c '. "$SPARK_HOME/lib/spark.sh" && spark_conf_set MOD alt'
  MOD_ALT="$alt"   # for check_mod_x
  # The setting: bash and python read it alike; an unknown value means super and is logged.
  probe_mod() {
    # shellcheck disable=SC2016  # expanded by the inner bash
    SPARK_HOME="$alt" bash -c '. "$SPARK_HOME/lib/spark.sh"; spark_mod'
    SPARK_HOME="$alt" python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import sparklib; print(sparklib.mod())' "$alt/lib"
  }
  got="alt: $(probe_mod | tr '\n' ' ')"
  # shellcheck disable=SC2016  # expanded by the inner bash
  SPARK_HOME="$alt" bash -c '. "$SPARK_HOME/lib/spark.sh" && spark_conf_set MOD Hyper'
  got+="| Hyper: $(probe_mod | tr '\n' ' ')"
  # shellcheck disable=SC2016  # expanded by the inner bash
  env -u DISPLAY XDG_STATE_HOME="$state" SPARK_HOME="$alt" \
    bash -c '. "$SPARK_HOME/lib/spark.sh"; spark_mod_apply; spark_conf_set MOD alt'
  if grep -q "MOD='Hyper' is not super or alt; using super" "$state/spark-desktop/spark.log" 2>/dev/null; then
    got+="(logged)"
  fi
  printf '%s\n' "$got" >"$LOG/mod-setting.txt"
  if [ "$got" = "alt: alt alt | Hyper: super super (logged)" ]; then
    result PASS mod "MOD in spark.conf" "bash and python read MOD=alt alike; MOD=Hyper means super, logged"
  else
    result FAIL mod "MOD in spark.conf" "$got"
  fi
  if python3 "$CHECKS" mod-keys "$SPARK" >"$LOG/mod-keys.txt" 2>&1; then
    result PASS mod "spark_keys, sparklib.keys" "agree for super and alt; super changes nothing; only combinations with Super swap"
  else
    result FAIL mod "spark_keys, sparklib.keys" "$(first "$LOG/mod-keys.txt")"
  fi
  # i3 -C never reads X resources (it takes set_from_resource's fallback, Mod4), so check
  # the config the way i3 loads it with MOD=alt: $mod Mod1 and $alt Mod4, mod-Mod1.conf.
  cfg="$alt/config/i3/config.mod-alt"
  # shellcheck disable=SC2016  # i3 variables, not shell ones
  sed -e 's/^set_from_resource \$mod spark\.mod .*/set $mod Mod1/' \
      -e 's/^set_from_resource \$alt spark\.alt .*/set $alt Mod4/' "$alt/config/i3/config" >"$cfg"
  log="$LOG/mod-i3-validate.txt"
  i3 -C -c "$cfg" >"$log" 2>&1
  rc=$?
  # shellcheck disable=SC2016  # i3 variables, not shell ones
  if [ "$(grep -cE '^set \$(mod Mod1|alt Mod4)$' "$cfg")" -ne 2 ]; then
    result FAIL mod "i3 -C, MOD=alt" "config/i3/config no longer sets \$mod and \$alt with set_from_resource"
  elif [ "$rc" -eq 0 ] && ! grep -qE 'ERROR|WARN' "$log"; then
    result PASS mod "i3 -C, MOD=alt" "\$mod Mod1, \$alt Mod4, with mod-Mod1.conf: clean"
  else
    result FAIL mod "i3 -C, MOD=alt" "exit $rc: $(grep -m1 -E 'ERROR|WARN' "$log" | sed 's/^.* - //' | cut -c1-90)"
  fi
  for t in super alt; do
    log="$LOG/mod-dupes-$t.txt"
    if python3 "$CHECKS" i3-dupes "$SPARK/config/i3/config" "$SPARK" "$t" >"$log" 2>&1; then
      result PASS mod "no key bound twice, MOD=$t" "$(grep -m1 '^note:' "$log" | cut -c7-100)"
    else
      result FAIL mod "no key bound twice, MOD=$t" "$(first "$log")"
    fi
  done
  # What the desktop shows with MOD=alt: the cheatsheet (i3 page from the live config, the
  # TSV pages, tmux's defaults), the palette's hints and -h texts. Super+PrtSc stays: Alt+PrtSc
  # is the kernel's SysRq chord.
  log="$LOG/mod-shown.txt"
  if SPARK_KEYS_I3_CONFIG="$alt/config/i3/config" SPARK_KEYS_TMUX_CONF=/nonexistent SPARK_HOME="$alt" \
       python3 - "$alt" >"$log" 2>&1 <<'PY'
import importlib.machinery, importlib.util, re, subprocess, sys
spark = sys.argv[1]
def load(name):
    loader = importlib.machinery.SourceFileLoader(name.replace("-", "_"), f"{spark}/bin/{name}")
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod
bad = []
keys = load("spark-keys")
rows = [r for _, rs in keys.build("i3")[0] for r in rs]
shown = {r.keys: r for r in rows}
for want in ("Alt+Enter", "Alt+Super+N", "Alt+; / Alt+:", "Alt+R \u25b8 H / \u2190", "Super+PrtSc", "Alt+1\u20260"):
    if want not in shown:
        bad.append(f"cheatsheet: no row {want!r}")
for k in shown:
    if "Super" in k and k not in ("Alt+Super+N", "Super+PrtSc"):
        bad.append(f"cheatsheet: {k!r} still names Super")
    if "Sys" in k or "Alt+PrtSc" in k or k in ("Super+Space", "Super+Enter", "Super+Q"):
        bad.append(f"cheatsheet: {k!r} shows (SysRq, or a hidden mod-Mod1.conf key)")
enter = shown.get("Alt+Enter")
for word in ("mod+enter", "alt+enter", "alt+return", "$mod+return"):
    if enter is None or word not in enter.meta.lower():
        bad.append(f"cheatsheet: '{word}' does not find Alt+Enter")
vim = [r.desc for _, rs in keys.build("vim")[0] for r in rs]
if not any("(Alt+C shows its history)" in d for d in vim):
    bad.append("cheatsheet vim page: the clipboard row does not say Alt+C")
apps = [r.keys for _, rs in keys.build("apps")[0] for r in rs]
if "Super+1\u20260" not in apps:
    bad.append("cheatsheet apps page: rofi's own Super+1…0 changed")
# app keys that i3 takes with MOD=alt are marked, and only those
taken = [(p, r.keys) for p in ("terminal", "tmux", "vim", "zsh", "apps")
         for _, rs in keys.build(p)[0] for r in rs if r.desc.endswith(keys.TAKEN_NOTE)]
want = [("terminal", "Alt+V"), ("tmux", "Ctrl+B \u25b8 Alt+1\u20265"), ("tmux", "Ctrl+B \u25b8 Alt+\u2190/\u2193/\u2191/\u2192")]
if taken != want:
    bad.append(f"cheatsheet: rows marked as taken by i3: {taken}, want {want}")
pal = load("spark-palette")
hints = {r.id: re.sub(r"<[^>]*>", "", pal.render(r).split("\0")[0]).split("\t")[1].strip() for r in pal.all_rows()}
if (hints.get("help.keys"), hints.get("toggle.dnd"), hints.get("shot.window")) != ("Alt+/", "Alt+Super+N", "Super+PrtSc"):
    bad.append(f"palette: help.keys {hints.get('help.keys')!r}, toggle.dnd {hints.get('toggle.dnd')!r}, "
               f"shot.window {hints.get('shot.window')!r}")
for rid, h in hints.items():
    if "Super" in h and h not in ("Alt+Super+N", "Super+PrtSc"):
        bad.append(f"palette row {rid}: hint {h!r} still names Super")
for cmd in ("spark-keys", "spark-palette", "spark-clip", "spark-power", "spark-autotile"):
    out = subprocess.run([f"{spark}/bin/{cmd}", "-h"], capture_output=True, text=True).stdout
    if "Super+" in out or "Alt+" not in out:
        bad.append(f"{cmd} -h: keys not as for MOD=alt")
print("\n".join(bad) or "ok")
sys.exit(1 if bad else 0)
PY
  then
    result PASS mod "cheatsheet, palette, -h with MOD=alt" "Alt+Enter, Alt+Super+N, Alt+/ …, Super+PrtSc; rofi's Super+1…0 kept; 3 app keys marked taken"
  else
    result FAIL mod "cheatsheet, palette, -h with MOD=alt" "$(first "$log")"
  fi
  # With MOD=super (this copy) no row is marked as taken.
  log="$LOG/mod-taken-super.txt"
  SPARK_KEYS_TMUX_CONF=/nonexistent bin/spark-keys --print all >"$log" 2>&1
  if [ -s "$log" ] && ! grep -q 'taken by i3' "$log"; then
    result PASS mod "no taken marks, MOD=super" "spark-keys --print all"
  else
    result FAIL mod "no taken marks, MOD=super" "$(grep -m1 'taken by i3' "$log" | cut -c1-90)"
  fi
  # The rofi keys that close a menu with its own shortcut: argv as rofi would get it.
  mkdir -p "$TMP/fake-rofi"
  # shellcheck disable=SC2016  # the fake rofi expands $@ itself
  printf '#!/bin/sh\nprintf "%%s\\n" "$@" >"$SPARK_FAKE_ROFI_ARGV"\n' >"$TMP/fake-rofi/rofi"
  chmod +x "$TMP/fake-rofi/rofi"
  got=""
  for t in "$SPARK:spark-keys" "$SPARK:spark-palette" "$alt:spark-keys" "$alt:spark-palette"; do
    rm -f "$TMP/rofi-argv.txt"
    DISPLAY=:79 PATH="$TMP/fake-rofi:$PATH" SPARK_HOME="${t%%:*}" SPARK_FAKE_ROFI_ARGV="$TMP/rofi-argv.txt" \
      timeout 20 "${t%%:*}/bin/${t#*:}" >/dev/null 2>&1 </dev/null
    kb=$(grep -A1 -x -e '-kb-cancel' "$TMP/rofi-argv.txt" 2>/dev/null | tail -n1)
    got+="${kb##*bracketleft,} "
  done
  printf '%s\n' "$got" >"$LOG/mod-rofi-cancel.txt"
  if [ "$got" = "Super+slash Super+semicolon,Super+colon Alt+slash Alt+semicolon,Alt+colon " ]; then
    result PASS mod "rofi close keys" "MOD=super: Super+slash, Super+semicolon; MOD=alt: Alt+slash, Alt+semicolon,Alt+colon"
  else
    result FAIL mod "rofi close keys" "got: $got"
  fi
  # Notifications and menus that name a key, with MOD=alt: spark-mark (no marks yet; no mark
  # to swap with), spark-launch's force-kill refusal and spark-theme's message off i3. The
  # stubs record what notify-send and rofi get; i3-msg fails, and xdotool offers a window
  # whose process is PID 1 (not ours: force-kill refuses).
  mkdir -p "$TMP/fake-ui"
  # shellcheck disable=SC2016  # the stubs expand $@ themselves
  printf '#!/bin/sh\nprintf "%%s\\n" "$@" >>"$SPARK_FAKE_UI"\n' >"$TMP/fake-ui/notify-send"
  cp "$TMP/fake-ui/notify-send" "$TMP/fake-ui/rofi"
  printf '#!/bin/sh\nexit 1\n' >"$TMP/fake-ui/i3-msg"
  # shellcheck disable=SC2016  # the stub expands $1 itself
  printf '#!/bin/sh\ncase "$1" in getactivewindow) echo 4242 ;; getwindowname) echo probe ;; getwindowpid) echo 1 ;; esac\n' \
    >"$TMP/fake-ui/xdotool"
  chmod +x "$TMP/fake-ui/"*
  log="$LOG/mod-notify.txt"
  : >"$log"
  for t in "spark-mark goto" "spark-mark apply swap a" "spark-launch force-kill"; do
    # shellcheck disable=SC2086  # $t is the command and its arguments
    env -u DISPLAY PATH="$TMP/fake-ui:$PATH" SPARK_HOME="$alt" SPARK_FAKE_UI="$log" XDG_STATE_HOME="$state" \
      timeout 20 "$alt/bin/"$t >/dev/null 2>&1 </dev/null
  done
  t=$(sed -nE 's/^THEME=([A-Za-z0-9_-]+).*/\1/p' "$alt/spark.conf" | tail -n1)
  env -u DISPLAY SPARK_HOME="$alt" XDG_STATE_HOME="$state" XDG_CACHE_HOME="$TMP/mod-cache" \
    timeout 60 "$alt/bin/spark-theme" apply "${t:-midnight}" >>"$log" 2>&1 </dev/null
  got=""
  for t in "Alt+M then a letter marks the focused window." "<b>Alt+M</b> then a letter marks a window" \
           "Alt+M then a marks a window first." "Alt+Q closes the window politely." "(or Alt+Shift+R there)"; do
    grep -qF -- "$t" "$log" || got+="no '$t'; "
  done
  grep -q 'Super' "$log" && got+="still names Super: $(grep -m1 -o '.\{0,30\}Super.\{0,20\}' "$log")"
  if [ -z "$got" ]; then
    result PASS mod "notifications, MOD=alt" "spark-mark, spark-launch force-kill, spark-theme: Alt+M, Alt+Q, Alt+Shift+R"
  else
    result FAIL mod "notifications, MOD=alt" "$got"
  fi
}

check_mod_toggle() {  # spark-input mod: print, save and toggle MOD; the palette row; System mode's m
  section "the main-key toggle: spark-input mod, the palette, System mode's m (DESIGN.md 19.5)"
  local c="$TMP/mod-toggle" state="$TMP/mod-toggle-state" log="$LOG/mod-toggle.txt" got want t
  if ! grep -q '^  mod-toggle)' bin/spark-input 2>/dev/null; then
    result SKIP mod "main-key toggle" "bin/spark-input has no mod-toggle"
    return
  fi
  # A copy whose spark.conf has a MOD line with a comment in column 27, as spark.conf does.
  mkdir -p "$c" "$state"
  cp -a bin lib config cheatsheets themes templates spark.conf "$c/"
  sed -i '/^MOD=/d' "$c/spark.conf"
  printf '%-26s# super | alt  (lint)\n' MOD=super >>"$c/spark.conf"
  mod_cli() {  # mod_cli ARGS... → spark-input's output and exit status, without a display
    env -u DISPLAY -u I3SOCK XDG_STATE_HOME="$state" SPARK_HOME="$c" "$c/bin/spark-input" "$@" 2>&1
    echo "rc=$?"
  }
  { mod_cli mod; mod_cli mod alt; mod_cli mod; grep '^MOD=' "$c/spark.conf"; mod_cli mod toggle
    mod_cli mod SUPER; mod_cli mod-toggle; mod_cli mod bogus; } >"$log"
  want="super
rc=0
MOD=alt saved in spark.conf; i3 switches at its next reload (Super+Shift+C) or login.
rc=0
alt
rc=0
$(printf '%-26s# super | alt  (lint)' MOD=alt)
MOD=super saved in spark.conf; i3 switches at its next reload (Alt+Shift+C) or login.
rc=0
MOD=super saved in spark.conf; i3 switches at its next reload (Super+Shift+C) or login.
rc=0
MOD=alt saved in spark.conf; i3 switches at its next reload (Super+Shift+C) or login.
rc=0
spark-input: mod takes super, alt or toggle
rc=2"
  if [ "$(cat "$log")" = "$want" ]; then
    result PASS mod "spark-input mod, no display" "prints, saves (comment column kept) and toggles MOD, names the reload key that still runs, refuses 'bogus'"
  else
    result FAIL mod "spark-input mod, no display" "$(diff <(printf '%s\n' "$want") "$log" | grep -m1 '^[<>]')"
  fi
  # What the palette row and the cheatsheet's System-mode row show for each value.
  got=""
  for t in super alt; do
    mod_cli mod "$t" >/dev/null
    got+=$(env -u DISPLAY SPARK_HOME="$c" "$c/bin/spark-palette" --list 2>/dev/null |
             grep -F 'Toggle: Main key' | cut -f1,2 | tr '\t' '|')
    got+=" / "
    got+=$(env -u DISPLAY SPARK_HOME="$c" SPARK_KEYS_I3_CONFIG="$c/config/i3/config" SPARK_KEYS_TMUX_CONF=/nonexistent \
             "$c/bin/spark-keys" --print i3 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | grep -F 'Main key:' | sed -E 's/  +.*//')
    got+=" ; "
  done
  printf '%s\n' "$got" >"$LOG/mod-toggle-shown.txt"
  want="Toggle: Main key (Super ↔ Alt) (super)|Super+X ▸ M / Super+X ▸ M ; Toggle: Main key (Super ↔ Alt) (alt)|Alt+X ▸ M / Alt+X ▸ M ; "
  if [ "$got" = "$want" ]; then
    result PASS mod "palette and cheatsheet rows" "Toggle: Main key (super / alt) with Super+X ▸ M / Alt+X ▸ M; the cheatsheet's System-mode row likewise"
  else
    result FAIL mod "palette and cheatsheet rows" "got: $got"
  fi
}

check_appearance() {  # light and dark: the clock's part, the light themes, spark-theme's commands, the menus
  section "light and dark: APPEARANCE and DAYLIGHT (DESIGN.md section 20)"
  local c="$TMP/appearance" state="$TMP/appearance-state" log="$LOG/appearance.txt" got want t h day night end pair
  if python3 "$CHECKS" daylight "$SPARK" >"$LOG/daylight.txt" 2>&1; then
    result PASS appearance "lib/daylight.py" "sunrise and sunset in 4 cities, polar day and night, fixed hours, a clock change, the time zone's city, a hand switch"
  else
    result FAIL appearance "lib/daylight.py" "$(first "$LOG/daylight.txt")"
  fi
  if ! command -v vim >/dev/null || ! command -v tmux >/dev/null; then
    result SKIP appearance "text in other terminals" "vim or tmux missing"
  elif python3 "$CHECKS" terminals "$SPARK" >"$LOG/terminals.txt" 2>&1; then
    result PASS appearance "text in other terminals" "13 real vims (dark, white and silent terminals, tmux, an editor, plain SSH) and btop bring the light paper along where they must; printed text uses the terminal's 16 colours there"
  else
    result FAIL appearance "text in other terminals" "$(first "$LOG/terminals.txt")"
  fi
  got=""
  for t in themes/*.theme; do
    t=$(basename "$t" .theme)
    case "$t" in
      *-light) [ -f "themes/${t%-light}.theme" ] || got+="$t has no dark version; " ;;
      *) [ -f "themes/$t-light.theme" ] || got+="$t has no light version; " ;;
    esac
  done
  got+=$(grep -m1 '^warn .*-light:' "$LOG/theme-check.txt" 2>/dev/null)   # contrast, paper that glares
  if [ -z "$got" ]; then
    result PASS appearance "light themes" "one for every theme; spark-theme check has no warning about them (contrast, off-white paper)"
  else
    result FAIL appearance "light themes" "$got"
  fi
  if [ ! -x bin/spark-theme ]; then
    result SKIP appearance "bin/spark-theme" "missing or not executable"
    return
  fi
  # A copy whose DAYLIGHT is fixed hours around now, or away from it: the same at any time.
  mkdir -p "$c" "$state"
  cp -a bin lib config cheatsheets themes templates spark.conf "$c/"
  sed -i '/^APPEARANCE=/d; /^DAYLIGHT=/d' "$c/spark.conf"
  h=$(TZ=UTC0 date +%-H)
  day=$(printf '%02d:00-%02d:00' $(((h + 22) % 24)) $(((h + 3) % 24)))
  night=$(printf '%02d:00-%02d:00' $(((h + 6) % 24)) $(((h + 9) % 24)))
  end=${day#*-}
  printf '%-26s# lint\n' APPEARANCE=dark "DAYLIGHT=$day" >>"$c/spark.conf"
  ap() {  # ap ARGS... → spark-theme's output (less its note that i3 is not running) and status
    env -u DISPLAY -u I3SOCK -u TMUX TZ=UTC0 XDG_STATE_HOME="$state" SPARK_HOME="$c" \
      "$c/bin/spark-theme" "$@" 2>&1 | grep -v '^spark-theme: APPEARANCE='
    echo "rc=${PIPESTATUS[0]}"
  }
  sums() { for pair in "${REGISTRY[@]}"; do (cd "$c" && sha256sum "${pair#*=}" 2>&1); done; }
  ap render >/dev/null
  sums >"$TMP/appearance-dark.sums"
  { ap status; ap light; grep '^APPEARANCE=' "$c/spark.conf"; cut -d' ' -f1 "$state/spark-desktop/appearance"; } >"$log"
  sums >"$TMP/appearance-light.sums"
  { ap toggle; cut -d' ' -f1 "$state/spark-desktop/appearance"; } >>"$log"
  sums >"$TMP/appearance-back.sums"
  { ap auto; ap toggle; ap status; grep '^APPEARANCE=' "$c/spark.conf"; ap auto; ap status; ap bogus | tail -n1; } >>"$log"
  want="dark
rc=0
Light mode.
rc=0
$(printf '%-26s# lint' APPEARANCE=light)
light
Dark mode.
rc=0
dark
Auto: light until $end.
rc=0
Dark mode until $end.
rc=0
auto: dark until $end, switched by hand
rc=0
$(printf '%-26s# lint' APPEARANCE=auto)
Auto: light until $end.
rc=0
auto: light until $end
rc=0
rc=2"
  if [ "$(cat "$log")" = "$want" ]; then
    result PASS appearance "spark-theme light, dark, auto, toggle" "saved in spark.conf (comment column kept); toggle under auto holds until the next change, auto ends that; refuses 'bogus'"
  else
    result FAIL appearance "spark-theme light, dark, auto, toggle" "$(diff <(printf '%s\n' "$want") "$log" | grep -m1 '^[<>]')"
  fi
  t=$(comm -12 <(sort "$TMP/appearance-dark.sums") <(sort "$TMP/appearance-light.sums") | awk '{ print $2 }' | tr '\n' ' ')
  if [ -n "$t" ]; then
    result FAIL appearance "light and back" "the same in light and dark: $t"
  elif ! cmp -s "$TMP/appearance-dark.sums" "$TMP/appearance-back.sums"; then
    result FAIL appearance "light and back" "dark again, but not as before: $(diff "$TMP/appearance-dark.sums" "$TMP/appearance-back.sums" | awk '/^>/ { print $3; exit }')"
  else
    result PASS appearance "light and back" "all ${#REGISTRY[@]} generated files change, and are byte for byte as before after switching back"
  fi
  # spark.conf edited by hand, or the hour passed: sync follows (exit 10), then rests (0).
  got=""
  sed -i "s/^DAYLIGHT=[^ ]*/DAYLIGHT=$night/" "$c/spark.conf"
  got+="$(ap sync --files) $(cut -d' ' -f1 "$state/spark-desktop/appearance") $(ap sync --files) "
  sed -i 's/^APPEARANCE=[^ ]*/APPEARANCE=light/' "$c/spark.conf"
  got+="$(ap sync --files) $(cut -d' ' -f1 "$state/spark-desktop/appearance") $(ap sync --files) "
  sed -i 's/^APPEARANCE=[^ ]*/APPEARANCE=purple/' "$c/spark.conf"
  got+="$(ap sync --files) $(ap status) $(grep -c "APPEARANCE='purple' is not" "$state/spark-desktop/spark.log")"
  want="rc=10 dark rc=0 rc=10 light rc=0 rc=10 dark
rc=0 1"
  if [ "$got" = "$want" ]; then
    result PASS appearance "spark-theme sync" "follows DAYLIGHT and APPEARANCE edited in spark.conf, then finds nothing to do; APPEARANCE=purple means dark, logged once"
  else
    result FAIL appearance "spark-theme sync" "got: $(tr '\n' ' ' <<<"$got")"
  fi
  # What the palette and the cheatsheet's System-mode row show.
  got=""
  for t in dark light auto; do
    ap "$t" >/dev/null
    got+=$(env -u DISPLAY XDG_STATE_HOME="$state" TZ=UTC0 SPARK_HOME="$c" "$c/bin/spark-palette" --list 2>/dev/null |
             grep -E '^(Toggle: Light|Appearance:.*✓)' | cut -f1,2 | tr '\t\n' '| ')
  done
  got+=$(env -u DISPLAY SPARK_HOME="$c" SPARK_KEYS_I3_CONFIG="$c/config/i3/config" SPARK_KEYS_TMUX_CONF=/nonexistent \
           "$c/bin/spark-keys" --print i3 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | grep -E 'Super\+X ▸ D' | sed -E 's/  +/|/g')
  printf '%s\n' "$got" >"$LOG/appearance-shown.txt"
  want="Toggle: Light / dark (dark)|Super+X ▸ D Appearance: Dark ✓| Toggle: Light / dark (light)|Super+X ▸ D Appearance: Light ✓| Toggle: Light / dark (dark)|Super+X ▸ D Appearance: Auto (light by day) ✓| Super+X ▸ D|Light / dark: switch the whole desktop (with APPEARANCE=auto until the next sunrise or sunset)|System mode"
  if [ "$got" = "$want" ]; then
    result PASS appearance "palette and cheatsheet rows" "Toggle: Light / dark, Appearance: Light, Dark, Auto (a tick on the current one); Super+X ▸ D in both"
  else
    result FAIL appearance "palette and cheatsheet rows" "got: $got"
  fi
}

check_display() {
  section "spark-display status on captured xrandr output (SPARK_XRANDR_FIXTURE)"
  local fx name out rc missing o
  if [ ! -f bin/spark-display ]; then
    result SKIP display "bin/spark-display" "missing"
    return
  fi
  for fx in "$HERE"/fixtures/xrandr-*.txt; do
    name="$(basename "$fx" .txt)"
    out="$LOG/display-${name#xrandr-}.txt"
    SPARK_XRANDR_FIXTURE="$fx" timeout 10 bin/spark-display status >"$out" 2>&1 </dev/null
    rc=$?
    missing=""
    while read -r o; do  # every connected output must show up in the status
      grep -qF -- "$o" "$out" || missing+=" $o"
    done < <(awk '$2 == "connected" { print $1 }' "$fx")
    if [ "$rc" -eq 0 ] && [ -s "$out" ] && [ -z "$missing" ]; then
      result PASS display "status: ${name#xrandr-}" "$(first "$out" 80)"
    else
      result FAIL display "status: ${name#xrandr-}" "exit $rc$([ -s "$out" ] || echo ', no output')${missing:+, does not mention:$missing}"
    fi
  done
}

check_ime() {  # IME_ENGINES=auto: GNOME's input sources as ibus engines (spark-ime engines)
  section "spark-ime engines: GNOME's input sources (a gsettings stand-in, ibus's simple.xml excerpt)"
  local d="$TMP/ime" out want
  if [ ! -f bin/spark-ime ]; then
    result SKIP ime "bin/spark-ime" "missing"
    return
  fi
  mkdir -p "$d/bin"
  # gsettings answers only `get org.gnome.desktop.input-sources sources`, with $SOURCES
  # shellcheck disable=SC2016  # expanded by the stand-in
  printf '#!/bin/sh\n[ "$2 $3" = "org.gnome.desktop.input-sources sources" ] && echo "$SOURCES"\n' >"$d/bin/gsettings"
  chmod +x "$d/bin/gsettings"
  # IME_ENGINES=auto in a spark.conf of its own (the repo's is the user's to change)
  mkdir -p "$d/spark"
  ln -sfn "$SPARK/bin" "$d/spark/bin"
  ln -sfn "$SPARK/lib" "$d/spark/lib"
  printf 'IME_ENGINES=auto\n' >"$d/spark/spark.conf"
  ime_engines() {  # ime_engines SOURCES → what `spark-ime engines` prints, on one line
    SOURCES="$1" PATH="$d/bin:$PATH" SPARK_HOME="$d/spark" \
      SPARK_IBUS_SIMPLE_XML="$HERE/fixtures/ibus-simple.xml" timeout 10 bin/spark-ime engines 2>&1 |
      tr '\n' ' '
  }
  out="us+ir: $(ime_engines "[('xkb', 'us'), ('xkb', 'ir')]")"
  out+="| mozc, de+nodeadkeys, be: $(ime_engines "[('ibus', 'mozc-jp'), ('xkb', 'de+nodeadkeys'), ('xkb', 'be')]")"
  out+="| none: $(ime_engines '@a(ss) []')"
  want="us+ir: xkb:us::eng xkb:ir::fas | mozc, de+nodeadkeys, be: mozc-jp xkb:de:nodeadkeys:deu xkb:be::deu | none: xkb:us::eng "
  printf '%s\n' "$out" >"$LOG/ime-engines.txt"
  if [ "$out" = "$want" ]; then
    result PASS ime "IME_ENGINES=auto" "us+ir -> xkb:us::eng xkb:ir::fas; mozc, variants, no sources"
  else
    result FAIL ime "IME_ENGINES=auto" "$(cut -c1-110 <<<"$out")"
  fi
}

# file|extended regex (matched against whitespace-trimmed lines): DESIGN.md sections 13, 15
SPEC_LINES=(
  'system/spark-i3.desktop|^Name=Spark i3$'
  'system/spark-i3.desktop|^Comment=i3 tiling desktop from ~/spark-desktop$'
  'system/spark-i3.desktop|^Exec=/usr/local/bin/spark-i3-session$'
  'system/spark-i3.desktop|^TryExec=/usr/local/bin/spark-i3-session$'
  'system/spark-i3.desktop|^Type=Application$'
  'system/spark-i3.desktop|^DesktopNames=i3;?$'
  'system/spark-i3-session|^#! ?/bin/sh'
  'system/spark-i3-session|spark-desktop.*/bin/spark-session'
  'system/spark-i3-session|exec i3'
  'config/systemd/user/spark-i3-session.target|^BindsTo=graphical-session\.target$'
  'config/systemd/user/spark-i3-session.target|^Wants=graphical-session-pre\.target$'
  'config/systemd/user/spark-i3-session.target|^After=graphical-session-pre\.target$'
  'config/xdg-desktop-portal/i3-portals.conf|^\[preferred\]$'
  'config/xdg-desktop-portal/i3-portals.conf|^default=gtk;?$'
  'config/xdg-desktop-portal/i3-portals.conf|^org\.freedesktop\.impl\.portal\.Secret=gnome-keyring;?$'
  'config/i3-mimeapps.list|^application/pdf=org\.pwmt\.zathura\.desktop(;.*)?$'
  'config/i3-mimeapps.list|^image/png=nsxiv\.desktop(;.*)?$'
  'config/i3-mimeapps.list|^image/jpeg=nsxiv\.desktop(;.*)?$'
  'config/i3-mimeapps.list|^image/gif=nsxiv\.desktop(;.*)?$'
  'config/i3-mimeapps.list|^image/webp=nsxiv\.desktop(;.*)?$'
  'config/i3-mimeapps.list|^image/bmp=nsxiv\.desktop(;.*)?$'
  'config/i3-mimeapps.list|^image/tiff=nsxiv\.desktop(;.*)?$'
  # rendered from templates/xsettingsd.conf: the theme's gtk_theme / icon_theme (Yaru variants)
  'config/xsettingsd/xsettingsd.conf|^Net/ThemeName[[:space:]]+"Yaru(-[a-z]+)?-dark"$'
  'config/xsettingsd/xsettingsd.conf|^Net/IconThemeName[[:space:]]+"Yaru(-[a-z]+)?"$'
  'config/xsettingsd/xsettingsd.conf|^Gtk/CursorThemeName[[:space:]]+"Yaru"$'
  'config/xsettingsd/xsettingsd.conf|^Gtk/CursorThemeSize[[:space:]]+24$'
  'config/xsettingsd/xsettingsd.conf|^Gtk/FontName[[:space:]]+"Ubuntu Sans 11"$'
  'config/xsettingsd/xsettingsd.conf|^Xft/DPI[[:space:]]+98304$'
  'config/xsettingsd/xsettingsd.conf|^Gtk/DecorationLayout[[:space:]]+":close"$'
  'config/xsettingsd/xsettingsd.conf|^Net/EnableEventSounds[[:space:]]+0$'
  'config/xsettingsd/xsettingsd.conf|^Gtk/IMModule[[:space:]]+"ibus"$'
  'config/xresources/Xresources|^Xft\.dpi:[[:space:]]*96$'
  'config/xresources/Xresources|^Xcursor\.theme:[[:space:]]*Yaru$'
  'config/xresources/Xresources|^Xcursor\.size:[[:space:]]*24$'
)

check_spec_files() {
  section "small config files match the spec (DESIGN.md sections 13 and 15)"
  local files=() f entry pat miss n
  for entry in "${SPEC_LINES[@]}"; do
    f="${entry%%|*}"
    [[ " ${files[*]} " == *" $f "* ]] || files+=("$f")
  done
  for f in "${files[@]}"; do
    if [ ! -f "$f" ]; then result SKIP spec "$f" "missing"; continue; fi
    miss="" n=0
    sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' "$f" >"$TMP/spec-trimmed"
    for entry in "${SPEC_LINES[@]}"; do
      [ "${entry%%|*}" = "$f" ] || continue
      pat="${entry#*|}"
      n=$((n + 1))
      grep -qE -- "$pat" "$TMP/spec-trimmed" || miss+=" ${pat}"
    done
    if [ -z "$miss" ]; then
      result PASS spec "$f" "$n required lines present"
    else
      result FAIL spec "$f" "no line matching:$(printf '%s' "$miss" | cut -c1-100)"
    fi
  done
}

check_install() {
  section "install.sh / uninstall.sh round trip in a scratch HOME"
  local h="$TMP/install-home" before after rc pair link target wrong="" b f n
  local -a new_dirs=()
  if [ ! -f install.sh ]; then
    result SKIP install "install.sh" "missing"
    return
  fi
  mkdir -p "$h/.config/i3" "$h/.config/rofi"
  printf '# my own i3 config (must survive install + uninstall)\n' >"$h/.config/i3/config"
  printf '/* my own rofi config */\n' >"$h/.config/rofi/config.rasi"
  # a Latin-1 byte (not UTF-8: grep calls the file binary) and no final newline
  printf 'set -g prefix C-a  # my own tmux config\n# r\351glages' >"$h/.tmux.conf"
  cp -- "$h/.tmux.conf" "$TMP/tmux.conf.orig"
  run_in_home() {  # run_in_home LOGFILE SCRIPT ARGS... (scratch HOME, no X)
    local logf="$1"; shift
    env -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME -u DBUS_SESSION_BUS_ADDRESS \
      HOME="$h" SPARK_HOME="$SPARK" timeout 300 bash "$@" >"$logf" 2>&1 </dev/null
  }
  backup_dirs() { find "$SPARK/backups" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort; }
  before="$(backup_dirs)"
  run_in_home "$LOG/install-1.txt" ./install.sh --no-fonts --no-wallpaper
  rc=$?
  for pair in "${LINKS[@]}"; do
    link="$h/${pair%%=*}" target="$SPARK/${pair#*=}"
    [ -e "$target" ] || continue
    if [ ! -L "$link" ] || [ "$(readlink -f "$link")" != "$(readlink -f "$target")" ]; then
      wrong+=" ${pair%%=*}"
    fi
  done
  if [ -f config/btop/btop.conf ] && { [ ! -f "$h/.config/btop/btop.conf" ] || [ -L "$h/.config/btop/btop.conf" ]; }; then
    wrong+=" .config/btop/btop.conf(copy)"
  fi
  if [ "$rc" -eq 0 ] && [ -z "$wrong" ]; then
    result PASS install "links (DESIGN.md section 8)" "exit 0, every link points into the repo"
  else
    result FAIL install "links (DESIGN.md section 8)" "exit $rc${wrong:+, wrong or missing:$wrong}"
  fi
  if [ -f config/vim/vimrc ]; then
    if [ "$(readlink -f "$h/.vimrc")" = "$(readlink -f config/vim/vimrc)" ] &&
       [ "$(LC_ALL=C grep -ac 'config/tmux/spark-theme.conf' "$h/.tmux.conf")" = 1 ] &&
       LC_ALL=C grep -aqs 'my own tmux config' "$h/.tmux.conf"; then
      result PASS install "vim and tmux" ".vimrc linked (there was none); one theme line in .tmux.conf"
    else
      result FAIL install "vim and tmux" ".vimrc -> $(readlink "$h/.vimrc" || echo none); $(LC_ALL=C grep -ac 'config/tmux/spark-theme.conf' "$h/.tmux.conf") theme line(s) in .tmux.conf"
    fi
  fi
  after="$(backup_dirs)"
  mapfile -t new_dirs < <(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | grep -v '^$')
  b=""
  for f in "${new_dirs[@]}"; do
    if grep -qs 'my own i3 config' "$f/.config/i3/config"; then b="$f"; fi
  done
  if [ -n "$b" ]; then
    result PASS install "backup of replaced files" "${b#"$SPARK"/}/.config/i3/config"
  else
    result FAIL install "backup of replaced files" "the user's ~/.config/i3/config was not found under backups/<stamp>/.config/i3/"
  fi
  sleep 1.1   # a new second, so a second backup dir would get its own name
  before="$(backup_dirs)"
  run_in_home "$LOG/install-2.txt" ./install.sh --no-fonts --no-wallpaper
  rc=$?
  after="$(backup_dirs)"
  mapfile -t new_dirs < <(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | grep -v '^$')
  n=0
  for f in "${new_dirs[@]}"; do n=$((n + $(find "$f" -mindepth 1 \( -type f -o -type l \) | wc -l))); done
  if [ -f config/vim/vimrc ] && [ "$(LC_ALL=C grep -ac 'config/tmux/spark-theme.conf' "$h/.tmux.conf")" != 1 ]; then
    n=$((n + 1000))   # a second theme line counts as a failure of idempotence
  fi
  if [ "$rc" -eq 0 ] && [ "$n" -eq 0 ]; then
    result PASS install "second run is idempotent" "exit 0, nothing new backed up"
  else
    result FAIL install "second run is idempotent" "exit $rc, backed up $n more path(s) (its own links?)"
  fi
  if [ ! -f uninstall.sh ]; then
    result SKIP install "uninstall.sh" "missing"
    return
  fi
  run_in_home "$LOG/uninstall.txt" ./uninstall.sh
  rc=$?
  wrong=""
  for pair in "${LINKS[@]}"; do
    link="$h/${pair%%=*}"
    if [ -L "$link" ] && [[ "$(readlink -f "$link")" == "$SPARK"/* ]]; then wrong+=" ${pair%%=*}"; fi
  done
  if [ "$rc" -eq 0 ] && [ -z "$wrong" ] && grep -qs 'my own i3 config' "$h/.config/i3/config" \
     && grep -qs 'my own rofi config' "$h/.config/rofi/config.rasi"; then
    result PASS install "uninstall.sh restores" "links removed, user's i3 and rofi configs back"
  else
    result FAIL install "uninstall.sh restores" "exit $rc${wrong:+, still linked:$wrong}$(grep -qs 'my own i3 config' "$h/.config/i3/config" || echo ', ~/.config/i3/config not restored')"
  fi
  if [ -f config/vim/vimrc ]; then
    if [ ! -e "$h/.vimrc" ] && [ ! -L "$h/.vimrc" ] && cmp -s -- "$h/.tmux.conf" "$TMP/tmux.conf.orig"; then
      result PASS install "uninstall: vim and tmux" ".vimrc link removed, .tmux.conf byte for byte as before"
    else
      result FAIL install "uninstall: vim and tmux" ".vimrc: $(readlink "$h/.vimrc" || echo gone); .tmux.conf: $(tr '\n' '|' <"$h/.tmux.conf" | cut -c1-60)"
    fi
  fi
  # A ~/.tmux.conf that links to nothing (a dotfiles checkout not there yet) stays as it
  # is: install.sh must not create the link's target, and uninstall.sh keeps the link.
  local h2="$TMP/install-dangling" made
  mkdir -p "$h2/dotfiles"
  ln -s "$h2/dotfiles/tmux.conf" "$h2/.tmux.conf"
  # install.sh's own step (sourcing it only defines things), then a whole uninstall.sh
  h="$h2" run_in_home "$LOG/install-dangling.txt" -c '. ./install.sh && tmux_theme_line'
  made=$([ -e "$h2/dotfiles/tmux.conf" ] && echo "install.sh created the link's target")
  h="$h2" run_in_home "$LOG/uninstall-dangling.txt" ./uninstall.sh -y
  if [ -z "$made" ] && [ "$(readlink "$h2/.tmux.conf")" = "$h2/dotfiles/tmux.conf" ]; then
    result PASS install "a dangling ~/.tmux.conf link" "left alone by install.sh and uninstall.sh"
  else
    result FAIL install "a dangling ~/.tmux.conf link" "${made:-the target stayed absent}; link: $(readlink "$h2/.tmux.conf" || echo removed)"
  fi
}

check_editor() {
  section "vim and tmux (config/vim/vimrc, templates/vim-colors.vim, templates/tmux-theme.conf)"
  local maps bad t out rc theme_now home vimrc=config/vim/vimrc tconf=config/tmux/spark-theme.conf
  if [ -f "$vimrc" ]; then
    # leader mappings only, about ten, each on the cheatsheet's vim page
    maps=$(grep -oE '^[[:space:]]*[nvxsoilc]?(nore)?map[[:space:]]+(<[a-z]+>[[:space:]]+)*[^[:space:]]+' "$vimrc" |
           awk '{print $NF}' | sort -u)
    bad=$(grep -v '^<Leader>' <<<"$maps" | tr '\n' ' ')
    while IFS= read -r t; do
      [ -n "$t" ] || continue
      grep -qP "(\t| / )Space \Q$t\E[\t /{]" cheatsheets/vim.tsv 2>/dev/null || bad+="$t(not on the cheatsheet) "
    done < <(grep '^<Leader>' <<<"$maps" | sed 's/^<Leader>//')
    if [ -z "$bad" ] && [ "$(wc -l <<<"$maps")" -le 12 ]; then
      result PASS vim "$vimrc mappings" "$(wc -l <<<"$maps") leader keys, all on cheatsheets/vim.tsv"
    else
      result FAIL vim "$vimrc mappings" "${bad:-more than 12 mappings}"
    fi
  else
    result SKIP vim "$vimrc" "missing"
  fi
  if [ -f "$tconf" ]; then
    # colours, the bar and terminal features only: no binding, no behaviour option
    bad=$(grep -nE '^[[:space:]]*(bind|unbind|bind-key|unbind-key|set|set-option|setw|set-window-option)\b' "$tconf" |
          grep -E '\b(bind|unbind|bind-key|unbind-key)\b|set[^"]*[[:space:]](prefix|prefix2|mouse|escape-time|mode-keys|status-keys|base-index|pane-base-index|history-limit|default-shell|default-command|default-terminal|set-clipboard|focus-events|repeat-time|status-interval|status-position|status|allow-passthrough|update-environment|destroy-unattached|exit-empty)[[:space:]]' | head -n1)
    if [ -z "$bad" ]; then
      result PASS tmux "$tconf" "sets no key binding and no behaviour option"
    else
      result FAIL tmux "$tconf" "touches behaviour: $bad"
    fi
  fi
  if [ ! -x bin/spark-theme ] || [ ! -f templates/vim-colors.vim ]; then
    result SKIP vim "every theme" "bin/spark-theme or the templates missing"
    return
  fi
  theme_now=$(PYTHONPATH="$SPARK/lib" python3 -c 'import sparklib; print(sparklib.load_conf()["THEME"])' 2>/dev/null)
  home="$TMP/editor-home"
  mkdir -p "$home"
  for t in $(bin/spark-theme list | sed 's/^[* ] //'); do
    bin/spark-theme render "$t" >/dev/null 2>&1 || { result FAIL vim "theme $t" "render failed"; continue; }
    if have tmux && [ -f "$tconf" ]; then
      out=$(HOME="$home" tmux -f /dev/null -L "lint-$$" new -d -s lint 2>&1 &&
            HOME="$home" tmux -L "lint-$$" source-file "$tconf" 2>&1 &&
            HOME="$home" tmux -L "lint-$$" source-file "$tconf" 2>&1)
      rc=$?
      HOME="$home" tmux -L "lint-$$" kill-server >/dev/null 2>&1
      if [ "$rc" -eq 0 ] && [ -z "$out" ]; then
        result PASS tmux "theme $t" "tmux $(tmux -V | cut -d' ' -f2) sources it twice without a message"
      else
        result FAIL tmux "theme $t" "rc $rc: $(head -n1 <<<"$out" | cut -c1-90)"
      fi
    fi
    if have vim; then
      out=$(HOME="$home" timeout 20 vim -Nu "$vimrc" -es \
              -c 'if get(g:, "colors_name", "") !=# "spark" | cquit | endif' +q 2>&1)
      rc=$?
      if [ "$rc" -eq 0 ] && [ -z "$out" ]; then
        result PASS vim "theme $t" "vim -Nu $vimrc -es: silent, colorscheme spark loaded"
      else
        result FAIL vim "theme $t" "rc $rc (1: scheme not loaded): $(head -n1 <<<"$out" | cut -c1-80)"
      fi
    else
      result SKIP vim "theme $t" "vim is not installed in this image (packages.txt: vim-gtk3)"
    fi
  done
  bin/spark-theme render "${theme_now:-midnight}" >/dev/null 2>&1
}

check_extras() {
  section "extras: cava's config, spark-fetch and spark-osd (no X, no audio)"
  local log rc fifo cfg out lines t0 times=() i home err
  # cava 0.7.4 reads its whole config at start and refuses a bad colour or value
  # ("Error loading config ..."); it ignores unknown keys. Input comes from a fifo nobody
  # writes to (the container has no sound server) and output goes to a pty: a good config
  # keeps running until the timeout.
  if [ ! -f config/cava/config ]; then
    result SKIP cava "config/cava/config" "not generated (templates/cava missing)"
  elif ! have cava || ! have script; then
    result SKIP cava "config/cava/config" "cava or script(1) not installed"
  else
    fifo="$TMP/cava.fifo" cfg="$TMP/cava.conf" log="$LOG/cava.txt"
    mkfifo "$fifo"
    { cat config/cava/config; printf '\n[input]\nmethod = fifo\nsource = %s\n' "$fifo"; } >"$cfg"
    TERM=xterm-256color timeout 4 script -qec "stty rows 30 cols 100; cava -p '$cfg'" /dev/null \
      </dev/null >"$log" 2>&1
    rc=$?
    err=$(grep -aoiE '(error loading config|invalid|unable to|could not)[^]]{0,70}' "$log" | head -n1)
    if [ "$rc" -eq 124 ] && [ -z "$err" ]; then
      result PASS cava "config/cava/config" "cava -p loads it and draws (fifo input: no sound server here)"
    else
      result FAIL cava "config/cava/config" "exit $rc: ${err:-$(first "$log" 80)}"
    fi
  fi
  # spark-fetch: plain text without a terminal or X, fast (DESIGN.md 17.4: under 150 ms)
  if [ ! -x bin/spark-fetch ]; then
    result SKIP fetch "bin/spark-fetch" "missing"
  else
    home="$TMP/fetch-home"
    mkdir -p "$home"
    out=$(cd "$home" && env -u DISPLAY -u DBUS_SESSION_BUS_ADDRESS HOME="$home" SPARK_HOME="$SPARK" \
          timeout 20 "$SPARK/bin/spark-fetch" --plain 2>"$LOG/fetch.err")
    rc=$?
    printf '%s\n' "$out" >"$LOG/fetch.txt"
    lines=$(count_lines "$LOG/fetch.txt")
    for i in 1 2 3 4 5; do
      t0=$(now_ms)
      env -u DISPLAY HOME="$home" SPARK_HOME="$SPARK" "$SPARK/bin/spark-fetch" --plain >/dev/null 2>&1
      times+=($(($(now_ms) - t0)))
    done
    mapfile -t times < <(printf '%s\n' "${times[@]}" | sort -n)
    if [ "$rc" -ne 0 ] || [ "$lines" -lt 8 ] || grep -q Traceback "$LOG/fetch.err"; then
      result FAIL fetch "spark-fetch --plain" "exit $rc, $lines lines$(grep -q Traceback "$LOG/fetch.err" && echo ', Python traceback')"
    elif [ "${times[2]}" -ge 150 ]; then
      result FAIL fetch "spark-fetch --plain" "median ${times[2]} ms of 5 runs (DESIGN.md 17.4: under 150 ms)"
    else
      result PASS fetch "spark-fetch --plain" "$lines lines, median ${times[2]} ms of 5 runs (no X, no TTY)"
    fi
  fi
  # spark-osd with no audio (hard rule 7): exit 0 and say nothing
  if [ ! -x bin/spark-osd ]; then
    result SKIP osd "bin/spark-osd" "missing"
  elif have wpctl; then
    result SKIP osd "bin/spark-osd (no audio)" "wpctl is installed here, so the no-audio path cannot be shown"
  else
    out=$(env -u DISPLAY -u DBUS_SESSION_BUS_ADDRESS timeout 10 bin/spark-osd volume up 2>&1 </dev/null)
    rc=$?
    if [ "$rc" -eq 0 ] && [ -z "$out" ]; then
      result PASS osd "spark-osd volume up (no audio)" "exit 0, no output, no popup (hard rule 7)"
    else
      result FAIL osd "spark-osd volume up (no audio)" "exit $rc: $(head -n1 <<<"$out" | cut -c1-90)"
    fi
  fi
}

# ------------------------------------------------------------------ X checks (private Xvfb)
shot() {  # shot FILE [WxH+X+Y] → screenshot of the lint display (optionally cropped)
  if [ -n "${2:-}" ]; then
    import -window root -crop "$2" +repage "$1" >/dev/null 2>&1
  else
    import -window root "$1" >/dev/null 2>&1
  fi
}

check_alacritty() {
  local cfg="$HOME/.config/alacritty/alacritty.toml" log="$LOG/alacritty.txt" rc bad
  if [ ! -f config/alacritty/alacritty.toml ]; then
    result SKIP alacritty "config/alacritty/alacritty.toml" "missing"
    return
  fi
  timeout -k 2 20 alacritty -vv --config-file "$cfg" -e true >"$log" 2>&1
  rc=$?
  bad=$(grep -E '\[(WARN|ERROR) *\]|Unused config key|Config error|import not found|Unable to' "$log" \
        | grep -vE 'Unable to load cursor|Could not get XInput' | head -n 3)
  if [ "$rc" -ne 0 ]; then
    result FAIL alacritty "config/alacritty/alacritty.toml" "exit $rc: $(grep -m1 -E 'ERROR|rror' "$log" | cut -c1-90)"
  elif [ -n "$bad" ]; then
    result FAIL alacritty "config/alacritty/alacritty.toml" "$(head -n1 <<<"$bad" | sed -E 's/^\[[^]]*\] //' | cut -c1-100)"
  elif [ -f config/alacritty/theme.toml ] && \
       ! grep -q 'theme.toml' < <(grep -A4 'Configuration files loaded from' "$log"); then
    result FAIL alacritty "config/alacritty/alacritty.toml" "theme.toml was not imported"
  else
    result PASS alacritty "config/alacritty/alacritty.toml" "no warnings with -vv; theme import loaded"
  fi
}

# rofi messages that only mean an icon could not be decoded (images built before
# librsvg2-common joined packages.txt had no SVG pixbuf loader); they are not config errors.
ROFI_ENV_OK='IconFetcher-WARNING.*Failed to load image'

# rofi reports bad key bindings and options only in an on-screen dialog, never on
# stderr, and that dialog's window is titled plain "rofi" instead of "rofi - <mode>".
rofi_live() {  # rofi_live LOG SHOT ARGS... → run rofi ARGS ~2.5 s; sets LIVE_TITLE, LIVE_RC
  local log="$1" png="$2" pid w
  shift 2
  LIVE_TITLE=""
  timeout 3 rofi "$@" >"$log" 2>&1 </dev/null &
  pid=$!
  for _ in $(seq 25); do
    w=$(xdotool search --onlyvisible --class '^rofi$' 2>/dev/null | head -n1)
    if [ -n "$w" ]; then
      sleep 0.4   # let it draw before the title is read and the screenshot taken
      LIVE_TITLE=$(xdotool getwindowname "$w" 2>/dev/null)
      [ -n "$png" ] && shot "$png"
      break
    fi
    sleep 0.1
  done
  wait "$pid"
  LIVE_RC=$?
}

check_rofi() {
  local log t f warn
  rofi -no-config -dump-config >"$TMP/rofi-known.rasi" 2>/dev/null
  rofi -dump-config >"$LOG/rofi-dump-config.rasi" 2>"$LOG/rofi-dump-config.err"
  if [ ! -f config/rofi/config.rasi ]; then
    result SKIP rofi "config/rofi/config.rasi" "missing"
  elif python3 "$CHECKS" rofi-dupes "$LOG/rofi-dump-config.rasi" >"$LOG/rofi-dupes.txt" 2>&1; then
    result PASS rofi "config.rasi: key bindings" "no key bound twice"
  else
    result FAIL rofi "config.rasi: key bindings" "$(first "$LOG/rofi-dupes.txt")"
  fi
  if ! compgen -G 'config/rofi/*.rasi' >/dev/null; then
    result SKIP rofi "configuration{} options" "no config/rofi/*.rasi yet"
  elif python3 "$CHECKS" rofi-options "$TMP/rofi-known.rasi" config/rofi/*.rasi >"$LOG/rofi-options.txt" 2>&1; then
    result PASS rofi "configuration{} options" "all known to rofi 1.7.5"
  else
    result FAIL rofi "configuration{} options" "$(first "$LOG/rofi-options.txt")"
  fi
  for t in spark launcher keys palette menu clip power confirm themes wallpaper mark colors; do
    f="config/rofi/$t.rasi"
    if [ ! -f "$f" ]; then result SKIP rofi "$f" "missing"; continue; fi
    log="$LOG/rofi-theme-$t.txt"
    rofi -no-config -theme "$HOME/.config/rofi/$t.rasi" -dump-theme >/dev/null 2>"$log"
    if grep -qE 'WARNING|CRITICAL|Failed|rror' "$log"; then
      result FAIL rofi "$f" "$(first "$log" 100)"
      continue
    fi
    if grep -q 'configuration' "$f"; then  # it changes options: bindings must stay unique
      rofi -theme "$HOME/.config/rofi/$t.rasi" -dump-config >"$TMP/rofi-$t.rasi" 2>/dev/null
      if ! python3 "$CHECKS" rofi-dupes "$TMP/rofi-$t.rasi" >"$LOG/rofi-dupes-$t.txt" 2>&1; then
        result FAIL rofi "$f" "duplicate binding: $(first "$LOG/rofi-dupes-$t.txt")"
        continue
      fi
      rofi_live "$LOG/rofi-live-$t.txt" "" -theme "$HOME/.config/rofi/$t.rasi" -show drun
      if [ "$LIVE_TITLE" = rofi ]; then
        result FAIL rofi "$f" "rofi shows an error dialog with this theme (bad key binding or option)"
        continue
      fi
    fi
    result PASS rofi "$f" "parses$(grep -q configuration "$f" && echo '; its bindings load cleanly')"
  done
  # Live: rofi -show drun with the real config.
  log="$LOG/rofi-drun.txt"
  rofi_live "$log" "$LOG/rofi-drun.png" -show drun
  warn=$(grep -E 'WARNING|CRITICAL' "$log" | grep -vE "$ROFI_ENV_OK" | head -n1 | cut -c1-100)
  if [ -z "$LIVE_TITLE" ]; then
    result FAIL rofi "rofi -show drun (live)" "no rofi window appeared (exit $LIVE_RC): $(first "$log" 80)"
  elif [ "$LIVE_TITLE" = rofi ]; then
    result FAIL rofi "rofi -show drun (live)" "error dialog instead of the menu (see lint/rofi-drun.png)"
  elif [ -n "$warn" ]; then
    result FAIL rofi "rofi -show drun (live)" "$warn"
  elif [ "$LIVE_RC" -ne 124 ]; then
    result FAIL rofi "rofi -show drun (live)" "exited early with status $LIVE_RC"
  else
    result PASS rofi "rofi -show drun (live)" "window '$LIVE_TITLE', no error dialog or warnings (lint/rofi-drun.png)"
  fi
}

# Container-only polybar messages: no Wi-Fi interface and no PulseAudio server here.
POLYBAR_ENV_OK='Invalid network interface|No interface found for type|Could not connect pulseaudio|Failed to query interface'

check_polybar() {
  local cfg="$HOME/.config/polybar/config.ini" bars bar log rc mon visible bad i3pid
  if [ ! -f config/polybar/config.ini ]; then
    result SKIP polybar "config/polybar/config.ini" "missing"
    return
  fi
  printf '# i3 config file (v4)\nfont pango:monospace 10\n' >"$TMP/i3-min.conf"
  i3 -c "$TMP/i3-min.conf" >"$LOG/polybar-i3.txt" 2>&1 &
  i3pid=$!
  for _ in $(seq 50); do i3-msg -t get_version >/dev/null 2>&1 && break; sleep 0.1; done
  mon="$(polybar --list-monitors 2>/dev/null | head -n1 | cut -d: -f1)"
  bars="$(sed -nE 's/^\[bar\/([^]]+)\].*/\1/p' config/polybar/config.ini)"
  [ -n "$bars" ] || bars=main
  for bar in $bars; do
    log="$LOG/polybar-$bar.txt"
    MONITOR="$mon" BAR_GAP=0 timeout 6 polybar -l info -c "$cfg" "$bar" >"$log" 2>&1 &
    sleep 3
    visible=$(xdotool search --onlyvisible --class polybar 2>/dev/null | wc -l)
    shot "$LOG/polybar-$bar.png" 1920x80+0+0
    wait $!
    rc=$?
    # Only what happened before shutdown counts; quitting makes the i3 module complain.
    bad=$(sed '/Received signal\|Termination signal received/,$d' "$log" \
          | grep -E '\|(error|warn):' | grep -vE "$POLYBAR_ENV_OK" | head -n 3)
    if [ "$rc" -ne 124 ]; then
      result FAIL polybar "[bar/$bar]" "exited early (status $rc): $(grep -m1 -E '\|error:' "$log" | cut -c1-90)"
    elif [ -n "$bad" ]; then
      result FAIL polybar "[bar/$bar]" "$(head -n1 <<<"$bad" | cut -c1-110)"
    elif [ "$visible" -lt 1 ]; then
      result FAIL polybar "[bar/$bar]" "no visible bar window"
    else
      result PASS polybar "[bar/$bar]" "loads and draws on $mon; only container-only notices (lint/polybar-$bar.png)"
    fi
  done
  i3-msg exit >/dev/null 2>&1
  wait "$i3pid" 2>/dev/null
}

PICOM_ENV_OK='Failed to enable vsync|DRI3|EGL_|libEGL|software renderer|Accelerated'

picom_runs() {  # picom_runs NAME BINARY CONFIG [ARGS...] → one verdict: 4 s on Xvfb, no warnings
  local name="$1" bin="$2" cfg="$3" log rc bad
  shift 3
  log="$LOG/picom-$(slug "$name").txt"
  timeout 4 "$bin" --config "$cfg" --log-level=warn "$@" >"$log" 2>&1
  rc=$?
  bad=$(grep -E '(WARN|ERROR|FATAL) *\]|syntax error' "$log" | grep -vE "$PICOM_ENV_OK" | head -n 3)
  if [ "$rc" -ne 124 ]; then
    result FAIL picom "$name" "exited early (status $rc): $(first "$log" 90)"
  elif [ -n "$bad" ]; then
    result FAIL picom "$name" "$(head -n1 <<<"$bad" | sed 's/^\[[^]]*\] //' | cut -c1-100)"
  else
    result PASS picom "$name" "parses and runs 4 s (glx on llvmpipe); vsync notice is Xvfb-only"
  fi
}

check_picom() {
  local legacy="$HOME/.config/picom/picom-legacy.conf" v13="$SPARK/vendor/bin/picom" rt
  # The apt picom 10 runs picom-legacy.conf whenever the vendored v13 cannot run.
  if [ ! -f config/picom/picom-legacy.conf ]; then
    result SKIP picom "config/picom/picom-legacy.conf" "missing"
  else
    if python3 "$CHECKS" picom-keys config/picom/picom-legacy.conf \
         /usr/share/doc/picom/examples/picom.sample.conf /usr/share/man/man1/picom.1.gz \
         >"$LOG/picom-options.txt" 2>&1; then
      result PASS picom "picom-legacy.conf options" "every top-level option is known to picom 10"
    else
      result FAIL picom "picom-legacy.conf options" "$(first "$LOG/picom-options.txt")"
    fi
    picom_runs "picom 10 + picom-legacy.conf" picom "$legacy"
  fi
  # The vendored picom v13 runs the rendered picom.conf; its rules @include
  # animations.conf, resolved next to the config picom was started with.
  if [ ! -f config/picom/picom.conf ]; then
    result SKIP picom "config/picom/picom.conf" "not rendered (templates/picom.conf missing?)"
    return
  fi
  if ! [ -x "$v13" ] || [[ "$(ldd "$v13" 2>&1)" == *"not found"* ]] || ! timeout 3 "$v13" --version >/dev/null 2>&1; then
    result SKIP picom "vendor/bin/picom (v13)" "not built or not runnable here (vendor/build.sh)"
    return
  fi
  # picom.conf sets shadow-spread, which only the patched build knows (an unpatched one
  # ignores it, and the focus glow thins out at the corners again).
  if timeout 3 "$v13" --help 2>/dev/null | grep -q -- '--shadow-spread'; then
    result PASS picom "vendor/bin/picom shadow-spread" "built with vendor/patches/picom-shadow-spread.patch"
  else
    result FAIL picom "vendor/bin/picom shadow-spread" "built without vendor/patches/picom-shadow-spread.patch: rerun vendor/build.sh"
  fi
  # Every patch is in the build (without picom-dock-over-shadows.patch the windows' shadows
  # fall on the bar), and nothing cuts the shadows at the bar's edge, which outlines it.
  local patches built
  patches=$(cd vendor/patches && echo picom-*.patch)
  built=$(sed -n 's/^picom [0-9a-f]* + //p' vendor/bin/VERSIONS 2>/dev/null)
  if [ "$built" = "$patches" ]; then
    result PASS picom "vendor/bin/VERSIONS" "picom was built with $patches"
  else
    result FAIL picom "vendor/bin/VERSIONS" "built with '${built:-?}', vendor/patches has '$patches': rerun vendor/build.sh"
  fi
  if grep -hE "dock|Polybar" -A2 config/picom/picom.conf config/picom/picom-legacy.conf | grep -v '^ *#' | grep -q 'clip-shadow-above = true'; then
    result FAIL picom "the bar's edge" "a rule cuts the windows' shadows at the bar (clip-shadow-above): it shows as a strip across the wallpaper"
  else
    result PASS picom "the bar's edge" "no rule cuts the windows' shadows there"
  fi
  picom_runs "picom v13 + picom.conf + animations" "$v13" "$HOME/.config/picom/picom.conf"
  # ANIMATIONS=off as spark-compositor runs it: a runtime config next to an empty stub.
  rt="$TMP/picom-runtime"
  mkdir -p "$rt"
  printf '@include "%s"\n' "$HOME/.config/picom/picom.conf" >"$rt/picom.conf"
  printf '# ANIMATIONS=off\n' >"$rt/animations.conf"
  picom_runs "picom v13, ANIMATIONS=off" "$v13" "$rt/picom.conf"
}

# Container-only dunst messages: no Yaru icons, no SVG pixbuf loader in the image.
DUNST_ENV_OK='Could not find theme|Failed to load image info|No icon found'

check_dunst() {
  local cfg="$HOME/.config/dunst/dunstrc" log="$LOG/dunst.txt" pid rc shown bad
  if [ ! -f config/dunst/dunstrc ]; then
    result SKIP dunst "config/dunst/dunstrc" "not generated (templates/dunstrc missing)"
    return
  fi
  # dunst ships a D-Bus service file: any call to org.freedesktop.Notifications before our
  # dunst owns the name would auto-start a second dunst with the stock config. So wait
  # with NameHasOwner, which never activates anything.
  pkill -u "$(id -u)" -x dunst 2>/dev/null
  timeout 8 dunst -config "$cfg" >"$log" 2>&1 &
  pid=$!
  for _ in $(seq 40); do
    bus_has_owner org.freedesktop.Notifications && break
    sleep 0.1
  done
  notify-send -a spark-lint "spark-desktop lint" "Rendered with the generated dunstrc" 2>>"$log"
  rc=$?
  notify-send -a spark-lint -u critical "Critical notification" "Urgent frame colour" 2>>"$log"
  sleep 1
  shown=$(dunstctl count displayed 2>/dev/null || echo 0)
  shot "$LOG/dunst.png" 700x420+1220+0
  dunstctl close-all >/dev/null 2>&1
  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  bad=$(grep -E '^(WARNING|ERROR|CRITICAL)' "$log" | grep -vE "$DUNST_ENV_OK" | head -n 3)
  if [ -n "$bad" ]; then
    result FAIL dunst "config/dunst/dunstrc" "$(head -n1 <<<"$bad" | cut -c1-110)"
  elif [ "$rc" -ne 0 ] || [ "${shown:-0}" -lt 1 ]; then
    result FAIL dunst "config/dunst/dunstrc" "notify-send exit $rc, $shown shown"
  else
    result PASS dunst "config/dunst/dunstrc" "starts, shows $shown notifications, no config warnings (lint/dunst.png)"
  fi
}

check_notify_activation() {  # D-Bus may start dunst for a notification under i3 only
  local svc=config/dbus/org.freedesktop.Notifications.service d="$TMP/dbus-act" gnome i3
  if [ ! -f "$svc" ]; then
    result SKIP dbus "$svc" "missing"
    return
  fi
  mkdir -p "$d/dbus-1/services" && ln -sf "$SPARK/$svc" "$d/dbus-1/services/"
  # A private bus per desktop; it reads $XDG_DATA_HOME/dbus-1/services before dunst's own
  # entry, as a login's bus does with ~/.local/share. Its activation environment is ours.
  probe() {
    # shellcheck disable=SC2016  # expanded by the inner bash
    XDG_DATA_HOME="$d" XDG_CURRENT_DESKTOP="$1" timeout 30 dbus-run-session -- bash -c '
      t0=$(date +%s%N)
      notify-send -t 1000 "activation" "probe" 2>/dev/null; rc=$?
      ms=$(( ($(date +%s%N) - t0) / 1000000 ))
      p=$(pgrep -n -u "$(id -u)" -x dunst)
      printf "rc=%s ms=%s dunst=%s\n" "$rc" "$ms" "${p:-none}"
      [ -n "$p" ] && kill "$p"; sleep 0.3' 2>/dev/null
  }
  pkill -u "$(id -u)" -x dunst 2>/dev/null
  gnome=$(probe ubuntu:GNOME)
  i3=$(probe i3)
  printf 'GNOME: %s\ni3: %s\n' "$gnome" "$i3" >"$LOG/dbus-activation.txt"
  if [[ "$gnome" == "rc=1 "*"dunst=none" && "$i3" == "rc=0 "* && "$i3" != *"dunst=none" ]]; then
    result PASS dbus "$svc" "under GNOME a notification starts no dunst (${gnome#* }); under i3 it does"
  else
    result FAIL dbus "$svc" "GNOME: $gnome; i3: $i3"
  fi
  # The host's order: the login's bus already runs, with no ~/.local/share/dbus-1 at its
  # start, when install.sh links the file. dbus-daemon watches only folders it saw at its
  # last reload, so it reads the file only because install.sh asks it to reload.
  local rel=".local/share/dbus-1/services/org.freedesktop.Notifications.service" late
  mkdir -p "$d/home"
  # shellcheck disable=SC2016  # expanded by the inner bash
  env -u XDG_DATA_HOME -u XDG_STATE_HOME -u XDG_CONFIG_HOME HOME="$d/home" \
      XDG_CURRENT_DESKTOP=ubuntu:GNOME timeout 30 dbus-run-session -- bash -c '
    . ./install.sh && link_one "$1" "$2" && reload_session_bus lint
    notify-send -t 1000 "activation" "probe" 2>/dev/null; rc=$?
    p=$(pgrep -n -u "$(id -u)" -x dunst)
    printf "rc=%s dunst=%s\n" "$rc" "${p:-none}"
    [ -n "$p" ] && kill "$p"; sleep 0.3' _ "$rel" "$svc" >"$LOG/dbus-activation-late.txt" 2>&1
  late=$(grep -m1 '^rc=' "$LOG/dbus-activation-late.txt")
  if [ "$late" = "rc=1 dunst=none" ] && grep -q 're-read its service files' "$LOG/dbus-activation-late.txt"; then
    result PASS dbus "install.sh, bus already running" "it reloads the bus: under GNOME no dunst starts ($late)"
  else
    result FAIL dbus "install.sh, bus already running" "${late:-no probe}: $(grep -m1 -i 'bus' "$LOG/dbus-activation-late.txt" | cut -c1-80)"
  fi
}

check_on_i3() {  # whose display? spark_on_i3 / sparklib.on_i3 ask the X server, not the environment
  local d="$TMP/on-i3" got want i3pid rc
  if ! grep -q '^spark_on_i3()' lib/spark.sh; then
    result SKIP on-i3 "lib/spark.sh" "no spark_on_i3"
    return
  fi
  mkdir -p "$d"
  printf '# i3 config file (v4)\nfont pango:monospace 10\n' >"$d/i3.conf"
  probe() {  # probe XDG_CURRENT_DESKTOP → two letters, bash then python: y (i3's) or n
    # shellcheck disable=SC2016  # expanded by the inner bash
    XDG_CURRENT_DESKTOP="$1" bash -c '. lib/spark.sh; spark_on_i3 && printf y || printf n'
    XDG_CURRENT_DESKTOP="$1" python3 -c 'import sys; sys.path.insert(0, "lib"); import sparklib
print("y" if sparklib.on_i3() else "n", end="")'
  }
  # A tmux pane in GNOME that still says i3 (its server was started under i3): no i3 here.
  got="X without i3, env i3: $(probe i3)"
  XDG_CURRENT_DESKTOP=i3 timeout 10 bin/spark-compositor on >"$d/compositor.txt" 2>&1
  rc=$?
  got+=" (spark-compositor on: rc $rc)"
  if pgrep -u "$(id -u)" -x picom >/dev/null; then
    got+=" picom started"
    pkill -u "$(id -u)" -x picom
  fi
  # A tmux pane under i3 whose server was started in GNOME.
  i3 -c "$d/i3.conf" >"$d/i3.txt" 2>&1 &
  i3pid=$!
  for _ in $(seq 50); do i3-msg -t get_version >/dev/null 2>&1 && break; sleep 0.1; done
  got+="; X with i3, env GNOME: $(probe ubuntu:GNOME)"
  XDG_CURRENT_DESKTOP=ubuntu:GNOME timeout 10 bin/spark-input caps-reapply >"$d/input.txt" 2>&1
  got+=" (spark-input caps-reapply: rc $?)"
  pkill -u "$(id -u)" -x xcape 2>/dev/null   # caps-reapply starts it for CAPS=esc-ctrl
  i3-msg exit >/dev/null 2>&1
  wait "$i3pid" 2>/dev/null
  got+="; no X, env GNOME: $(DISPLAY='' probe ubuntu:GNOME); no X, env unset: $(DISPLAY='' probe '')"
  want="X without i3, env i3: nn (spark-compositor on: rc 1); X with i3, env GNOME: yy (spark-input caps-reapply: rc 0); no X, env GNOME: nn; no X, env unset: yy"
  printf '%s\n' "$got" >"$LOG/on-i3.txt"
  if [ "$got" = "$want" ]; then
    result PASS on-i3 "spark_on_i3, sparklib.on_i3" "the X server decides, not XDG_CURRENT_DESKTOP (env only without X)"
  else
    result FAIL on-i3 "spark_on_i3, sparklib.on_i3" "$(cut -c1-120 <<<"$got")"
  fi
}

check_x_misc() {
  local f log rc
  f=config/xsettingsd/xsettingsd.conf log="$LOG/xsettingsd.txt"
  if [ -f "$f" ]; then
    timeout 2 xsettingsd -c "$f" >"$log" 2>&1
    rc=$?
    if [ "$rc" -eq 124 ] && ! grep -qiE 'unable|error|failed|invalid' "$log"; then
      result PASS xsettings "$f" "xsettingsd parses it and keeps running"
    else
      result FAIL xsettings "$f" "exit $rc: $(first "$log" 90)"
    fi
  else
    result SKIP xsettings "$f" "missing"
  fi
  for f in config/xresources/Xresources config/xresources/colors; do
    if [ ! -f "$f" ]; then result SKIP xrdb "$f" "missing"; continue; fi
    log="$LOG/xrdb-$(basename "$f").txt"
    if xrdb -nocpp -merge "$f" >"$log" 2>&1 && [ ! -s "$log" ]; then
      result PASS xrdb "$f" "merges cleanly (xrdb -nocpp)"
    else
      result FAIL xrdb "$f" "$(first "$log" 100)"
    fi
  done
  f=config/zathura/zathurarc log="$LOG/zathura.txt"
  if [ -f "$f" ]; then
    timeout 3 zathura --config-dir="$HOME/.config/zathura" >"$log" 2>&1 </dev/null
    rc=$?
    if [ "$rc" -eq 124 ] && ! grep -qiE 'error|unknown|invalid|could not' "$log"; then
      result PASS zathura "$f" "loads (with its include) without errors"
    else
      result FAIL zathura "$f" "exit $rc: $(first "$log" 90)"
    fi
  else
    result SKIP zathura "$f" "missing"
  fi
  f=config/ranger/rc.conf log="$LOG/ranger.txt"
  if [ -f "$f" ] && have ranger && have script; then
    # ranger needs a terminal: script(1) gives it a pty (sized, or curses sees 0x0).
    # With --debug a bad rc.conf line raises at startup (traceback, exit 1); a good one
    # leaves ranger running until the timeout. It runs in an empty directory so file
    # names on screen cannot look like errors.
    mkdir -p "$TMP/ranger-cwd"
    (cd "$TMP/ranger-cwd" && TERM=xterm-256color timeout 6 script -qec \
      "stty rows 40 cols 120; ranger --confdir='$HOME/.config/ranger' --debug" /dev/null \
      </dev/null) >"$log" 2>&1
    rc=$?
    sed -i -e 's/\x1b\[[0-9;?]*[A-Za-z]//g' -e 's/\r//g' "$log"
    if [ "$rc" -eq 124 ] && ! grep -qE 'Traceback|Error' "$log"; then
      result PASS ranger "$f" "ranger --debug loads it without errors"
    else
      result FAIL ranger "$f" "exit $rc: $(grep -E 'Error|rror:' "$log" | tail -n1 | cut -c1-90)"
    fi
  elif [ ! -f "$f" ]; then
    result SKIP ranger "$f" "missing"
  else
    result SKIP ranger "$f" "ranger or script(1) not installed"
  fi
}

i3_loaded() {  # i3_loaded → "<file>: <line>" for each bindsym/include i3 loaded (GET_CONFIG)
  python3 - <<'PY'
import json, os, socket, struct, subprocess
path = subprocess.run(["i3", "--get-socketpath"], capture_output=True, text=True).stdout.strip()
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(path)
s.sendall(b"i3-ipc" + struct.pack("=II", 0, 9))   # GET_CONFIG: includes, variables replaced
def read(n):
    buf = b""
    while len(buf) < n:
        chunk = s.recv(n - len(buf))
        if not chunk:
            raise SystemExit("i3 closed the socket")
        buf += chunk
    return buf
size = struct.unpack("=II", read(14)[6:])[0]
for conf in json.loads(read(size)).get("included_configs") or []:
    for line in (conf.get("variable_replaced_contents") or "").splitlines():
        if line.startswith(("bindsym", "include")):
            print(f"{os.path.basename(conf['path'])}: {' '.join(line.split())}")
PY
}

check_mod_x() {  # MOD on a real X server: the resources, then a real i3 that loads and reloads them
  local alt="${MOD_ALT:-}" cfg log rc1 rc2 got i3pid
  if [ -z "$alt" ] || [ ! -d "$alt" ]; then
    result SKIP mod "spark_mod_apply on X" "no MOD=alt copy (check_mod did not run)"
    return
  fi
  # shellcheck disable=SC2016  # expanded by the inner bash
  mod_apply() { SPARK_HOME="$alt" XDG_STATE_HOME="$TMP/mod-state" bash -c '. "$SPARK_HOME/lib/spark.sh"; spark_mod_apply'; }
  xres() { xrdb -query 2>/dev/null | awk -F':[ \t]*' '$1 == "spark.mod" || $1 == "spark.alt" { printf "%s=%s ", $1, $2 }'; }
  mod_apply; rc1=$?
  mod_apply; rc2=$?
  got="$(xres)changed=$rc1 again=$rc2"
  printf '%s\n' "$got" >"$LOG/mod-xrdb.txt"
  if [ "$got" = "spark.alt=Mod4 spark.mod=Mod1 changed=0 again=1" ]; then
    result PASS mod "spark_mod_apply, MOD=alt" "merges spark.mod=Mod1, spark.alt=Mod4 (says i3 must reload); a second run changes nothing"
  else
    result FAIL mod "spark_mod_apply, MOD=alt" "$got"
  fi
  # A real i3 with the real config (minus its autostart) takes Alt from the resources, then
  # Super again after MOD=super and a reload, as spark-autostart's re-apply does it.
  cfg="$alt/config/i3/config.lint"
  sed '/^exec_always /d' "$alt/config/i3/config" >"$cfg"
  log="$LOG/mod-i3.txt"
  i3 -c "$cfg" >"$log" 2>&1 &
  i3pid=$!
  for _ in $(seq 50); do i3-msg -t get_version >/dev/null 2>&1 && break; sleep 0.1; done
  i3_loaded >"$LOG/mod-i3-alt.txt" 2>&1
  # shellcheck disable=SC2016  # expanded by the inner bash
  SPARK_HOME="$alt" bash -c '. "$SPARK_HOME/lib/spark.sh" && spark_conf_set MOD super'
  if mod_apply; then i3-msg reload >/dev/null 2>&1; sleep 0.5; fi
  i3_loaded >"$LOG/mod-i3-super.txt" 2>&1
  i3-msg exit >/dev/null 2>&1
  wait "$i3pid" 2>/dev/null
  got=""
  grep -q '^config.lint: bindsym Mod1+Return exec' "$LOG/mod-i3-alt.txt" && got+="alt:Alt+Return "
  grep -q '^mod-Mod1.conf: bindsym Mod4+Return nop' "$LOG/mod-i3-alt.txt" && got+="mod-Mod1.conf "
  grep -q '^config.lint: bindsym Mod1+Mod4+n exec' "$LOG/mod-i3-alt.txt" && got+="Alt+Super+N "
  # the window screenshot stays Super+PrtSc: Alt+PrtSc is the kernel's SysRq chord
  grep -q '^config.lint: bindsym --release Mod4+Print exec' "$LOG/mod-i3-alt.txt" && got+="Super+PrtSc "
  grep -qE 'Mod1\+Print|Sys_Req' "$LOG/mod-i3-alt.txt" || got+="no-Alt+PrtSc "
  grep -q '^config.lint: bindsym Mod4+Return exec' "$LOG/mod-i3-super.txt" && got+="reload:Super+Return "
  grep -q '^config.lint: include mod-Mod4.conf' "$LOG/mod-i3-super.txt" && got+="mod-Mod4.conf "
  grep -q ' nop$' "$LOG/mod-i3-super.txt" || got+="no-nop "
  grep -qE 'ERROR|Duplicate' "$log" && got+="i3-errors"
  if [ "$got" = "alt:Alt+Return mod-Mod1.conf Alt+Super+N Super+PrtSc no-Alt+PrtSc reload:Super+Return mod-Mod4.conf no-nop " ]; then
    result PASS mod "i3 loads MOD from X" "MOD=alt: Mod1 bindings, mod-Mod1.conf, Super+PrtSc; MOD=super + reload: Mod4 and mod-Mod4.conf; no i3 errors"
  else
    result FAIL mod "i3 loads MOD from X" "${got:-nothing matched} (lint/mod-i3-*.txt)"
  fi
  # rofi takes the Alt close keys (a key bound twice would bring up its error dialog).
  got=""
  for kb in "Escape,Control+g,Control+bracketleft,Alt+slash" \
            "Escape,Control+g,Control+bracketleft,Alt+semicolon,Alt+colon"; do
    rofi_live "$LOG/mod-rofi.txt" "" -show drun -kb-cancel "$kb"
    got+="${LIVE_TITLE:-none} "
  done
  if [ "$got" = "rofi - apps rofi - apps " ]; then
    result PASS mod "rofi -kb-cancel with Alt" "the cheatsheet's and the palette's Alt close keys load (no error dialog)"
  else
    result FAIL mod "rofi -kb-cancel with Alt" "window titles: $got"
  fi
}

run_x_checks() {
  section "X checks (private Xvfb 1920x1080 + D-Bus session)"
  local dbus_pid
  # shellcheck source=xvfb.sh
  . "$HERE/xvfb.sh"
  if ! xvfb_start 1920x1080x24 90 2>"$LOG/xvfb.txt"; then
    result FAIL xvfb "Xvfb :90" "did not start: $(first "$LOG/xvfb.txt")"
    return
  fi
  eval "$(dbus-launch --sh-syntax 2>/dev/null)"
  dbus_pid="${DBUS_SESSION_BUS_PID:-}"
  check_alacritty
  check_rofi
  check_polybar
  check_picom
  check_dunst
  check_notify_activation
  check_on_i3
  check_x_misc
  check_mod_x
  [ -n "$dbus_pid" ] && kill "$dbus_pid" 2>/dev/null
  xvfb_stop
}

# ------------------------------------------------------------------ main
{
  printf 'spark-desktop lint  %s  (%s, %s)\n' "$(date '+%F %T')" "$(uname -m)" "$(i3 --version 2>/dev/null | cut -d' ' -f1-3)"
} | tee -a "$SUMMARY"
# The copy's spark.conf is yours: whatever MOD it says, these checks expect the default
# (check_mod makes a MOD=alt copy of its own).
# shellcheck disable=SC2016  # expanded by the inner bash
if [ -f lib/spark.sh ] && [ "$(bash -c '. "$SPARK_HOME/lib/spark.sh" && spark_mod')" != super ]; then
  bash -c '. "$SPARK_HOME/lib/spark.sh" && spark_conf_set MOD super'
  info "spark.conf: MOD=alt set back to super in this copy (the checks expect the default)"
fi
# The same for light and dark: `auto` would make the results depend on the hour
# (check_appearance makes copies of its own).
# shellcheck disable=SC2016  # expanded by the inner bash
if [ -f lib/spark.sh ] && [ "$(bash -c '. "$SPARK_HOME/lib/spark.sh" && printf %s "$APPEARANCE"')" != dark ]; then
  bash -c '. "$SPARK_HOME/lib/spark.sh" && spark_conf_set APPEARANCE dark'
  info "spark.conf: APPEARANCE set back to dark in this copy (the checks expect the default)"
fi
check_inventory
check_exec_bits
check_scripts
check_help
check_theme
link_home   # after render: some linked dirs (config/dunst) only exist once rendered
check_conf
check_i3
check_keys
check_search
check_mod
check_mod_toggle
check_appearance
check_display
check_ime
check_spec_files
check_install
check_editor
check_extras
if [ "$WANT_X" = 1 ]; then
  run_x_checks
else
  info "X checks skipped (--no-x)"
fi

printf '\nlint: %d PASS, %d FAIL, %d SKIP\n' "$N_PASS" "$N_FAIL" "$N_SKIP" | tee -a "$SUMMARY"
rm -rf "$TMP"
[ "$N_FAIL" -gt 125 ] && exit 125
exit "$N_FAIL"
