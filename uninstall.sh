#!/usr/bin/env bash
# uninstall.sh: undo ./install.sh. Removes the ~/.config links that point into this repo,
# puts back the newest backup of each path (backups/<timestamp>/...), removes the ~/.vimrc
# link and the one tmux theme line install.sh added, reloads systemd's user units and the
# D-Bus session bus's service files, and prints (never runs) the sudo commands that remove
# the login session and the packages.
# The repo, older backups, the font, your settings and logs stay put.

# shellcheck disable=SC2088  # "~/..." in messages is display text, not a path to expand

set -uo pipefail

# SPARK_LINKS, SPARK_SYSTEM_FILES, SPARK/HERE and the output helpers. Sourcing install.sh
# only defines things; its main() runs only when it is executed.
# shellcheck source=install.sh
. "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/install.sh" ||
  { echo "uninstall.sh: cannot load install.sh from the same folder" >&2; exit 1; }

ASSUME_YES=0
REMOVED=0
RESTORED=0
FAILED=0

usage() {
  cat <<'EOF'
usage: ./uninstall.sh [-y] [-n|--dry-run]

Undoes ./install.sh: removes the ~/.config links into this repo and puts back what was
there before (the newest backup of each path in backups/), removes the ~/.vimrc link
and the tmux theme line it added. Prints, but does not run, the sudo commands that
remove the "Spark i3" login entry and the packages.

  -y, --yes       do not ask, even when run inside the Spark i3 session
  -n, --dry-run   show what would change, and change nothing
  -h, --help      show this help
EOF
}

