# spark-desktop design spec

The contract every file in this repo follows. Build agents implement against this, and
reviewers check against it. If code and spec disagree, fix the code, or update the spec
deliberately and say why.

## 1. Context (the machine)

- DGX Spark `spark-cd64`: Ubuntu 24.04 **aarch64**, NVIDIA GB10, driver 580, **Xorg with the
  proprietary `nvidia` DDX** (GNOME currently runs on Xorg here). Display manager: GDM3.
  `/etc/gdm3/Xsession` sources `~/.profile` and `~/.xprofile`, then runs the session `Exec=`.
- Monitors get swapped: currently a Dell P3424WEB 3440x1440 on output `USB-C-2`; earlier
  a Lenovo P27h-20 2560x1440 on `USB-C-2.8` (DP-MST). Both are about 110 DPI; X DPI 96,
  scale 1.0. Hotplug must just work.
- Mouse: Logitech MX Master 3S (GNOME had natural scrolling on and accel -0.65). Keyboard: US.
  IME: ibus (GNOME's input sources were mozc-jp, us; since 2026-12-22 they are us, ir
  (Persian); `IME_ENGINES=auto` follows them, §9 `spark-ime`).
- Audio: PipeWire with wireplumber (`wpctl`); default sink is the Dell monitor's USB audio.
- GPU: `nvidia-smi --query-gpu=utilization.gpu,temperature.gpu,power.draw --format=csv,noheader,nounits`
  works; `memory.*` reads N/A because memory is unified (use `free` / `/proc/meminfo` instead).
- Network: Wi-Fi `wlP9s9`. Tailscale: `tailscale0` and `tailscale status --json`. GlobalProtect
  VPN interface `gpd0` exists only while connected. `~/.local/bin/spark-vpn` with no
  arguments prints status (read-only).
- GTK theme in GNOME: `Yaru-nvidia-dark`, icons `Yaru-nvidia`, cursor `Yaru` 24, UI font
  `Ubuntu Sans 11`, color-scheme prefer-dark. Default browser `google-chrome.desktop`;
  files `org.gnome.Nautilus.desktop`; Claude desktop `com.anthropic.Claude.desktop`.
- Shell: zsh (oh-my-zsh, p10k "Midnight Powerline" prompt using 256-colour codes
  141/117/150/203, `bindkey -v`; leave the prompt alone). tmux 3.4 with the user's own
  `~/.tmux.conf`: prefix `C-a`, vi copy mode, prefix+hjkl pane moves, prefix+HJKL resize,
  v/s splits, n/p windows, and no status styling. `EDITOR=vim`: vim 9.1 (Debian's
  `vim.basic`, no clipboard) with no `~/.vimrc` and no `~/.vim`; no neovim. Fonts:
  `JetBrainsMono Nerd Font` v3.5.1 and `MesloLGS NF` in `~/.local/share/fonts`, plus Noto
  Sans CJK JP and Noto Color Emoji.
- Exact versions (also in the test image): i3 4.23, polybar 3.7.1, rofi 1.7.5, picom 10.2,
  dunst 1.9.2, alacritty 0.13.2, i3lock 2.14.1, zathura 0.5.4, copyq 7.1.0, btop 1.3.0,
  feh 3.10, maim 5.7.4, cava 0.7.4, vim 9.1 (`vim-gtk3` in the image), tmux 3.4, python3
  3.12 with python3-i3ipc 2.2.1, python3-xlib, numpy, PIL. Vendored builds (§17.2,
  `vendor/bin`): picom v13 and i3lock-color 2.13.c.5.

## 2. Hard rules

1. **Never reboot, power off, suspend, hibernate or log out on its own.** Only the
   power menu and System mode do these, after an explicit key press, and reboot, power off
   and log out always ask for confirmation. There is **no suspend option anywhere** and
   no auto-suspend (people reach this box over SSH and Tailscale).
2. **Never touch networking.** No `nmcli ... up/down/connect`, no `tailscale up/down/set/logout`,
   no `spark-vpn up/down`, no `globalprotect connect/disconnect`, and no NetworkManager
   restarts. Status is read-only: `ip link`, `tailscale status --json`, `spark-vpn` with no
   arguments. Launching `nmtui` for the user to drive is fine.
3. **No sudo** anywhere except `setup-system.sh`. That script only runs `apt-get
   update/install` with `NEEDRESTART_MODE=l`, and installs `/usr/share/xsessions/spark-i3.desktop`
   and `/usr/local/bin/spark-i3-session`. It restarts nothing and never touches GDM.
4. **User-level install is reversible.** Before replacing a file or dir, back it up to
   `$SPARK/backups/<YYYYmmdd-HHMMSS>/<same relative path>`. Make it idempotent and never
   delete user data.
5. **Never read, print or source secrets** (`~/.config/credentials`, tokens, env dumps).
6. **GNOME keeps working unchanged.** Nothing here changes the user's `mimeapps.list` or
   gsettings, except that the session borrows `color-scheme`, the one place apps look for
   light or dark, and puts it back when it ends (§20.4). Nothing is installed into
   `~/.config/autostart`. Desktop-specific
   behaviour goes in i3-only places (`i3-mimeapps.list`, `i3-portals.conf`, xsettingsd
   started by our session). The one file that reaches GNOME on purpose is the user D-Bus
   service `org.freedesktop.Notifications.service` (§8): it shadows dunst's own
   activation file and starts dunst only under i3, so GNOME keeps its notifications
   exactly as before the install.
7. Everything must work on **aarch64** and degrade gracefully when a tool or device is
   missing: no nvidia-smi, no tailscale, no ibus, no audio, no network all show a quiet
   fallback and never an error popup loop. The Docker test has none of them.

## 3. Repo layout and ownership

`$SPARK` = `${SPARK_HOME:-$HOME/spark-desktop}`. Scripts never hardcode `/home/mahan`.

```
spark-desktop/
├── README.md                     user guide (packaging)
├── spark.conf                    user settings (exists; see §5)
├── packages.txt                  apt list (exists)
├── setup-system.sh               sudo part (packaging)
├── install.sh / uninstall.sh     user-level link/unlink (packaging)
├── system/spark-i3.desktop       GDM session entry (packaging)
├── system/spark-i3-session       /usr/local/bin wrapper (packaging)
├── lib/spark.sh, lib/sparklib.py shared helpers (exist; use them)
├── themes/*.theme                palettes (exist: midnight [default], spark, catppuccin, gruvbox)
├── templates/                    theme templates (see §6; each owner writes its own)
├── bin/                          commands (spark-theme exists; others per §9)
├── config/                       app configs, linked into ~/.config (see §8)
├── cheatsheets/*.tsv             static cheatsheet pages (cheatsheet)
├── wallpapers/                   generated wallpapers (theming); README.md explains them
├── vendor/                       build.sh + Dockerfile for picom v13 and i3lock-color;
│                                 the binaries land in vendor/bin (§17.2, not committed)
├── docs/DESIGN.md                this file
└── test/                         Docker harness (test-harness)
```

