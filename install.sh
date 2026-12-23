#!/usr/bin/env bash
# install.sh: user-level install of spark-desktop. No sudo, safe to re-run, undone by
# ./uninstall.sh. Safe inside a live GNOME session too: it writes only under ~/.config,
# ~/.local (fonts, a D-Bus service file, its log), ~/.cache/spark-desktop, ~/.vimrc and
# ~/.tmux.conf (step 4) and this repo, starts no GUI program, and never talks to the
# running X server (repo tools run with DISPLAY unset). Besides systemd's daemon-reload
# it asks the D-Bus session bus to re-read its service files (the bus's own reload), so
# the notification service file counts at once.
#
#   1. tools     warn about packages.txt entries that are missing (./setup-system.sh)
#   2. font      JetBrainsMono Nerd Font v3.5.1 if fontconfig lacks it (sha256-verified)
#   3. theme     chmod +x the scripts, then bin/spark-theme render
#   4. links     ~/.config/... -> config/..., moving whatever was there to
#                backups/<YYYYmmdd-HHMMSS>/<same path relative to ~>, and a reload of the
#                D-Bus session bus for the notification service file; then vim and tmux:
#                ~/.vimrc -> config/vim/vimrc only when you have no vimrc, and one marked
#                line at the end of ~/.tmux.conf (copied to the backup first)
#   5. extras    seed ~/.config/btop/btop.conf (copied: btop rewrites it), daemon-reload
#   6. wallpaper pre-render the current theme's wallpaper (needs numpy and PIL)
#   7. summary   what changed, plus whether the vendored picom v13 and i3lock-color run
#                here (vendor/bin; their libraries come from ./setup-system.sh)
#
# uninstall.sh sources this file for the link table and the helpers; sourcing only
# defines things, and `main` runs only when the file is executed.

# shellcheck disable=SC2088  # "~/..." in messages is display text, not a path to expand

set -uo pipefail   # no -e on purpose: each step fails soft and ends up in the summary

# =========================================================================================
# Shared with uninstall.sh
# =========================================================================================

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)

# The i3 config and the login session reach the repo as ~/spark-desktop, so prefer that
# spelling when it is this checkout; links then read the same way everywhere.
if [ "$(cd -- "$HOME/spark-desktop" 2>/dev/null && pwd -P)" = "$HERE" ]; then
  SPARK="$HOME/spark-desktop"
else
  SPARK="$HERE"
fi
export SPARK_HOME="$SPARK"   # bin/spark-theme, bin/spark-wallpaper and lib/ follow it

# DESIGN.md §8: path under ~, then the repo path it links to.
SPARK_LINKS=(
  ".config/i3                                    config/i3"
  ".config/polybar                               config/polybar"
  ".config/rofi                                  config/rofi"
  ".config/picom                                 config/picom"
  ".config/dunst                                 config/dunst"
  ".config/alacritty                             config/alacritty"
  ".config/zathura                               config/zathura"
  ".config/ranger                                config/ranger"
  ".config/xsettingsd                            config/xsettingsd"
  ".config/cava                                  config/cava"
  ".config/btop/themes/spark.theme               config/btop/themes/spark.theme"
  ".config/xdg-desktop-portal/i3-portals.conf    config/xdg-desktop-portal/i3-portals.conf"
  ".config/i3-mimeapps.list                      config/i3-mimeapps.list"
  ".config/systemd/user/spark-i3-session.target  config/systemd/user/spark-i3-session.target"
  # D-Bus starts dunst for notifications only under i3 (dunst's own entry would do it in
  # GNOME too, and keep the name for the rest of that GNOME session)
  ".local/share/dbus-1/services/org.freedesktop.Notifications.service  config/dbus/org.freedesktop.Notifications.service"
)

# vim and tmux. ~/.vimrc is linked only when you have no vimrc; one of your own is never
# touched (source config/vim/vimrc from it instead). ~/.tmux.conf gets this one line at its
# end; deleting it opts out, and the mark file keeps later runs from adding it back.
TMUX_THEME_LINE='source-file -q ~/spark-desktop/config/tmux/spark-theme.conf  # spark-desktop theme (remove this line to opt out)'
tmux_mark() { printf '%s/spark-desktop/tmux-theme-line' "${XDG_STATE_HOME:-$HOME/.local/state}"; }
tmux_conf() {  # the tmux config tmux 3.4 reads: ~/.tmux.conf, else the XDG one if it exists
  local xdg="${XDG_CONFIG_HOME:-$HOME/.config}/tmux/tmux.conf"
  if [ ! -e "$HOME/.tmux.conf" ] && [ -f "$xdg" ]; then printf '%s' "$xdg"; else printf '%s' "$HOME/.tmux.conf"; fi
}

# Login-session files that ./setup-system.sh installs (repo file, installed path).
SPARK_SYSTEM_FILES=(
  "system/spark-i3-session /usr/local/bin/spark-i3-session"
  "system/spark-i3.desktop /usr/share/xsessions/spark-i3.desktop"
)

DRY_RUN=0
CHANGES=()    # one line per change, for the summary
WARNINGS=()   # one line per problem, for the summary

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  B=$'\e[1m' D=$'\e[2m' G=$'\e[32m' Y=$'\e[33m' R=$'\e[31m' A=$'\e[35m' N=$'\e[0m'
else
  B='' D='' G='' Y='' R='' A='' N=''
fi