newest_backup() {  # newest_backup REL → newest backups/<timestamp>/REL worth restoring
  local dir candidate
  # Timestamps sort chronologically in the C locale (a same-second "-2" sorts after its twin).
  while IFS= read -r dir; do
    candidate="$dir/$1"
    [ -e "$candidate" ] || [ -L "$candidate" ] || continue
    points_into_spark "$candidate" && continue   # a link back into the repo restores nothing
    printf '%s' "$candidate"
    return 0
  done < <(for dir in "$SPARK"/backups/*; do [ -d "$dir" ] && printf '%s\n' "$dir"; done | LC_ALL=C sort -r)
  return 1
}

prune_empty() {  # prune_empty DIR STOP → rmdir DIR and its parents up to STOP while they are empty
  local dir=$1
  while [ "$dir" != "$2" ] && [ "${dir#"$2"/}" != "$dir" ]; do
    rmdir -- "$dir" 2>/dev/null || return 0
    dir=$(dirname -- "$dir")
  done
  rmdir -- "$2" 2>/dev/null || true
}

uninstall_one() {  # uninstall_one REL → remove our link at ~/REL, then restore its newest backup
  local rel=$1 dst="$HOME/$1" name backup removed=0
  name=$(tilde "$dst")
  if points_into_spark "$dst"; then
    if ! dry && ! rm -f -- "$dst"; then
      row_warn "$name" "could not remove the link"
      FAILED=1
      return
    fi
    removed=1
    REMOVED=$((REMOVED + 1))
  elif [ -e "$dst" ] || [ -L "$dst" ]; then
    # Something else lives there now (you replaced the link): it is yours, keep it.
    if backup=$(newest_backup "$rel"); then
      row_info "$name" "not a spark-desktop link; kept (an older copy is in $(tilde "$backup"))"
    else
      row_info "$name" "not a spark-desktop link; kept"
    fi
    return
  fi

  if ! backup=$(newest_backup "$rel"); then
    if [ "$removed" = 0 ]; then
      row_info "$name" "${D}not installed${N}"
    elif dry; then
      row_info "$name" "would remove the link (nothing was there before)"
    else
      row_ok "$name" "link removed ${D}(nothing was there before)${N}"
    fi
    return
  fi
  if dry; then
    if [ "$removed" = 1 ]; then
      row_info "$name" "would remove the link and restore $(tilde "$backup")"
    else
      row_info "$name" "would restore $(tilde "$backup")"
    fi
  elif mkdir -p -- "$(dirname -- "$dst")" && mv -- "$backup" "$dst"; then
    prune_empty "$(dirname -- "$backup")" "$SPARK/backups"
    row_ok "$name" "restored from $(tilde "${backup%/"$rel"}")"
  else
    row_warn "$name" "could not restore $(tilde "$backup")"
    FAILED=1
    return
  fi
  RESTORED=$((RESTORED + 1))
}

confirm_in_session() {  # removing the links under a running Spark i3 is allowed, but say so
  local reply="" reload
  [ "${SPARK_SESSION:-}" = 1 ] || [ "${XDG_CURRENT_DESKTOP:-}" = i3 ] || return 0
  # the key as MOD (spark.conf) has it; the subshell keeps lib/spark.sh out of this script
  reload=$( { load_settings && spark_keys Super+Shift+C; } 2>/dev/null ) || reload=""
  warn "you are inside the Spark i3 session"
  more "It keeps running, but its next reload (${reload:-Super+Shift+C}) loads whatever i3 config is"
  more "left: your old one, or i3's stock config. Logging out to GNOME first is smoother."
  if dry || [ "$ASSUME_YES" = 1 ]; then return 0; fi
  [ -t 0 ] || die "no terminal to confirm on; re-run with -y to go ahead"
  read -r -p "Uninstall anyway? [y/N] " reply || true
  case "$reply" in
    y|Y|yes|Yes|YES) return 0 ;;
  esac
  printf 'Cancelled; nothing was changed.\n'
  exit 1
}

uninstall_editor() {  # our ~/.vimrc link, and the theme line in the tmux config
  local conf mark tmp how="" marked="" this seen="" name rc size
  step "vim and tmux"
  uninstall_one .vimrc
  mark=$(tmux_mark)
  [ -f "$mark" ] && read -r how marked <"$mark"
  for conf in "$HOME/.tmux.conf" "${XDG_CONFIG_HOME:-$HOME/.config}/tmux/tmux.conf"; do
    # Bytes, not text (LC_ALL=C, -a): in a UTF-8 locale grep calls a file with a NUL or a
    # byte that is not UTF-8 "binary" and silently drops lines from its output.
    if [ ! -f "$conf" ] || ! LC_ALL=C grep -aqxF -- "$TMUX_THEME_LINE" "$conf"; then continue; fi
    seen=1 name=$(tilde "$conf")
    if dry; then
      row_info "$name" "would remove the tmux theme line"
      continue
    fi
    tmp=$(mktemp) || { row_warn "$name" "no temporary file; theme line left in"; FAILED=1; continue; }
    LC_ALL=C grep -a -vxF -- "$TMUX_THEME_LINE" "$conf" >"$tmp"; rc=$?
    # exactly the theme line(s) gone and every other line kept, or the file stays as it is
    if [ "$rc" -gt 1 ] || [ "$(LC_ALL=C grep -ac '' <"$tmp")" -ne \
         $(( $(LC_ALL=C grep -ac '' <"$conf") - $(LC_ALL=C grep -acxF -- "$TMUX_THEME_LINE" <"$conf") )) ]; then
      row_warn "$name" "could not filter it; the tmux theme line was left in"
      FAILED=1
      rm -f -- "$tmp"
      continue
    fi
    this=""   # what install.sh did to this file (the mark names the file it changed)
    if [ -n "$marked" ] && [ "$conf" -ef "$marked" ]; then this=$how; fi
    # The newline install.sh put after the old last line (added-newline:<old size>), when
    # the rest of the file is still that size: then the file is byte for byte as it was.
    size=${this#added-newline:}
    if [ "$size" != "$this" ] && [[ "$size" =~ ^[0-9]+$ ]] &&
       [ "$(wc -c <"$tmp")" -eq $((size + 1)) ] && [ "$(tail -c1 -- "$tmp" | wc -l)" -eq 1 ]; then
      truncate -s "$size" -- "$tmp"
    fi
    # A file install.sh created holds nothing else now; a link (yours) is never removed.
    if [ "$this" = created ] && [ ! -L "$conf" ] && ! grep -q '[^[:space:]]' "$tmp"; then
      rm -f -- "$conf" && row_ok "$name" "removed ${D}(install.sh had created it for the theme line)${N}"
    elif cat -- "$tmp" >"$conf"; then        # in place: keeps a link, the mode and the owner
      row_ok "$name" "tmux theme line removed"
    else
      row_warn "$name" "could not remove the tmux theme line"
      FAILED=1
    fi
    rm -f -- "$tmp"
  done
  [ -n "$seen" ] || row_info "$(tilde "$(tmux_conf)")" "${D}no tmux theme line${N}"
  dry || rm -f -- "$mark"
}

print_system_cleanup() {  # the sudo half is the user's call: print it, never run it
  local entry dst present=() pkgs=() status pkg installed=()
  step "System files ${D}(need sudo, so they are only printed)${N}"
  for entry in "${SPARK_SYSTEM_FILES[@]}"; do
    read -r _ dst <<<"$entry"
    if [ -e "$dst" ]; then present+=("$dst"); fi
  done
  if [ "${#present[@]}" -gt 0 ]; then
    info "to remove the \"Spark i3\" login entry:"
    printf '\n      sudo rm -f %s\n\n' "${present[*]}"
  else
    ok "the \"Spark i3\" login entry is not installed"
  fi

  # Only what ./setup-system.sh itself installed (it records that): most of packages.txt
  # was on this machine before, and GNOME, GDM, Xorg, CUDA and DGX OS depend on some of it
  # (libraries, fonts, jq, x11 utilities). Libraries and fonts are never offered.
  # `apt-mark auto` then `autoremove` removes only what nothing else needs.
  local record="${XDG_STATE_HOME:-$HOME/.local/state}/spark-desktop/apt-installed.txt"
  if [ ! -r "$record" ]; then
    info "packages: ./setup-system.sh has no record of what it installed (it began keeping one"
    more "later), so none are offered. Leave them, or check each one with apt-get -s remove first."
    return 0
  fi
  mapfile -t pkgs < <(sed -e 's/#.*//' -- "$record" 2>/dev/null | tr -s ' \t\r' '\n' |
                      grep -vE '^(lib|fonts-)' | sed '/^$/d')
  if [ "${#pkgs[@]}" -gt 0 ]; then
    status=$(dpkg-query -W -f='${Package} ${db:Status-Status}\n' "${pkgs[@]}" 2>/dev/null)
    for pkg in "${pkgs[@]}"; do
      if grep -qxF "$pkg installed" <<<"$status"; then installed+=("$pkg"); fi
    done
  fi
  if [ "${#installed[@]}" -eq 0 ]; then
    ok "none of the packages ./setup-system.sh installed are left"
    return 0
  fi
  info "optionally, the packages ./setup-system.sh installed. Marked as automatic, apt removes"
  more "only those nothing else needs; the dry run lists them first. It also lists anything else"
  more "nothing needs any more (an old kernel, say): remove those only if you meant to."
  printf '\n'
  # one copy-pasteable command, wrapped with " \" continuations
  printf '%s ' "${installed[@]}" | fold -s -w 76 |
    awk '{ sub(/ +$/, "") }
         NR == 1 { print "      sudo apt-mark auto \\" }
         NR > 1  { print prev " \\" }
                 { prev = "          " $0 }
         END     { print prev }'
  printf '      sudo apt-get autoremove --dry-run\n'
  printf '      sudo apt-get autoremove\n\n'
}

