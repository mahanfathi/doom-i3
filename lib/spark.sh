# shellcheck shell=bash
# spark-desktop: shared bash helpers.
#
# Every bash script in bin/ starts with:
#   SPARK="${SPARK_HOME:-$HOME/spark-desktop}"
#   # shellcheck source=../lib/spark.sh
#   . "$SPARK/lib/spark.sh"
#
# This file only defines things: no output, never exits the caller, safe to source twice.
# It sets $SPARK, $SPARK_STATE, $SPARK_RUN and every setting from spark.conf (defaults
# below are used for anything spark.conf leaves out).

SPARK="${SPARK_HOME:-$HOME/spark-desktop}"
export SPARK_HOME="$SPARK"
SPARK_STATE="${XDG_STATE_HOME:-$HOME/.local/state}/spark-desktop"   # logs, toggles that survive logout
SPARK_RUN="${XDG_RUNTIME_DIR:-/tmp/spark-$(id -u)}/spark-desktop"   # locks/pids for this boot
mkdir -p "$SPARK_STATE" "$SPARK_RUN" 2>/dev/null || true

# --- settings: defaults first, then spark.conf --------------------------------------
# shellcheck disable=SC2034  # these are read by the scripts that source this file
{
THEME=midnight
WALLPAPER=auto
COMPOSITOR=on
CAPS=esc-ctrl
KEY_REPEAT="300 40"
MOUSE_NATURAL_SCROLL=on
MOUSE_ACCEL=-0.65
CENTER_SINGLE=0.62
GAPS_INNER=10
GAPS_OUTER=6
IDLE_LOCK=300
DPMS_OFF=600
IME_ENGINES=auto
TERMINAL_CMD=alacritty
DISPLAY_CMD=""
SCREENSHOT_DIR="$HOME/Pictures/Screenshots"
ANIMATIONS=on
LOCK_STYLE=wallpaper
WS_ICONS=on
WALLPAPER_STYLE=theme
}

spark_conf_load() {  # re-read spark.conf into the current shell
  # shellcheck source=/dev/null
  [ -r "$SPARK/spark.conf" ] && . "$SPARK/spark.conf"
  return 0
}
spark_conf_load

# --- small utilities -----------------------------------------------------------------
have() { command -v "$1" >/dev/null 2>&1; }

spark_pgrep() {  # spark_pgrep [pgrep options] PATTERN → this user's processes in this session
  # By uid alone pgrep also sees containers that run as the same uid (the test image's
  # user was uid 1000 too): --ns … --nslist pid keeps to this PID namespace. $BASHPID,
  # not $$: a background subshell can outlive the script whose pid $$ is.
  pgrep -u "$(id -u)" --ns "$BASHPID" --nslist pid "$@"
}

spark_pkill() {  # spark_pkill [-SIGNAL] [pkill options] NAME → signal this user's NAME (exact name), here only
  pkill -u "$(id -u)" --ns "$BASHPID" --nslist pid -x "$@"
}

spark_running() {  # spark_running PROCESS_NAME → true if one runs for this user
  # -r skips zombies (state Z): an unreaped dead picom/i3lock must not count as running.
  spark_pgrep -x -r D,I,R,S,T,t,W "$1" >/dev/null 2>&1
}

spark_on_i3() {  # spark_on_i3 → 0: i3 runs this display, 1: it does not, 2: its X server did not answer
  # The X server named by $DISPLAY decides (i3's socket on its root window, as `i3
  # --get-socketpath` reads it), not the environment: a long-lived tmux server keeps the
  # XDG_CURRENT_DESKTOP of the desktop it was started in, while tmux updates DISPLAY on
  # every attach. Without a display (a TTY, SSH) XDG_CURRENT_DESKTOP decides; unset = i3.
  local sock d
  if [ -n "${DISPLAY:-}" ]; then
    sock=$(timeout 2 i3 --get-socketpath 2>/dev/null)
    case $? in
      0) [ -S "$sock" ]; return ;;   # an i3 that exited leaves the root property, not the socket
      124) return 2 ;;
      *) return 1 ;;
    esac
  fi
  d=":${XDG_CURRENT_DESKTOP:-i3}:"
  [[ "${d,,}" == *:i3:* ]]
}