step()  { printf '\n%s==>%s %s%s%s\n' "$A" "$N" "$B" "$*" "$N"; }
ok()    { printf '  %s✓%s %s\n' "$G" "$N" "$*"; }
info()  { printf '  %s·%s %s\n' "$D" "$N" "$*"; }
more()  { printf '    %s\n' "$*"; }   # continues the line above
warn()  { printf '  %s!%s %s\n' "$Y" "$N" "$*"; WARNINGS+=("$*"); }
words() {  # words ITEM... → the items as wrapped, indented lines under a message
  printf '%s ' "$@" | fold -s -w 84 | sed -e 's/ *$//' -e "s/^/    $D/" -e "s/\$/$N/"
}
# One aligned row per path (the link steps). A warning row is listed in the summary as
# "PATH: MESSAGE", without the padding.
row_ok()   { printf '  %s✓%s %-48s %s\n' "$G" "$N" "$1" "$2"; }
row_info() { printf '  %s·%s %-48s %s\n' "$D" "$N" "$1" "$2"; }
row_warn() { printf '  %s!%s %-48s %s\n' "$Y" "$N" "$1" "$2"; WARNINGS+=("$1: $2"); }
die()   { printf '%serror:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }
have()  { command -v "$1" >/dev/null 2>&1; }
dry()   { [ "$DRY_RUN" = 1 ]; }
tilde() { case "$1" in "$HOME"/*) printf '~/%s' "${1#"$HOME"/}" ;; *) printf '%s' "$1" ;; esac; }

points_into_spark() {  # points_into_spark PATH → PATH is a symlink into this checkout
  local target
  [ -L "$1" ] || return 1
  target=$(readlink -f -- "$1" 2>/dev/null) || target=$(readlink -- "$1")
  case "$target" in "$HERE"/*|"$SPARK"/*) return 0 ;; esac
  return 1
}

dbus_linked() {  # dbus_linked → a D-Bus service file of SPARK_LINKS is linked into this checkout
  local entry rel
  for entry in "${SPARK_LINKS[@]}"; do
    read -r rel _ <<<"$entry"
    case "$rel" in .local/share/dbus-1/*) points_into_spark "$HOME/$rel" && return 0 ;; esac
  done
  return 1
}

reload_session_bus() {  # reload_session_bus WHAT → ask the D-Bus session bus to re-read its service files
  # dbus-daemon notices a new service file only in a folder that existed at its last
  # reload, and a new link not even there (a link is no close-write). The user's bus
  # outlives logins (linger), so the file would wait for a reboot. ReloadConfig is
  # dbus.service's own reload; it goes to D-Bus only (DISPLAY unset: no X autolaunch).
  if dry; then
    info "would ask the D-Bus session bus to re-read its service files"
  elif have dbus-send && offscreen timeout 5 dbus-send --session --print-reply --type=method_call \
         --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.ReloadConfig >/dev/null 2>&1; then
    ok "the D-Bus session bus re-read its service files ${D}($1)${N}"
  elif [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] || [ -S "${XDG_RUNTIME_DIR:-/nonexistent}/bus" ]; then
    warn "the D-Bus session bus did not re-read its service files; run: systemctl --user reload dbus"
  else
    info "no D-Bus session bus runs here; it reads the service files when it starts"
  fi
}

refuse_root() {
  [ "$(id -u)" -ne 0 ] || die "run ${0##*/} as your normal user (no sudo): it only touches your home directory"
  [ -d "$HOME" ] || die "HOME ($HOME) is not a directory"
}

# =========================================================================================
# Install
# =========================================================================================

NF_VERSION=3.5.1
NF_BASE="https://github.com/ryanoasis/nerd-fonts/releases/download/v$NF_VERSION"
# sha256 of JetBrainsMono.tar.xz in that release (as listed in its SHA-256.txt). Pinned as
# well, so a release asset replaced together with its checksum file is still refused.
NF_SHA256=04d5e8f903693f9dd13e16f867e994834e681eb3c72c0d337a770dcda09010cf
FONT_DIR="$HOME/.local/share/fonts/JetBrainsMonoNerdFont"

# Packages whose main command has a different name (packages not listed here either
# ship a command named like the package, or ship no command at all).
declare -A PKG_CMD=(
  [i3-wm]=i3 [libnotify-bin]=notify-send [x11-xserver-utils]=xrandr [x11-utils]=xprop
  [imagemagick]=convert [vim-gtk3]=vim.gtk3
)

NO_FONTS=0
NO_WALLPAPER=0
BACKUP_DIR=""     # backups/<timestamp>, created on the first backup of this run
BACKUP_COUNT=0
BACKUP_COPIES=0   # files copied (not moved) to the backup: ~/.tmux.conf before its line
PREVIEW=""        # scratch copy the theme is first rendered into
TMP_DIRS=()
LINK_FAILED=0
MISSING_PKGS=()
THEME_ID=midnight

usage() {
  cat <<'EOF'
usage: ./install.sh [--no-fonts] [--no-wallpaper] [-n|--dry-run]

Links spark-desktop's configs into ~/.config (backing up whatever is there to
backups/<timestamp>/), installs the JetBrainsMono Nerd Font if it is missing, and
renders the theme files and the wallpaper. No sudo; safe to re-run; ./uninstall.sh
undoes it. Packages and the "Spark i3" login entry come from ./setup-system.sh.

  --no-fonts       do not download the JetBrainsMono Nerd Font
  --no-wallpaper   do not pre-render the wallpaper
  -n, --dry-run    show what would change, and change nothing
  -h, --help       show this help
