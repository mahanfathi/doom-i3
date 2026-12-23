# shellcheck shell=bash
# Shared helpers for the polybar module scripts and launch.sh (sourced, never run).
#
# Module scripts print one line: the module text with polybar tags, or an empty line,
# which hides the module. They stay silent on errors, and anything that asks another
# program (nvidia-smi, tailscale, dunst, ibus) runs under `timeout 1`, so a hung tool
# can never stall the bar.

SPARK="${SPARK_HOME:-$HOME/spark-desktop}"
# shellcheck source-path=SCRIPTDIR source=../../../lib/spark.sh
. "$SPARK/lib/spark.sh" 2>/dev/null || have() { command -v "$1" >/dev/null 2>&1; }

# config/polybar (or ~/.config/polybar, its link): colors.ini lives there.
BAR_DIR="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd)"

# The powerline half discs U+E0B6 (left) and U+E0B4 (right) that round the islands and
# the pills. Written as UTF-8 byte escapes: editors, heredocs and some tools strip
# Private Use Area characters from files, escapes survive anything.
BAR_GLYPH_L=$'\xee\x82\xb6'
BAR_GLYPH_R=$'\xee\x82\xb4'

# bar_colors: load [colors] from colors.ini (rendered by spark-theme) into C_<key>,
# dashes turned into underscores: C_fg, C_fg_dim, C_ok, C_warn, C_urgent, C_island, ...
bar_colors() {
  local f="$BAR_DIR/colors.ini" line key val section=""
  [ -r "$f" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      \[*\]) section="$line"; continue ;;
      '' | \;* | \#*) continue ;;
    esac
    [ "$section" = "[colors]" ] || continue
    key="${line%%=*}" val="${line#*=}"
    key="${key//[[:space:]]/}" val="${val//[[:space:]]/}"
    case "$key" in '' | *[!A-Za-z0-9_-]*) continue ;; esac
    printf -v "C_${key//-/_}" '%s' "$val"
  done <"$f"
}

# _bar_pill FILL TEXT_COLOUR TOKEN [icons|plain]: one pill on the surface colour
# $BAR_SURFACE (the island): a workspace ("icons" when its name may end in an app icon,
# "plain" for bare numbers) or, with no fourth argument, the mode hint. An empty FILL
# gives invisible caps and no body: the same width as a pill, so a row of workspaces
# never shifts when the focus moves.
#
# Anatomy (all widths are whole pixels: polybar's cairo rounds glyph advances):
#   caps    U+E0B6/U+E0B4 in font-4 (%{T5}, a 19 px em): 11 px wide, about 25 px tall
#   lead    a space in font-5 (%{T6}, 8.75 pt): 7 px
#   TOKEN   a workspace name in font-1 (13 pt, the size of every other icon on the bar),
#           the mode hint in font-0 (11 pt)
#   trail   with "icons": a plain space in the name's own run (font-1, 10 px). Nerd Font
#           icons are wider than their advance and polybar paints each new run's
#           background over whatever spills into it, so a name ending in an icon needs
#           its trailing room inside its own run. The icon's spill (about 4 px) leaves
#           6 px; after a bare number 11 px: the 7 px lead splits the difference.
#           Otherwise the 7 px font-5 space, like the lead.
# A module background fills the whole 32 px bar height, so 4 px over- and underlines in
# the surface colour trim caps and body to a 24 px pill; config.ini composites lines
# with "source", so they replace those pixels instead of blending. The background after
# the pill is set back to the surface explicitly: %{B-} would mean the bar's background.
# (The right cap's glyph reaches 0.7 px back into the body, so a faint pixel can sit
# just above and below that junction; polybar positions glyphs in whole pixels and
# offers no clean way to trim it. Invisible at 1:1.)
_bar_pill() {
  local s="$BAR_SURFACE" lead='%{T6} %{T-}' trail='%{T6} %{T-}' token="$3"
  case "${4:-}" in
    icons) trail="" token="%{T2}$3 %{T-}" ;;
    plain) token="%{T2}$3%{T-}" ;;
  esac
  if [ -n "$1" ]; then
    printf '%%{o%s}%%{u%s}%%{+o}%%{+u}%%{T5}%%{F%s}%s%%{T-}%%{B%s}%%{F%s}%s%s%s%%{B%s}%%{F%s}%%{T5}%s%%{T-}%%{F-}%%{-o}%%{-u}' \
      "$s" "$s" "$1" "$BAR_GLYPH_L" "$1" "$2" "$lead" "$token" "$trail" "$s" "$1" "$BAR_GLYPH_R"
  else
    printf '%%{T5}%%{F#00000000}%s%%{T-}%%{F%s}%s%s%s%%{F#00000000}%%{T5}%s%%{T-}%%{F-}' \
      "$BAR_GLYPH_L" "$2" "$lead" "$token" "$trail" "$BAR_GLYPH_R"
  fi
}