restore_scheme() {  # GNOME's own light/dark setting, if spark-theme changed it for the apps
  local saved="${XDG_STATE_HOME:-$HOME/.local/state}/spark-desktop/gnome-color-scheme"
  [ -s "$saved" ] || return 0
  if dry; then
    info "would set GNOME's light/dark style back to $(cat "$saved")"
  elif "$SPARK/bin/spark-theme" restore-scheme; then
    ok "GNOME's own light/dark style is set again"
  else
    warn "could not set GNOME's light/dark style back; choose it in Settings > Appearance"
  fi
}

summary() {
  local btop="$HOME/.config/btop/btop.conf"
  step "Summary"
  if dry; then
    info "dry run: nothing was changed"
  elif [ "$REMOVED" -eq 0 ] && [ "$RESTORED" -eq 0 ]; then
    ok "nothing to undo: no spark-desktop links were found"
  else
    ok "removed $REMOVED link(s), restored $RESTORED backup(s)"
  fi
  info "left in place: this repo (generated files, wallpapers, any other backups), the font,"
  more "~/.local/state/spark-desktop (logs and toggles), ~/.cache/spark-desktop (previews and"
  more "the launcher and lock pictures; safe to delete), and your screenshots"
  if grep -q '^color_theme *= *"spark"' "$btop" 2>/dev/null; then
    info "~/.config/btop/btop.conf (btop's own copy) still names the \"spark\" colour theme;"
    more "btop falls back to its default theme, or set color_theme = \"Default\" in it"
  fi
  if [ -d "$SPARK/backups" ] && ! dry; then
    info "older backups remain in $(tilde "$SPARK/backups")/"
  fi
  if [ "${SPARK_SESSION:-}" = 1 ] || [ "${XDG_CURRENT_DESKTOP:-}" = i3 ]; then
    printf '\n%sNext%s: log out, click your name, then the gear, and choose "Ubuntu".\n' "$B" "$N"
  fi
}

main() {
  local entry rel had_dbus=0
  while [ $# -gt 0 ]; do
    case "$1" in
      -y|--yes) ASSUME_YES=1 ;;
      -n|--dry-run) DRY_RUN=1 ;;
      -h|--help) usage; exit 0 ;;
      *) printf '%serror:%s unknown option: %s\n\n' "$R" "$N" "$1" >&2; usage >&2; exit 2 ;;
    esac
    shift
  done
  refuse_root

  printf '%sspark-desktop uninstall%s  %s%s%s\n' "$B" "$N" "$D" "$(tilde "$SPARK")" "$N"
  dry && printf '%s(dry run: nothing will be changed)%s\n' "$Y" "$N"
  confirm_in_session

  step "Config links"
  dbus_linked && had_dbus=1
  for entry in "${SPARK_LINKS[@]}"; do
    read -r rel _ <<<"$entry"
    uninstall_one "$rel"
  done
  # the bus keeps the removed notification service file until it re-reads its folders
  [ "$had_dbus" = 0 ] || reload_session_bus "dunst's own D-Bus entry applies again"
  uninstall_editor

  if dry; then
    info "would run systemctl --user daemon-reload"
  elif have systemctl && systemctl --user daemon-reload >/dev/null 2>&1; then
    ok "systemd user units reloaded"
  fi
  restore_scheme

  print_system_cleanup
  summary
  [ "$FAILED" = 0 ]
}

main "$@"