EOF
}

offscreen() {  # run a repo tool with no way to reach the live X/Wayland session
  env -u DISPLAY -u WAYLAND_DISPLAY "$@"
}

scratch_dir() {  # scratch_dir VAR → mktemp -d into VAR, removed when the script exits
  local dir
  dir=$(mktemp -d "${TMPDIR:-/tmp}/spark-install.XXXXXX") || return 1
  TMP_DIRS+=("$dir")
  printf -v "$1" '%s' "$dir"
}

cleanup() {
  [ "${#TMP_DIRS[@]}" -eq 0 ] || rm -rf -- "${TMP_DIRS[@]}"
}

backup_dir() {  # backup_dir → set BACKUP_DIR to backups/<timestamp> (one per run)
  local base n=1
  [ -n "$BACKUP_DIR" ] && return 0
  base="$SPARK/backups/$(date +%Y%m%d-%H%M%S)"
  BACKUP_DIR=$base
  while [ -e "$BACKUP_DIR" ]; do   # two runs within one second: keep both
    n=$((n + 1))
    BACKUP_DIR="$base-$n"
  done
}

backup() {  # backup REL → move ~/REL to backups/<timestamp>/REL (one timestamp per run)
  local rel=$1
  backup_dir
  BACKUP_COUNT=$((BACKUP_COUNT + 1))
  dry && return 0
  mkdir -p -- "$(dirname -- "$BACKUP_DIR/$rel")" && mv -- "$HOME/$rel" "$BACKUP_DIR/$rel"
}

backup_copy() {  # backup_copy REL → copy ~/REL (its content, even through a link) into the backup
  local rel=$1
  backup_dir
  BACKUP_COPIES=$((BACKUP_COPIES + 1))
  dry && return 0
  mkdir -p -- "$(dirname -- "$BACKUP_DIR/$rel")" && cp -pL -- "$HOME/$rel" "$BACKUP_DIR/$rel"
}

load_settings() {  # THEME, WALLPAPER, ... : spark.conf over lib/spark.sh's defaults
  if dry; then
    mkdir() { :; }   # lib/spark.sh creates its state dirs when sourced; a dry run writes nothing
  fi
  # shellcheck source=lib/spark.sh
  . "$SPARK/lib/spark.sh"
  unset -f mkdir
  THEME_ID=${THEME:-midnight}
}

read_packages() {  # package names from packages.txt ('#' comments and blank lines dropped)
  sed -e 's/#.*//' -- "$SPARK/packages.txt" 2>/dev/null | tr -s ' \t\r' '\n' | sed '/^$/d'
}

# --- 1. tools ------------------------------------------------------------------------------
check_tools() {
  local pkgs=() status pkg
  step "Tools"
  mapfile -t pkgs < <(read_packages)
  if [ "${#pkgs[@]}" -eq 0 ]; then
    warn "could not read packages.txt; skipping the check"
    return
  fi
  status=$(dpkg-query -W -f='${Package} ${db:Status-Status}\n' "${pkgs[@]}" 2>/dev/null)
  for pkg in "${pkgs[@]}"; do
    grep -qxF "$pkg installed" <<<"$status" && continue
    have "${PKG_CMD[$pkg]:-$pkg}" && continue   # installed some other way (source build, ...)
    MISSING_PKGS+=("$pkg")
  done
  if [ "${#MISSING_PKGS[@]}" -eq 0 ]; then
    ok "all ${#pkgs[@]} packages from packages.txt are installed"
  else
    warn "${#MISSING_PKGS[@]} of ${#pkgs[@]} packages are missing: ${MISSING_PKGS[*]}"
    more "./setup-system.sh installs them (sudo apt-get); continuing without them"
  fi
}

# --- 2. font -------------------------------------------------------------------------------
font_present() { have fc-list && fc-list -q 'JetBrainsMono Nerd Font'; }

extract_fonts() {  # extract_fonts ARCHIVE DIR → only the two families we use, plus the licence
  if have xz; then
    tar -xJf "$1" -C "$2" --wildcards \
      'JetBrainsMonoNerdFont-*.ttf' 'JetBrainsMonoNerdFontMono-*.ttf' 'OFL.txt'
  else  # no xz-utils: Python's tarfile reads .tar.xz on its own
    /usr/bin/python3 -I - "$1" "$2" <<'PY'
import fnmatch, sys, tarfile
keep = ("JetBrainsMonoNerdFont-*.ttf", "JetBrainsMonoNerdFontMono-*.ttf", "OFL.txt")
with tarfile.open(sys.argv[1]) as tar:
    members = [m for m in tar.getmembers()
               if m.isfile() and any(fnmatch.fnmatchcase(m.name, k) for k in keep)]
    tar.extractall(sys.argv[2], members=members, filter="data")
PY
  fi
}