spark_log() {  # spark_log MESSAGE... → appended to $SPARK_STATE/spark.log (kept under ~1 MB)
  local f="$SPARK_STATE/spark.log" size
  size=$(stat -c %s "$f" 2>/dev/null || echo 0)
  [ "$size" -gt 1048576 ] && mv -f "$f" "$f.1" 2>/dev/null
  # 2>/dev/null first, so a failing >> (unwritable state dir) stays silent too
  printf '%s [%s] %s\n' "$(date '+%F %T')" "${0##*/}" "$*" 2>/dev/null >>"$f" || true
}

spark_notify() {  # spark_notify [notify-send options...] SUMMARY [BODY]
  have notify-send || return 0
  # -i NAME shows the theme-coloured glyph spark-theme drew for NAME, when there is one
  # (sparklib.NOTIFY_GLYPHS); a file test, no python per notification.
  local args=()
  while [ $# -gt 0 ]; do
    if [ "$1" = -i ] && [ $# -gt 2 ]; then
      args+=(-i "$(spark_notify_icon "$2")"); shift 2
    else
      args+=("$1"); shift
    fi
  done
  notify-send -a spark-desktop "${args[@]}" >/dev/null 2>&1 || true
}

spark_notify_icon() {  # spark_notify_icon NAME → the themed glyph PNG for icon NAME, else NAME
  local f="${XDG_CACHE_HOME:-$HOME/.cache}/spark-desktop/notify-icons/$1.png"
  if [ -f "$f" ]; then printf '%s' "$f"; else printf '%s' "$1"; fi
}

spark_conf_set() {  # spark_conf_set KEY VALUE → persist in spark.conf, keeping any trailing comment
  local key="$1" val="$2" f="$SPARK/spark.conf" tmp line
  [ -n "$key" ] || return 1
  case "$val" in
    *[!A-Za-z0-9_./:+@%,-]*|'') line="\"${val//\"/\\\"}\"" ;;   # quote anything unusual
    *) line="$val" ;;
  esac
  [ -e "$f" ] || : >"$f"
  tmp=$(mktemp "$f.XXXXXX") || return 1
  # Keeps a trailing "# comment" in the same column, so the aligned spark.conf stays aligned.
  K="$key" V="$line" awk '
    BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"]; done = 0 }
    !done && index($0, k "=") == 1 {
      rest = substr($0, length(k) + 2); com = ""; hashcol = 0
      if (substr(rest, 1, 1) == "\"") {
        i = index(substr(rest, 2), "\"")
        if (i) { after = substr(rest, i + 2)
                 if (match(after, /^[ \t]*#/)) { hashcol = i + 1 + RLENGTH; com = substr(rest, hashcol) } }
      } else if (match(rest, /[ \t]+#/)) { hashcol = RSTART + RLENGTH - 1; com = substr(rest, hashcol) }
      if (com != "") {
        pad = hashcol - 1 - length(v); if (pad < 1) pad = 1
        fmt = "%s=%s%" pad "s%s\n"; printf fmt, k, v, "", com
      } else print k "=" v
      done = 1; next
    }
    { print }
    END { if (!done) print k "=" v }
  ' "$f" >"$tmp" && cat "$tmp" >"$f"   # cat keeps the file (and any symlink) in place
  rm -f "$tmp"
  printf -v "$key" '%s' "$val"
}

spark_theme_load() {  # spark_theme_load [NAME] → sets T_<key> for each key of themes/NAME.theme
  local name="${1:-$THEME}" file key val
  file="$SPARK/themes/$name.theme"
  if [ ! -r "$file" ]; then
    spark_log "theme not found: $name"
    return 1
  fi
  while IFS='=' read -r key val || [ -n "$key" ]; do
    case "$key" in ''|\#*|*[!A-Za-z0-9_]*) continue ;; esac
    val="${val#"${val%%[![:space:]]*}"}"   # trim leading space
    val="${val%"${val##*[![:space:]]}"}"   # trim trailing space
    printf -v "T_$key" '%s' "$val"
  done <"$file"
}

spark_hex_rgbf() {  # spark_hex_rgbf "#rrggbb" [ALPHA 0..1] → "r,g,b,a" floats (maim/slop -c)
  local h="${1#\#}" a="${2:-1}"
  awk -v r=$((16#${h:0:2})) -v g=$((16#${h:2:2})) -v b=$((16#${h:4:2})) -v a="$a" \
    'BEGIN { printf "%.3f,%.3f,%.3f,%s\n", r/255, g/255, b/255, a }'
}

spark_vendor_bin() {  # spark_vendor_bin NAME → prints $SPARK/vendor/bin/NAME if it is usable here
  # Usable = executable, every shared library resolves (ldd), and `NAME --version` exits 0
  # within 3 s. The verdict is cached in $SPARK_RUN, keyed by the file's mtime and dpkg's
  # status mtime (so installing the runtime libraries with apt re-checks at once).
  local name="$1" bin="$SPARK/vendor/bin/$1" stamp cache
  [ -n "$name" ] && [ -x "$bin" ] || return 1
  stamp=$(stat -c %Y "$bin" 2>/dev/null) || return 1
  stamp="$stamp-$(stat -c %Y /var/lib/dpkg/status 2>/dev/null || echo 0)"
  cache="$SPARK_RUN/vendor-$name.$stamp"
  if [ -e "$cache.ok" ]; then printf '%s\n' "$bin"; return 0; fi
  [ -e "$cache.bad" ] && return 1
  rm -f "$SPARK_RUN/vendor-$name".* 2>/dev/null
  if ! ldd "$bin" 2>/dev/null | grep -q 'not found' \
     && timeout 3 "$bin" --version >/dev/null 2>&1; then
    : >"$cache.ok" 2>/dev/null; printf '%s\n' "$bin"; return 0
  fi
  : >"$cache.bad" 2>/dev/null
  spark_log "vendor/bin/$name is not usable here (missing libraries? run ./setup-system.sh); using the apt version"
  return 1
}

spark_polybar_hook() {  # spark_polybar_hook MODULE [HOOK] → re-run a polybar custom/ipc hook
  have polybar-msg || return 0
  polybar-msg action "#${1}.hook.${2:-0}" >/dev/null 2>&1 || true
}

spark_single_instance() {  # spark_single_instance NAME → exit 0 now if NAME is already running
  # Holds fd 9 for the life of the calling process.
  exec 9>"$SPARK_RUN/$1.lock" || return 0
  flock -n 9 || exit 0
}

spark_defer() {  # spark_defer CMD [ARGS...] → run detached ~0.15 s later (after a menu closes)
  # Drops rofi's script-mode variables, so a deferred rofi script does not think rofi called it.
  setsid -f env -u ROFI_RETV -u ROFI_INFO -u ROFI_DATA -u ROFI_OUTSIDE \
    bash -c 'sleep 0.15; exec "$@"' spark-defer "$@" >/dev/null 2>&1 </dev/null
}

spark_term() {  # spark_term [--float] [--hold] [--title T] [--cwd DIR] [--class NAME] [--] [CMD ARGS...]
  # Opens a new terminal (TERMINAL_CMD, alacritty), optionally running CMD, and returns at
  # once. --float gives it the instance/class "spark-float" (i3 floats and centres it),
  # --class NAME any other; --hold keeps it open after CMD exits until a key is pressed.
  # A terminal key must always give a terminal: when TERMINAL_CMD is missing, or dies
  # within 2 s (alacritty exits at once when OpenGL cannot start, e.g. after an NVIDIA
  # driver update before the reboot), the reason is shown once and x-terminal-emulator
  # opens instead (spark_term_fallback). A detached watcher waits those 2 s.
  # shellcheck disable=SC2016  # expanded by the watcher's bash
  setsid -f bash -c '. "$0/lib/spark.sh" && _spark_term_watch "$@"' "$SPARK" "$@" \
    >/dev/null 2>&1 </dev/null
}

_spark_term_failed() {  # _spark_term_failed URGENCY SUMMARY BODY → log; notify once until a terminal starts again
  spark_log "$2: ${3//$'\n'/ }"
  [ -e "$SPARK_RUN/term-failed" ] && return 0
  : >"$SPARK_RUN/term-failed" 2>/dev/null
  spark_notify -u "$1" -i utilities-terminal "$2" "$3"
}

_spark_term_watch() {  # the detached half of spark_term: start the terminal, fall back if it fails
  local float=0 hold=0 title="" cwd="" class="" opts=("$@") args=() term="${TERMINAL_CMD:-alacritty}"
  local err pid rc i why
  while [ $# -gt 0 ]; do
    case "$1" in
      --float) float=1 ;;
      --hold) hold=1 ;;
      --title) title="${2:-}"; shift ;;
      --cwd) cwd="${2:-}"; shift ;;
      --class) class="${2:-}"; shift ;;
      --) shift; break ;;
      *) break ;;
    esac
    shift
  done
  if ! have "$term"; then
    if spark_term_fallback "${opts[@]}"; then why="Opened x-terminal-emulator instead."
    else why="No other terminal was found either."; fi
    _spark_term_failed normal "$term is not installed" "Install it with: sudo apt install alacritty
$why"
    return 0
  fi
  [ "$float" = 1 ] && class=spark-float
  [ -n "$class" ] && args+=(--class "$class,$class")
  [ -n "$title" ] && args+=(--title "$title")
  [ -n "$cwd" ] && [ -d "$cwd" ] && args+=(--working-directory "$cwd")
  if [ $# -gt 0 ]; then
    if [ "$hold" = 1 ]; then
      # shellcheck disable=SC2016  # expanded by the inner bash
      args+=(-e bash -c '"$@"; rc=$?; printf "\n\033[2m[exit %s, press any key]\033[0m" "$rc"; read -rsn1' spark-term "$@")
    else
      args+=(-e "$@")
    fi
  fi
  # Its stderr goes to a file that is unlinked once the terminal is up (it may keep
  # writing to it; nobody reads that).
  err=$(mktemp "$SPARK_RUN/term-err.XXXXXX" 2>/dev/null) || err=/dev/null
  "$term" "${args[@]}" >/dev/null 2>"$err" </dev/null &
  pid=$!
  for ((i = 0; i < 20; i++)); do
    sleep 0.1
    kill -0 "$pid" 2>/dev/null || break
  done
  if kill -0 "$pid" 2>/dev/null; then              # still up after 2 s: it started
    [ "$err" = /dev/null ] || rm -f "$err"
    rm -f "$SPARK_RUN/term-failed"
    return 0
  fi
  wait "$pid"
  rc=$?
  why=$(sed -e 's/\x1b\[[0-9;]*m//g' "$err" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -n 1 | cut -c1-200)
  [ "$err" = /dev/null ] || rm -f "$err"
  case "$rc" in
    0|129|130|137|143) return 0 ;;   # closed at once, or ended from outside: nothing failed
  esac
  why="${why:-exit status $rc}"
  why="${why//&/"&amp;"}"
  why="${why//</"&lt;"}"
  why="${why//>/"&gt;"}"
  if spark_term_fallback "${opts[@]}"; then
    _spark_term_failed critical "$term could not start" "$why
Opened x-terminal-emulator instead."
  else
    _spark_term_failed critical "$term could not start" "$why"
  fi
}

spark_term_fallback() {  # spark_term_fallback [spark_term options] [--] [CMD ARGS...]
  # The same terminal through x-terminal-emulator (gnome-terminal here), else xterm.
  # Debian only promises -T and -e for x-terminal-emulator, so the alacritty-only
  # options (--float, --class) are dropped; --cwd becomes the starting directory.
  local title="" cwd="" hold=0 args=() alt="" mine
  while [ $# -gt 0 ]; do
    case "$1" in
      --float) ;;
      --hold) hold=1 ;;
      --title) title="${2:-}"; shift ;;
      --cwd) cwd="${2:-}"; shift ;;
      --class) shift ;;
      --) shift; break ;;
      *) break ;;
    esac
    shift
  done
  mine=$(readlink -f -- "$(command -v "${TERMINAL_CMD:-alacritty}" 2>/dev/null)" 2>/dev/null)
  if have x-terminal-emulator &&
     [ "$(readlink -f -- "$(command -v x-terminal-emulator)")" != "${mine:-/nonexistent}" ]; then
    alt=x-terminal-emulator                       # unless it is the terminal that failed
  elif have xterm; then
    alt=xterm
  else
    return 1
  fi
  [ -n "$title" ] && args+=(-T "$title")
  if [ $# -gt 0 ] && [ "$hold" = 1 ]; then
    # shellcheck disable=SC2016  # expanded by the inner bash
    args+=(-e bash -c '"$@"; read -rsn1 -p "[press any key]"' spark-term "$@")
  elif [ $# -gt 0 ]; then
    args+=(-e "$@")
  fi
  (cd -- "${cwd:-$HOME}" 2>/dev/null || cd -- "$HOME" || exit 1
   setsid -f "$alt" "${args[@]}" >/dev/null 2>&1 </dev/null)
}