Ownership (only write files you own; **read** anything). This is the v1 table; the visual
pass (§17.3) reassigned many files, and for those §17.3 is current; the third pass's
owners are in §18.5. Since then the rofi-ui
row also holds `config/rofi/launcher.rasi` (`config.rasi`'s `@theme`), `power.rasi` and
`confirm.rasi`; `config/picom/picom.conf` and `config/xsettingsd/xsettingsd.conf` are
generated (below).

| owner | files |
|---|---|
| i3-config | `config/i3/config`, `config/i3/config.d/README`, `templates/i3-theme.conf` |
| session | `bin/spark-session`, `bin/spark-autostart`, `bin/spark-input`, `bin/spark-display`, `bin/spark-hotplug`, `bin/spark-ime`, `config/systemd/user/spark-i3-session.target`, `config/xsettingsd/xsettingsd.conf`, `config/xresources/Xresources`, `config/xdg-desktop-portal/i3-portals.conf`, `config/i3-mimeapps.list` |
| helpers | `bin/spark-launch`, `bin/spark-autotile`, `bin/spark-dropdown`, `bin/spark-mark`, `bin/spark-zen`, `bin/spark-shot`, `bin/spark-lock`, `bin/spark-dnd`, `bin/spark-compositor` |
| polybar | `config/polybar/config.ini`, `config/polybar/launch.sh`, `config/polybar/scripts/*`, `templates/polybar-colors.ini` |
| rofi-ui | `config/rofi/config.rasi`, `config/rofi/spark.rasi`, `config/rofi/palette.rasi`, `config/rofi/menu.rasi`, `config/rofi/clip.rasi`, `templates/rofi-colors.rasi`, `bin/spark-palette`, `bin/spark-power`, `bin/spark-clip` |
| cheatsheet | `bin/spark-keys`, `config/rofi/keys.rasi`, `cheatsheets/*.tsv` |
| theming | `templates/{alacritty-theme.toml,dunstrc,zathura-theme,btop.theme,xresources-colors}`, `config/alacritty/alacritty.toml`, `config/picom/picom.conf`, `config/zathura/zathurarc`, `config/ranger/rc.conf`, `config/btop/btop.conf`, `bin/spark-wallpaper`, `bin/spark-wallpaper-gen.py` |
| packaging | `README.md`, `install.sh`, `uninstall.sh`, `setup-system.sh`, `system/*` |
| test-harness | `test/*` (except `test/Dockerfile`, which exists) |

Generated files (`config/i3/theme.conf`, `config/polybar/colors.ini`, `config/rofi/colors.rasi`,
`config/alacritty/theme.toml`, `config/dunst/dunstrc`, `config/zathura/theme`,
`config/btop/themes/spark.theme`, `config/xresources/colors`, `config/picom/picom.conf`,
`config/xsettingsd/xsettingsd.conf`, `config/cava/config`, `config/vim/colors/spark.vim`,
`config/tmux/spark-theme.conf`) are written only by `bin/spark-theme render`. Never
hand-edit them; `.gitignore` lists them.

## 4. Conventions

- **Bash scripts:** `#!/usr/bin/env bash`, then
  `SPARK="${SPARK_HOME:-$HOME/spark-desktop}"` and `. "$SPARK/lib/spark.sh"`. Use `set -u`
  and `-o pipefail` where it helps, but avoid `set -e` in long-running or i3-invoked
  scripts. They must pass `shellcheck` (warnings fixed or disabled with a reason). Add a
  `-h/--help` usage line.
- **Python scripts:** `#!/usr/bin/python3` (system Python plus apt modules only; never the
  uv venv), stdlib plus `i3ipc` and `Xlib` where needed. Import `sparklib` as its docstring
  shows. Must `py_compile`.
- Every `bin/` file is executable (`chmod +x`). No file extension, except
  `spark-wallpaper-gen.py`.
- i3 runs commands through `/bin/sh -c`. In the i3 config use `$bin/<script>`, where
  `set $bin ~/spark-desktop/bin`, and always `exec --no-startup-id`.
- Long-running helpers are single-instance via `spark_single_instance NAME` (bash) or an
  `fcntl.flock` on `$SPARK_RUN/NAME.lock` (python).
- Logs go to `$SPARK_STATE` (`~/.local/state/spark-desktop/`): `spark_log` / `sparklib.log`,
  or a per-daemon log file there.
- User-facing errors go through `notify-send -a spark-desktop` (helpers `spark_notify` /
  `sparklib.notify`). Notify at most once per failure; never loop.
- Running things from menus: rofi grabs the keyboard, so anything launched from a rofi
  selection goes through `spark_defer` / `sparklib.defer`.
- Terminals: `spark_term [--float] [--hold] [--title T] [--cwd DIR] -- CMD...` (bash) or
  `sparklib.term_cmd(...)` (python). Floating tool windows use instance/class `spark-float`,
  and the dropdown uses `spark-dropdown`.
- **Fonts:** UI and terminal use `JetBrainsMono Nerd Font` (bar/menu text Medium, icons
  from the same font), with `Noto Sans CJK JP` as fallback in the bar and menus (needed
  for あ). Sizes: terminal 12, polybar text 11 and icons 13, rofi 12, dunst 11, i3 tab
  titles 11.
- **Visual language:** dark, calm, one accent. Radii (v2, §17.1): windows 12, bar islands
  fully round (32 px tall, radius 16), rofi 16, dunst 12. Borders 2 px. Gaps inner 10,
  outer 6. Accent only for focus, the active workspace, selection and the prompt icon.
  `urgent` for alerts, `muted` for inactive and hints (secondary text that must be read
  uses `fg_dim` or 72 % of the text colour, ≥ 4.5:1). Soft shadows, and a faint accent glow
  around the focused window. Icons are Nerd Font glyphs tinted `accent2` or `fg_dim`, and
  labels use `fg`; where a menu or a notification needs an image icon, spark-desktop's own
  rows and cards use such a glyph drawn into a PNG (`sparklib.glyph_png`), not a
  full-colour icon theme.

## 5. Settings: `spark.conf`

Keys (defaults in `lib/spark.sh` / `sparklib.DEFAULTS`): `THEME`, `WALLPAPER` (auto|path),
`COMPOSITOR` (on|off), `CAPS` (esc-ctrl|esc|ctrl|off), `KEY_REPEAT` ("delay rate"),
`MOUSE_NATURAL_SCROLL` (on|off), `MOUSE_ACCEL` (-1..1), `CENTER_SINGLE` (0..1, 0=off),
`GAPS_INNER`, `GAPS_OUTER`, `IDLE_LOCK` (s, 0=never), `DPMS_OFF` (s, 0=never; for both,
only `0` means never: any other value that is not a number of seconds falls back to 300 /
600, is logged and notified once), `IME_ENGINES` (`auto`, the default: GNOME's input
sources; or space-separated ibus engines),
`TERMINAL_CMD`, `DISPLAY_CMD` (custom xrandr command, empty=auto), `SCREENSHOT_DIR`.
Added by the visual pass (§17):
- `ANIMATIONS` (on|off, default on): picom v13's motion. `spark-compositor animations
  [on|off|toggle]` saves and applies it; off leaves only quick fades. Needs the vendored
  picom (the apt picom 10 has no animations).
- `LOCK_STYLE` (wallpaper|blur|pixel, default wallpaper since §18): the lock screen's
  background. Read at every lock; unknown values mean wallpaper; wallpaper falls back to
  blur without `lock.png`.
- `WS_ICONS` (on|off, default on): app icons in the workspace names (`spark-wsnames`).
- `WALLPAPER_STYLE` (theme|aurora|dunes|waves|nebula|contours, default theme): `theme` means
  the theme's own `wallpaper_style` (or its picture); `spark-wallpaper style|pick` write it.
Added by the fourth pass (§19):
- `MOD` (super|alt, default super, any case): the key that drives the desktop, i3's `$mod`.
  `alt` makes Alt `$mod` and Super `$alt`, and every key the desktop shows follows. Anything
  else means super and is logged (`spark_mod_apply`). It applies at the next i3 reload,
  restart or login (§19.1). The window screenshot stays `Super+PrtSc` either way.

Added by the fifth pass (§20):
- `APPEARANCE` (dark|light|auto, default dark, any case): which version of THEME shows. `auto`
  is light while DAYLIGHT says it is day. Anything else means dark and is logged (`sync`).
- `DAYLIGHT` (sun|LAT,LON|HH:MM-HH:MM, default sun): when `auto` is light. Anything else, and
  `sun` in a time zone without a city, means 07:00-19:00.

Read with bash `. lib/spark.sh` (variables appear) or `sparklib.load_conf()`. Persist toggles
with `spark_conf_set KEY VALUE` / `sparklib.conf_set`.

## 6. Themes and templates

`themes/NAME.theme` holds `key=value` lines. Keys: `name`, `wallpaper_style`, `bg`, `bg_dark`,
`bg_alt`, `bg_hl`, `border`, `fg`, `fg_dim`, `muted`, `accent`, `accent2`, `on_accent`, `urgent`,
`warn`, `ok`, `info`, `color0`…`color15`, `cursor`, `cursor_text`, `selection_bg`, `selection_fg`.
Since v2 also the string keys `gtk_theme` and `icon_theme`: the installed Yaru accent variant
nearest the accent (hue distance plus 200 × chroma difference; GTK uses the `-dark` variant,
icons the plain one; derived from the accent when a theme lacks them), and the optional
`wallpaper` (an absolute path; themes made from a picture set it, with
`wallpaper_style=image`). Default styles: midnight aurora, spark contours, catppuccin nebula,
gruvbox dunes. Bash: `spark_theme_load [NAME]` sets `T_<key>`. Python: `sparklib.load_theme()`.

Template placeholders (rendered by `bin/spark-theme`):
`{{key}}` → `#rrggbb`; `{{key.hex}}` → `rrggbb`; `{{key.rgb}}` → `r,g,b`;
`{{key.argb:AA}}` → `#AArrggbb` (polybar); `{{key.rgba:AA}}` → `#rrggbbAA` (rofi/dunst);
`{{theme}}` = theme id, `{{name}}` = display name; string keys (`{{gtk_theme}}`) render as
they are. Unknown keys are a hard error. `derived()` adds a few values that differ between a
light and a dark theme (`{{mode}}`, `{{papirus}}`, `{{shadow_opacity}}`, `{{soft}}`,
`{{fg_soft}}`, `{{twin_bg}}`, `{{island}}`, `{{indexed_colors}}`; its docstring has the list).
`themes/NAME-light.theme` is the light version of NAME (§20.1); `THEME` always names NAME.
Each template starts with a comment, in its own syntax, saying it is generated from
`templates/<file>` and should not be edited. `bin/spark-theme check` validates all themes.

Registry (template → generated file):

| template | generated | consumed by |
|---|---|---|
| `i3-theme.conf` | `config/i3/theme.conf` | `include` in i3 config |
| `polybar-colors.ini` | `config/polybar/colors.ini` | `include-file` in polybar config |
| `rofi-colors.rasi` | `config/rofi/colors.rasi` | `@import` in `spark.rasi` |
| `alacritty-theme.toml` | `config/alacritty/theme.toml` | `import` in alacritty.toml |
| `dunstrc` | `config/dunst/dunstrc` | the whole dunst config, rendered |
| `zathura-theme` | `config/zathura/theme` | `include theme` in zathurarc |
| `btop.theme` | `config/btop/themes/spark.theme` | `color_theme` in btop.conf |
| `xresources-colors` | `config/xresources/colors` | `xrdb -nocpp -merge` (nsxiv, xterm, …) |
| `picom.conf` | `config/picom/picom.conf` | the vendored picom v13 (through spark-compositor's runtime config) |
| `xsettingsd.conf` | `config/xsettingsd/xsettingsd.conf` | xsettingsd (GTK theme, icons, fonts) |
| `cava` | `config/cava/config` | cava (`~/.config/cava`) |
| `vim-colors.vim` | `config/vim/colors/spark.vim` | `colorscheme spark` in `config/vim/vimrc` (§18) |
| `tmux-theme.conf` | `config/tmux/spark-theme.conf` | the `source-file` line install.sh adds to `~/.tmux.conf` (§18) |

The vim scheme mixes the few shades a theme lacks (a comment grey, the selection tint, diff
backgrounds) at load time, in compiled Vim9 functions, with the contrast floors of §17.1
enforced (body 7:1, syntax and secondary text 4.5:1, also on the cursor line).

`config/rofi/colors.rasi` must define these variables (and no others), which `spark.rasi`,
`keys.rasi` and every other menu rely on:
`bg, bg-dark, bg-alt, bg-hl, border-col, fg, fg-dim, muted, accent, accent2, on-accent,
urgent, warn, ok, info, bg-trans` (bg-trans = `{{bg.rgba:f2}}`), plus the v2 menu-family
tokens (§17.4): `accent-soft` = `{{accent.rgba:29}}` (selection fill), `fg-soft` =
`{{fg.rgba:b8}}` (secondary text), and the linear gradients `bg-sheen` (a window's top light),
`panel-fallback`, `panel-glow`, `panel-scrim` (the launcher's image panel). rofi 1.7.5 rejects
`@variables` inside `linear-gradient()`, so every gradient lives in the template. The file also
ends with a small `configuration { }` block, for the two options that depend on light or dark:
`icon-theme` and the alpha of the secondary text in `window-format`. (Every menu imports the
file last, and rofi keeps the last value it reads.)

`spark-theme apply NAME` re-renders, sets THEME, draws the notification glyphs
(`sparklib.render_notify_icons`, also run by `render`), re-sources the tmux theme in a
running tmux (`tmux -N source-file -q`, only while the user's tmux config still sources
it; never starts a server; needs no X), then reloads i3, polybar (`launch.sh`), dunst,
xrdb, xsettingsd (SIGHUP), picom (`spark-compositor reload`, if it runs), a running cava
(SIGUSR2), running zathuras (`SourceConfig` on D-Bus) and the wallpaper (`spark-wallpaper
set`). btop 1.3 cannot re-read a theme (SIGUSR2 would end it): it follows on its next start. Alacritty live-reloads its import and
running vims check the scheme's mtime every 2 s (and on FocusGained). The live reload
happens only on a display i3 runs (`i3 --get-socketpath`): elsewhere (a GNOME terminal,
SSH) apply renders, sets THEME and says so, starting no bar or picom. When `i3-msg reload`
succeeds and spark-autostart's reload watcher holds `reload-watch.lock`, the bar,
wallpaper, xrdb and xsettingsd are left to the watcher's re-apply (one bar relaunch, not
two). dunst 1.9.2 has no `dunstctl reload` and SIGHUP ends it, so dunst restarts with
do-not-disturb restored; while DND holds back notifications it keeps its old colours
instead (the history is lost on a restart). `render` and `apply` run `validate` first and
write nothing for a theme with a missing or malformed colour.
`spark-theme check [--verbose]` fails on a missing or malformed colour or a
template error, and warns on missing `name`/`wallpaper_style`/`gtk_theme`/`icon_theme`, GTK
or icon themes that are not installed, a missing `wallpaper` file, and contrast below
fg/bg 7, fg_dim/bg 4.5, accent/bg 3, on_accent/accent 4.5.

## 7. Keymap (canonical; the i3 config implements exactly this)

`$mod` = Mod4 (Super), `$alt` = Mod1; with `MOD=alt` (§19) `$mod` = Mod1 and `$alt` = Mod4.
The config takes both from X resources (`set_from_resource $mod spark.mod Mod4`, `$alt`
alike). Category order below = section order in the config
(which is the cheatsheet order). Each row is one cheatsheet entry. Rows listing two keys
(`h / ←`) are one annotation followed by both `bindsym` lines.

**Essentials**
| key | i3 command | description |
|---|---|---|
| `$mod+Return` | `exec --no-startup-id $bin/spark-launch terminal` | Open a terminal |
| `$mod+Shift+Return` | `exec --no-startup-id $bin/spark-launch terminal-here` | Terminal in the focused window's directory |
| `$mod+grave` | `exec --no-startup-id $bin/spark-dropdown` | Toggle the dropdown terminal |
| `$mod+slash` | `exec --no-startup-id $bin/spark-keys` | Keybinding cheatsheet (searchable) |
| `$mod+semicolon` / `$mod+Shift+semicolon` | `exec --no-startup-id $bin/spark-palette` | Command palette (like vim's `:`) |
| `$mod+d` | `exec --no-startup-id rofi -show drun` | App launcher |
| `$mod+Shift+d` | `exec --no-startup-id rofi -show run` | Run a command |
| `$mod+w` | `exec --no-startup-id rofi -show window` | Switch to any window |
| `$mod+Shift+w` | `exec --no-startup-id $bin/spark-wallpaper pick` | Pick a wallpaper (a preview of every style) |
| `$mod+q` | `kill` | Close window (like `:q`) |
| `$mod+Shift+q` | `exec --no-startup-id $bin/spark-launch force-kill` | Force-kill the window's process |

**Focus**
| `$mod+h` / `$mod+Left` | `focus left` | Focus left |
| `$mod+j` / `$mod+Down` | `focus down` | Focus down |
| `$mod+k` / `$mod+Up` | `focus up` | Focus up |
| `$mod+l` / `$mod+Right` | `focus right` | Focus right |
| `$mod+a` | `focus parent` | Focus parent container |
| `$mod+Shift+a` | `focus child` | Focus child container |
| `$mod+u` | `[urgent=latest] focus` | Jump to urgent window |
| `$mod+Ctrl+space` | `focus mode_toggle` | Toggle focus tiling ↔ floating |
| `$mod+comma` | `focus output left` | Focus monitor to the left |
| `$mod+period` | `focus output right` | Focus monitor to the right |

**Move**
| `$mod+Shift+h` / `$mod+Shift+Left` | `move left` | Move window left |
| `$mod+Shift+j` / `$mod+Shift+Down` | `move down` | Move window down |
| `$mod+Shift+k` / `$mod+Shift+Up` | `move up` | Move window up |
| `$mod+Shift+l` / `$mod+Shift+Right` | `move right` | Move window right |
| `$mod+Shift+comma` | `move workspace to output left` | Move workspace to monitor left |
| `$mod+Shift+period` | `move workspace to output right` | Move workspace to monitor right |

**Resize**
| `$mod+Ctrl+h` | `resize shrink width 40 px or 4 ppt` | Narrower |
| `$mod+Ctrl+l` | `resize grow width 40 px or 4 ppt` | Wider |
| `$mod+Ctrl+k` | `resize shrink height 40 px or 4 ppt` | Shorter |
| `$mod+Ctrl+j` | `resize grow height 40 px or 4 ppt` | Taller |
| `$mod+r` | `mode "$mode_resize"` | Resize mode |

**Layout** (the three split keys also send `exec --no-startup-id i3-msg -t send_tick
spark:split`, so spark-autotile keeps the chosen split until a window opens there; §9)
| `$mod+v` | `split h; exec … spark:split` | Split side by side (next window opens right, like `:vsplit`) |
| `$mod+s` | `split v; exec … spark:split` | Split stacked (next window opens below, like `:split`) |
| `$mod+e` | `layout toggle split; exec … spark:split` | Toggle split direction |
| `$mod+t` | `layout tabbed` | Tabbed layout |
| `$mod+Shift+t` | `layout stacking` | Stacked layout |
| `$mod+f` | `fullscreen toggle` | Fullscreen |
| `$mod+Shift+space` | `floating toggle` | Toggle floating |
| `$mod+p` | `sticky toggle` | Pin floating window on every workspace |
| `$mod+backslash` | `exec --no-startup-id $bin/spark-autotile --toggle-center` | Toggle centring of a lone window (ultrawide) |
| `$mod+z` | `exec --no-startup-id $bin/spark-zen` | Zen mode (hide bar, no gaps) |
| `$mod+b` | `exec --no-startup-id polybar-msg cmd toggle` | Toggle the bar |
| `$mod+g` | `mode "$mode_gaps"` | Gaps mode |

**Workspaces**
| `$mod+1`…`$mod+0` | `workspace number 1`…`10` | Go to workspace N |
| `$mod+Shift+1`…`0` | `move container to workspace number N` | Send window to workspace N |
| `$mod+Ctrl+1`…`0` | `move container to workspace number N; workspace number N` | Send window to workspace N and follow |
| `$mod+Tab` | `workspace back_and_forth` | Previous workspace (like `Ctrl-^`) |
| `$mod+bracketright` | `workspace next_on_output` | Next workspace (like `]b`) |
| `$mod+bracketleft` | `workspace prev_on_output` | Previous workspace (like `[b`) |
| `$mod+Shift+bracketright` | `move container to workspace next_on_output; workspace next_on_output` | Carry window to next workspace |
| `$mod+Shift+bracketleft` | `move container to workspace prev_on_output; workspace prev_on_output` | Carry window to previous workspace |

**Marks**, then **Scratchpad** (single-topic categories since §18, so a search for a
category word never lands on an unrelated first row)
| `$mod+m` | `exec --no-startup-id $bin/spark-mark set` | Mark window with a letter (like `m{a-z}`) |
| `$mod+apostrophe` | `exec --no-startup-id $bin/spark-mark goto` | Jump to a mark (like `'{a-z}`) |
| `$mod+Shift+m` | `exec --no-startup-id $bin/spark-mark swap` | Swap window with a mark |
| `$mod+minus` | `scratchpad show` | Show or cycle the scratchpad |
| `$mod+Shift+minus` | `move scratchpad` | Send window to the scratchpad |

**Clipboard**, then **Screenshots**. Bind screenshot keys with `bindsym --release`.
| `$mod+c` | `exec --no-startup-id $bin/spark-clip` | Clipboard history (registers) |
| `Print` | `exec --no-startup-id $bin/spark-shot full` | Screenshot the screen (file + clipboard) |
| `Shift+Print` | `exec --no-startup-id $bin/spark-shot region` | Screenshot a region |
| `Mod4+Print` | `exec --no-startup-id $bin/spark-shot window` | Screenshot the focused window (Super whatever `MOD` says: Alt+PrtSc is the kernel's SysRq chord, §19.1) |
| `$mod+y` | `exec --no-startup-id $bin/spark-shot region --clip` | Yank a region to the clipboard |
| `$mod+Shift+y` | `exec --no-startup-id $bin/spark-shot window --clip` | Yank the window to the clipboard |

**Notifications**
| `$mod+n` | `exec --no-startup-id dunstctl close` | Dismiss notification |
| `$mod+Shift+n` | `exec --no-startup-id dunstctl close-all` | Dismiss all |
| `$mod+Ctrl+n` | `exec --no-startup-id dunstctl history-pop` | Bring back the last notification |
| `$mod+$alt+n` | `exec --no-startup-id $bin/spark-dnd toggle` | Toggle do-not-disturb |

**Input**, then **Media** (the volume keys go through `spark-osd`, which runs the wpctl
command and then shows the level as a card; §9)
| `$mod+space` | `exec --no-startup-id $bin/spark-ime toggle` | Switch input method (EN ↔ your second input source) |
| `XF86AudioRaiseVolume` / `$mod+F12` | `exec --no-startup-id $bin/spark-osd volume up` | Volume up (shows the level) |
| `XF86AudioLowerVolume` / `$mod+F11` | `exec --no-startup-id $bin/spark-osd volume down` | Volume down |
| `XF86AudioMute` / `$mod+F10` | `exec --no-startup-id $bin/spark-osd volume mute` | Mute |
| `XF86AudioMicMute` | `exec --no-startup-id $bin/spark-osd volume mic-mute` | Mute microphone |
| `XF86AudioPlay` | `exec --no-startup-id playerctl play-pause` | Play/pause |
| `XF86AudioNext` | `exec --no-startup-id playerctl next` | Next track |
| `XF86AudioPrev` | `exec --no-startup-id playerctl previous` | Previous track |

**Session** (`$mod+Shift+x` sits before `$mod+x`, so a search for "lock" runs the lock,
not System mode)
| `$mod+o` | `mode "$mode_open"` | Open mode: launch an app with one key |
| `$mod+Shift+x` | `exec --no-startup-id $bin/spark-lock` | Lock the screen now |
| `$mod+x` | `mode "$mode_system"` | System mode: lock / log out / light or dark / main key / reboot / power off |
| `$mod+Shift+p` | `exec --no-startup-id $bin/spark-display auto` | Re-detect monitors |
| `$mod+Shift+c` | `reload` | Reload i3 config |
| `$mod+Shift+r` | `restart` | Restart i3 in place (keeps windows) |
| `$mod+Shift+Escape` | `exec --no-startup-id $bin/spark-compositor off` | Compositor off (black or frozen screen; needs no menu) |
| `XF86PowerOff` | `exec --no-startup-id $bin/spark-power poweroff` | Power button: power off (asks first; spark-session holds logind's power-key inhibitor) |

**Modes** (the mode name is the hint shown in the bar, plain text, no markup; every mode
also exits on `Escape`, `Return` and `Ctrl+bracketleft`):
- `$mode_resize` = `RESIZE  h/l narrower/wider · k/j shorter/taller · shift ×5 · esc done`:
  `h` shrink width 10 px or 2 ppt, `l` grow width, `k` shrink height, `j` grow height (and
  the arrow keys), `Shift+h/j/k/l` at 50 px or 10 ppt.
- `$mode_gaps` = `GAPS  k/j inner +/- · l/h outer +/- · 0 reset · shift+0 none · esc done`:
  `k`/`j` `gaps inner current plus/minus 4`, `l`/`h` `gaps outer current plus/minus 4`,
  `0` `gaps inner current set 10; gaps outer current set 6; exec --no-startup-id i3-msg -t
  send_tick spark:center` (the tick centres a lone window on the ultrawide again),
  `Shift+0` set both to 0.
- `$mode_open` = `OPEN  t term · b browser · f files · F file GUI · e editor · m monitor · g gpu · c claude · d dashboard · s settings · a audio · n network · v cava · V vpn · i fetch`:
  each runs `exec --no-startup-id $bin/spark-launch <target>; mode "default"` with targets
  `terminal, browser, files, files-gui (Shift+f), editor, monitor, gpu, claude, dashboard,
  settings, audio, network, visualizer (v), vpn-status (Shift+v), fetch (i)`.
- `$mode_system` = `SYSTEM  l lock · e log out · d light/dark · m super/alt · shift+r reboot · shift+s power off · esc cancel`:
  `l` → `spark-lock`, `e` → `spark-power logout`, `d` → `spark-theme toggle` (§20),
  `m` → `spark-input mod-toggle` (§19.5), `Shift+r` → `spark-power reboot`,
  `Shift+s` → `spark-power poweroff` (spark-power confirms), each then `mode "default"`.

Mouse: `floating_modifier $mod`, `tiling_drag modifier titlebar`.

### Cheatsheet annotations (grammar parsed by `spark-keys`)

- `#: Category | Description` or `#: Category | Description | extra search words`, on the
  line directly above a `bindsym`/`bindcode` run. A **run** is a block of consecutive
  bind lines with no blank or comment lines between them. The annotation covers the
  whole run. A run of more than one binding becomes a single row. Keys that differ only
  in a trailing digit show as a range (`Super+1…0`); otherwise they are joined with
  ` / `. The row is executable only if every command in the run is identical.
- `#:mode Label` on the line directly above `mode "$mode_x" {` names that mode. Its
  bindings appear under the category "Label mode", and their keys show the full sequence,
  e.g. `Super+R ▸ H`.
- `#:hide` hides the following run. Unannotated bindings land in the category "Other"
  with the raw command as their description.
- `set $var value` variables, `set_from_resource` (the resources `spark.mod` and
  `spark.alt` take the values `MOD` gives them, others their fallback), `include` (glob, `~`,
  variables, paths relative to the including file) and `\` line continuations are all
  resolved.
- Key display: Mod4 → `Super`, Mod1 → `Alt` (`$mod` is whichever `MOD` makes it, and leads:
  `$mod`, Ctrl, `$alt`), Control/Ctrl → `Ctrl`, Shift →
  `Shift`, letters in upper case, `Return` → `Enter`, `Escape` → `Esc`, `grave` → `` ` ``,
  `slash` → `/`, `semicolon` → `;`, `apostrophe` → `'`, `minus` → `-`, `backslash` → `\`,
  `bracketleft`/`bracketright` → `[`/`]`, `comma`/`period` → `,`/`.`, `space` → `Space`,
  arrows → `← ↓ ↑ →`, `Print` → `PrtSc`, `XF86Audio*` → `Vol+`, `Vol−`, `Mute`,
  `Mic mute`, `Play`, `Next`, `Prev`. `Shift` plus a US-shifted symbol shows the shifted
  character (`Shift+semicolon` → `:`).

## 8. Config files and links

`install.sh` creates these links (backing up whatever was there):

| link | → repo path | kind |
|---|---|---|
| `~/.config/i3` | `config/i3` | dir |
| `~/.config/polybar` | `config/polybar` | dir |
| `~/.config/rofi` | `config/rofi` | dir |
| `~/.config/picom` | `config/picom` | dir |
| `~/.config/dunst` | `config/dunst` | dir |
| `~/.config/alacritty` | `config/alacritty` | dir |
| `~/.config/zathura` | `config/zathura` | dir |
| `~/.config/ranger` | `config/ranger` | dir |
| `~/.config/xsettingsd` | `config/xsettingsd` | dir |
| `~/.config/cava` | `config/cava` | dir (holds only the generated `config`) |
| `~/.config/btop/themes/spark.theme` | `config/btop/themes/spark.theme` | file |
| `~/.config/xdg-desktop-portal/i3-portals.conf` | `config/xdg-desktop-portal/i3-portals.conf` | file |
| `~/.config/i3-mimeapps.list` | `config/i3-mimeapps.list` | file |
| `~/.config/systemd/user/spark-i3-session.target` | `config/systemd/user/spark-i3-session.target` | file |
| `~/.local/share/dbus-1/services/org.freedesktop.Notifications.service` | `config/dbus/org.freedesktop.Notifications.service` | file (shadows dunst's own activation file: `Exec` runs dunst only when `XDG_CURRENT_DESKTOP` contains i3, else exits 1 at once). dbus-daemon only watches the folders it saw at its last reload, and a new link is no close-write, so install.sh (on every run) and uninstall.sh then call `org.freedesktop.DBus.ReloadConfig` on the session bus (`dbus-send`, DISPLAY unset; dbus.service's own reload), and say if the bus did not answer |

Then the editor (§18), outside `SPARK_LINKS`: `~/.vimrc` → `config/vim/vimrc` only when
neither `~/.vimrc` nor `~/.vim/vimrc` exists (a user's vimrc is never backed up, moved or
replaced; install.sh prints a one-line `source ~/spark-desktop/config/vim/vimrc` hint), and
one marked line at the end of `~/.tmux.conf` (or the XDG `tmux/tmux.conf` when only that
exists), after a content copy of the file into the run's backup folder:

```
source-file -q ~/spark-desktop/config/tmux/spark-theme.conf  # spark-desktop theme (remove this line to opt out)
```

A file that already mentions the theme is left alone, and so is one that is not a regular
file or is a link to nothing (writing through it would create the link's target);
the mark file `~/.local/state/spark-desktop/tmux-theme-line`
(`added|added-newline:<old size>|created PATH`) keeps a deleted line deleted on later runs.
uninstall.sh removes exactly that line, byte for byte (`LC_ALL=C grep -a`: a NUL or a
non-UTF-8 byte must not make grep drop lines; it refuses, with a warning, unless exactly
the theme lines are gone), takes off the newline install.sh added after a last line that
had none (`added-newline`, when the rest is still the old size), removes a `~/.tmux.conf`
install.sh created for the line alone (never a link) and the mark.

`~/.config/btop/btop.conf` is **copied** from `config/btop/btop.conf` only if missing,
because btop rewrites it on exit. Xresources are not linked: `spark-autostart` merges
`config/xresources/Xresources` and `config/xresources/colors` with `xrdb -nocpp -merge`.
Generated directories (`config/dunst`, `config/cava`) exist once `spark-theme render` ran,
which install.sh does before linking. Caches live in `${XDG_CACHE_HOME:-~/.cache}/spark-desktop/`
(`panel.png`, `lock.png`, wallpaper previews in `thumbs/`, theme cards in `swatches/`) and are
never linked or backed up.

## 9. Commands (`bin/`): interfaces

All of them take `-h`. Behaviour must match, because other files call them.

- `spark-session`: X session entry (started by `/usr/local/bin/spark-i3-session`). Exports
  `SPARK_SESSION=1`, `XDG_CURRENT_DESKTOP=i3`, `XDG_SESSION_DESKTOP=i3`, `DESKTOP_SESSION=i3`,
  `TERMINAL=alacritty`, `_JAVA_AWT_WM_NONREPARENTING=1`, and prepends `$SPARK/bin` to PATH. If
  `ibus-daemon` exists it also exports `GTK_IM_MODULE=ibus QT_IM_MODULE=ibus
  XMODIFIERS=@im=ibus SDL_IM_MODULE=ibus`. It runs
  `dbus-update-activation-environment --systemd` for the display, session and IME vars
  (**not** PATH), stops stale portals from a previous GNOME login with
  `systemctl --user stop xdg-desktop-portal.service xdg-desktop-portal-gnome.service
  xdg-desktop-portal-gtk.service`, and starts `spark-i3-session.target`. For the session it
  holds `systemd-inhibit --what=handle-power-key --mode=block` (logind's `HandlePowerKey`
  is `poweroff` here, and GNOME's gsd-media-keys is what normally holds that lock), so the
  power button reaches i3, which asks first (§7). Before i3 starts it merges
  `config/xresources/Xresources` and `colors`, then `MOD`'s resources (`spark_mod_apply`,
  §19), so i3's first load already has its modifier. It then runs `i3` (not exec), logging to
  `$SPARK_STATE/i3.log`, and on exit stops the target and the inhibitor. It degrades to
  plain `exec i3` if anything is missing.
- `spark-autostart`: run by i3 via `exec_always`. First run in an i3 instance (marker
  `$SPARK_RUN/started-<basename of $I3SOCK>`) does the full start; later runs (reload or
  restart) only re-apply. Full order: `spark-display auto` → xrdb merges → xsettingsd (the
  rendered `~/.config/xsettingsd/xsettingsd.conf`) → `spark-input apply` → `spark-wallpaper
  set` → xset/xss-lock (`xset s $IDLE_LOCK 15`, dpms `$DPMS_OFF`, `xss-lock -n
  "$bin/spark-lock --notify" -- "$bin/spark-lock"`; before picom, so locking never waits
  on or depends on the compositor) → `spark-compositor start` under `timeout 40` (the
  vendored picom v13, else the apt picom; a no-op with `COMPOSITOR=off`) → dunst →
  `config/polybar/launch.sh` → polkit agent
  (`/usr/lib/policykit-1-gnome/polkit-gnome-authentication-agent-1`) → `spark-ime start` →
  copyq server (`copyq --start-server hide`, and its config via `copyq config`, including
  vi navigation and `disable_tray true`: CopyQ stays out of the tray, and since that
  option only applies at a server start, the server restarts once when the config
  changed; `hide_main_window true` keeps a tray-less CopyQ from mapping its window at a
  server start (`hide` alone does not) and makes Esc and `close_on_unfocus` hide it, where
  "minimize" would leave it on screen under i3) → `dex --autostart
  --environment i3` → `spark-autotile`, `spark-hotplug` and (with `WS_ICONS=on`)
  `spark-wsnames` daemons → `spark-theme sync` (light or dark, §20.4) → a one-time welcome card (the three keys in the accent, padded
  to one column, category `x-spark.plain`, no icon) recorded under `$SPARK_STATE`. A full
  start also clears the `picom-*.crashed` markers. The xrdb step also runs `spark_mod_apply`
  (§19): when `MOD`'s resources had to change (MOD edited since, or a plain-i3 login), i3
  loaded the old ones, so it reloads i3 once. Re-apply runs `spark-input apply`, the
  xrdb merges, the idle lock, `spark-wallpaper set`, `spark-compositor start` and
  `launch.sh`, and restarts daemons that died (launch.sh also starts `spark-wsnames`, or
  runs `spark-wsnames --restore` with `WS_ICONS=off`). The reload watcher reads i3's
  events with a 60 s timeout and, after each quiet minute, runs `spark-autostart
  --idle-guard`, which restarts xss-lock if it died. If
  `SPARK_SESSION` is unset (plain "i3" chosen at login) the first run also does the
  dbus/systemd env import itself. Every step is skipped quietly when its binary is
  missing, and each runs at most once. **i3 4.23 re-runs `exec_always` on `restart` but not
  on `reload`**, so the first run also starts `spark-autostart --watch-reload`, a
  single-instance IPC watcher that runs the re-apply on every reload (Super+Shift+c).
- `spark-input [apply|caps MODE|caps-reapply|caps-toggle|mod [KEY]|mod-toggle|status]`: `xset r rate
  $KEY_REPEAT`. CAPS: `esc-ctrl` → `setxkbmap -option '' -option caps:ctrl_modifier` +
  `xcape -e 'Caps_Lock=Escape'` (restart xcape); `esc` → `caps:escape`; `ctrl` →
  `ctrl:nocaps`; `off` → clear and kill xcape. Mouse: for every pointer with libinput props
  set natural scrolling (`MOUSE_NATURAL_SCROLL`) and accel speed (`MOUSE_ACCEL`).
  `caps-reapply` is used after ibus engine switches. `caps-toggle` flips esc-ctrl ↔ off and
  persists it. Before any mode other than `off`, a Caps Lock left locked is released first
  (stop xcape, clear the options, one `xdotool key Caps_Lock`): the remapped key could no
  longer unlock it. `mod` prints the main key; `mod super|alt|toggle` and `mod-toggle`
  switch it (§19.5).
- `spark-display [auto|status]`: if `DISPLAY_CMD` is set, run it. Otherwise lay out all
  connected outputs at their preferred mode (the `+` mode in `xrandr --query`) left to
  right; the primary is the current primary if it is still connected, else the largest.
  Disconnected outputs that still have a mode are turned off. Apply only when the result
  differs from the current layout (no flicker, no event loops), then relaunch polybar and
  re-set the wallpaper. Parse logic is testable on captured `xrandr` text
  (`SPARK_XRANDR_FIXTURE=file`).
- `spark-hotplug`: python3-xlib daemon. Selects RandR screen/output change events on the
  root window, debounces them (1.5 s) and runs `spark-display auto`. Single instance.
- `spark-daylight`: python3 daemon that switches light and dark by the clock while
  APPEARANCE=auto, and gives GNOME its `color-scheme` back when i3 ends (§20.3). Started by
  spark-theme when there is something to do. Single instance.
- `spark-ime [toggle|status|start|engines]`: `start` runs `ibus-daemon -drxR` if it exists
  and is not running, then selects the first engine. The engines are `IME_ENGINES`; with
  `auto` (the default) GNOME's input sources, read with `gsettings get
  org.gnome.desktop.input-sources sources` (never written): `('ibus', ID)` is ID, `('xkb',
  'L+V')` the `xkb:L:V:<lang>` engine of `/usr/share/ibus/component/simple.xml` (else
  `ibus list-engine`), e.g. ir → `xkb:ir::fas`; nothing usable → `xkb:us::eng`. `engines`
  prints them. `toggle` cycles `ibus engine` through them. After each switch: for an XKB
  engine whose layout is not us, wait up to 1.5 s for ibus's panel to set its layout
  (it makes that layout group 1, "ir" or "ir,us", and i3 resolves `bindsym` keysyms in
  group 1, so Super+letter/digit bindings would die), then `setxkbmap -layout us,L
  -variant ,V`; then `spark-input caps-reapply`; then, with two groups, lock the engine's
  (XkbLockGroup via python3 ctypes on libX11: 1 for that layout, 0 otherwise); then
  `spark_polybar_hook ime`. `status` prints `EN` for `xkb:us*`, `あ` for mozc/anthy/kkc,
  otherwise the engine id upper-cased and shortened (`IR`), or nothing when ibus is not
  running. Switching to mozc while `~/.config/mozc/ibus_config.textproto` (read only,
  never edited) lacks `active_on_launch: True` notifies once per login that mozc starts in
  direct input and how to change that. `start` and `toggle` refuse when i3 does not run
  the display (`spark_on_i3`, below at `spark-compositor`), unless `--force`.
- `spark-launch TARGET [ARGS]`: targets `terminal`, `terminal-here` (cwd of the focused
  window's deepest child process, else `$HOME`), `browser [URL]` (default browser via
  `xdg-settings get default-web-browser` + `gtk-launch`, falling back to `xdg-open` or
  `google-chrome`), `files` (ranger in a terminal), `files-gui` (nautilus), `editor [FILE]`
  (`${EDITOR:-vim}` in a terminal), `monitor` (btop, floating), `gpu` (nvtop, else `watch
  -n1 nvidia-smi`, floating), `claude` (`gtk-launch com.anthropic.Claude`), `dashboard`
  (browser `http://localhost:11000`), `settings` (`env XDG_CURRENT_DESKTOP=GNOME
  gnome-control-center`), `audio` (pavucontrol), `network` (nmtui in a floating terminal),
  `display` (arandr), `vpn-status` (`~/.local/bin/spark-vpn`, read-only, in a floating
  terminal with `--hold`), `tailscale-status` (`tailscale status`, with `--hold`),
  `visualizer` (cava in a terminal via `term_app`, so its window stays open with the reason
  if it stops at once), `fetch` (`spark-fetch --hold` in alacritty with class
  `spark-fetch`, sized from `spark-fetch --size`, floated and centred by an i3 rule),
  `showcase` (`spark-showcase`), `edit-config NAME` (NAME ∈ i3, polybar, picom, alacritty,
  rofi, dunst, vim, tmux, spark, keys, readme; opens the repo files in `$EDITOR` in a
  terminal; `picom` opens `templates/picom.conf` and `config/picom/animations.conf`, `rofi`
  opens `config.rasi`, `spark.rasi` and `launcher.rasi`, `dunst` opens `templates/dunstrc`,
  `vim` opens `config/vim/vimrc` and `templates/vim-colors.vim`, `tmux` opens the user's
  tmux config and `templates/tmux-theme.conf`), and `force-kill` (`kill -9` the focused
  window's PID after `xdotool getactivewindow getwindowpid`). A missing app gets a
  notification naming the apt package. Every terminal goes through `spark_term` (lib/spark.sh;
  `sparklib.term_cmd` wraps it), which starts it from a detached watcher: when
  `TERMINAL_CMD` is missing, or exits non-zero within 2 s (alacritty does when GL cannot
  start, e.g. after an NVIDIA driver update before the reboot), it notifies once with the
  last stderr line and opens `x-terminal-emulator` (else xterm) with the same command, so a
  terminal key always gives a terminal. `--class NAME` sets alacritty's instance/class.
- `spark-autotile [--toggle-center]`: i3ipc daemon. **Autotiling:** on window focus, if the
  focused window is tiled and its parent is not tabbed/stacked, `split v` when it is
  taller than wide, else `split h`. **Ultrawide centring:** when the focused workspace's
  output has aspect ≥ 2.0, `CENTER_SINGLE` > 0, the state file `$SPARK_STATE/center` is
  not `off`, and the workspace has exactly one tiled, non-fullscreen window, set
  `gaps horizontal current set <px>` so that window spans `CENTER_SINGLE` of the width;
  otherwise restore `gaps horizontal current set $GAPS_OUTER`. Re-evaluate on
  window new/close/move/floating/fullscreen, workspace focus/init, output events, and
  tick payload `spark:center`. `--toggle-center` flips the state file and sends
  `i3-msg -t send_tick spark:center`. Single instance. It remembers the gaps it set per
  workspace *number*, which survives `spark-wsnames`' renames. **Chosen splits:** the tick
  `spark:split` (sent by Super+V/S/E) pins the focused window: focus no longer re-splits it
  until a window opens beside it (or it closes). **Frame hint:** it sets
  `_NET_FRAME_EXTENTS` = i3's border width on all four sides of every client (on
  `window::new`, and for the whole tree after each (re)connect; one python3-xlib
  connection, X errors caught). With rounded corners it let picom v13 draw the 2 px focus
  ring along the curve instead of cutting it off; windows are square now (§17.2), so it
  only matters if a corner radius comes back. The value is true, so toolkits that read it
  get exact insets.
- `spark-dropdown`: toggle a quake-style alacritty (`spark_term --class spark-dropdown`).
  The i3 rule floats it at 70% × 50%, centred, and moves it to the scratchpad; the script
  launches it if absent, else runs `[instance="spark-dropdown"] scratchpad show` with the
  size for this monitor, then hangs it from the top of the focused workspace: `move
  position <its x> px <workspace rect.y + GAPS_INNER> px`, level with the tiled windows'
  tops (y 64), still centred across.
- `spark-mark set|goto|swap|apply`: `set` and `swap` ask for one key in rofi with
  `config/rofi/mark.rasi` (the menu family: a hidden list of a–z and 0–9 with `-matching
  prefix -auto-select`, so the first key press returns; a footer lists the marks in use;
  `Esc` and `Ctrl+[` cancel; under `timeout 30`), then run `spark-mark apply set|swap KEY`,
  which acts only on `^[A-Za-z0-9]$`: `mark --add KEY`, or `swap container with mark KEY`
  (a missing mark notifies). Without rofi, `i3-input` (also under `timeout 30`) calls
  `apply`. `goto` → a rofi list of the marks with window titles, each single-character
  mark also a `-kb-custom-N` hotkey (no `-auto-select`: with one mark it would jump before
  the letter is typed, and the letter would land in that window), then `[con_mark="X"]
  focus`; with no marks it still opens a one-row menu ("No marks yet") whose letters,
  digits and Esc all close it, so the letter never reaches the focused window.
- `spark-zen`: toggle. On: `polybar-msg cmd hide` and `gaps inner all set 0; gaps outer all set 0`.
  Off: show the bar and restore `GAPS_INNER`/`GAPS_OUTER`. State lives in `$SPARK_RUN/zen`.
- `spark-shot full|region|window [--clip]`: maim (`-u` hides the cursor; region uses
  `-s` with an accent-coloured selection). Saves to
  `$SCREENSHOT_DIR/Screenshot_%Y-%m-%d_%H-%M-%S.png` (unless `--clip`) and always copies
  `image/png` to the clipboard with xclip. Notifies with the image as icon. A cancelled
  region is a quiet exit.
- `spark-lock [--notify]`: `--notify` only posts "Locking in 15 s" (low urgency). Without it:
  skip if an i3lock or i3lock-color already runs in this session (zombies ignored; a test
  container's do not count) or another spark-lock is starting (flock); close rofi and
  i3-input, which hold the keyboard grab the locker needs; pause dunst (remember the
  previous state); build the background for `LOCK_STYLE` (default wallpaper) as raw RGB in
  `$SPARK_RUN` (wallpaper: `~/.cache/spark-desktop/lock.png`, blur when it is missing or
  unreadable; blur: maim → 1/16 → blur → theme grade bg_dark…dim ceiling → vignette →
  upscale; pixel: 1/20 blocks), plus the "eclipse" under i3lock-color's ring (an accent2
  corona that only spills outward, over a dark disc that keeps every text ≥ 4.5:1); lock
  with the vendored i3lock-color (`spark_vendor_bin`, and only if `/etc/pam.d/i3lock`
  exists: clock, date, hostname and a themed ring centred on every monitor, `-n -e -f`, no
  power-key flags; ring radius 264 px on a 1440-px screen, ExtraLight clock at 120 px, about
  64 % of the ring's inner width), else `i3lock -n -e -f -c bg_dark` over the same picture.
  If i3lock-color ends with an error status or a crash signal, relock at once with plain
  i3lock (HUP/INT/TERM count as an unlock from outside, and so does KILL, the SSH rescue,
  unless the session cgroup's `memory.events` `oom_kill` rose meanwhile: an OOM kill
  relocks and notifies). When the plain locker fails within 10 s (another client holds the
  keyboard), it is retried every ~2 s for up to 2 minutes with dunst still paused, after
  one `xdotool key Escape`; only then does it notify. Restore dunst afterwards. About 0.3 s
  from key press to lock at 3440x1440.
- `spark-dnd toggle|on|off|status`: `dunstctl set-paused`; `status` prints `on` or `off`;
  changes call `spark_polybar_hook dnd`.
- `spark-compositor toggle|on|off|status|reload|start|animations [on|off|toggle]`: v13
  (vendored) runs the runtime config `$SPARK_RUN/picom.conf`, which `@include`s the rendered
  `~/.config/picom/picom.conf`; its rules `@include "animations.conf"`, which resolves to
  the stub `$SPARK_RUN/animations.conf` (an `@include` of `config/picom/animations.conf`, or
  empty with `ANIMATIONS=off`). Without a usable v13, the apt picom runs
  `picom-legacy.conf`. `on`/`off`/`toggle` save `COMPOSITOR`, relaunch polybar's
  `launch.sh` and notify (low urgency); `status` prints one line, e.g. `on v13 (vendored)
  animations=on`, `on v10 (apt) animations=unsupported` or `off`; `start` is the quiet
  session start used by spark-autostart (respects `COMPOSITOR`, writes nothing, leaves the
  bar alone); `reload` rebuilds the runtime config and makes picom re-read it exactly once
  (no SIGUSR1 when its own file watcher already reset it; swaps the apt picom for v13 once
  v13 became usable); `animations` with no argument prints the saved value, with
  on/off/toggle saves `ANIMATIONS` and applies it at once. State changes are serialised
  with a lock (`$SPARK_RUN/compositor.lock`); picom logs to `$SPARK_STATE/picom.log`.
  `SPARK_TEST_PICOM_BACKEND` overrides the backend (glx with vsync otherwise). Each launch
  runs under `timeout -k 2 15` (a GLX start-up that hangs falls through to the apt picom).
  After each start a detached watcher (`spark-compositor watch PID KIND`) waits 60 s: a
  picom that dies in that time, not stopped on purpose and with X still up, is marked
  crashed for this login (`$SPARK_RUN/picom-v13.crashed` → the apt picom takes over;
  `picom-apt.crashed` → off), the bar is relaunched and one notification says so. `on` and
  a full autostart clear the markers. `on|off|toggle|start|reload` refuse (exit 1, spark.conf
  untouched) when i3 does not run the display, unless `--force`. Whose display it is,
  `spark_on_i3` (lib/spark.sh; `sparklib.on_i3`) asks the X server named by `$DISPLAY`:
  `i3 --get-socketpath` (the root window's `I3_SOCKET_PATH`) under `timeout 2`, and that
  socket must exist (an i3 that exited leaves the property). The environment is not
  trusted there: a long-lived tmux server keeps `XDG_CURRENT_DESKTOP` from the desktop it
  started in, while tmux updates `DISPLAY` on every attach. Without `DISPLAY` (a TTY, SSH)
  `XDG_CURRENT_DESKTOP` decides, unset meaning i3. `off` also acts when the X server does
  not answer in time, so the way out of a frozen screen stays open. spark-ime,
  spark-input, spark-display, launch.sh and spark-theme's reloads use the same check.
  `Super+Shift+Escape` runs `off` with no menu in the way.
- `spark-keys [--page P] | --print [P]`: see §11.
- `spark-palette`: see §12.
- `spark-power [menu|lock|logout|reboot|poweroff]`: a row of four big glyph buttons in rofi
  (`power.rasi`): lock, log out, reboot and power off, and **no suspend**. ← → / Ctrl+h/l /
  Tab / Ctrl+j/k move, Enter or a single click runs one, typing filters. logout, reboot and
  poweroff always ask "Are you sure?" in a compact two-button row (`confirm.rasi`) with No
  preselected, prefix matching (y leaves only Yes) and Enter still required; both fall back
  to `menu.rasi`. Actions: `spark-lock`, `i3-msg exit`, `systemctl reboot`,
  `systemctl poweroff`.
- `spark-clip [menu|clear]`: CopyQ history in rofi (`clip.rasi`: hangs from 16 % of the
  screen like the palette, up to 12 rows and only as tall as the history). One line per
  item: newlines shown as `⏎`, truncated to about 160 chars, markup-escaped. Fetch
  everything in one `copyq eval` call. Selecting runs `copyq select <row>` (puts it on the
  clipboard) and notifies. Starts the copyq server if needed (`copyq --start-server hide`).
  `clear` empties the history.
- `spark-theme [pick|list|current|render [NAME]|apply NAME|light|dark|auto|toggle|status|
  sync [--files]|check [--verbose]|from-image IMAGE [--name NAME] [--apply] [--force]|
  swatch [--force] [NAME...]]` (light to sync: §20.4): no argument opens the
  picker (`config/rofi/themes.rasi`): a 4-column grid of 192 px preview cards cached in
  `${XDG_CACHE_HOME:-~/.cache}/spark-desktop/swatches/<theme>.png`; Ctrl+h/l, ←/→ or Tab
  between cards, Ctrl+j/k or ↑/↓ by row, type to filter, Enter applies. `from-image`
  builds a theme from a picture (k-means in OKLab, every contrast rule guaranteed) into
  `themes/<slug>.theme` and its light version (§20.1), re-run to regenerate, never overwriting the four built-ins (or a
  hand-made theme without `--force`). Applying a theme made from a picture also sets
  `WALLPAPER_STYLE=theme`, so its picture shows even after a style was pinned. The
  palette's "Theme: From a picture…" (`spark-palette --from-image`) asks for the picture in
  rofi and runs `from-image --apply`. `render` and `apply` print `spark-theme: skipping
  missing template templates/X` for a template that does not exist. numpy and PIL are
  needed only by `from-image`, the cards and the notification glyphs. What `apply` reloads,
  and where, is in §6.
- `spark-wallpaper [set|generate [--force] [--theme N] [--size WxH] [--seed N] [--style S]|new|
  styles [-v]|style NAME|next|prev|theme|pick]`: what shows is, first that applies:
  `WALLPAPER=path` > (`WALLPAPER_STYLE=theme` and the theme's `wallpaper=` picture) >
  `WALLPAPER_STYLE=<style>` > the theme's `wallpaper_style` > aurora. Renders are
  `wallpapers/<theme>-<style>-<W>x<H>[-s<seed>].png` for the largest active output (3840x2160
  without X), generated when missing; `feh --no-fehbg --bg-fill`, falling back to `xsetroot
  -solid $T_bg_dark`. Generation runs `spark-wallpaper-gen.py` with the first of
  `~/envs/default/.venv/bin/python`, `/usr/bin/python3` that can import numpy and PIL.
  `new` picks a new seed; `style` saves `WALLPAPER_STYLE` (refused, with a notification,
  while `WALLPAPER` is a path); `pick` is a one-row strip of previews
  (`config/rofi/wallpaper.rasi`, `Super+Shift+w`: the caller sets `columns: N; lines: 1`
  and the width N·256 + (N−1)·16 + 44 px for its N cards, since rofi 1.7.5 reserves
  MIN(lines, cards) rows and a fixed grid would leave a hole). Every set/new/style
  refreshes `~/.cache/spark-desktop/panel.png` (a 640x1000 portrait crop for the launcher)
  and `lock.png` (darkened, softly blurred, at the largest monitor's size, for
  `LOCK_STYLE=wallpaper`), written atomically. Pruning old renders only ever deletes PNGs
  that carry the generator's tEXt marker (`spark-wallpaper-gen.py` in the first 4 KiB) and,
  for v2 names, a known style: a picture of the user's that merely looks like a render
  (`gruvbox-3840x2160.png`) is never touched.
- `spark-wallpaper-gen.py`: styles `aurora|dunes|waves|nebula|contours`, each palette-only,
  deterministic per seed, with a luminous focal point in the left or right third, a calm
  strip under the bar and film grain; `--theme N --size WxH --seed S --style S --out FILE`;
  `--list-styles [-v]` (no numpy needed); `--derive IMG --size WxH --panel F --lock F`;
  `--thumbs DIR --theme N --seed S --size WxH [--image F]` (prints `name<TAB>path`; keeps
  the 60 newest of its own cards in DIR and never prunes another file). About 0.5–2 s at
  3440x1440.
- `spark-wsnames [--restore|--toggle|--print]`: i3ipc daemon (single instance via
  `$SPARK_RUN/spark-wsnames.lock`, reconnecting like spark-autotile) that renames workspaces
  `N` → `N <icons>` (a space, no colon): up to 4 distinct nf-md glyphs from a WM_CLASS
  table, in reading order, then `+n`. Only bare numbers and its own names are touched;
  renames only on change. `--restore` stops the daemon and puts the plain numbers back,
  `--toggle` flips `WS_ICONS` and relaunches the bar, `--print` is a dry run. The i3 tick
  `spark:wsnames` re-reads spark.conf; `WS_ICONS=off` restores and exits; SIGTERM/SIGINT
  restore first.
- `spark-fetch [--no-logo|--plain|--center|--hold|--size|--theme N]`: system info beside an
  original spark mark (22x15 half-block cells, an OKLCH gradient from accent to accent2, a
  bevel and two sparkles): user@host, OS, kernel, uptime, packages, shell, WM, theme,
  terminal, font, CPU (core types), GPU (GB10, driver, CUDA), unified memory, disk,
  network status (read-only, no addresses or names), colour blocks. Plain text to a pipe;
  `NO_COLOR` honoured; 24-bit colour with `COLORTERM`, else 16 colours. nvidia-smi and
  `tailscale status --json` are cached 60 s in `$SPARK_RUN/fetch-cache.json`. `--hold`:
  alternate screen, redraws on resize and every 30 s, q/Esc/Enter close. `--size` prints
  `COLUMNS ROWS` for a terminal that fits. Under 150 ms.
- `spark-osd volume up|down|mute|mic-mute|show`: wpctl (up is +5 % capped at 100 % and
  unmutes), then `notify-send -a spark-osd -u low -e -t 1200 -h
  string:x-dunst-stack-tag:spark-osd -h int:value:N` (plus `-c x-spark.muted` when muted;
  the markup is in the body because dunst escapes summaries). Nothing while dunst is paused
  (DND). Exit 0 and quiet (logged once per boot) without wpctl or an audio device.
- `spark-showcase [open|rebuild|close] [--workspace N] [--notify]`: a screenshot layout on
  the first empty workspace via `append_layout`: spark-fetch over cava, vim on the i3 config
  (else the cheatsheet; opened at the key bindings with `search()`, so the vimrc's hlsearch
  leaves no highlight), btop; three columns at an aspect of 2:1 or more, else 2x2.
  Terminal instances are `spark-showcase-{fetch,cava,editor,monitor}`; empty placeholders
  are closed after 10 s. `open` on a running showcase only goes to it.

## 10. Polybar (`config/polybar/`)

Two bar sections, launched once per monitor by `launch.sh` with `MONITOR=<name>`.
`[bar/main]` (picom running) is a fully transparent window, height 32, with transparent
borders of 16 px top/left/right (a 48 px window, strut 48). It holds rounded translucent
islands drawn with the half discs U+E0B6/U+E0B4 (made at runtime, env `BAR_CAP_L/R`) in
colors.ini's `island` (bg_alt, or by day bg, at ~92 % alpha): left = launcher + workspace pills + mode-hint
pill, then a title island; centre = the clock; right = the status groups. `[bar/solid]`
(no compositor) is the same bar as one opaque `bg_dark` strip, 32 px, flush with the screen
edges. Island edges line up with the window edges below (i3 gaps 6 + 10, so windows start at
y 64, 16 px in); islands are 10 px apart. Tray on the primary monitor only, inside the right
island (`tray-background` = island). `enable-ipc = true`. `include-file` for `colors.ini`
(keys `island` and `solid` beside `bar`). Fonts as in §4; workspace names at 13 pt like
every icon. Modules:

- left: `launcher` (bolt glyph; click-left → `spark-palette`, click-right → `spark-keys`),
  `i3` (every workspace a 24 px chip, so the row has one even 8 px rhythm: focused =
  accent background with `on_accent` text, visible = a `border` chip with `fg`, unfocused =
  a `bg_hl` chip with `fg_dim` text (≥ 5.15:1 in every theme; chips keep the pill width, so
  the row never shifts), urgent = `urgent` background with dark text; `label-mode` = a warn pill with dark
  text showing the mode hint), `xwindow` (the title island: app icon in accent2 + title in
  `fg_dim`, at most 60 chars and shortened so it never reaches the clock; `title.py` reads
  `BAR_WIDTH`/`BAR_WS_ICONS`; `%{` is defused; it reads i3's IPC through
  `sparklib.make_connection_class()`, the exact-length reader spark-autotile and
  spark-wsnames use, since stock i3ipc 2.2.1 spins at 100 % CPU when i3 closes the socket
  mid-message)
- center: `date` (clock icon, `%a %d %b` in `fg_dim`, `%H:%M` bold `fg`; click toggles
  `%Y-%m-%d %H:%M:%S`)
- right: `gpu` (script, 3 s: `󰢮 util% temp°C`, hidden when nvidia-smi is missing;
  click → `spark-launch gpu`), `cpu`, `memory` (used/total GB, unified memory), `fs` (`/`
  used %), `net` (`wlP9s9`: signal ramp + signal %, never the ESSID: polybar parses `%{…}`
  tags inside label tokens, and a network name does not belong in screenshots;
  disconnected in urgent), `vpn` (script,
  5 s: `gpd0` up → "VPN" in `ok`, else dim; click → `spark-launch vpn-status`),
  `tailscale` (script, 10 s: Running and online → "TS" in `ok`, NeedsLogin or Stopped → dim
  or `warn`, hidden if missing; click → `spark-launch tailscale-status`), `ime`
  (`custom/ipc`, `hook-0 = ~/spark-desktop/bin/spark-ime status`, `initial = 1`, click →
  `spark-ime toggle`), `pulseaudio` (scroll changes volume, click mutes, right-click opens
  pavucontrol), `dnd` (`custom/ipc` showing bell / bell-off, click → `spark-dnd toggle`),
  `tray` (`internal/tray`), `power` (⏻ in `urgent`, click → `spark-power`). The groups
  (gpu cpu memory fs │ net vpn tailscale │ ime volume dnd tray │ power) are separated by
  `custom/text` labels from `BAR_SEP_NET`/`BAR_SEP_CTL` (empty when a group has nothing to
  show).
- Module scripts live in `config/polybar/scripts/` and must be fast (< 200 ms) and silent
  on failure. `scripts/lib.sh` builds the labels (`bar_labels islands|solid`).
- `launch.sh [--force]`: exits at once when i3 does not run the display (`spark_on_i3`,
  §9: a theme switch typed in a GNOME terminal must not put bars over GNOME), unless
  `--force`. Quits running bars (`polybar-msg cmd quit`, then `spark_pkill` as a fallback:
  this session's bars only, never a test container's), waits, then starts one bar per
  monitor from `polybar --list-monitors` **without** `--reload` (its inotify watcher could
  end the bar when the user's inotify instances ran out; spark-theme, spark-display and
  spark-compositor relaunch the bar after their changes, Super+Shift+R after a hand edit),
  logging to `$SPARK_STATE/polybar-<mon>.log`. Picks `[bar/main]` when picom runs (process
  name `picom`, so the vendored binary keeps the name), else `[bar/solid]`; builds the
  labels; starts `scripts/modewatch.sh`, and `bin/spark-wsnames` when `WS_ICONS=on`
  (`spark-wsnames --restore` when off); re-runs the ime/dnd ipc hooks once each bar
  answers and again about 2 s later (a first nudge can be lost under load, leaving a
  literal `%output%`); keeps a zen-hidden bar hidden. Safe to call repeatedly or
  concurrently (flock).
- `modewatch.sh` makes room for a long mode hint: it hides `xwindow`, then `date`, then the
  right island's system group (gpu cpu memory fs) and network group (net vpn tailscale)
  as the hint needs; `launch.sh` also cuts the hint to what fits on a narrow monitor.

## 11. Cheatsheet: `spark-keys` (Super+/)

- Shows rofi in script mode with pages as modi: `all, i3, terminal, tmux, vim, zsh, apps`,
  with the mode-switcher tabs visible. `Ctrl+l`/`Ctrl+Tab`/`Shift+→` go to the next page and
  `Ctrl+h`/`Ctrl+Shift+Tab`/`Shift+←` to the previous; `Esc`, `Ctrl+g`, `Ctrl+[` and
  `Super+/` (the key that opened it; `Alt+/` with `MOD=alt`) close. Type to search: every word, in any order,
  case-insensitive, no typos (`-matching normal -tokenize`), and matches keep the
  cheatsheet's order (`-no-sort`), so i3's own rows come first: rofi's fzf scorer favoured
  a match in the category column at the end of an unrelated row, and Enter then ran the
  wrong binding. The message bar shows `type to search · ⏎ run · ctrl+h/l pages · esc
  close`. Theme: `keys.rasi` (imports `spark.rasi`; wide, monospace, about 18 lines). rofi
  1.7.5 script modes match the raw Pango markup, so fuzzy matching would hit tag text.
- Rows: monospace with aligned columns: the key column (accent, bold), the description
  (fg), and the category (72 % of the row colour, ≥ 4.5:1 even when selected) on the right,
  in Pango markup. Each category gets a non-selectable header row (`── Windows ──…`, rules
  in muted) whose title has a WORD JOINER (U+2060) between its letters, so a header never
  matches a search and never trails the results. Extra search words go in `meta`, with
  each key's other spellings (`Super` as `mod`, `win` and `$mod`; the keysym form
  `Super+Return`), and a mode row's command as the mode's label only (its long hint would
  match almost anything).
- Page `i3` is parsed live from `~/.config/i3/config` and its includes, per the grammar in
  §7. Selecting an executable row runs its i3 command through `i3-msg` after rofi closes
  (deferred). Selecting a mode row enters that mode. Other rows just close.
- Pages `terminal` (alacritty: vi mode, search, hints, copy/paste, font size), `vim` (the
  vimrc's ten `Space` keys first, then vim 9.1 built-ins: windows and tabs, files and
  netrw, search, registers, undo, marks, spelling, folds, terminal and diff), `zsh` (vi
  mode essentials plus the user's bindkeys) and `apps` (rofi's vim keys, zathura, ranger,
  btop, nsxiv, copyq) come from `cheatsheets/<page>.tsv`
  (`category<TAB>keys<TAB>description[<TAB>keywords]`, `#` comments; the keys are the app's
  own and show as written, while a desktop key in a description follows `MOD`). Page `tmux` is parsed
  live from `~/.tmux.conf`: the prefix from `set -g prefix`, and for each `bind [-r] [-n]
  [-T table] KEY CMD` the description comes from the nearest comment block above it
  (else the command). Fall back to `cheatsheets/tmux.tsv` when the file is absent. Page
  `all` is everything, each section titled by page and category.
- `spark-keys --print [PAGE]`: plain aligned text to stdout (works over SSH with no X). This
  is the test hook.
- Fast: under 150 ms to list on this machine. Never crashes on an odd config line (skip
  it).

## 12. Command palette: `spark-palette` (Super+; / Super+:)

Rofi script mode with `palette.rasi` (top-centre, 16 % from the top, 800 px wide, 11 lines,
key hints in a footer). Rows: icon, title, and a soft hint (the keybinding, if any); a
toggle's state in brackets. The state and hint are one weight thinner than the title
(`<span weight="book">`, drawn with the font's Regular): rofi 1.7.5 matches the raw row
markup, so the markup must hold no digit and no word a row is found by. With `alpha="72%"`,
typing `workspace 2` matched a toggle through the 2 of 72 and ran it; with `weight="light"`,
`light` matched every row. `test/lint.sh` compares the markup with every row's words.
Matching is `-matching normal -tokenize` (every word, any order).
`Super+;` and `Super+:` close it again (`-kb-cancel`; `Alt+;` and `Alt+:` with `MOD=alt`, and
the hints follow `MOD` too, §19). The icons are nf-md glyphs drawn in
the theme's accent2 (`glyph_icon`, cached per colour in `~/.cache/spark-desktop/glyphs/`;
Papirus names without PIL or the font); theme rows keep their preview cards. Actions
include: every theme (`Theme: Midnight ✓`, with the
picker's card as the icon once it exists), the theme picker, a theme from a picture
(`spark-palette --from-image`: a rofi prompt listing recent pictures from ~/Pictures,
~/Downloads and ~/Desktop, or a typed path, then `spark-theme from-image PATH --apply`;
plus "Match the wallpaper picture" while `WALLPAPER` is a file), the wallpaper (pick a
style, next style, the theme's own style, a new layout), toggles (compositor, animations,
Caps→Esc/Ctrl via `spark-input caps-toggle`, the main key (Super ↔ Alt) via `spark-input
mod-toggle`, ultrawide centring, do-not-disturb, bar,
workspace icons, zen, gaps reset), the lock screen's background (`Lock screen: Wallpaper ✓ /
Blurred desktop / Pixelated`, via `spark-palette --lock-style`), launchers (settings,
audio, display arrangement (arandr), re-detect monitors, network, files, system monitor, GPU
monitor, the visualizer, system info (spark-fetch), the showcase, DGX dashboard, VPN
status, Tailscale status, Claude), config editing (i3, polybar, picom, alacritty, rofi,
dunst template, vim, tmux, spark.conf, README via `spark-launch edit-config`), i3 reload
and restart, lock, log out, reboot and power off (all through spark-power), screenshots,
the cheatsheet, clipboard clear. **Custom input**, i.e. text that matched nothing,
followed by Enter (or any text with `Ctrl+Enter`): if it starts with `!`, run the rest as
a shell command in a held terminal (like `:!cmd`); otherwise run it as an i3 command with
`i3-msg` and notify i3's error if it fails (like `:` ex commands). A bare numeric target
(`workspace 3`, `move [container|window] [to] workspace 3`) becomes `workspace number 3`
first: with workspace icons on, workspace 3 is named `3 󰈹`, and a plain `workspace 3`
would create a second, empty "3". The picture prompt of "Theme: From a picture…"
unbinds the page keys (`-kb-mode-next/previous ""`) and lets `Ctrl+h` delete a character,
as in the shell.

## 13. Session plumbing

- GDM entry `system/spark-i3.desktop`: `Name=Spark i3`,
  `Comment=i3 tiling desktop from ~/spark-desktop`, `Exec=/usr/local/bin/spark-i3-session`,
  `TryExec=` the same, `Type=Application`, `DesktopNames=i3`.
- `system/spark-i3-session`: POSIX sh. Exec `$HOME/spark-desktop/bin/spark-session` if it is
  executable, else `exec i3`.
- `config/systemd/user/spark-i3-session.target`: `BindsTo=graphical-session.target`,
  `Wants=graphical-session-pre.target`, `After=graphical-session-pre.target`.
- `config/xdg-desktop-portal/i3-portals.conf`: `[preferred]` `default=gtk`,
  `org.freedesktop.impl.portal.Secret=gnome-keyring`.
- `config/i3-mimeapps.list` (applies only when `XDG_CURRENT_DESKTOP=i3`): PDFs →
  `org.pwmt.zathura.desktop`; png/jpeg/gif/webp/bmp/tiff → `nsxiv.desktop`.
- `config/xsettingsd/xsettingsd.conf` (rendered from `templates/xsettingsd.conf`):
  `Net/ThemeName` and `Net/IconThemeName` from the theme's `gtk_theme` / `icon_theme`
  (`"Yaru-nvidia-dark"` / `"Yaru-nvidia"` for spark, `Yaru-purple-dark` / `Yaru-purple` for
  midnight and catppuccin, `Yaru-bark-dark` / `Yaru-bark` for gruvbox), `Gtk/CursorThemeName
  "Yaru"`, `Gtk/CursorThemeSize 24`,
  `Gtk/FontName "Ubuntu Sans 11"`, `Xft/DPI 98304`, antialias, hintslight, rgba,
  `Gtk/DecorationLayout ":close"`, `Net/EnableEventSounds 0`, and `Gtk/IMModule "ibus"`.
- `config/xresources/Xresources`: `Xft.dpi: 96`, antialias, hinting, hintslight, rgba,
  lcddefault, `Xcursor.theme: Yaru`, `Xcursor.size: 24`.

## 14. Theming details (owner: theming)

- **alacritty.toml (0.13 schema):** top-level `import = ["~/.config/alacritty/theme.toml"]`
  and `live_config_reload = true`; `[env] TERM = "xterm-256color"`; window padding 20/16
  with `dynamic_padding`, `opacity = 0.92` (v2), `dynamic_title`; font JetBrainsMono Nerd Font
  12 (Regular, Bold, Italic, Bold Italic); cursor block (beam not needed, since zsh's vi
  mode controls the shape); `vi_mode_style` block that blinks; `unfocused_hollow`;
  scrollback 50000; `hide_when_typing`; hints alphabet `jfkdlsahgurieowpq`; hints for
  URLs (open; `Ctrl+Shift+O`), paths, git SHAs and IPs (copy; `Ctrl+Shift+Y`); key
  `Ctrl+Shift+Return` → `SpawnNewInstance` (same cwd). Keep the default vi-mode bindings
  (`Ctrl+Shift+Space`). Zero "Unused config key" warnings.
- **picom.conf (v13, rendered from `templates/picom.conf`, owner fx):** glx backend, vsync,
  `use-damage`, `xrender-sync-fence` (NVIDIA), `unredir-if-possible = false`,
  `crop-shadow-to-monitor`; written only with v13 `rules` and `{{accent}}`/`{{urgent}}`.
  Radius 12 for windows, Rofi 16, Dunst 12 (its shadow follows the cards), i3's tab/stack
  title bars 6; large soft shadows (radius 28, opacity 0.55); the focused window's shadow is
  `accent` (a faint glow, cross-faded over 220 ms; urgent windows glow `urgent`); dual_kawase
  blur (strength 6) behind translucent windows. Dock/Polybar, desktop, menus, GTK CSD
  frames, slop and i3lock get no corners, shadow or blur (the bar draws its own islands, and
  windows' shadows fade out behind them, §17.2). Hidden tabs are opacity 0. No inactive dimming. Its rules
  `@include "animations.conf"` (static, `config/picom/animations.conf`): open ~180 ms (scale
  0.94 + fade), tiling geometry ~200 ms (never for floating windows, so drags stay exact),
  notifications fly in from the right (220 ms) and out (160 ms), rofi pops in ~120 ms, the
  dropdown (`spark-dropdown`) drops 64 px into place; workspace switches use picom's quick
  fade; closing i3-framed windows is instant (i3 destroys the client before the frame, so
  the neighbours' glide carries the motion). `config/picom/picom-legacy.conf` is the v1
  file for the apt picom 10 (radius 10, no rules, no animations).
- **i3 window colours (`templates/i3-theme.conf`):** `client.focused` is `bg_alt bg_alt accent
  accent accent`: the 2 px border is the accent on all four edges (the split indicator, the
  fourth column, takes the accent too: autotiling re-splits on every focus, so a second
  accent on one edge would show almost always), and the focused tab or stack title is a
  raised `bg_alt` block with accent text and no 1 px outline (accent on bg_alt ≥ 6.19:1 in
  every theme). Unfocused tabs are `bg_dark` with `fg_dim`; urgent is `urgent`.
- **dunstrc:** top-right under the bar: `offset = 16x64` (dunst puts the card frame exactly
  at the offset, so the 2 px frame starts at y 64 and ends 16 px from the right edge, level
  with the window borders and the right island; measured at 3440 and 2560), width 440,
  `gap_size 8` (one card each), up to 6 notifications, `corner_radius 12`, background
  `{{bg.rgba:f0}}`, frame 2 px (border for low, accent for normal, urgent for critical),
  body in `fg_dim`, JetBrainsMono Nerd Font 11, 48 px icons (pictures up to 64) from
  `Papirus-Dark` then `Yaru` (recursive lookup; spark-desktop's own cards pass a themed
  glyph PNG instead, see §18.3), progress bar 10 px with radius 5, history 50, left-click
  runs the action and closes, middle-click closes all, `dmenu = rofi -dmenu -p dunst
  -kb-mode-next "" -kb-mode-previous "" -kb-remove-char-back
  "BackSpace,Shift+BackSpace,Control+h" -theme ~/.config/rofi/menu.rasi` (in a one-page menu
  the page keys would cancel it), `browser = xdg-open`, and the rules `[spark_osd]` (the
  volume card: stack tag `spark-osd`, format `%b`, no icon, accent bar, 1.2 s, kept out of
  the history), `[spark_osd_muted]` (category `x-spark.muted`: the bar in muted) and
  `[spark_plain]` (category `x-spark.plain`: no icon at all, for cards that lay out their
  own text, such as the welcome card).
- **cava (`templates/cava`, cava 0.7.4 keys only):** pulse input with source auto, ncurses
  output, stereo, `bar_width 2`, `bar_spacing 1`, 60 fps, `sleep_timer 5`, monstercat, and
  a 3-stop gradient accent2 → accent → accent.
- **zathurarc:** `include theme`, `selection-clipboard clipboard`, `recolor true` with
  `recolor-keephue`, Nerd font, half-page `Ctrl+d`/`Ctrl+u`, and `i` toggles recolor.
- **ranger rc.conf:** small. `draw_borders both`, `preview_images false`,
  `vcs_aware false`, `show_hidden false`, `confirm_on_delete always`, `line_numbers relative`.
- **btop.conf seed:** `color_theme = "spark"`, `vim_keys = True`, `theme_background = True` (§20.2),
  `rounded_corners = True`, `update_ms = 1500`, and `shown_boxes = "cpu mem net proc"`
  (add `gpu0` if 1.3.0 supports it).
- **xresources-colors:** `*.foreground/background/cursorColor/color0..15`, plus
  `Nsxiv.window.background/foreground`, `Nsxiv.bar.background/foreground` and
  `Nsxiv.bar.font`.

## 15. Packaging

- `setup-system.sh`: refuses to run as root (it calls sudo itself) and checks `uname -m`
  = aarch64 (warns otherwise). Its plan shows apt's own simulated summary (`LC_ALL=C apt-get
  -s install --no-install-recommends …`, no root needed), including the installed packages
  the new ones pull to a newer version (about 21 libraries today), before it asks. Runs
  `sudo env NEEDRESTART_MODE=l apt-get update` and `... apt-get install -y
  --no-install-recommends <packages.txt>`, then records the packages it actually installed
  (its missing list, still installed afterwards) in
  `~/.local/state/spark-desktop/apt-installed.txt` (sorted, deduplicated). Installs
  `system/spark-i3-session` → `/usr/local/bin/spark-i3-session` (0755) and
  `system/spark-i3.desktop` → `/usr/share/xsessions/spark-i3.desktop` (0644) with
  `install -D`. Prints next steps. Restarts nothing, never reboots, idempotent.
- `install.sh [--no-fonts] [--no-wallpaper]`: no sudo. Checks for commands and warns
  about missing ones (suggesting `./setup-system.sh`) but continues. Fonts: if
  `JetBrainsMono Nerd Font` is missing, download v3.5.1 `JetBrainsMono.tar.xz` and
  `SHA-256.txt` from the GitHub release, verify the sha256, and install
  `JetBrainsMonoNerdFont-*.ttf` and `JetBrainsMonoNerdFontMono-*.ttf` into
  `~/.local/share/fonts/JetBrainsMonoNerdFont/`, then `fc-cache`. Then `chmod +x bin/*`,
  `spark-theme render`, the links from §8 (with backups), the editor step (the `~/.vimrc`
  link and the tmux theme line, §8 and §18), the btop.conf seed,
  `systemctl --user daemon-reload`, and the wallpaper for the current theme (only if
  numpy and PIL are importable). Ends with a summary, which also says whether the vendored
  builds run here (`spark_vendor_bin`'s test against a scratch cache, so nothing is
  written): "run here", "not usable yet; ./setup-system.sh installs the libraries" plus the
  missing ones (expected on a box where setup-system.sh has not run since the vendored
  builds arrived) or "not built (vendor/build.sh)".
- `uninstall.sh`: removes links pointing into `$SPARK`, restores the newest backup of each
  path, removes the `~/.vimrc` link and exactly the tmux theme line (and a `~/.tmux.conf`
  install.sh created for that line alone; lint checks the file ends byte-identical),
  `daemon-reload`s, and prints (does not run) the sudo commands that remove the session
  files and, optionally, packages: only those `apt-installed.txt` records and that are
  still installed, never `lib*` or `fonts-*`, as `sudo apt-mark auto …`, then `sudo apt-get
  autoremove --dry-run` and `sudo apt-get autoremove` (apt then removes only what nothing
  needs; a plain `apt-get remove` of packages.txt would have taken GDM, gnome-shell, Xorg,
  CUDA and DGX OS packages with it). Without a record it offers none. It leaves
  `~/.cache/spark-desktop` (previews) in place.
- `README.md`: what it is, screenshots and the demo video (`docs/media/`, downscaled from the gallery),
  install, how to switch at the GDM gear menu (log out, never reboot), the v2 look (§17:
  what is new, its settings, the vendored builds), the full keymap from §7, the vim & tmux
  section (§18), customisation (spark.conf, themes, `config/i3/config.d/*.conf` for local
  overrides, templates), troubleshooting (`Super+Shift+Esc`, `spark-compositor off`,
  `spark-compositor animations off`, `LOCK_STYLE`, mozc's `active_on_launch`, logs in
  `~/.local/state/spark-desktop`, `spark-keys --print`), the file layout, and uninstall.
- `packages.txt` also lists the runtime libraries of the vendored builds (§17.2); the
  visual pass added no other package, and the third pass added `vim-gtk3` (§18).

## 16. Testing

- Image `spark-desktop-test` (built from `test/Dockerfile`) has every package plus Xvfb,
  Mesa (GLX via llvmpipe), shellcheck, tmux, zsh, ffmpeg, man pages and docs, numpy and
  PIL. User `tester` (uid 1999, `/run/user/1999`), `HOME=/home/tester`: a uid the host user
  does not have, because without user namespaces the kernel counts per-uid limits across
  the host and every container (a test session as uid 1000 ate into the desktop user's 128
  inotify instances, and the host's `pgrep -u 1000` saw the tests' processes).
  `test/entry.sh` starts as root, lends the repo copy and `/out` to tester, runs the part
  as a child and gives both back to `SPARK_HOST_UID:SPARK_HOST_GID` (run.sh passes them;
  after a killed run, run.sh reclaims them with a throwaway root container).
  `SPARK_TEST_IMAGE` picks another (derived) image.
- Quick checks: `docker run --rm -v ~/spark-desktop:/home/tester/spark-desktop:ro
  spark-desktop-test <cmd>`. Use `-v` with a copy (`cp -a`) when the command writes,
  e.g. `spark-theme render`. **Mount only the repo (or a copy) and specific font dirs,
  never all of `$HOME`.**
- Read the real docs for these versions inside the image: `man 5 alacritty`, `man picom`,
  `man rofi-script`, `man rofi-theme`, `man dunst`, `man 5 zathurarc`,
  `/usr/share/doc/polybar/`, `/usr/share/doc/picom/`, `/etc/xdg/picom.conf`,
  `/etc/xdg/dunst/dunstrc`, `rofi -dump-config`, `i3 -C -c FILE`.
- Learned the hard way (all verified in the image):
  - Xvfb resets (dropping root properties, XKB options and the wallpaper) when its last
    client disconnects; always start it with `-noreset`.
  - A bind mount at `~/.local/share/fonts` makes Docker create `~/.local` as root; the
    harness's `test/entry.sh` chowns it before dropping to `tester`.
  - Under Xvfb, Mesa llvmpipe's GLX cannot show GL clients (alacritty) inside picom's glx
    backend (the window is blank; rofi's colours are BGR-swapped). Screenshots therefore use
    picom's **xrender** backend (`test/shims/picom` for the apt picom;
    `SPARK_TEST_PICOM_BACKEND=xrender`, exported by the scenario, for the vendored v13, where
    spark-compositor also adds `--no-use-damage --blur-method none`: xrender with damage
    tracking leaves windows blank on Xvfb): corners, shadows, the focus glow, opacity and
    picom v13 animations render, blur does not. The real NVIDIA GLX path is fine.
  - Rofi 1.7.5 expands `~` inside `url("~/…")` theme images.
  - cava 0.7.4 refuses a bad colour at start-up ("Error loading config") and ignores unknown
    keys; with a fifo as input and a pty as output it runs without a sound server.
- The harness (`test/run.sh`) copies the repo and the Nerd Font into a temp dir, then runs
  `test/lint.sh` (shellcheck, py_compile, `-h` of every command, `spark-theme check` and
  render (13 generated files), `i3 -C`, the keymap, alacritty config warnings, rofi
  duplicate-binding check and every `.rasi`, polybar config load, picom (`picom-legacy.conf`
  with picom 10; the rendered config with the vendored v13, animations on and off), cava's
  config, dunst start, `spark-keys --print`, `spark-fetch --plain` speed, `spark-osd`
  without audio, the install round trip including the `~/.vimrc` link and the tmux line
  (a `~/.tmux.conf` with a non-UTF-8 byte and no final newline comes back byte for byte;
  a dangling `~/.tmux.conf` link is left alone), `spark-ime engines` on GNOME's input
  sources (a gsettings stand-in, `test/fixtures/ibus-simple.xml`), `spark_on_i3` on an X
  display with and without i3,
  the editor section (the vimrc's mappings are all `<Leader>` keys, at most 12, each on
  `cheatsheets/vim.tsv`; the rendered tmux theme sets no binding or behaviour option; for
  every theme: tmux 3.4 sources the rendered theme twice without a message, and `vim -Nu
  config/vim/vimrc -es +q` is silent and loads `colorscheme spark`), what a search in the
  cheatsheet and palette can match, a malformed colour refused, and the D-Bus activation
  rule, also for install.sh against a bus that was already running, and `MOD=alt` (§19.4))
  and `test/scenario.sh` (Xvfb 3440x1440 session
  via `spark-session`, a scripted key walk with a screenshot per step: the launcher with its
  image panel, the volume card (`test/shims/wpctl` fakes a sink), the showcase, the power
  menu, the wallpaper and theme pickers, a theme switch, zen, the lock (i3lock-color when
  usable); `-s 2560x1440x24` for the 16:9 monitor; `SPARK_TEST_MOD=alt`, or `run.sh --mod
  alt`, walks it with Alt, §19.4) in the container. The image is labelled
  with a hash of the Dockerfile and the package names. Results go to an output dir given
  with `-o`.

## 17. Visual pass ("v2 look")

The base (§1–16) works and is calm, but it looks like a stock dark i3. The user has seen
r/unixporn and has high expectations. v2 makes the desktop **striking at first sight and
still calm enough to work in for 10 hours a day**. Everything in §2 (hard rules) still
applies. Every v2 feature degrades to the v1 look: no vendored binaries → the apt picom and
i3lock; `COMPOSITOR=off` → flat but tidy.

### 17.1 Art direction (all owners)

- **Cohesion first.** One palette drives everything: wallpaper, bar, menus, lock screen,
  notifications, terminal, fetch. Nothing uses a colour outside the theme file.
- **Depth.** Floating surfaces with soft, large shadows. The focused window glows faintly
  in `accent` (picom v13 per-window `shadow-color`, animated by the `color` trigger), and
  other windows keep neutral shadows. Translucent terminal, menus, bar islands and
  notifications, with blur behind them on the real GLX backend. Layering is
  `bg_dark` < `bg` < `bg_alt` < `bg_hl`.
- **Rhythm.** One radius family: windows 12, bar islands 12 (pill caps fully round), rofi
  16, dunst 12. Consistent inner padding. Nothing touches a screen edge. Gaps stay inner 10
  / outer 6 (§5).
- **Type.** JetBrainsMono Nerd Font everywhere, sized for 3440x1440 at about 110 DPI, with a
  clear hierarchy: `accent` marks what is active, `fg` is content, `fg_dim`/`muted` is
  secondary. Icons are Nerd Font glyphs aligned on one baseline, never clipped.
- **Motion.** Short and snappy, never laggy: open about 180 ms (scale 0.94 plus fade),
  close about 120 ms, tiling geometry about 200 ms, notifications slide in from the right
  in about 220 ms, rofi pops in about 120 ms, and the dropdown slides down in about 200 ms.
  Workspace switches get a very short fade or none (pick what feels instant). Anything
  over 250 ms feels laggy in a tiling WM. `ANIMATIONS=off` removes all motion.
- **A hero.** Each theme gets a wallpaper with a luminous focal point (glow, gradient
  depth, subtle grain) that is visibly *there* behind windows, not a near-black rectangle,
  and it keeps the top bar area calm. The lock screen clock and the fetch are the other
  hero moments.
- **Restraint.** No neon overload, no rainbow, no clutter, no low-contrast text: body text
  contrast is at least 7:1 on its surface and secondary text at least 4.5:1.
- **Original work.** Take inspiration from the r/unixporn style, but write every config and
  asset from scratch. Copy no one's dotfiles or images, and use no trademarked logos (no
  NVIDIA logo: the fetch logo is an original "spark" mark).

### 17.2 Vendored binaries

`vendor/build.sh` builds **picom v13** and **i3lock-color 2.13.c.5** in Docker
(`vendor/Dockerfile`, sources pinned to the release commits) into `vendor/bin/`. Their
runtime libraries come from `packages.txt` (setup-system.sh). picom is patched with
`vendor/patches/picom-*.patch`, applied in order on top of the release (`git apply`; the
build fails if one does not apply). Today there are two.

`picom-shadow-spread.patch` adds `shadow-spread = N` (grow the window's shape by N px before blurring its shadow; the image
grows and shifts by N, so the offsets keep their meaning). A Gaussian blur fades at a
convex corner: just past a square corner's tip it is about half of what an edge gets
(shadow radius 28 is sigma 11.7), and while windows had 12 px rounded corners, the
cut-off corner showed as a dark notch in the focus glow. Windows are square now
(`corner-radius = 0`; rofi and dunst keep their own radii through their rules, and the
apt picom's picom-legacy.conf is square too), and spread 8 lifts the glow at the corner
tips to about 0.75 of the edge glow (the grown shape's corners get half the window's
radius: square here, 6 px if a 12 px radius ever comes back, which measured 0.9 to 1.0 on
xrender and Mesa glx). The template also centres the shadow (offset-y -28, was
-22), which had left the top corners darkest, and gives the `focused` rule
`clip-shadow-above`: i3 never raises a tiled window, so a neighbour stacked above the
focused one laid its dark shadow on that side of the ring (9 % dimmer before, 21 % with the
spread; now 0). An unpatched picom ignores the key and only the corners suffer.

`picom-dock-over-shadows.patch` draws a dock window after the windows above it that cover no
part of it (`raise_docks` in picom's `layout.c`), so that nothing outlines the bar. i3 stacks
its windows above the bar, so their shadows (up to 36 px, over a 16 px gap) were drawn after
it. The bar used to have `clip-shadow-above` to keep its islands clean, but that cuts the
shadows along the edge of the whole transparent window: a clean strip across the wallpaper,
with a step of 15 of 255 at its lower edge in a light theme. Now the shadows fade out behind
the islands (no step over 3). A window that covers part of the bar (fullscreen, a floating
one dragged there) stays above it. On an unpatched picom, the apt one too, the shadows fall
on the islands' lower edge instead; `clip-shadow-above` must not come back.

Lint compares `vendor/bin/VERSIONS`, which names the patches of the build, with
`vendor/patches`, and checks that `vendor/bin/picom --help` lists `--shadow-spread`.

Use the vendored binaries only through
`spark_vendor_bin NAME` (bash) or `sparklib.vendor_bin(NAME)` (python). These return the
path only when the binary runs here (ldd clean and `--version` OK), and cache the verdict per
binary mtime and dpkg-status mtime. Otherwise fall back to the apt binary. On the host
today they report "not usable" until the user runs setup-system.sh; that is expected. Never
modify vendor/.

### 17.3 Ownership in this pass

| owner | files |
|---|---|
| fx | `templates/picom.conf` (new: v13 config, rendered to `config/picom/picom.conf`), `config/picom/animations.conf` (new), `config/picom/picom-legacy.conf` (new: today's v10 file, moved), `bin/spark-compositor`, `config/alacritty/alacritty.toml`, `templates/alacritty-theme.toml`, `templates/i3-theme.conf` |
| lock | `bin/spark-lock` |
| bar | `config/polybar/**`, `templates/polybar-colors.ini`, `bin/spark-wsnames` (new) |
| menus | `config/rofi/*.rasi` (all, including keys.rasi and the new `launcher.rasi`, `power.rasi`, `confirm.rasi`; styling only), `templates/rofi-colors.rasi`, `bin/spark-power`; the look parts of `bin/spark-palette`, `bin/spark-clip`, `bin/spark-mark` (no behaviour changes) |
| wall | `bin/spark-wallpaper-gen.py`, `bin/spark-wallpaper`, `config/rofi/wallpaper.rasi` (new), `wallpapers/README.md` |
| themegen | `bin/spark-theme`, `themes/*.theme`, `templates/xsettingsd.conf` (new, rendered to `config/xsettingsd/xsettingsd.conf`), `config/rofi/themes.rasi` (new) |
| extras | `bin/spark-fetch` (new), `bin/spark-osd` (new), `bin/spark-showcase` (new), `templates/dunstrc`, `templates/cava` (new, rendered to `config/cava/config`) |
| wiring | everything shared, applied after the others: `config/i3/config`, `bin/spark-autostart`, `bin/spark-launch`, the behaviour of `bin/spark-palette`, `lib/*`, `spark.conf`, `packages.txt`, `install.sh`, `uninstall.sh`, `setup-system.sh`, `README.md`, `docs/DESIGN.md`, `cheatsheets/*`, `test/*`, `.gitignore`, `config/i3/config.d/README` |

Anything you need from a file you do not own goes in your result as a **wiring request**
(file, exact change, reason). The wiring owner applies them after everyone finishes.

### 17.4 Contracts between owners

- **Theme keys (themegen).** Every theme gains the string keys `gtk_theme` and
  `icon_theme`: the installed Yaru accent variant nearest the theme's accent hue, e.g.
  `Yaru-purple-dark`. The spark theme keeps `Yaru-nvidia-dark` / `Yaru-nvidia`. A theme may
  also gain an optional `wallpaper=<absolute path>` (themes made from an image). Template
  tokens stay as in §6; `{{gtk_theme}}` renders the raw string.
- **Registry (themegen adds the rows):** `picom.conf` → `config/picom/picom.conf`,
  `xsettingsd.conf` → `config/xsettingsd/xsettingsd.conf`, `cava` → `config/cava/config`. A
  missing template is skipped with a warning, as today. install.sh links `~/.config/cava`
  (wiring).
- **`spark-theme apply`** also runs `spark-compositor reload` (if picom is running) and
  `pkill -HUP -x xsettingsd`, and still calls `spark-wallpaper set`.
- **Compositor (fx).** `spark-compositor` picks the vendored v13, else the apt v10 with
  `picom-legacy.conf`. With v13 it writes a runtime config `$SPARK_RUN/picom.conf` that
  includes the rendered `config/picom/picom.conf`, plus `animations.conf` when
  `ANIMATIONS=on`. Use libconfig `@include` with absolute paths if picom accepts it, else
  concatenate (picom v13 accepts `@include` with absolute paths; see §9). Subcommands:
  `toggle|on|off|status|reload|start|animations [on|off|toggle]`. `status` prints one line
  such as `on v13 (vendored) animations=on` or `off`. `reload` rebuilds the runtime config
  and makes picom re-read it once (SIGUSR1, unless picom's own file watcher already reset
  it). `start` is spark-autostart's quiet start. Backend: glx with vsync, overridable by
  `SPARK_TEST_PICOM_BACKEND` (the test harness sets xrender). picom's process name stays
  `picom` (launch.sh picks the bar by it).
- **Image paths (wall writes them; menus and lock read them):**
  `${XDG_CACHE_HOME:-$HOME/.cache}/spark-desktop/panel.png` (a portrait crop of the current
  wallpaper for the launcher's image panel, about 640x1000) and `.../lock.png` (the current
  wallpaper, darkened and softly blurred, at the largest monitor's size, for
  `LOCK_STYLE=wallpaper`). Both are refreshed by every `spark-wallpaper set|new|style`.
  Readers must still look fine when either file is missing: rofi falls back to a
  `linear-gradient`, and the lock falls back to `blur`.
- **Wallpaper styles (wall).** Add at least three high-quality styles beside `contours`
  (`contours` may be improved too), and pick a default per theme. The wiring owner writes
  `wallpaper_style=` into the theme files only if themegen did not (done: midnight aurora,
  spark contours, catppuccin nebula, gruvbox dunes; waves is picker-only). `WALLPAPER_STYLE=theme`
  uses the theme's own style. New subcommands: `spark-wallpaper styles` (list),
  `style NAME|next`, and `pick` (a rofi grid of thumbnails, styled by
  `config/rofi/wallpaper.rasi`).
- **Lock (lock).** Uses vendored i3lock-color when it is usable **and** `/etc/pam.d/i3lock`
  exists, else today's i3lock path. The look: background per `LOCK_STYLE` (`blur` = a
  heavily blurred and darkened screenshot so no text stays readable; `wallpaper` =
  lock.png; `pixel` = today's), a large clock and date, a themed ring indicator (`accent2`
  ring, `accent` key highlight, `warn` backspace, `urgent` wrong, `info` verifying), the
  hostname in muted text, and JetBrainsMono Nerd Font. Fail-safe: if i3lock-color exits
  non-zero within about 1 s (bad flag, crash), lock again at once with plain i3lock; the
  screen must never be left unlocked. Keep `-n` (xss-lock), `-e`, `-f`, the dunst pause,
  and the "already locked" check (which also covers `i3lock-color`). Never pass power-key
  flags.
- **Bar (bar).** Floating islands: a fully transparent bar window with three rounded,
  translucent islands. Left: launcher plus workspaces. Centre: clock and date. Right: the
  status groups. Polybar draws each island with the pill caps. Workspace pills show
  `number + app icons` when `WS_ICONS=on`: `bin/spark-wsnames`, an i3ipc daemon
  (single-instance, reconnecting like spark-autotile), renames workspaces to `N <icons>`
  (a space, no colon: polybar prints the name verbatim, and `strip-wsnumbers` would turn a
  bare `N` into `N N`) from a WM_CLASS → nf-md glyph table, at most 4 distinct icons, then
  `+n`. It renames only on change, keeps the number prefix so `workspace number N` still
  works, and restores plain `N` when WS_ICONS is off or on exit. CLI: `spark-wsnames
  [--restore|--toggle|--print]`; the i3 tick payload `spark:wsnames` re-reads spark.conf.
  launch.sh starts it, and spark-autostart restarts it if it died. Every §10 module keeps
  working. Without a compositor (no alpha) the bar falls back to the solid v1 look
  automatically (launch.sh already knows whether picom runs).
- **Menus (menus).** A new look for every rofi menu, sharing one family:
  - the launcher (drun, run, window): an image panel from panel.png beside the list, icons
    from Papirus-Dark;
  - the palette and the cheatsheet: same function, restyled;
  - the power menu: a row of big glyph buttons (lock, log out, reboot, power off; **no
    suspend**) plus a compact confirm row. Confirmations still default to No and still
    need Enter;
  - clipboard, marks and dunst's menu;
  - `themes.rasi` (theme picker, owned by themegen) and `wallpaper.rasi` (owned by wall)
    follow the same family. The menus owner publishes the shared tokens (sizes, radii,
    paddings) in a comment at the top of spark.rasi.
- **Extras (extras):**
  - `spark-fetch`: themed system info that works over SSH without X, in under 150 ms
    (cache slow probes such as nvidia-smi for 60 s in `$SPARK_RUN`). An original
    spark/lightning ASCII mark is shaded `accent`→`accent2` in 24-bit colour when the
    terminal supports it, else in the 16 ANSI colours. Info: user@host, OS, kernel,
    uptime, packages, shell, WM, theme, terminal, font, CPU (core types), GPU (GB10, driver,
    CUDA), unified memory, disk, network status (read-only), and colour blocks.
  - `spark-osd volume up|down|mute|mic-mute`: wpctl, then a dunst notification with a
    progress bar (`-h int:value:N`, `-h string:x-dunst-stack-tag:spark-osd`, low urgency,
    about 1.2 s). Quiet if there is no audio.
  - `spark-showcase`: opens a "rice" layout for screenshots on a free workspace, for
    example the fetch, btop, cava (if installed) and the cheatsheet or vim.
  - The dunstrc restyle covers the OSD progress bar (`highlight` = accent, with a track),
    icons, and per-urgency frames.
  - The cava template renders a theme gradient (3 stops: accent2, accent, accent).
  - Wiring: `spark-launch visualizer|fetch|showcase`, open mode `v` (cava), `Shift+v` (VPN
    status, moved from `v`) and `i` (the fetch card, floated by the i3 rule for instance
    `spark-fetch`), the volume keys through `spark-osd`, and palette rows for all three.
- **New settings** (defaults in lib/spark.sh, lib/sparklib.py and spark.conf):
  `ANIMATIONS=on`, `LOCK_STYLE=blur` (`wallpaper` since §18), `WS_ICONS=on`,
  `WALLPAPER_STYLE=theme`.

### 17.5 How to work and verify (every owner)

- Write repo files with the Write and Edit tools, not shell redirection (an earlier
  shell-created tree vanished). `chmod +x` through Bash is fine.
- **Nerd Font glyphs in the BMP Private Use Area (U+E000–U+F8FF: powerline, nf-fa, nf-oct,
  nf-cod) are silently stripped when written through the Write tool or a heredoc.** Prefer
  nf-md glyphs (U+F0000 and up), which survive. Where a BMP glyph is essential (the
  powerline round caps U+E0B6/U+E0B4), produce it with an escape at runtime (bash
  `$'\ue0b6'` or `printf`, python `"\ue0b6"`). Verify codepoints by dumping them.
- Test only in Docker (`spark-desktop-test`). Mount a **copy** of the repo plus the font dir,
  never all of `$HOME` or the live display. Use `test/xvfb.sh` and `test/run.sh --shell`, or
  your own scripts in a scratch directory outside the repo. The vendored
  binaries are inside the repo copy. Use picom's xrender backend in Xvfb (§16).
- **Look at your own screenshots** (open the PNGs) at 3440x1440 for all four themes, plus
  2560x1440 where layout matters. Iterate until they look excellent, not merely correct:
  alignment, baselines, padding, clipping, contrast, and how it sits with the other pieces.
  Report the final screenshot paths.
- Keep shellcheck, py_compile, `spark-theme check` and `test/lint.sh` clean for your files.

## 18. Third pass: editor cohesion, polish and robustness

The third pass made the editor part of the desktop, took a critic's list of the last
"stock i3" tells, and fixed what three reviewers found (keys and vim-ness, session
robustness and GNOME coexistence, every script's correctness). Everything in §2 still
applies; sections 1–17 above are updated in place, and this section says what is new.

### 18.1 Editor cohesion: the contract (vim and tmux)

The host has vim 9.1 (Debian's `vim.basic`: no clipboard, `+termguicolors +timers
+popupwin +terminal`), no `~/.vimrc`, no `~/.vim`, no neovim, and tmux 3.4 with the user's
own `~/.tmux.conf` (§1). The zsh prompt (powerlevel10k, fixed 256-colour values) is left
alone.

- **`config/vim/vimrc`** sources `$VIMRUNTIME/defaults.vim` first, then adds the repo's
  `config/vim` to `'runtimepath'` (it resolves the `~/.vimrc` link to find it). The
  baseline: `number` + `relativenumber`, `cursorline` (focused window only),
  `termguicolors` where the terminal announces truecolor (and `t_8f`/`t_8b` inside tmux),
  `signcolumn=yes`, `scrolloff`, `incsearch`/`hlsearch`, `ignorecase` + `smartcase`,
  `splitright`/`splitbelow`, `hidden`, `wildmenu` with `wildoptions=pum`, `undofile`, quiet
  `listchars` and `fillchars`, and cursor shapes like zsh's vi mode. Undo, swap, backup,
  viminfo, netrw history and the `zg` word list (`'spellfile'`, `spell/en.utf-8.add`)
  live in `~/.local/state/vim` (mode 0700; never in the repo or `~/.vim`; an old
  `~/.viminfo` is copied once, before vim reads `'viminfofile'`, so every file's marks and
  `v:oldfiles` come along), with no undo or swap files for `/tmp`, `/dev/shm`, `/run/user`,
  `~/.config/credentials` and the files that hold keys (`~/.zshrc`, `~/.zshenv`,
  `~/.bashrc`, `~/.profile`, `~/.netrc`, `~/.git-credentials`, `*.env`). Leader is Space
  with ten mappings (`w y p P h e b s l z`; `Space s` is `:%s/\C\<word\>//g`, exact case
  despite smartcase), none over a core key or motion, every one on `cheatsheets/vim.tsv`.
  `~/.vimrc.local` is sourced last, and the status line's glyphs are worked out after it;
  `g:spark_glyphs = 0` and `g:spark_yank_flash = 0` are its two knobs. No `ModeChanged`
  autocommand (vim 9.1 redraws the mode pill by itself; a `redrawstatus` there made
  macros and `:g`/`:normal` 4-8x slower and defeated 'lazyredraw'). No plugins, no plugin
  manager, no network; about 3 ms of start-up on the X925 cores (6 on the A725s).
- **The status line** is drawn like the bar's islands from highlight groups of the scheme:
  a mode pill (accent normal, accent2 insert, warn visual/select, urgent replace, ok
  command, info terminal), the file island (folder dim, name bold, a modified dot in warn,
  a read-only lock), the filetype (encoding and format only when unusual) and a position
  island; width-aware, with a recording indicator, a quiet line for inactive windows, a
  workspace-style tabline, and a 180 ms yank flash. Under another colorscheme it falls back
  to plain text.
- **`templates/vim-colors.vim`** → `config/vim/colors/spark.vim` (registry, §6): a complete
  scheme from the palette. `Normal` has `guibg=NONE`, so alacritty's translucency shows
  through (gvim gets a background); syntax, UI, diff, spell, popup menu, statusline,
  tabline, netrw, gitcommit and terminal groups; `g:terminal_ansi_colors`; cterm fallbacks
  through the 16 themed ANSI slots. Running vims check the file's mtime every 2 s and on
  `FocusGained`, and reload it. A missing file falls back silently to `habamax`. It needs
  vim 9.0 or newer (compiled Vim9 functions); older vims fall back too.
- **`templates/tmux-theme.conf`** → `config/tmux/spark-theme.conf` (registry, §6): a
  transparent status bar of islands like the desktop bar (a session island with the bolt;
  the windows with the current one an accent pill, a bell an urgent pill, activity in
  warn; a warn pill for the prefix or a pane mode; the host; a clock island), pane borders
  (active in accent), message, mode and menu styles, and `terminal-features[90/91]` RGB for
  alacritty (TERM=xterm-256color) so vim's truecolor survives tmux; `set -g
  @spark_truecolor off` above the theme line in `~/.tmux.conf` leaves slot 90 unset (a
  `%if` in the theme, so `spark-theme apply` keeps it off). It sets no key binding and no
  behaviour option (lint checks a list of them), and sourcing it again is idempotent
  (indexed `terminal-features`).
- **Install and uninstall** (§8, §15): `~/.vimrc` is linked only when neither `~/.vimrc` nor
  `~/.vim/vimrc` exists; otherwise one row tells the user to `source
  ~/spark-desktop/config/vim/vimrc` from theirs. `~/.tmux.conf` is copied into the run's
  `backups/` folder, then gets exactly one marked line at its end; deleting it opts out for
  good (the mark file). `uninstall.sh` removes exactly that line and the link.
  `spark-theme apply` re-sources the file only in a running tmux server (`tmux -N`) and
  only while the user's config still sources it.
- **`packages.txt`** gains `vim-gtk3`: terminal vim with `+clipboard`, so `"+y` (and
  `Space y`) reaches the X clipboard and CopyQ; it becomes `/usr/bin/vim` through the
  alternatives system. The generated scheme and tmux theme are git-ignored.
- The cheatsheet gains the page `vim` (§11), the palette two rows "Edit config: vim" and
  "Edit config: tmux" (`spark-launch edit-config vim|tmux`), and spark-showcase's vim pane
  opens with `search()` instead of `/`, so hlsearch leaves no highlight in screenshots.

### 18.2 The visual polish (the critic's list)

| id | change | where |
|---|---|---|
| C1 | the focused frame is the accent on all four edges (split indicator = accent) | `templates/i3-theme.conf` |
| C2 | `_NET_FRAME_EXTENTS` on every client, so picom's rounded corners keep the 2 px ring (windows are square since; kept for exact insets) | `bin/spark-autotile` (FrameHint) |
| C3 | palette rows: nf-md glyphs in accent2 instead of full-colour Papirus icons | `bin/spark-palette`, `sparklib.glyph_png` |
| C4 | `LOCK_STYLE=wallpaper` is the default; the ring is wider (264 px) and the clock smaller (120 px) | `spark.conf`, `lib/*`, `bin/spark-lock` |
| C5 | the mark prompts are one-key rofi menus (`config/rofi/mark.rasi`), not i3-input's red box | `bin/spark-mark` |
| C6 | every workspace is a chip: unfocused on `bg_hl`, visible on `border` | `config/polybar/scripts/lib.sh` |
| C7 | tab titles at 11 pt; the focused tab is a raised `bg_alt` block, no 1 px outline | `config/i3/config`, `templates/i3-theme.conf` |
| C8 | the welcome card: keys in the accent in one column, no icon (`[spark_plain]`) | `bin/spark-autostart`, `templates/dunstrc` |
| C9 | CopyQ out of the tray (`disable_tray`, with `hide_main_window` so no server start maps its window) | `bin/spark-autostart`, `bin/spark-clip` |
| C10 | the dropdown hangs from the top of the workspace (y 64), centred across | `bin/spark-dropdown` |
| C11 | the wallpaper picker is one row of N cards, never a grid with a hole | `bin/spark-wallpaper` |
| C12 | cheatsheet section headers never match a search (WORD JOINERs) | `bin/spark-keys` |
| C13 | the clipboard menu hangs at 16 % and is only as tall as the history | `config/rofi/clip.rasi` |
| C14 | notification cards on the window grid (`offset = 16x64`); spark-desktop's own cards show themed glyphs (§18.3) | `templates/dunstrc`, `lib/*`, `bin/spark-theme` |

Also: launch.sh nudges the bar's ipc hooks a second time about 2 s after a launch (a lost
first nudge left a literal `%output%` on the dnd module under load).

### 18.3 Glyph icons

`sparklib.glyph_png(glyph, colour, px, out, em)` draws one Nerd Font glyph (the font from
`fc-match 'JetBrainsMono Nerd Font:style=Regular'`; nothing when fontconfig falls back to
another font) centred on a transparent square, written atomically. Two users:

- the palette (`glyph_icon`): 24 px, accent2, cached per colour under
  `~/.cache/spark-desktop/glyphs/<rrggbb>/<codepoint>-24.png`;
- spark-desktop's own notifications: `sparklib.NOTIFY_GLYPHS` maps the icon names the
  scripts already pass (`preferences-desktop-theme`, `system-lock-screen`,
  `video-display`, `dialog-warning`, …) to an nf-md glyph and a theme colour key (accent2;
  info, warn and urgent for the dialog icons). `spark-theme render` and `apply` draw them at
  48 px into `~/.cache/spark-desktop/notify-icons/<name>.png` (about 17 files, in
  milliseconds), so they always match the rendered theme. `sparklib.notify` and bash
  `spark_notify` swap `-i NAME` for that file when it exists (a file test, no python per
  notification), as does spark-lock's "Locking in 15 s". Every call site stays unchanged;
  without PIL or the font the Papirus names are used as before. spark-shot keeps the
  screenshot itself as its icon.

### 18.4 Robustness (the reviews)

The reviewers' confirmed findings were all fixed except where noted:

- **Keys.** The palette matches plain words (`-matching normal -tokenize`) on digit-free
  markup, so typed i3 commands run as typed (K1); the cheatsheet keeps its own order and
  its headers cannot match (K2, C12); key spellings such as `mod+enter` find their row
  (K11); `Super+/` and `Super+;` close what they opened (K12); a terminal key always gives
  a terminal (K3, §9 `spark_term`); marks: no `-auto-select`, the letter is swallowed
  with no marks, and `Ctrl+[` cancels (K4, K5); gaps `0` re-centres (K6); a locked Caps
  Lock is released before Caps becomes Esc/Ctrl (K7); one-page menus ignore the page keys
  (K8); the power menu moves with `Ctrl+h/l` (K9); mozc's direct-input start is explained
  (K10); the apps sheet's `Shift+Delete` row is honest (K13); a chosen split sticks (K14).
- **Session.** uninstall.sh offers only recorded packages, as `apt-mark auto` +
  `autoremove` (R1); picom starts under timeouts after the idle lock, a crashing v13 is
  replaced for the login, and `Super+Shift+Esc` turns the compositor off blind (R2, R3);
  a keyboard grab no longer leaves the screen unlocked (R4); title.py reads IPC safely
  (R5, B7); tests run as uid 1999 (R6); dunst is D-Bus-activated only under i3 (R7); the
  bar has no `--reload` watcher (R8); the power button asks first (R9); setup-system.sh
  shows apt's real plan, upgrades included (R10); README says what the packages add to
  GNOME (R11; no autostart mask, which rule 6 forbids, and the failed picom start is
  harmless); a non-numeric `IDLE_LOCK` no longer disables the lock (R12); the reload
  watcher restarts a dead xss-lock (R13; the fake-logind harness half was not built).
- **Scripts.** A theme switch keeps do-not-disturb (B1); a malformed colour is refused
  before anything is written (B2); `spark-theme apply` and `spark-compositor` stay out of
  GNOME (B3); every pgrep and pkill is scoped to this PID namespace (`spark_pgrep`,
  `spark_pkill`, `sparklib.pids`), so test containers of the same uid are never seen or
  killed (B4); wallpaper pruning only touches marked renders (B5) and `--thumbs` only its
  own cards (B6); the bar shows the Wi-Fi signal, never the ESSID (B8); `workspace 3` in
  the palette means `workspace number 3` (B9); one bar relaunch per theme switch (B10); an
  OOM-killed locker relocks (B11); `spark-keys --print` uses 24-bit colour only with
  `COLORTERM` (B12).

### 18.5 Ownership in this pass

| owner | files |
|---|---|
| vim (editor cohesion) | `config/vim/**` (except the generated `colors/spark.vim`), `templates/vim-colors.vim`, `templates/tmux-theme.conf`, `cheatsheets/vim.tsv` |
| visual | `templates/i3-theme.conf`, `templates/dunstrc`, `config/rofi/clip.rasi`, `config/rofi/mark.rasi` (new), `config/rofi/wallpaper.rasi`, `config/polybar/launch.sh` |
| codefix | the reviews' fixes: `bin/*` (most), `lib/*`, `config/i3/config`, `config/polybar/scripts/title.py` and `modewatch.sh`, `config/dbus/org.freedesktop.Notifications.service` (new), `cheatsheets/apps.tsv`, `install.sh`, `uninstall.sh`, `setup-system.sh`, `test/*` |
| critic, reviewers | read-only: prototypes, findings and verdicts |
| integrator | every cross-owner request (the vim wiring in spark-theme, install.sh, uninstall.sh, spark-keys, lint and spark-showcase; the critic's patches; C14b), `README.md`, `docs/DESIGN.md`, `packages.txt`, `.gitignore`, the test image rebuild, `docs/screenshots/` |

### 18.6 What the harness can and cannot show

lint now runs the editor section with vim present (the image installs `vim-gtk3`), and the
scenario passes in all four themes at 3440x1440 and in midnight at 2560x1440. Not visible
in Docker: blur (GL-only), picom's glx corner drawing on NVIDIA for C2 (checked on Mesa glx
with core-X windows), logind's power-key inhibitor (no logind in the container), an OOM
kill of the locker, ibus-mozc, a real Wi-Fi interface, and tray icons that only the host
adds through dex (nm-applet, ibus).

### 18.7 The final review

A last review of the integrator's late edits, of the host and of the editor found these;
all are fixed, and each fix has a lint or scenario check where one fits:

- **tmux line round trip** (A1, A3). uninstall.sh filters `~/.tmux.conf` as bytes
  (`LC_ALL=C grep -a`: in a UTF-8 locale grep silently dropped a non-UTF-8 line, and
  emptied a file with a NUL), refuses with a warning unless exactly the theme lines went,
  and takes off the newline install.sh added after a last line that had none (the mark
  file says `added-newline:<old size>`). A `~/.tmux.conf` that links to nothing is left
  alone by install.sh (it used to create the link's target), and uninstall.sh never
  removes a link. Lint: a fixture with a Latin-1 byte and no final newline must come back
  byte for byte (`cmp`); a dangling link must survive both scripts.
- **CopyQ's window** (A2). `hide_main_window true` beside `disable_tray true`: every server
  start used to map and focus CopyQ's window for a moment, and Esc or `close_on_unfocus`
  "minimized" a shown window, which i3 ignores. Scenario: i3's window events during
  autostart show no CopyQ window.
- **The D-Bus file in a running session** (H2). The user bus outlives logins (linger) and
  reads a service file in a new folder only after a reload, so install.sh and uninstall.sh
  call `ReloadConfig` (§8). Lint: install.sh against a bus started before the folder
  existed, then a notification under GNOME's environment starts no dunst.
- **Input sources** (H3). `IME_ENGINES=auto` (the new default) follows GNOME's input
  sources, today us and ir, so Super+Space reaches Persian instead of a stale mozc; a
  non-US layout keeps US as XKB group 1 with its own group locked, because i3 resolves
  bindings in group 1 (§9 `spark-ime`). Checked once with the host's ibus 1.5.29 in the
  test image: ibus's panel alone set `ir` and Super+H/Super+1 stopped working; after
  `spark-ime toggle`, `us,ir` with group 2 locked, all bindings fire, also after an i3
  reload and back in US. Lint: `spark-ime engines` against a gsettings stand-in and
  `test/fixtures/ibus-simple.xml`.
- **Whose display** (H5). `spark_on_i3` / `sparklib.on_i3` (§9 `spark-compositor`) replace
  the `XDG_CURRENT_DESKTOP` tests in spark-compositor, spark-ime, spark-input,
  spark-display, launch.sh and spark-theme. README tip for tmux's `update-environment`
  (the theme itself sets no behaviour option). Lint: the check on an X display with and
  without i3, through spark-compositor and spark-input too.
- **vim** (V1–V8). `Space s` matches the exact case; no `ModeChanged` redraw (4-8x faster
  `:normal`, `:g` and macros, 9-16 MB less terminal output over SSH); `~/.viminfo` copied
  whole once; `g:spark_glyphs` from `~/.vimrc.local` and a Nerd Font `'guifont'` from
  `~/.gvimrc` take effect (`GUIEnter`); no undo files for the shell startup files, which
  hold API keys; `zg` writes to `~/.local/state/vim/spell`; `@spark_truecolor off` is the
  tmux opt-out that survives `spark-theme apply`; the netrw `gh` row is honest.

## 19. Fourth pass: Alt as the main modifier (`MOD`)

The user wanted Alt instead of Super. `MOD` (§5) picks the key. `super` stays the default and
today's behaviour, byte for byte: the cheatsheet's pages (printed and as rofi rows), the
palette's rows, every `-h` text and the 171 bindings i3 loads were compared with the
previous commit.

### 19.1 How the choice reaches i3

- **Not through an include.** i3 4.23 expands a file's variables before it reads any of its
  includes, so a `set` in an included file never reaches the including file's lines (a
  later sibling include does see it). Checked in the test image with `i3 -C` and with a real
  i3 on Xvfb pressing Super+t and Alt+t: a generated `set $mod Mod1` included where `$mod`
  was set left every binding of the main config on Mod4. `i3 -C` does not notice either way;
  an unexpanded `$mod+t` passes it.
- **X resources.** `config/i3/config` reads both variables with `set_from_resource $mod
  spark.mod Mod4` and `set_from_resource $alt spark.alt Mod1`. i3 reads the resource
  database each time it loads its config (start, reload, restart); without the resources it
  falls back to Mod4 and Mod1, so a session that never merged them is exactly the old one.
  `i3 -C` never reads them (it takes the fallback even with a display).
- **`spark_mod_apply`** (lib/spark.sh) merges `spark.mod` and `spark.alt` for MOD (super:
  Mod4, Mod1; alt: Mod1, Mod4) with `xrdb -nocpp -merge`, returns 0 when they changed (i3
  then holds the old ones and must reload) and logs an unknown MOD value. spark-session runs
  it before i3 starts; spark-autostart's xrdb step runs it at every start, reload (through
  the reload watcher) and restart, and reloads i3 once when it changed. So after editing
  MOD, one reload (`Super+Shift+C`) is enough: it still loads the old resources, the
  watcher's re-apply merges the new ones and reloads i3 again, and that reload's re-apply
  finds nothing to change. A plain-i3 login gets Alt the same way. Without a running reload
  watcher a reload re-applies nothing, however often; a restart (`exec_always` re-runs
  spark-autostart, which also starts the watcher again) or a new login does.
- **The window screenshot stays `Super+PrtSc`** (`Mod4+Print`, not `$mod+Print`). With
  MOD=alt, `$mod+Print` would be Alt+PrtSc, which is the kernel's Magic SysRq chord, not a
  key: the kernel's sysrq input filter sits on every keyboard, holds Alt+SysRq back from X
  until Alt is released, and takes each key pressed meanwhile as a SysRq command. Ubuntu's
  `kernel.sysrq=176` (`/etc/sysctl.d/10-magic-sysrq.conf`) enables sync, remount read-only
  and reboot/power-off, so Alt+PrtSc followed by the toggle-bar key (Alt+B) would reboot at
  once, and Alt+O (open mode) power off. (Under X the key also types Sys_Req with Alt
  held, XKB's `PC_ALT_LEVEL2` type, so `$mod+Print` would not even match.) Nothing binds an
  Alt+PrtSc chord, and the helpers leave `Super+PrtSc` as it is (§19.2).
- **Keys only Alt needs.** i3 also expands variables in an `include` path: the bindings end
  with `include mod-$mod.conf`, i.e. `config/i3/mod-Mod1.conf` with MOD=alt and
  `mod-Mod4.conf` (which binds nothing) with MOD=super. mod-Mod1.conf holds bindings hidden
  from the cheatsheet. `$alt+space`, i.e. Super+Space, runs `spark-ime toggle`: ibus's own
  switcher hotkey is `<Super>space` (`org.freedesktop.ibus.general.hotkey triggers`, the
  host's ibus-ui-gtk3 panel), which ibus grabs when i3 does not hold it, and it would switch
  engines without spark-ime's layout care (§18.7 H3). `$alt+Return`, `$alt+Shift+Return`
  and `$alt+q` are `nop`: left unbound, the old habit keys reach the focused window, where
  a terminal takes Super+Enter as Enter and runs a half-typed command (seen on Xvfb).
- Nothing is generated or rendered for MOD: `spark-theme render` does not read it.

### 19.2 What follows MOD

- **One rule, two helpers.** Text names keys as for MOD=super; bash `spark_keys [TEXT]` (no
  TEXT: a filter for help texts) and `sparklib.keys(text)` give what to press. With
  MOD=alt, Super and Alt trade places in every key combination that names Super (`Super+/`
  → `Alt+/`, `Super+Alt+N` → `Alt+Super+N`, rofi's `Super+slash` → `Alt+slash`); a
  combination without Super (an app's Alt+B, tmux's M-h shown as Alt+H) stays as it is, and
  so does `Super+PrtSc` (§19.1). Also `spark_mod` / `sparklib.mod()` (super or alt),
  `sparklib.mod_names()` (the key names of `$mod`, `$alt`) and `sparklib.mod_resources()`.
  Lint holds the two helpers to the same output.
- **Users:** the cheatsheet (the i3 page names the modifiers i3 uses, `$mod` first, and
  takes `set_from_resource` values from `mod_resources()`, so `--print` needs no X; i3
  descriptions; the TSV pages' descriptions; the search words `mod`, `$mod` and `alt`; its
  `-kb-cancel`; `-h`), the palette (hints, `-kb-cancel`, `-h`), spark-autostart's welcome
  card, spark-mark's notifications and footer, spark-launch's force-kill notice,
  spark-theme's "not on an i3 display" message, the `-h` of spark-clip, spark-power and
  spark-autotile, and the closing notes of `install.sh`, `uninstall.sh` (in-session warning)
  and `setup-system.sh`.
- **Left alone, on purpose:** an app's own keys (the TSV key columns: rofi keeps its
  `Super+1…0` row keys with MOD=alt), comments, the README (it says Super and explains
  MOD=alt in "Prefer Alt?"), polybar's mode hints (they name no modifier). xcape
  (`Caps_Lock=Escape`), picom's rules and the keys scripts send (Escape, Caps_Lock) do not
  involve Super.
- With MOD=alt i3 takes the Alt combinations it binds, so apps no longer get them (zsh's
  Alt+., a browser's Alt+←, Alt+Tab). The cheatsheet's tmux and TSV pages say so: with
  MOD=alt a row whose key (any step or alternative of it) i3 binds with Alt outside its
  modes gets " · taken by i3" (`mark_taken`; today alacritty's vi-mode Alt+V and tmux's
  prefix Alt+1…5 and Alt+arrows). rofi's rows are exempt: rofi holds the keyboard while its
  menu is open.

### 19.3 Files

`lib/spark.sh`, `lib/sparklib.py` (the default and the helpers), `config/i3/config`,
`config/i3/mod-Mod1.conf` and `mod-Mod4.conf` (new), `bin/spark-session`,
`bin/spark-autostart`, `bin/spark-keys`, `bin/spark-palette`, `bin/spark-mark`,
`bin/spark-launch`, `bin/spark-theme`, `bin/spark-clip`, `bin/spark-power`,
`bin/spark-autotile`, `bin/spark-input` (§19.5), `install.sh`, `uninstall.sh`, `setup-system.sh`, `test/checks.py`,
`test/lint.sh`, `test/scenario.sh`, `test/run.sh`, `test/README.md`, `README.md`,
`config/i3/config.d/README`, this file; `spark.conf` gains the line `MOD=super`.
`test/fixtures/keymap.txt` checks the default; its window-screenshot row says `Mod4+Print`
(§7).

### 19.4 Tests

- lint, section "MOD=alt": bash and python read MOD alike and an unknown value means super,
  logged; `spark_keys` and `sparklib.keys` agree for both values (super changes nothing);
  `i3 -C` on the config as i3 loads it with MOD=alt (`$mod` Mod1, `$alt` Mod4,
  mod-Mod1.conf); no key bound twice in one mode with MOD=super and with alt (`checks.py
  i3-dupes`, since `i3 -C` cannot see this); what the cheatsheet, the palette and the `-h`
  texts show with MOD=alt (Super+PrtSc kept, exactly the three app rows marked "taken by
  i3", none with MOD=super); the rofi close keys spark-keys and spark-palette pass rofi
  (Super for the default, Alt for alt); spark-mark's notifications and footer, spark-launch's
  force-kill notice and spark-theme's message, through stand-ins for notify-send, rofi,
  i3-msg and xdotool. On the lint's Xvfb: `spark_mod_apply` merges the resources and
  reports one change; a real i3 with the real config (minus its autostart) loads Mod1
  bindings, mod-Mod1.conf and `Mod4+Print` (no Alt+PrtSc chord), then Mod4 and
  mod-Mod4.conf after MOD=super and a reload, with no errors; rofi takes the Alt close keys
  without its error dialog.
- scenario: `SPARK_TEST_MOD=alt` (or `test/run.sh --mod alt`) sets MOD=alt in the copy's
  spark.conf before the install and walks the same keymap with Alt, plus checks of its own:
  spark-session merged the resources before i3 started (its spark.log line; Mod1 bindings
  and mod-Mod1.conf loaded) and spark-autostart had no reload to do, the welcome card says
  Alt+/, Alt+; and Alt+Enter, Super+Return in a terminal neither runs the typed command nor
  opens a terminal, `Alt+;` closes the palette, and `Super+PrtSc` takes a window
  screenshot. The default walk is unchanged.
- Both parts pin MOD in the repo copy, whose spark.conf is the user's own: lint to super
  (its MOD=alt checks use a copy of their own), the scenario to `SPARK_TEST_MOD` (super
  unless set). A spark.conf that says `MOD=alt` therefore changes no default result.
- The toggle (§19.5): lint runs `spark-input mod` without a display on a copy (print, set,
  toggle, any case, a bad value refused, the comment column kept, the reload key named for
  the MOD that still runs) and checks the palette row's state and hint and the cheatsheet's
  System-mode row for both values. Both scenario walks press `$mod+x`, then `m`: spark.conf,
  the X resources and i3's bindings switch to the other key, and the other key then opens
  System mode, where `m` switches back.

### 19.5 Switching without editing: `spark-input mod`

The user asked for a switch that needs no editing. `spark-input mod super|alt|toggle` (and
`mod-toggle`) saves MOD with `spark_conf_set`, which keeps the line's comment column, and,
when i3 runs the display (`spark_on_i3`), applies it at once: `spark_mod_apply`, then one
`i3-msg reload` when the resources changed. The reload watcher's re-apply then finds
nothing to change, so i3 reloads once. A notification names the new keys ("Main key: Alt":
Alt+Enter, Alt+/, Alt+;, and Alt+X then M to switch back), written for Super and passed
through `spark_keys` with the new MOD. Without a display, or with another desktop on it
(SSH, GNOME), it only saves, and names the reload key of the MOD that still runs. `spark-input
mod` alone prints super or alt. Two ways in, both relative to `$mod`, so the same keys switch
back: System mode's `m` (`$mod+x`, then `m`; the bar's System hint names it, and the
cheatsheet lists it and can run it), and the palette's "Toggle: Main key (Super ↔ Alt)" row,
whose state is the current key (`sparklib.mod()`).

## 20. Fifth pass: light and dark (`APPEARANCE`, `DAYLIGHT`)

The user asked for a light mode, switched by hand or by the time of day. Everything the
themes colour follows, at once and without a new login. `dark` stays the default, and a dark
desktop looks as it did: its rendered files were compared with the previous commit's, and
every colour in them is the same.

### 20.1 Two versions of a theme

- `themes/NAME-light.theme` is the light version of `NAME`. `THEME` keeps naming the family
  (`catppuccin`); APPEARANCE picks the version. `sparklib.theme_id(name)`, `theme_names()`
  (families only), `load_theme()` and bash `spark_theme_id` / `spark_theme_load` resolve it,
  so no other script knows about the suffix. `spark-theme apply gruvbox-light` sets both.
- **Off-white paper.** The first palettes used the light themes' usual near-white
  backgrounds (luminance 0.86 to 0.92); on a 34-inch screen the user found them blinding. The
  papers now sit at 0.75 to 0.80, and `spark-theme check` warns above `PAPER_MAX` = 0.8.
  Catppuccin Latte's hues sit on eggshell instead of its blue-white; Gruvbox Light uses its
  official "soft" surfaces. Text and accents were darkened with the paper, so every pair
  still meets its contrast rule.
- **Rules.** The contrast rules of §6 hold for both versions, and `LIGHT_RULES` adds the
  pairs that a dark theme meets by itself: coloured text on `bg_alt` and on a menu's selected
  row, `bg_dark` text on coloured fills, and the 16 terminal colours on `bg`.
- **Themes without a light version** (your own, or older ones made from a picture) get one
  the first time it is needed: `light_palette()` keeps the neutrals' tint and every colour's
  hue, puts them on the same off-white steps, and darkens each colour until its rules hold
  (OKLCH). The first line of the file marks it as worked out; it is redone when the dark file
  changes, until that line is deleted. `from-image` writes both versions.

### 20.2 What draws differently by day

- **Bar:** the islands take `bg` instead of `bg_alt`, so they are lighter than the wallpaper
  as they are at night. **Shadows** (picom) go from 0.55 to 0.32: black weighs far more on a
  light desktop. **Menus:** Papirus-Light line icons, and secondary text at the alpha that
  still gives 4.5:1 on a selected row.
- **Terminal:** alacritty gets its colours 16 to 255 as well (`xterm_palette`): each keeps
  the contrast with the light paper that it has with the dark `bg`, so prompts and tools that
  use the 256-colour cube (powerlevel10k) stay readable. A dark theme leaves them alone.
- **In a terminal that does not wear the theme** (over SSH, an editor's terminal, or a tmux
  that was started here and is attached from elsewhere) dark text could land on a dark
  background. Only alacritty itself is sure to match: `ALACRITTY_WINDOW_ID` is set, and
  `TMUX`, `STY` and `TERM_PROGRAM` are not (`sparklib.own_terminal`). Everywhere else:
  - **vim** paints the light theme's paper instead of leaving the background to the terminal.
    The dark theme does that only where the terminal says it is light: vim asks at its start,
    and the vimrc reads the answer on `TermResponse` (Ubuntu's vim 9.1 has no
    `TermResponseAll`). Inside tmux vim does not ask. The scheme always sets `background`
    itself, even to vim's default: otherwise a dark terminal's answer flips it, and vim drops
    a scheme that disagrees;
  - **btop** always uses 24-bit colour and cannot tell where it runs, so its light theme
    always has a `main_bg` (`{{paint_bg}}`); the dark ones leave it empty (see-through), with
    `theme_background = True` in btop.conf;
  - **printed text** (`spark-keys --print`, `spark-fetch`) uses the terminal's own 16 colours.
- **Wallpaper:** the same picture (same seed), drawn as ink on paper instead of light in the
  dark: `spark-wallpaper-gen.py --light`, cached per version, so later switches are instant.
- **Lock screen:** a dark clock on a pale disc with a ring of `accent2` ink, over the washed
  out wallpaper; the finished picture is multiplied with the theme's paper, so nothing on it
  is whiter than a window.

### 20.3 When it is day: `lib/daylight.py`, `spark-daylight`

- `sun` takes the coordinates of the time zone's city from tzdata's `zone1970.tab` (old zone
  names through the links in `tzdata.zi`) and works out sunrise and sunset with the sunrise
  equation: good to a minute or two there, to half an hour or so elsewhere in most zones. No
  network and no location service. Polar day and night are light and dark throughout.
- `spark-daylight` is a small daemon, one per session (a lock in `$XDG_RUNTIME_DIR`). It
  sleeps until the next change, and at most a minute, so a changed clock or time zone, an
  edited `spark.conf` and a machine that slept through the sunset are noticed too. When the
  wanted version changes it runs `spark-theme sync`, which is silent and leaves dunst its old
  colours while a notification is on screen. spark-theme starts it when there is something to
  do; it ends when APPEARANCE is no longer `auto` and nothing is borrowed from GNOME, or when
  i3 is gone (it holds an IPC connection, and waits out a restart in place).
- **A hand switch under auto** is written to `$SPARK_STATE/appearance-hold` with the time of
  the next change, when the schedule takes over again.

### 20.4 Switching: `spark-theme light|dark|auto|toggle|status|sync`

- `light`, `dark` and `auto` save APPEARANCE; `toggle` saves it too, or holds under `auto`.
  Then it is `apply`'s path (§6): render, then reload what runs. `$SPARK_STATE/appearance`
  says what the generated files show now (`light catppuccin 89%`; the last word is the
  menus' text alpha).
- `sync` makes the desktop match spark.conf and the clock without a notification, and exits
  10 when it changed something. spark-session runs `sync --files` before i3 starts, so a
  login never flashes the wrong version; spark-autostart runs `sync` after an i3 reload.
- **Apps** are told through gsettings, `org.gnome.desktop.interface color-scheme`: the
  settings portal passes it on to browsers, Electron and libadwaita apps, while xsettingsd
  gives GTK 3 apps the light or dark Yaru. GNOME's own value is saved first
  (`$SPARK_STATE/gnome-color-scheme`) and put back when the session ends: by spark-session,
  by spark-daylight (a plain i3 login, or an i3 that was killed) and by `uninstall.sh`.
  After a power cut in the light it stays `prefer-light` until the next Spark i3 session
  ends; the saved value survives.
- **Behind the lock** a switch by the clock changes everything but the lock's own picture.
  The bar it relaunches sees notifications paused, so spark-lock refreshes the bar's bell
  after it un-pauses them.
- Two ways in by key: System mode's `d` (`$mod+x`, then `d`) and the palette's "Toggle:
  Light / dark" and "Appearance: …" rows.

### 20.5 Tests

- lint, section "light and dark": `checks.py terminals` starts real vims in pseudo-terminals
  that report a dark, a white or no background (also in tmux, as an editor's terminal and as
  plain SSH) and reads back what they paint; `checks.py daylight` holds the time maths to
  almanac times in four cities (New York, London, Reykjavik, Sydney), polar day and night,
  fixed hours (over midnight, over a clock change), the time zone's city, bad values and the
  life of a hand switch; every theme has a light version without a warning; `spark-theme light`,
  `toggle`, `auto` and `status` on a copy without a display; light and back leaves all
  generated files byte for byte as they were; `sync` follows an edited spark.conf and then
  rests; the palette's and the cheatsheet's rows.
- scenario: `$mod+x`, `d` switches the running session (the state file, i3, terminal and bar
  colours, what apps are told, the notification, and the measured brightness of the screen);
  then with APPEARANCE=auto, DAYLIGHT is moved so that it becomes night, and spark-daylight
  switches back by itself; then "light" typed in the palette, and Enter, must find the switch;
  at the end i3 exits and `color-scheme` must be GNOME's again
  (`shims/gsettings`).
- Both pin APPEARANCE=dark in the repo copy first, so results do not depend on the hour.