fetch_fonts() {  # download, verify and install; on failure sets FONT_ERR and returns 1
  local tmp want got file dest count=0
  scratch_dir tmp || { FONT_ERR="could not create a temporary directory"; return 1; }
  have curl || { FONT_ERR="curl is not installed"; return 1; }
  info "downloading JetBrainsMono Nerd Font v$NF_VERSION (7 MB) from GitHub"
  # curl's own message (once, not once per retry) goes into FONT_ERR
  if ! curl -fsSL --retry 2 --connect-timeout 15 --max-time 600 \
         -o "$tmp/JetBrainsMono.tar.xz" "$NF_BASE/JetBrainsMono.tar.xz" 2>"$tmp/curl.err" ||
     ! curl -fsSL --retry 2 --connect-timeout 15 --max-time 60 \
         -o "$tmp/SHA-256.txt" "$NF_BASE/SHA-256.txt" 2>"$tmp/curl.err"; then
    FONT_ERR="download failed: $(tail -n1 "$tmp/curl.err" | sed 's/^curl: ([0-9]*) //')"
    return 1
  fi
  want=$(awk '$2 == "JetBrainsMono.tar.xz" { print $1 }' "$tmp/SHA-256.txt")
  got=$(sha256sum "$tmp/JetBrainsMono.tar.xz" | cut -d' ' -f1)
  if [ "$got" != "$want" ]; then
    FONT_ERR="the download does not match the release's SHA-256.txt; nothing installed"
    return 1
  fi
  if [ "$got" != "$NF_SHA256" ]; then
    FONT_ERR="the release's checksum differs from the one pinned in install.sh; nothing installed"
    return 1
  fi
  if ! mkdir -p "$tmp/x" || ! extract_fonts "$tmp/JetBrainsMono.tar.xz" "$tmp/x"; then
    FONT_ERR="could not unpack JetBrainsMono.tar.xz"
    return 1
  fi
  mkdir -p -- "$FONT_DIR" || { FONT_ERR="cannot create $(tilde "$FONT_DIR")"; return 1; }
  for file in "$tmp"/x/JetBrainsMonoNerdFont-*.ttf "$tmp"/x/JetBrainsMonoNerdFontMono-*.ttf "$tmp/x/OFL.txt"; do
    [ -f "$file" ] || continue
    dest="$FONT_DIR/${file##*/}"
    if [ -e "$dest" ] && ! cmp -s -- "$file" "$dest"; then
      backup "${dest#"$HOME"/}" || { FONT_ERR="could not back up $(tilde "$dest")"; return 1; }
    fi
    install -m 0644 -- "$file" "$dest" || { FONT_ERR="could not write $(tilde "$dest")"; return 1; }
    count=$((count + 1))
  done
  [ "$count" -gt 1 ] || { FONT_ERR="the archive held no JetBrainsMono Nerd Font files"; return 1; }
  if have fc-cache; then fc-cache -f -- "$FONT_DIR" >/dev/null 2>&1; fi
  if have fc-list && ! font_present; then
    FONT_ERR="installed the files, but fontconfig still cannot find the family"
    return 1
  fi
  FONT_COUNT=$count
}

install_fonts() {
  FONT_ERR="" FONT_COUNT=0
  step "Font"
  if [ "$NO_FONTS" = 1 ]; then
    info "skipped (--no-fonts)"
    return
  fi
  if font_present; then
    ok "JetBrainsMono Nerd Font is installed"
    return
  fi
  # Files present but fontconfig's cache is stale: refreshing it is enough.
  if [ -f "$FONT_DIR/JetBrainsMonoNerdFont-Regular.ttf" ] && have fc-cache; then
    if dry; then
      info "would refresh the font cache for $(tilde "$FONT_DIR")"
      return
    fi
    fc-cache -f -- "$FONT_DIR" >/dev/null 2>&1
    if font_present; then
      ok "JetBrainsMono Nerd Font found after refreshing the font cache"
      CHANGES+=("refreshed the font cache")
      return
    fi
  fi
  if dry; then
    info "would download JetBrainsMono Nerd Font v$NF_VERSION (sha256-checked) into $(tilde "$FONT_DIR")"
    return
  fi
  if fetch_fonts; then
    ok "installed JetBrainsMono Nerd Font v$NF_VERSION ($FONT_COUNT files) into $(tilde "$FONT_DIR")"
    CHANGES+=("installed JetBrainsMono Nerd Font v$NF_VERSION")
  else
    warn "JetBrainsMono Nerd Font not installed: $FONT_ERR"
    more "The desktop works without it, but bar and menu icons show as boxes. Re-run"
    more "./install.sh when online, or install it by hand from $NF_BASE/JetBrainsMono.tar.xz"
  fi
}