# bar_labels [islands|solid]: export what config.ini reads from the environment:
#   BAR_CAP_L, BAR_CAP_R             the island caps
#   BAR_WS_FOCUSED, BAR_WS_VISIBLE, BAR_WS_URGENT, BAR_WS_UNFOCUSED, BAR_MODE
#                                    the workspace and mode pills
#   BAR_DATE_LABEL                   the clock: icon, dim date, bright bold time
#   BAR_SEP_NET, BAR_SEP_CTL         unset here: launch.sh sets them to the separator
#                                    glyph when their group has something to show
# They need theme colours inside one string, and polybar only substitutes a ${...}
# reference that is the whole value, so they cannot be written in config.ini itself.
# The surface is the island colour, or the solid strip's for [bar/solid]. With
# WS_ICONS=on the workspace pills leave room for a trailing icon (see _bar_pill).
# Returns 1 (and exports nothing: config.ini falls back to plain labels) without colours.
bar_labels() {
  local ws=plain
  bar_colors
  case "${1:-islands}" in
    solid) BAR_SURFACE=${C_solid:-${C_bg_dark:-}} ;;
    *) BAR_SURFACE=${C_island:-${C_bar:-}} ;;
  esac
  [ -n "$BAR_SURFACE" ] && [ -n "${C_accent:-}" ] || return 1
  [ "${WS_ICONS:-on}" = on ] && ws=icons
  export BAR_CAP_L="$BAR_GLYPH_L" BAR_CAP_R="$BAR_GLYPH_R"
  export BAR_WS_FOCUSED BAR_WS_VISIBLE BAR_WS_URGENT BAR_WS_UNFOCUSED BAR_MODE BAR_DATE_LABEL
  # Every workspace is a 24 px chip, so the row has one even rhythm: focused in the
  # accent, visible (shown on another monitor) one step up on border, the others on
  # bg_hl with dim text (fg_dim on bg_hl and fg on border stay above 4.5:1 in every theme).
  BAR_WS_FOCUSED=$(_bar_pill "$C_accent" "${C_on_accent:-}" %name% "$ws")
  BAR_WS_VISIBLE=$(_bar_pill "${C_border:-}" "${C_fg:-}" %name% "$ws")
  BAR_WS_URGENT=$(_bar_pill "${C_urgent:-}" "${C_bg_dark:-}" %name% "$ws")
  BAR_WS_UNFOCUSED=$(_bar_pill "${C_bg_hl:-}" "${C_fg_dim:-}" %name% "$ws")
  BAR_MODE=$(_bar_pill "${C_warn:-}" "${C_bg_dark:-}" %mode%)
  # 󰥔 Tue 22 Dec  14:33 (a click shows 2026-12-22  14:33:07). The space after the icon
  # stays in the icon's run (same font and colour): see icon().
  BAR_DATE_LABEL="%{T2}%{F${C_accent2:-}}󰥔 %{T-}%{F${C_fg_dim:-}}%date%%{O9}%{T8}%{F${C_fg:-}}%time%%{T-}%{F-}"
}

# bar_mode_pill MAXCHARS: the mode pill with the hint cut to MAXCHARS (ending in …), for
# monitors too narrow for the longest hint. Needs bar_labels (the colours) first.
bar_mode_pill() {
  _bar_pill "${C_warn:-}" "${C_bg_dark:-}" "%mode:0:$1:…%"
}

# fg COLOUR TEXT: TEXT in that foreground colour (plain TEXT when the colour is unknown).
fg() {
  if [ -n "$1" ]; then printf '%%{F%s}%s%%{F-}' "$1" "$2"; else printf '%s' "$2"; fi
}

# icon GLYPH: the glyph in the icon font (font-1 = %{T2}, 13 pt) plus a space in the same
# run. Nerd Font icons are wider than their advance; polybar paints the next run's
# background over the overflow, so the space that follows an icon must be part of its
# run (same font and colour) or the icon loses its right edge.
icon() { printf '%%{T2}%s %%{T-}' "$1"; }

# usage_if_help "TEXT" ARGS...: print TEXT and exit when the first arg is -h/--help.
usage_if_help() {
  case "${2:-}" in -h | --help) printf 'usage: %s\n' "$1"; exit 0 ;; esac
}