# --- 3. scripts and theme ------------------------------------------------------------------
make_executable() {
  local file fixed=()
  step "Scripts and theme"
  for file in "$SPARK"/bin/* "$SPARK"/install.sh "$SPARK"/uninstall.sh "$SPARK"/setup-system.sh \
              "$SPARK"/config/polybar/launch.sh "$SPARK"/config/polybar/scripts/*; do
    if [ ! -f "$file" ] || [ -x "$file" ]; then continue; fi
    case "$file" in
      "$SPARK"/bin/*) ;;                                   # every bin/ file is a command
      *) [ "$(head -c2 -- "$file" 2>/dev/null)" = '#!' ] || continue ;;   # scripts only
    esac
    fixed+=("${file#"$SPARK"/}")
    dry || chmod +x -- "$file"
  done
  if [ "${#fixed[@]}" -eq 0 ]; then
    ok "scripts are executable"
    return
  fi
  if dry; then
    info "would chmod +x ${#fixed[@]} script(s):"
  else
    ok "chmod +x ${#fixed[@]} script(s):"
    CHANGES+=("made ${#fixed[@]} script(s) executable")
  fi
  words "${fixed[@]}"
}

config_sums() {  # "sha256  path" for each file under config/ in DIR (to see what render changed)
  (cd -- "$1" 2>/dev/null && find config -type f -print0 2>/dev/null | sort -z | xargs -0r sha256sum)
}

render_theme() {
  local out rc changed=() line item
  if [ ! -r "$SPARK/themes/$THEME_ID.theme" ]; then
    warn "THEME=$THEME_ID in spark.conf has no themes/$THEME_ID.theme; using midnight (fix THEME in spark.conf)"
    THEME_ID=midnight
  fi
  if [ ! -x /usr/bin/python3 ]; then
    warn "/usr/bin/python3 is missing, so the theme files cannot be rendered"
    return
  fi
  # Render into a scratch copy first. That shows what would change (the dry run, and
  # which generated sources such as config/dunst the link step can count on), and the
  # real render runs only if something differs: rewriting identical files would still
  # bump their mtimes and make a running alacritty reload its theme for nothing.
  scratch_dir PREVIEW || return
  for item in bin lib themes templates config spark.conf; do
    if [ -e "$SPARK/$item" ]; then cp -a -- "$SPARK/$item" "$PREVIEW/"; fi
  done
  # sparklib creates its state and run dirs on import, and render draws the notification
  # glyphs into the cache: keep all of those in the scratch copy
  out=$(offscreen env SPARK_HOME="$PREVIEW" XDG_STATE_HOME="$PREVIEW/.state" XDG_CACHE_HOME="$PREVIEW/.cache" \
          XDG_RUNTIME_DIR="$PREVIEW/.run" /usr/bin/python3 "$PREVIEW/bin/spark-theme" render "$THEME_ID" 2>&1)
  rc=$?
  if [ "$rc" -ne 0 ]; then
    warn "bin/spark-theme render $THEME_ID failed: $(tail -n1 <<<"$out")"
    more "bin/spark-theme check shows the details"
    return
  fi
  while IFS= read -r line; do
    case "$line" in *"skipping missing template"*) info "${line#spark-theme: }" ;; esac
  done <<<"$out"
  mapfile -t changed < <(comm -13 <(config_sums "$SPARK" | sort) <(config_sums "$PREVIEW" | sort) | cut -c67-)
  if [ "${#changed[@]}" -eq 0 ]; then
    ok "theme '$THEME_ID': colour files are up to date"
    return
  fi
  if dry; then
    info "would render theme '$THEME_ID', updating ${#changed[@]} file(s):"
    words "${changed[@]}"
    return
  fi
  if ! out=$(offscreen /usr/bin/python3 "$SPARK/bin/spark-theme" render "$THEME_ID" 2>&1); then
    warn "bin/spark-theme render $THEME_ID failed: $(tail -n1 <<<"$out")"
    return
  fi
  ok "rendered theme '$THEME_ID', updating ${#changed[@]} file(s):"
  words "${changed[@]}"
  CHANGES+=("rendered theme '$THEME_ID' (${#changed[@]} files)")
}

# --- 4. links ------------------------------------------------------------------------------
link_one() {  # link_one REL SRC → ~/REL becomes a symlink to $SPARK/SRC
  local rel=$1 src="$SPARK/$2" dst="$HOME/$1" name parent backed_up=0
  name=$(tilde "$dst")
  if [ ! -e "$src" ] && ! { dry && [ -n "$PREVIEW" ] && [ -e "$PREVIEW/$2" ]; }; then
    row_warn "$name" "$2 is not in the repo; not linked"
    return
  fi
  # Ours already, possibly through a parent link, or dangling until render recreates src.
  if { [ -e "$dst" ] || [ -L "$dst" ]; } && [ "$(readlink -f -- "$dst")" = "$(readlink -f -- "$src")" ]; then
    row_info "$name" "${D}already linked${N}"
    return
  fi
  # Never move anything that really lives inside the repo (a parent folder linked into it).
  parent=$(readlink -f -- "$(dirname -- "$dst")" 2>/dev/null)
  case "$parent/" in
    "$HERE"/*) row_warn "$name" "its folder is a link into the repo; left alone"; return ;;
  esac
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    if ! backup "$rel"; then
      row_warn "$name" "could not be moved to $(tilde "$BACKUP_DIR"); left alone"
      LINK_FAILED=1
      return
    fi
    backed_up=1
  fi
  if dry; then
    if [ "$backed_up" = 1 ]; then
      row_info "$name" "would back up what is there, then link it"
    else
      row_info "$name" "would link it"
    fi
  elif mkdir -p -- "$(dirname -- "$dst")" && ln -sT -- "$src" "$dst"; then
    if [ "$backed_up" = 1 ]; then
      row_ok "$name" "linked ${D}(the old one is in the backup)${N}"
    else
      row_ok "$name" "linked"
    fi
    CHANGES+=("linked $name")
  else
    row_warn "$name" "could not be linked"
    LINK_FAILED=1
  fi
}

link_configs() {
  local entry rel src
  step "Config links ${D}(~/.config → $(tilde "$SPARK")/config)${N}"
  for entry in "${SPARK_LINKS[@]}"; do
    read -r rel src <<<"$entry"
    link_one "$rel" "$src"
  done
  # Also when the link was there already: a re-run repairs a bus that never read it.
  if dry || dbus_linked; then
    reload_session_bus "notifications: dunst is started only under i3"
  fi
}

link_vimrc() {  # ~/.vimrc -> config/vim/vimrc, only when you have no vimrc at all
  local src="$SPARK/config/vim/vimrc" dst="$HOME/.vimrc"
  if [ ! -f "$src" ]; then
    row_warn "~/.vimrc" "config/vim/vimrc is not in the repo; not linked"
  elif [ -L "$dst" ] && [ "$(readlink -f -- "$dst")" = "$(readlink -f -- "$src")" ]; then
    row_info "~/.vimrc" "${D}already linked${N}"
  elif grep -qs 'spark-desktop/config/vim/vimrc' -- "$dst" "$HOME/.vim/vimrc"; then
    row_info "~/.vimrc" "${D}yours; it sources spark's vimrc${N}"
  elif [ -e "$dst" ] || [ -L "$dst" ] || [ -e "$HOME/.vim/vimrc" ]; then
    # vim reads ~/.vimrc, else ~/.vim/vimrc: either one is yours and stays as it is
    row_info "~/.vimrc" "yours, kept; for spark's look add at its top: source $(tilde "$SPARK")/config/vim/vimrc"
  elif dry; then
    row_info "~/.vimrc" "would link it"
  elif ln -s -- "$src" "$dst"; then
    row_ok "~/.vimrc" "linked"
    CHANGES+=("linked ~/.vimrc")
  else
    row_warn "~/.vimrc" "could not be linked"
  fi
}

tmux_theme_line() {  # one marked line at the end of ~/.tmux.conf sources the tmux theme
  local conf mark name how=added
  conf=$(tmux_conf) mark=$(tmux_mark)
  name=$(tilde "$conf")
  if [ -f "$conf" ] && LC_ALL=C grep -aqF 'spark-desktop/config/tmux/spark-theme.conf' -- "$conf"; then
    row_info "$name" "${D}sources the tmux theme already${N}"
  elif [ -e "$mark" ]; then
    row_info "$name" "you removed the theme line; left out (delete $(tilde "$mark") to have it back)"
  elif { [ -e "$conf" ] || [ -L "$conf" ]; } && [ ! -f "$conf" ]; then
    # a link to nothing too: writing through it would create a file in its target folder
    row_warn "$name" "not a regular file (or a link to nothing); the tmux theme line was not added"
  elif dry; then
    row_info "$name" "would copy it to the backup, then add one line at its end for the tmux theme"
  else
    if [ -f "$conf" ]; then
      if ! backup_copy "${conf#"$HOME"/}"; then
        row_warn "$name" "could not be copied to the backup; left alone"
        return
      fi
      # The last line needs its newline first; the mark keeps the old size, so uninstall.sh
      # can take that newline off again.
      if [ -s "$conf" ] && [ "$(tail -c1 -- "$conf" | wc -l)" -eq 0 ]; then
        how="added-newline:$(wc -c <"$conf")"
        printf '\n' >>"$conf" || how=added
      fi
    else
      how=created
    fi
    if printf '%s\n' "$TMUX_THEME_LINE" >>"$conf"; then
      mkdir -p -- "$(dirname -- "$mark")" && printf '%s %s\n' "$how" "$conf" >"$mark"
      if [ "$how" = created ]; then
        row_ok "$name" "created with one line for the tmux theme"
      else
        row_ok "$name" "one line added for the tmux theme ${D}(the old file is in the backup)${N}"
      fi
      CHANGES+=("$name sources the tmux theme")
    else
      row_warn "$name" "could not add the tmux theme line"
    fi
  fi
}

link_editor() {
  step "vim and tmux"
  link_vimrc
  tmux_theme_line
}

check_i3_config() {  # i3 -C only parses the file: no X connection
  local cfg="$SPARK/config/i3/config" out
  if dry || ! have i3 || [ ! -r "$cfg" ]; then return 0; fi
  if out=$(offscreen i3 -C -c "$cfg" 2>&1) && ! grep -q 'ERROR' <<<"$out"; then
    ok "i3 config parses cleanly (i3 -C)"
  else
    warn "i3 -C reports $(grep -c 'ERROR' <<<"$out") error line(s) in config/i3/config; see: i3 -C -c ~/.config/i3/config"
  fi
}

# --- 5. extras -----------------------------------------------------------------------------
seed_btop() {
  local src="$SPARK/config/btop/btop.conf" dst="$HOME/.config/btop/btop.conf"
  step "Extras"
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    if grep -q '^color_theme *= *"spark"' "$dst" 2>/dev/null; then
      info "~/.config/btop/btop.conf exists ${D}(kept; btop owns it)${N}"
      # the seed said False until the light themes came
      ! grep -q '^theme_background *= *False' "$dst" 2>/dev/null ||
        info "set theme_background = True in it, or light mode is hard to read in btop over SSH"
    else
      info "~/.config/btop/btop.conf exists and was kept; set color_theme = \"spark\" in it for the theme"
    fi
  elif [ ! -f "$src" ]; then
    warn "config/btop/btop.conf is not in the repo; btop keeps its defaults"
  elif dry; then
    info "would copy config/btop/btop.conf to ~/.config/btop/btop.conf"
  elif mkdir -p -- "$(dirname -- "$dst")" && cp -- "$src" "$dst"; then
    ok "seeded ~/.config/btop/btop.conf ${D}(a copy: btop rewrites it on exit)${N}"
    CHANGES+=("seeded ~/.config/btop/btop.conf")
  else
    warn "could not copy btop.conf to ~/.config/btop/"
  fi
}

reload_systemd() {
  if dry; then
    info "would run systemctl --user daemon-reload"
  elif have systemctl && systemctl --user daemon-reload >/dev/null 2>&1; then
    ok "systemd user units reloaded (spark-i3-session.target)"
  else
    info "systemd user manager not reachable; skipped daemon-reload (it reloads at next login)"
  fi
}

# --- 6. wallpaper --------------------------------------------------------------------------
wallpaper_python() {  # same choice as spark-wallpaper: first interpreter with numpy and PIL
  local py
  for py in "$HOME/envs/default/.venv/bin/python" /usr/bin/python3; do
    if [ -x "$py" ] && "$py" -I -c 'import numpy, PIL' >/dev/null 2>&1; then
      printf '%s' "$py"
      return 0
    fi
  done
  return 1
}

display_size() {  # largest connected output's preferred mode, read from the kernel (no X)
  local conn mode best="" area=0
  for conn in /sys/class/drm/card*-*; do
    [ "$(cat -- "$conn/status" 2>/dev/null)" = connected ] || continue
    mode=$(head -n1 -- "$conn/modes" 2>/dev/null)   # the kernel lists the preferred mode first
    [[ $mode =~ ^([0-9]+)x([0-9]+) ]] || continue
    if [ $((BASH_REMATCH[1] * BASH_REMATCH[2])) -gt "$area" ]; then
      area=$((BASH_REMATCH[1] * BASH_REMATCH[2]))
      best="${BASH_REMATCH[1]}x${BASH_REMATCH[2]}"
    fi
  done
  [ -n "$best" ] && printf '%s' "$best"
}

make_wallpaper() {
  local sizes size file cached before tmp=""
  step "Wallpaper"
  if [ "$NO_WALLPAPER" = 1 ]; then
    info "skipped (--no-wallpaper)"
    return
  fi
  case "${WALLPAPER:-auto}" in
    auto|"") ;;
    *) info "WALLPAPER in spark.conf points at your own image; nothing to render"; return ;;
  esac
  if [ ! -f "$SPARK/bin/spark-wallpaper" ]; then
    warn "bin/spark-wallpaper is missing; skipped"
    return
  fi
  if ! wallpaper_python >/dev/null; then
    info "numpy and PIL are not importable (apt: python3-numpy python3-pil); the session uses a plain colour"
    return
  fi
  # NVIDIA keeps its outputs to X, so the kernel often knows no sizes: cover this box's
  # 3440x1440 monitor and spark-wallpaper's default instead.
  sizes=$(display_size) || sizes="3440x1440 3840x2160"
  for size in $sizes; do
    # spark-wallpaper names the file (<theme>-<style>-<W>x<H>.png; a re-rolled layout adds
    # -s<seed>), so ask it rather than guess: `generate` renders only when nothing is cached
    # and prints the path. The glob only decides whether to say "rendering".
    cached=$(compgen -G "$SPARK/wallpapers/$THEME_ID-*-$size.png"; compgen -G "$SPARK/wallpapers/$THEME_ID-*-$size-s*.png")
    if dry; then
      if [ -n "$cached" ]; then
        ok "the $size wallpaper for '$THEME_ID' is rendered"
      else
        info "would render the $size wallpaper for '$THEME_ID'"
      fi
      continue
    fi
    [ -n "$cached" ] || info "rendering the $size wallpaper for '$THEME_ID' (a few seconds)"
    [ -n "$tmp" ] || scratch_dir tmp || return
    before=$(ls -1 -- "$SPARK/wallpapers" 2>/dev/null)
    if file=$(offscreen "$SPARK/bin/spark-wallpaper" generate --theme "$THEME_ID" --size "$size" \
                2>"$tmp/errors" | tail -n1) && [ -s "$file" ]; then
      if grep -qxF -- "${file##*/}" <<<"$before"; then
        ok "${file#"$SPARK"/} is up to date"
      else
        ok "rendered ${file#"$SPARK"/}"
        CHANGES+=("rendered ${file#"$SPARK"/}")
      fi
    else
      warn "could not render the $size wallpaper: $(tail -n1 -- "$tmp/errors" 2>/dev/null)"
    fi
  done
}

# --- summary -------------------------------------------------------------------------------
vendor_status() {  # one line: do vendor/bin's picom v13 and i3lock-color run on this machine?
  local name bin tmp="" missing=() unbuilt=() usable=() unusable=() libs=()
  scratch_dir tmp || return 0
  for name in picom i3lock-color; do
    bin="$SPARK/vendor/bin/$name"
    if [ ! -e "$bin" ]; then
      unbuilt+=("$name")
    # spark_vendor_bin's own test (executable, every library found, --version answers),
    # run against a scratch cache so the session's cache and spark.log stay untouched
    elif (SPARK_RUN="$tmp"; spark_log() { :; }; spark_vendor_bin "$name") >/dev/null 2>&1; then
      usable+=("$name")
    else
      unusable+=("$name")
      mapfile -t missing < <(ldd "$bin" 2>/dev/null | awk '/not found/ { print $1 }')
      libs+=("${missing[@]}")
    fi
  done
  if [ "${#usable[@]}" -eq 2 ]; then
    ok "vendored builds run here: picom v13 (animations, focus glow) and i3lock-color (the lock clock)"
  elif [ "${#unbuilt[@]}" -eq 2 ]; then
    info "vendored builds: not built; vendor/build.sh builds picom v13 and i3lock-color (Docker)"
    more "until then the apt picom and i3lock run: the calm v1 look, no animations"
  else
    [ "${#usable[@]}" -gt 0 ] && ok "vendored ${usable[*]} runs here"
    if [ "${#unusable[@]}" -gt 0 ]; then
      mapfile -t libs < <(printf '%s\n' "${libs[@]}" | sed '/^$/d' | sort -u)
      info "vendored ${unusable[0]}${unusable[1]:+ and ${unusable[1]}}: not usable yet; ./setup-system.sh installs the libraries"
      [ "${#libs[@]}" -gt 0 ] && more "(missing: ${libs[*]})"
      more "until then the apt picom and i3lock run: the calm v1 look, no animations"
    fi
    [ "${#unbuilt[@]}" -gt 0 ] && info "vendored ${unbuilt[*]}: not built (vendor/build.sh)"
  fi
  return 0
}

session_state() {  # missing | stale | ok: the login-session files from ./setup-system.sh
  local entry src dst state=ok
  for entry in "${SPARK_SYSTEM_FILES[@]}"; do
    read -r src dst <<<"$entry"
    [ -e "$dst" ] || { echo missing; return; }
    cmp -s -- "$SPARK/$src" "$dst" || state=stale
  done
  echo "$state"
}

summary() {
  local item n=1 session
  step "Summary"
  if dry; then
    info "dry run: nothing was changed"
  elif [ "${#CHANGES[@]}" -eq 0 ]; then
    ok "nothing to do: everything was already in place"
  else
    for item in "${CHANGES[@]}"; do ok "$item"; done
  fi
  if [ "$BACKUP_COUNT" -gt 0 ]; then
    if dry; then
      info "$BACKUP_COUNT existing path(s) would move to $(tilde "$BACKUP_DIR")/"
    else
      ok "$BACKUP_COUNT existing path(s) moved to $(tilde "$BACKUP_DIR")/ (./uninstall.sh puts them back)"
    fi
  fi
  if [ "$BACKUP_COPIES" -gt 0 ] && ! dry; then
    ok "a copy of your tmux config is in $(tilde "$BACKUP_DIR")/ (./uninstall.sh removes the added line)"
  fi
  vendor_status
  if [ "${#WARNINGS[@]}" -gt 0 ]; then
    printf '\n  %s%d warning(s):%s\n' "$Y" "${#WARNINGS[@]}" "$N"
    for item in "${WARNINGS[@]}"; do printf '    %s-%s %s\n' "$Y" "$N" "$item"; done
  fi

  printf '\n%sNext%s\n' "$B" "$N"
  session=$(session_state)
  if [ "$session" = missing ]; then
    printf '  %d. ./setup-system.sh   adds "Spark i3" to the login screen and installs the packages (sudo)\n' "$n"
    n=$((n + 1))
  elif [ "$session" = stale ]; then
    printf '  %d. ./setup-system.sh   the installed login-session files differ from system/; refresh them\n' "$n"
    n=$((n + 1))
  elif [ "${#MISSING_PKGS[@]}" -gt 0 ]; then
    printf '  %d. ./setup-system.sh   installs the missing packages (sudo)\n' "$n"
    n=$((n + 1))
  fi
  if [ "${SPARK_SESSION:-}" = 1 ] || [ "${XDG_CURRENT_DESKTOP:-}" = i3 ]; then
    # restart, not reload: only a restart re-runs spark-autostart (bar, input, wallpaper)
    printf '  %d. %s restarts i3 in place: your windows stay, the new files load\n' "$n" "$(spark_keys Super+Shift+R)"
  else
    printf '  %d. Log out (no reboot needed). On the login screen click your name, then the gear\n' "$n"
    printf '     in the bottom-right corner, choose "Spark i3" and sign in. GNOME stays one click away.\n'
  fi
  n=$((n + 1))
  printf '  %d. %s. Undo all: ./uninstall.sh\n' "$n" \
    "$(spark_keys 'Super+/ lists every shortcut; Super+; is the command palette')"
}

main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --no-fonts) NO_FONTS=1 ;;
      --no-wallpaper) NO_WALLPAPER=1 ;;
      -n|--dry-run) DRY_RUN=1 ;;
      -h|--help) usage; exit 0 ;;
      *) printf '%serror:%s unknown option: %s\n\n' "$R" "$N" "$1" >&2; usage >&2; exit 2 ;;
    esac
    shift
  done
  refuse_root
  [ -r "$SPARK/lib/spark.sh" ] || die "$SPARK does not look like a spark-desktop checkout (no lib/spark.sh)"
  trap cleanup EXIT
  load_settings

  printf '%sspark-desktop install%s  %s%s · theme %s%s\n' "$B" "$N" "$D" "$(tilde "$SPARK")" "$THEME_ID" "$N"
  dry && printf '%s(dry run: nothing will be changed)%s\n' "$Y" "$N"
  if [ "$SPARK" != "$HOME/spark-desktop" ]; then
    warn "this checkout is at $(tilde "$HERE"), not ~/spark-desktop"
    more "The i3 config and the login session use ~/spark-desktop: move the checkout there,"
    more "or link it: ln -s $(tilde "$HERE") ~/spark-desktop"
  fi

  check_tools
  install_fonts
  make_executable
  render_theme
  link_configs
  link_editor
  check_i3_config
  seed_btop
  reload_systemd
  make_wallpaper
  summary

  # Log real changes only, so a no-op re-run leaves every file untouched.
  if ! dry && [ "${#CHANGES[@]}" -gt 0 ]; then
    spark_log "install.sh: ${#CHANGES[@]} change(s), ${#WARNINGS[@]} warning(s)${BACKUP_DIR:+, backups in $BACKUP_DIR}"
  fi
  [ "$LINK_FAILED" = 0 ]
}

# uninstall.sh sources this file for the shared part; only an actual run installs.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
