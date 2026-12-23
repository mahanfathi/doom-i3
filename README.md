# doom-i3

A calm, keyboard-first i3 desktop for the NVIDIA DGX Spark, with vim keys everywhere.
One palette colours everything, `Super+/` shows every shortcut, and `Super+;` opens a
command palette. It sits next to GNOME: you pick it at the login screen, and GNOME keeps
working exactly as before. (Inside, it calls itself spark-desktop: the scripts are
`spark-*`, and it lives in `~/spark-desktop`.)

![Spark i3 on the 3440x1440 ultrawide in the midnight theme: spark-fetch over the cava visualizer, vim with the themed colorscheme inside tmux, and btop, under the floating bar islands](docs/media/hero-midnight.png)

[![37 seconds of the desktop in motion: terminals opening and tiling, the launcher, a notification, the dropdown terminal, live theme switches, the switch to light mode, the wallpaper picker and the lock screen](docs/media/demo-preview.webp)](docs/media/demo.mp4)

*37 seconds in motion: windows tiling, the launcher, the dropdown terminal, live theme
switches, light mode and the lock screen. Click it for the full-quality
[MP4](docs/media/demo.mp4).*

- **vim all the way down.** `h j k l` move focus, add `Shift` to move the window and
  `Ctrl` to resize it. Modes work like vim's (`Esc` or `Ctrl+[` leaves), marks work
  like `m{a-z}` / `'{a-z}`, and `Super+;` is your `:`. vim itself gets a calm vimrc and a
  colorscheme drawn from the theme, and tmux a status bar like the desktop's
  ([Vim & tmux](#vim--tmux)).
- **Discoverable.** `Super+/` opens a searchable cheatsheet that is parsed live from
  your i3 config, `~/.tmux.conf` and zsh, so it never goes stale. The command palette
  reaches every action, and the bar shows a mode's keys while you are in it.
- **One palette, four themes, each light and dark.** i3, the bar, menus, notifications, the
  terminal, the PDF viewer, btop, cava, the lock screen and a generated wallpaper all change
  together, live. `Super+X`, then `D` flips between light and dark, or the desktop follows
  the sun by itself ([Light and dark](#light-and-dark)). Or make a theme from any picture.
- **Made to be looked at.** Floating translucent bar islands with app icons on the
  workspaces, a soft accent glow around the focused window, short animations, a luminous
  wallpaper per theme, an image-panel launcher and a lock screen clock in a glowing ring
  ([the v2 look](#the-v2-look)). Still calm enough for a long day, and every bit of motion
  switches off with one setting.
- **Made for this machine.** A lone window is centred on the ultrawide, and the bar
  shows the GPU, unified memory, Wi-Fi, GlobalProtect and Tailscale. Monitor hotplug
  just works, `Super+Space` switches EN ↔ your second input source (GNOME's own list),
  and the MX Master keeps its GNOME scroll and speed settings.
- **Safe by design.** Nothing suspends (people reach this box over SSH), networking is
  only ever read, sudo is used in exactly one script, and the install is backed up and
  reversible.

## Gallery

The same work layout in all four themes: midnight (the default), spark, catppuccin and
gruvbox.

![The work layout (spark-fetch, cava, vim in tmux, btop) in the four themes, side by side](docs/media/themes.png)

And by day: every theme has a light version, on off-white paper that is easy on the eyes.

![The same work layout in the four light themes, side by side](docs/media/themes-light.png)

One family of menus: the launcher, the searchable cheatsheet, the command palette, the
power menu, the theme and wallpaper pickers, notifications with the volume card, and the
lock screen.

![Eight menus in the midnight theme](docs/media/menus.png)

The dropdown terminal (`` Super+` ``) over the work layout, here showing the vim page of
the cheatsheet:

![The dropdown terminal hanging from the bar over the work layout](docs/media/dropdown.png)

Each theme draws its own wallpaper. Here each one sits behind the system-info card
(`Super+O`, then `I`):

![The system-info card over the four generated wallpapers: aurora, contours, nebula and dunes](docs/media/wallpapers.png)

Every picture here comes from the test harness: a real session on Xvfb, rendered in
software. The menus and the video leave out the frosted blur behind translucent windows,
and on a real GPU the motion is smoother.

## Contents

- [Gallery](#gallery)
- [Install](#install)
- [A two-minute tour](#a-two-minute-tour)
- [The v2 look](#the-v2-look)
- [Keymap](#keymap)
- [The bar](#the-bar)
- [Command palette](#command-palette)
- [Cheatsheet](#cheatsheet)
- [Vim & tmux](#vim--tmux)
- [Settings](#settings)
- [Themes](#themes)
- [Customising](#customising)
- [Commands](#commands)
- [Troubleshooting](#troubleshooting)
- [File layout](#file-layout)
- [Uninstall](#uninstall)
- [Ground rules](#ground-rules)

## Install

You need Ubuntu 24.04 on aarch64 (DGX OS 7), GDM, and Xorg with the NVIDIA driver,
which is how GNOME already runs on this box. The repo must live at `~/spark-desktop`:
the i3 config and the login entry use that path.

```sh
git clone https://github.com/mahanfathi/doom-i3.git ~/spark-desktop
cd ~/spark-desktop
```

### 1. System packages and the login entry (sudo)

```sh
./setup-system.sh --dry-run   # print every sudo command it would run
./setup-system.sh             # shows the plan, asks, then runs it
```

This is the only script that uses sudo, and it runs only these commands:

| Step | Command |
|---|---|
| Packages | `apt-get update`, then `apt-get install --no-install-recommends` with everything in `packages.txt` |
| Login entry | `install -D` of `system/spark-i3.desktop` to `/usr/share/xsessions/` (0644) |
| Session wrapper | `install -D` of `system/spark-i3-session` to `/usr/local/bin/` (0755) |

Before it asks, the plan shows apt's own simulated summary (no root needed), including the
installed packages that the new ones pull up to a newer version (about 20 libraries such
as `libstdc++6` today: ordinary Ubuntu updates, which a system update installs too). It
records the packages it really installed in `~/.local/state/spark-desktop/apt-installed.txt`,
so `uninstall.sh` can offer exactly those back. apt runs with `NEEDRESTART_MODE=l`, so
needrestart only lists services and restarts none of them. The script never reboots and
never touches GDM's settings. Re-running it is harmless. `-y` skips the question.

### 2. User install (no sudo)

```sh
./install.sh --dry-run        # show what would change, change nothing
./install.sh
```

| Step | What happens |
|---|---|
| Tools | Warns about any `packages.txt` entry that is missing, then carries on |
| Font | If fontconfig has no `JetBrainsMono Nerd Font`, downloads v3.5.1 from the Nerd Fonts GitHub release, checks its sha256, and installs it into `~/.local/share/fonts/JetBrainsMonoNerdFont/` |
| Theme | `chmod +x` on the scripts, then `bin/spark-theme render` writes the generated colour files |
| Links | Links each config into `~/.config` (table below). Anything already there is first moved to `backups/<YYYYmmdd-HHMMSS>/` under the same relative path, e.g. `backups/20261222-134421/.config/i3` |
| vim and tmux | Links `~/.vimrc` to `config/vim/vimrc` only when you have no vimrc (yours is never touched), and adds one marked line at the end of `~/.tmux.conf` after copying it to the same backup folder ([Vim & tmux](#vim--tmux)) |
| Extras | Copies `config/btop/btop.conf` to `~/.config/btop/` only if you have none (btop rewrites that file, so it is copied, not linked), then `systemctl --user daemon-reload` |
| Wallpaper | Renders the theme's wallpaper (needs numpy and PIL) |

| `~/.config/...` | links to `~/spark-desktop/...` |
|---|---|
| `i3`, `polybar`, `rofi`, `picom`, `dunst`, `alacritty`, `zathura`, `ranger`, `xsettingsd`, `cava` | `config/<same name>` (folders) |
| `btop/themes/spark.theme` | `config/btop/themes/spark.theme` |
| `xdg-desktop-portal/i3-portals.conf` | `config/xdg-desktop-portal/i3-portals.conf` |
| `i3-mimeapps.list` | `config/i3-mimeapps.list` |
| `systemd/user/spark-i3-session.target` | `config/systemd/user/spark-i3-session.target` |
| `~/.local/share/dbus-1/services/org.freedesktop.Notifications.service` | `config/dbus/org.freedesktop.Notifications.service`: D-Bus may start dunst for a notification only under i3, so GNOME keeps its own notifications. `install.sh` then asks the session bus to re-read its service files (the bus notices a new one only after a reload or a reboot) |

`install.sh` is idempotent: a second run reports "nothing to do" and writes nothing. It
is safe to run inside GNOME, because it writes only under `~/.config`, `~/.local`,
`~/.cache/spark-desktop`, `~/.vimrc`, `~/.tmux.conf` and the repo, starts no GUI program,
and never talks to the running X server (besides systemd's `daemon-reload`, it only asks
the D-Bus session bus to re-read its service files, as `systemctl --user reload dbus`
does). Options:
`--no-fonts`, `--no-wallpaper`, `--dry-run`. Its summary also says whether the two
[vendored builds](#vendored-builds) run on this machine; "not usable yet;
./setup-system.sh installs the libraries" is expected until the packages are in.

### 3. Switch at the login screen

Log out. **No reboot is needed.** On the login screen, click your name, then the gear
in the bottom-right corner, choose **Spark i3**, and sign in. GDM remembers the choice
for next time. To go back to GNOME, pick **Ubuntu** (or **Ubuntu on Xorg**) from the
same gear. Both desktops share your files and apps.

On the first login a notification reminds you that `Super+/` shows every shortcut.

### Updating

```sh
cd ~/spark-desktop && git pull && ./install.sh
```

Then press `Super+Shift+R` (restart i3 in place; your windows stay). If the pull
changed `packages.txt` or `system/`, the summary of `install.sh` tells you to re-run
`./setup-system.sh`. If it changed `vendor/`, rebuild the vendored programs with
`vendor/build.sh` (Docker, no sudo).

## A two-minute tour

| Press | And you get |
|---|---|
| `Super+Enter` | A terminal (alacritty) |
| `Super+D` | The app launcher. Type, then `Enter` |
| `Super+/` | Every shortcut, searchable. `Enter` runs the selected one |
| `Super+;` | The command palette: themes, toggles, tools, config files |
| `Super+O`, then `B` | Open mode: one key launches an app (`B` browser, `F` files, `M` btop, `G` GPU, `C` Claude, ...) |
| `Super+H/J/K/L` | Move focus. Add `Shift` to move the window, `Ctrl` to resize it |
| `Super+V`, `Super+S` | Next window opens to the right (`:vsplit`), or below (`:split`) |
| `Super+1`…`Super+0` | Workspaces 1 to 10. `Super+Tab` flips back, like `Ctrl-^` |
| `` Super+` `` | A dropdown terminal that hides and comes back |
| `Super+Shift+W` | Pick a wallpaper from previews of every style |
| `Super+O`, then `I` | System info (spark-fetch) in a small floating card |
| `Super+X` | System mode: `L` lock, `E` log out, `D` [light or dark](#light-and-dark), `M` main key (Super ↔ Alt), `Shift+R` reboot, `Shift+S` power off |
| `Esc` | Leaves any mode, as in vim (`Ctrl+[` and `Enter` work too) |

## The v2 look

The desktop's second pass is about looks, without giving up calm or speed:

- **Bar islands.** The bar is a row of rounded, translucent islands on the bare wallpaper,
  16 px below the top edge and in line with the windows: launcher and workspaces, the window
  title, the clock in the middle, the status on the right. Each workspace pill shows its
  apps as icons (`3 󰈹 󰆍`). Without a compositor it falls back to one solid strip.
- **Windows.** Square corners, large soft shadows and a faint accent glow around the
  focused window that stays strong round its corners. With the
  [vendored picom v13](#vendored-builds), windows open with a short scale and fade, tiles
  glide when the layout changes, notifications fly in from the right, menus pop and the
  dropdown drops into place, all in 120 to 220 ms. Terminals are slightly
  translucent; on the GPU the wallpaper shows through them frosted.
- **Wallpapers.** Five styles drawn from the theme's own colours, each with one luminous
  focal point and a calm strip under the bar: `aurora` (midnight's), `dunes` (gruvbox's),
  `nebula` (catppuccin's), `contours` (spark's) and `waves`. `Super+Shift+W` shows a preview
  of each; [wallpapers/README.md](wallpapers/README.md) has the details.
- **Menus.** One family: the launcher has an image panel cut from the wallpaper, a large
  preview of the selected app's icon and apps / run / windows tabs (`Ctrl+H/L`); the
  palette and cheatsheet are restyled, and the palette's icons are glyphs in the theme's
  colour; the power menu is a row of big buttons (`← →` or `Ctrl+H/L`, and `Enter`, or a
  click; log out, reboot and power off still ask, with "No" preselected); the theme picker
  is a grid and the wallpaper picker one row of preview cards; the mark prompts
  (`Super+M`, `Super+Shift+M`) are one-key menus.
- **Lock screen.** A big clock and the date inside a glowing ring, over your wallpaper,
  darkened and softly blurred (`LOCK_STYLE=blur`: your desktop, blurred past reading). The
  ring lights up as you type, turns amber on backspace and red on a wrong password.
- **Notifications.** Rounded cards that line up with the windows; spark-desktop's own cards
  carry a glyph in the theme's colours. The volume keys show a small card with the level as
  a bar.
- **Window frames.** The focused window's 2 px frame is the accent on all four edges, and
  no neighbour's shadow falls across it; the focused tab is a raised block with accent text.

| Setting (`spark.conf`) | Default | Meaning |
|---|---|---|
| `ANIMATIONS` | `on` | Window, menu and notification motion (picom v13). `off` leaves quick fades only: `spark-compositor animations off`, or the palette's "Toggle: Animations" |
| `LOCK_STYLE` | `wallpaper` | The lock screen's background: `wallpaper` (the wallpaper, darkened and softly blurred), `blur` (your desktop, blurred and darkened), `pixel` (the v1 pixelated screenshot). Palette: "Lock screen: …" |
| `WS_ICONS` | `on` | App icons next to the workspace numbers (`spark-wsnames` renames workspaces to `3 <icons>`; `Super+3` and every binding keep working; names you set yourself are never touched). Palette: "Toggle: Workspace icons", or `spark-wsnames --toggle` |
| `WALLPAPER_STYLE` | `theme` | `theme` uses the theme's own style (or its picture); or a style name: `aurora`, `dunes`, `waves`, `nebula`, `contours`. `Super+Shift+W` and `spark-wallpaper style NAME` set it |

### A theme from a picture

```sh
spark-theme from-image ~/Pictures/fuji.jpg --name 'Fuji Dusk' --apply
```

This builds a theme from the picture's colours, with every contrast rule checked, into
`themes/fuji-dusk.theme` (dark) and `themes/fuji-dusk-light.theme`, with the picture as its
wallpaper. Re-run it to regenerate; it
never overwrites the four built-in themes. In the palette, "Theme: From a picture…" lists
your recent pictures (or type a path), and `spark-theme` alone opens a picker with a preview
card per theme. GTK apps under i3 follow the theme's Yaru accent (`gtk_theme` and
`icon_theme` in the theme file, which you can edit).

### Extras

- **System info** (`Super+O` then `I`, or `spark-fetch` in any terminal, over SSH too): an
  original spark mark beside OS, host, kernel, uptime, packages, shell, WM, theme,
  terminal, font, CPU (10× Cortex-X925 + 10× Cortex-A725), GPU (GB10, driver, CUDA),
  unified memory, disk and network status. `--no-logo` drops the mark; `--plain` (and any
  pipe) gives plain text. It only reads files and status commands, never prints IP
  addresses or network names, and caches nvidia-smi and Tailscale for 60 s.
- **Volume card**: the volume keys and `Super+F10/F11/F12` show the level as a bar for
  about a second. It replaces itself, stays out of the history, and is quiet in
  do-not-disturb.
- **Visualizer** (`Super+O` then `V`): cava in the theme colours (accent2 rising into
  accent). It moves while something plays and follows theme changes; `r` reloads, `q`
  quits.
- **Showcase** (palette: "Open: Showcase layout"): `spark-showcase` fills the first empty
  workspace with spark-fetch, cava, vim (on the i3 config) and btop, ready for `PrtSc`.
  `spark-showcase close` removes it and `spark-showcase rebuild` starts over.

### Vendored builds

The animations and the lock screen clock need newer programs than Ubuntu 24.04 ships:
picom v13 (apt has 10.2) and i3lock-color 2.13 (apt has the plain i3lock).
`vendor/build.sh` builds both in Docker from pinned release commits (`vendor/Dockerfile`)
into `vendor/bin/`; no sudo, and nothing is installed on the host. Their runtime libraries
are in `packages.txt`, so they run once `./setup-system.sh` has installed the packages.
picom gets two small patches of ours on top (`vendor/patches/`): a `shadow-spread` option
that grows a window's shape before its shadow is blurred, so the focused window's glow stays
strong around the corners, and the bar is drawn over the windows' shadows, so they fade out
behind its items and nothing marks the bar's edge. After a rebuild, `spark-compositor reload`
switches the running desktop to the new picom.

Until then, or whenever they cannot run, spark-compositor uses the apt picom and spark-lock
the apt i3lock: the calm v1 look, without animations or the clock. Nothing else changes, and
nothing breaks. `vendor/bin` is not committed: on a fresh clone run `vendor/build.sh` (needs
Docker), and run it again after an Ubuntu release upgrade. `spark-compositor status` says
which picom runs, `./install.sh` says whether both builds work here, and
`~/.local/state/spark-desktop/spark.log` says which locker locked.

## Keymap

`Super` is the Windows key. Keys are written the way the cheatsheet shows them:
letters in upper case as on the keycaps, `Shift` spelled out, and a shifted symbol
written as the symbol it types on a US keyboard. So `Super+:` is `Super+Shift+;`,
`Super+<` is `Super+Shift+,`, `Super+_` is `Super+Shift+-` and `Super+{` is
`Super+Shift+[`.

**Prefer Alt?** Press `Super+X`, then `M` (System mode), or pick "Toggle: Main key" in the
palette (`Super+;`). Either one saves `MOD=alt` in `spark.conf` and reloads i3 in place, and
the same keys, now `Alt+X` then `M`, switch back. From a terminal, `spark-input mod alt` (or
`super`, or `toggle`) does the same. `MOD` edited by hand takes effect at the next reload
(`Super+Shift+C`); if Super still drives i3 then, restart it (`Super+Shift+R`) or log in
again. Every `Super` in this guide then means `Alt`, and the one key with both,
`Super+Alt+N`, becomes `Alt+Super+N`. The cheatsheet, the palette, the menus and the
notifications say Alt by themselves. What else changes:

- `Super+PrtSc` stays the window screenshot. Keep away from `Alt+PrtSc`: it is the
  kernel's SysRq chord, and while Alt is still held, `B` reboots, `O` powers off and `U`
  remounts the disks read-only, at once (Ubuntu's `kernel.sysrq=176` allows those).
- Apps no longer get the Alt keys i3 takes: back and forward (`Alt+←`, `Alt+→`) and tab
  switching (`Alt+1…9`) in browsers, `Alt+D`, `Alt+F` and `Alt+E` (address bar, menus),
  the shell's `Alt+B`, `Alt+F`, `Alt+D` and `Alt+.`, and `Alt+Tab`, which now goes to the
  previous workspace. `Alt+Q` closes the window at once, and `Alt+X` enters System mode,
  where `L` locks. Alt with the mouse is i3's too: Alt+drag moves a window, Alt+right-drag
  resizes a floating one. Still free: `Alt+F4`, `Alt+Home`, `Alt+Backspace` and
  `Alt+F1`…`Alt+F9`. The cheatsheet marks the app keys i3 takes as "taken by i3"
  (alacritty's vi-mode `Alt+V`, tmux's `Alt+1…5` and `Alt+←/↓/↑/→`).
- Super keys reach apps now, except `Super+Enter`, `Super+Shift+Enter` and `Super+Q`,
  which do nothing (a terminal would take `Super+Enter` as Enter and run a half-typed
  command), and `Super+Space`, which still switches the input method. rofi's own
  `Super+1…0` stays as it is.

### Essentials

| Key | Action |
|---|---|
| `Super+Enter` | Open a terminal |
| `Super+Shift+Enter` | Terminal in the focused window's directory |
| `` Super+` `` | Toggle the dropdown terminal |
| `Super+/` | Keybinding cheatsheet (searchable) |
| `Super+;` / `Super+:` | Command palette (like vim's `:`) |
| `Super+D` | App launcher |
| `Super+Shift+D` | Run a command |
| `Super+W` | Switch to any window |
| `Super+Shift+W` | Pick a wallpaper (a preview of every style) |
| `Super+Q` | Close window (like `:q`) |
| `Super+Shift+Q` | Force-kill the window's process |

### Focus

| Key | Action |
|---|---|
| `Super+H` / `Super+←` | Focus left |
| `Super+J` / `Super+↓` | Focus down |
| `Super+K` / `Super+↑` | Focus up |
| `Super+L` / `Super+→` | Focus right |
| `Super+A` | Focus parent container |
| `Super+Shift+A` | Focus child container |
| `Super+U` | Jump to the urgent window |
| `Super+Ctrl+Space` | Toggle focus between tiling and floating windows |
| `Super+,` | Focus the monitor to the left |
| `Super+.` | Focus the monitor to the right |

### Move

| Key | Action |
|---|---|
| `Super+Shift+H` / `Super+Shift+←` | Move window left |
| `Super+Shift+J` / `Super+Shift+↓` | Move window down |
| `Super+Shift+K` / `Super+Shift+↑` | Move window up |
| `Super+Shift+L` / `Super+Shift+→` | Move window right |
| `Super+<` | Move the workspace to the monitor on the left |
| `Super+>` | Move the workspace to the monitor on the right |

### Resize

| Key | Action |
|---|---|
| `Super+Ctrl+H` | Narrower |
| `Super+Ctrl+L` | Wider |
| `Super+Ctrl+K` | Shorter |
| `Super+Ctrl+J` | Taller |
| `Super+R` | Resize mode (below) |

### Layout

| Key | Action |
|---|---|
| `Super+V` | Split side by side: the next window opens on the right (like `:vsplit`) |
| `Super+S` | Split stacked: the next window opens below (like `:split`) |
| `Super+E` | Toggle the split direction |
| `Super+T` | Tabbed layout |
| `Super+Shift+T` | Stacked layout |
| `Super+F` | Fullscreen |
| `Super+Shift+Space` | Toggle floating |
| `Super+P` | Pin a floating window to every workspace |
| `Super+\` | Toggle centring of a lone window (ultrawide) |
| `Super+Z` | Zen mode: hide the bar, no gaps |
| `Super+B` | Toggle the bar |
| `Super+G` | Gaps mode (below) |

A split you choose (`Super+V`, `Super+S`, `Super+E`) stays until a window opens there,
even when focus goes elsewhere and comes back. Otherwise new windows split along the
longer side of the focused window, so tiles stay roughly square.

### Workspaces

| Key | Action |
|---|---|
| `Super+1`…`Super+0` | Go to workspace 1…10 |
| `Super+Shift+1`…`0` | Send the window to workspace N |
| `Super+Ctrl+1`…`0` | Send the window to workspace N and follow it |
| `Super+Tab` | Previous workspace (like `Ctrl-^`) |
| `Super+]` | Next workspace on this monitor (like `]b`) |
| `Super+[` | Previous workspace on this monitor (like `[b`) |
| `Super+}` | Carry the window to the next workspace |
| `Super+{` | Carry the window to the previous workspace |

Pressing the key of the workspace you are already on also takes you back.

### Marks & scratchpad

| Key | Action |
|---|---|
| `Super+M`, then a letter | Mark the window (like `m{a-z}`) |
| `Super+'`, then a letter | Jump to a mark (like `'{a-z}`; the list also takes `Enter`) |
| `Super+Shift+M`, then a letter | Swap the window with a mark |

The mark prompts are small one-key menus that list the marks in use; `Esc` or `Ctrl+[`
cancels, and any key that is not a letter or digit does nothing.
| `Super+-` | Show or cycle the scratchpad |
| `Super+_` | Send the window to the scratchpad |

### Clipboard & screenshots

| Key | Action |
|---|---|
| `Super+C` | Clipboard history ("registers", from CopyQ) |
| `PrtSc` | Screenshot the screen (file + clipboard) |
| `Shift+PrtSc` | Screenshot a region |
| `Super+PrtSc` | Screenshot the focused window |
| `Super+Y` | Yank a region to the clipboard (no file) |
| `Super+Shift+Y` | Yank the window to the clipboard (no file) |

Screenshots go to `~/Pictures/Screenshots/Screenshot_YYYY-mm-dd_HH-MM-SS.png`
(`SCREENSHOT_DIR`). `Esc` cancels a region selection.

### Notifications

| Key | Action |
|---|---|
| `Super+N` | Dismiss the notification |
| `Super+Shift+N` | Dismiss all |
| `Super+Ctrl+N` | Bring back the last notification |
| `Super+Alt+N` | Toggle do-not-disturb |

### Input & media

| Key | Action |
|---|---|
| `Super+Space` | Switch the input method (EN ↔ your second input source) |
| `Vol+` / `Super+F12` | Volume up (capped at 100 %; shows the level and unmutes) |
| `Vol−` / `Super+F11` | Volume down |
| `Mute` / `Super+F10` | Mute |
| `Mic mute` | Mute the microphone |
| `Play` | Play/pause |
| `Next` | Next track |
| `Prev` | Previous track |

The volume keys show a small card with the level as a bar. It replaces itself, stays out of
the notification history, and is quiet in do-not-disturb.

### Session

| Key | Action |
|---|---|
| `Super+O` | Open mode: launch an app with one key |
| `Super+X` | System mode: lock, log out, light or dark, main key, reboot, power off |
| `Super+Shift+X` | Lock the screen now |
| `Super+Shift+P` | Re-detect monitors |
| `Super+Shift+C` | Reload the i3 config |
| `Super+Shift+R` | Restart i3 in place (keeps windows; also re-applies settings) |
| `Super+Shift+Esc` | Compositor off: the way out of a black, frozen or garbled screen, no menu needed |
| Power button | Power off, after asking (as in GNOME; it never powers off at once) |

### Modes

While a mode is active, the bar shows its keys. `Esc`, `Enter` and `Ctrl+[` always
leave it.

**Resize** (`Super+R`). The bar shows
`RESIZE  h/l narrower/wider · k/j shorter/taller · shift ×5 · esc done`.

| Key | Action |
|---|---|
| `H` / `←` | Narrower (10 px) |
| `L` / `→` | Wider |
| `K` / `↑` | Shorter |
| `J` / `↓` | Taller |
| `Shift+H` `Shift+J` `Shift+K` `Shift+L` | The same, five times as far (50 px) |

**Gaps** (`Super+G`). The bar shows
`GAPS  k/j inner +/- · l/h outer +/- · 0 reset · shift+0 none · esc done`. Changes apply
to the current workspace.

| Key | Action |
|---|---|
| `K` / `J` | Inner gaps +4 / −4 px |
| `L` / `H` | Outer gaps +4 / −4 px |
| `0` | Reset (inner 10, outer 6; a lone window is centred again) |
| `Shift+0` | No gaps |

**Open** (`Super+O`, then one key; the mode closes by itself).

| Key | Opens | Key | Opens |
|---|---|---|---|
| `T` | Terminal | `G` | GPU monitor (nvtop, else `nvidia-smi`) |
| `B` | Your default browser | `C` | Claude |
| `F` | Files in ranger | `D` | DGX Dashboard (`localhost:11000`) |
| `Shift+F` | Files in Nautilus | `S` | GNOME Settings |
| `E` | Editor (`$EDITOR`, vim) | `A` | Audio mixer (pavucontrol) |
| `M` | System monitor (btop) | `N` | Network (nmtui) |
| `I` | System info (spark-fetch) | `V` | Audio visualizer (cava) |
| | | `Shift+V` | VPN status (read-only) |

**System** (`Super+X`).

| Key | Action |
|---|---|
| `L` | Lock the screen |
| `E` | Log out (asks first) |
| `D` | Light or dark: switch the whole desktop ([Light and dark](#light-and-dark)) |
| `M` | Main key: switch between Super and Alt ([Prefer Alt?](#keymap)) |
| `Shift+R` | Reboot (asks first) |
| `Shift+S` | Power off (asks first) |

There is no suspend, here or anywhere else, and nothing suspends on its own: people
reach this box over SSH and Tailscale.

### Mouse

- `Super` + drag moves a floating window, or drags a tile to a new place (dragging a
  tab title works without `Super`). `Super` + right-drag resizes a floating window.
- Focus follows the keyboard and clicks, not the pointer. When focus moves to another
  monitor, the pointer goes with it.
- Natural scrolling and pointer speed match your GNOME settings (`MOUSE_*` below).

## The bar

One bar per monitor. With the compositor on, it is a row of rounded, translucent islands
floating 16 px from the top and sides, in line with the windows below; without one, the
same modules sit on one solid strip. The tray is on the primary monitor, inside the right
island.

| Where | Module | Click |
|---|---|---|
| left | launcher (bolt) | palette; right-click: cheatsheet |
| left | workspaces as chips of one size, each with its apps' icons (`WS_ICONS`): focused in the accent colour, the others raised one step, urgent in red; plus the mode hint | switch |
| left | the focused window's icon and title (kept clear of the clock) | |
| centre | date and time | toggles `YYYY-mm-dd HH:MM:SS` |
| right | GPU utilisation and temperature (hidden without `nvidia-smi`) | GPU monitor |
| right | CPU, memory used/total (unified memory), disk `/` | |
| right | Wi-Fi signal strength (red when disconnected; the network's name stays out of screenshots) | nmtui |
| right | `VPN`, green while GlobalProtect (`gpd0`) is up | VPN status |
| right | `TS`, green while Tailscale is running and online | `tailscale status` |
| right | input method: `EN`, or your second input source (`IR`, `あ`, ...) | switch |
| right | volume | mute; scroll changes it; right-click opens the mixer |
| right | do-not-disturb bell | toggle |
| right | tray, then ⏻ | power menu |

Every module stays quiet when its tool or device is missing. While a mode shows its keys,
the bar makes room for the hint: the title goes first, then the clock, then the system and
network groups. CopyQ keeps out of the tray (`Super+C` opens the clipboard history).

## Command palette

`Super+;` (or `Super+:`): type to filter (every word you type must appear, in any order;
no typos), `Enter` runs, and `Super+;` again or `Esc` closes. It holds:

- every theme (`Theme: Midnight ✓`), the theme picker, and a theme made from a picture
  ("Theme: From a picture…": your recent pictures, or type a path; while `WALLPAPER` is a
  picture, also "Theme: Match the wallpaper picture");
- the wallpaper: pick a style from previews, the next style, the theme's own style, a new
  layout;
- light and dark: a toggle, and "Appearance: Light", "Dark" or "Auto (light by day, dark at
  night)";
- toggles: compositor, animations, Caps Lock as Esc/Ctrl, the main key (Super ↔ Alt), ultrawide centring,
  do-not-disturb, the bar, workspace icons, zen mode, reset gaps;
- the lock screen's background ("Lock screen: Wallpaper ✓", "Blurred desktop",
  "Pixelated");
- launchers: settings, audio, display arrangement (arandr), re-detect monitors, network,
  files, system monitor, GPU monitor, the audio visualizer, system info, the showcase,
  DGX Dashboard, VPN status, Tailscale status, Claude;
- config files to edit: i3, polybar, picom, alacritty, rofi, the dunst template, vim (the
  vimrc and the colorscheme template), tmux (your `~/.tmux.conf` and the theme template),
  `spark.conf` and this README;
- reload or restart i3, lock, log out, reboot, power off (the last three ask first);
- screenshots, the cheatsheet, clearing the clipboard history.

Text that matches nothing still runs when you press `Enter`, as vim's `:` would, and
`Ctrl+Enter` always runs it as typed, even when some row matches:

| You type | It runs |
|---|---|
| `!htop` | A shell command, in a terminal that stays open (like `:!cmd`) |
| `gaps inner all set 20` | An i3 command; i3's error is shown if it fails |
| `move workspace to output right` | Any other i3 command, too |
| `workspace 3` | `workspace number 3`: a bare number means the numbered workspace, whatever icons its name carries |

## Cheatsheet

`Super+/` lists every binding in pages: **all**, **i3**, **terminal** (alacritty),
**tmux**, **vim** (the vimrc's `Space` keys and vim's own), **zsh** and **apps** (rofi,
zathura, ranger, btop, nsxiv, CopyQ).

| Key | Action |
|---|---|
| type | Search: every word, in any order, also across hidden keywords (no typos). Matches keep the cheatsheet's order, so i3's own bindings come first. Keys can be typed as `Super+Enter`, `mod+enter`, `win+enter` or `Super+Return` |
| `Ctrl+L` / `Ctrl+Tab` / `Shift+→` | Next page |
| `Ctrl+H` / `Ctrl+Shift+Tab` / `Shift+←` | Previous page |
| `Enter` | Run the selected i3 binding, or enter its mode |
| `Esc` / `Super+/` | Close |

The i3 page is read live from `~/.config/i3/config` and its includes, so your own
bindings appear as soon as you add them. The tmux page is read from `~/.tmux.conf`.
Without X, for example over SSH, `~/spark-desktop/bin/spark-keys --print [PAGE]` prints
the same as text.

## Vim & tmux

The editor wears the desktop's theme too, and follows it when it changes.

**vim.** `install.sh` links `config/vim/vimrc` as `~/.vimrc` only when you have no vimrc.
One of your own (`~/.vimrc` or `~/.vim/vimrc`) is never touched: put
`source ~/spark-desktop/config/vim/vimrc` at its top to get the same. It is a calm
baseline with no plugins, no plugin manager and no network, and it adds about 3 ms to
vim's start:

- vim's own `defaults.vim`, relative line numbers, a cursor line in the focused window
  only, smart-case incremental search, splits that open right and below (like `Super+V`
  and `Super+S`), hidden buffers, a popup completion menu for `:` commands, and
  persistent undo;
- `colorscheme spark`, drawn from the theme: the background stays see-through, so the
  terminal's translucency shows behind the code, and running vims switch within 2 s of a
  `spark-theme apply`. Truecolor in alacritty and in tmux, the 16 themed colours elsewhere;
- a status line made of islands like the bar: the mode in a pill (accent for normal,
  accent2 for insert, amber for visual, red for replace), then the file, its flags and
  type, and the position;
- undo, swap, backup, viminfo and spelling (`zg`) files in `~/.local/state/vim` (an old
  `~/.viminfo` is copied over once, with every file's last position and marks), never
  for files in `/tmp`, `/dev/shm`, `/run/user` or `~/.config/credentials`, nor for the
  files that tend to hold keys: `~/.zshrc`, `~/.zshenv`, `~/.bashrc`, `~/.profile`,
  `~/.netrc`, `~/.git-credentials` and `*.env` (an undo file would keep a key you removed).

Your own settings go in `~/.vimrc.local`, which is read last. `let g:spark_glyphs = 0`
there gives a status line without Nerd Font glyphs (for a terminal without them), and
`let g:spark_yank_flash = 0` stops the brief flash on yanked text. The leader is `Space`:

| Key | Action |
|---|---|
| `Space w` | Save the file, if it changed |
| `Space y{motion}`, `Space y` in visual mode | Copy to the desktop clipboard (CopyQ keeps it) |
| `Space p` / `Space P` | Paste the desktop clipboard after / before the cursor |
| `Space h` | Hide the search highlight |
| `Space e` | Browse files (netrw) in this window |
| `Space b` | List the buffers, then type one to switch to it |
| `Space s` | Replace the word under the cursor (exact case) in the whole file |
| `Space l` | Show or hide tabs and trailing spaces |
| `Space z` | Spell checking on / off |

The clipboard keys need a vim built with the clipboard: `vim-gtk3`, which
`./setup-system.sh` installs (Ubuntu's `vim.basic` has none, and says so once). The
cheatsheet's **vim** page shows these keys with the vim built-ins worth knowing (windows,
netrw, registers, undo, marks, spelling, folds).

**tmux.** `install.sh` copies your `~/.tmux.conf` into `backups/<timestamp>/` and adds
this one line at its end:

```
source-file -q ~/spark-desktop/config/tmux/spark-theme.conf  # spark-desktop theme (remove this line to opt out)
```

The theme styles the status bar like the desktop's (a session island, the windows as pills
with the current one in the accent, an amber pill while the prefix or copy mode is on, a
clock island), the pane borders, messages, copy mode and menus, and lets alacritty's
24-bit colour through so vim's colours stay exact. It changes no key binding and no
behaviour option. `spark-theme apply` re-sources it in a running tmux (and never starts
one). To opt out, delete the line: later runs of `install.sh` leave it out, and
`uninstall.sh` removes it for you. A `~/.tmux.conf` that is not a plain file, or a link to
nothing yet (a dotfiles checkout still to come), is left alone.

Three tips. tmux 3.4 waits 500 ms after `Esc` (its `escape-time`), so
`set -sg escape-time 10` in your `~/.tmux.conf` makes vim's `Esc` instant. When you attach
from a terminal without 24-bit colour, put `set -g @spark_truecolor off` *above* the theme
line (it then stays off, also after `spark-theme apply`). And a tmux server keeps the
environment of the desktop it was started in: the `spark-*` commands ask the X server
whose display it is, but other programs (`xdg-open`) read `XDG_CURRENT_DESKTOP`, so
`set -ga update-environment ' XDG_CURRENT_DESKTOP SPARK_SESSION'` in `~/.tmux.conf`
refreshes both at every attach (for new windows and panes).

## Settings

Your settings live in `~/spark-desktop/spark.conf` as plain `KEY=value` lines, with no
spaces around `=` (quote values that contain spaces). Everything applies at the next
login. Keyboard, mouse, wallpaper and bar settings also re-apply on `Super+Shift+R`
(restart i3 in place; windows stay). Palette toggles and `spark-theme apply` act at once
and update the file for you.

| Key | Default | Meaning |
|---|---|---|
| `THEME` | `midnight` | `midnight`, `spark`, `catppuccin`, `gruvbox`, or any file in `themes/` |
| `APPEARANCE` | `dark` | `dark`, `light`, or `auto`: light by day, dark at night ([Light and dark](#light-and-dark)). `Super+X` then `D`, the palette and `spark-theme light\|dark\|auto` switch it at once; edited by hand, it applies at the next i3 reload. Anything else means `dark`, with a line in `spark.log` |
| `DAYLIGHT` | `sun` | When `auto` is light: `sun` (sunrise to sunset at your time zone's city), your own `LAT,LON`, or fixed hours like `07:30-19:00` |
| `WALLPAPER` | `auto` | `auto` renders one from the theme; or an absolute path to an image |
| `WALLPAPER_STYLE` | `theme` | `theme` = the theme's own style (or picture); or `aurora`, `dunes`, `waves`, `nebula`, `contours` |
| `COMPOSITOR` | `on` | picom: shadows, glow, blur, fades (`off` to disable) |
| `ANIMATIONS` | `on` | Motion (needs the vendored picom v13); `off` = quick fades only |
| `LOCK_STYLE` | `wallpaper` | Lock screen background: `wallpaper`, `blur` or `pixel` |
| `WS_ICONS` | `on` | App icons next to the workspace numbers in the bar |
| `CAPS` | `esc-ctrl` | Caps Lock: `esc-ctrl` (tap = Esc, hold = Ctrl), `esc`, `ctrl` or `off` |
| `MOD` | `super` | The key that drives the desktop: `super`, or `alt` to press Alt wherever this guide says Super ([Prefer Alt?](#keymap)). `Super+X` then `M`, the palette's "Toggle: Main key" and `spark-input mod alt` switch it and apply it at once; edited by hand, it applies at the next i3 reload, restart or login. Anything else means `super`, with a line in `spark.log` |
| `KEY_REPEAT` | `"300 40"` | Key repeat delay (ms) and rate (per second) |
| `MOUSE_NATURAL_SCROLL` | `on` | Natural scrolling for every pointer |
| `MOUSE_ACCEL` | `-0.65` | Pointer speed, -1 to 1 (libinput) |
| `CENTER_SINGLE` | `0.62` | Ultrawide: width share of a lone tiled window (`0` = off) |
| `GAPS_INNER` | `10` | Inner gaps; keep in sync with `gaps inner` in the i3 config |
| `GAPS_OUTER` | `6` | Outer gaps; keep in sync with `gaps outer` |
| `IDLE_LOCK` | `300` | Seconds idle before the screen locks, after a 15 s warning (`0` = never; anything that is not a number, such as `10m`, means 300, with a notice) |
| `DPMS_OFF` | `600` | Seconds idle before the monitors sleep (`0` = never; not a number means 600) |
| `IME_ENGINES` | `auto` | What `Super+Space` cycles through. `auto`: GNOME's input sources, in GNOME's order (read, never changed; today US and Persian); or your own list of ibus engines, e.g. `"xkb:us::eng mozc-jp"`. `spark-ime engines` prints the list. A keyboard layout other than US keeps US underneath for the `Super` keys |
| `TERMINAL_CMD` | `alacritty` | Terminal for every launcher (must accept alacritty's flags) |
| `DISPLAY_CMD` | `""` | Your own `xrandr ...` layout command; empty = automatic |
| `SCREENSHOT_DIR` | `"$HOME/Pictures/Screenshots"` | Where screenshots are saved |

Monitors are laid out automatically: every connected output at its preferred mode, left
to right, and the primary one stays primary. Unplugging or swapping a monitor re-runs
the layout by itself. For anything else, set `DISPLAY_CMD`.

## Themes

| Theme | Look | [In the light](#light-and-dark) |
|---|---|---|
| `midnight` (default) | Tokyo Night with a purple accent; matches the "Midnight Powerline" zsh prompt. Wallpaper: aurora | Midnight Light: cool grey paper, violet accent |
| `spark` | Graphite with NVIDIA green; matches the Yaru-nvidia-dark GTK theme. Wallpaper: contours | Spark Light: green-grey paper, deep green accent |
| `catppuccin` | Catppuccin Mocha, mauve accent. Wallpaper: nebula | Catppuccin Latte on eggshell |
| `gruvbox` | Gruvbox dark, yellow accent. Wallpaper: dunes | Gruvbox Light (soft), rust accent |

Switch from the palette (`Theme: ...`), with the picker (`spark-theme`: a preview card
per theme; `Ctrl+H/J/K/L`, the arrows or `Tab` move, typing filters, `Enter` applies), or
from any terminal with `spark-theme apply gruvbox`. That re-renders the colour files and
reloads i3, the bar, notifications, X resources, GTK settings (xsettingsd), picom, a running
cava, running zathuras, a running tmux and the wallpaper. Alacritty and running vims pick
the change up by themselves; btop on its next start. To make a theme from a picture, see [A
theme from a picture](#a-theme-from-a-picture).

Notifications restart with the new colours: do-not-disturb stays as it was, but the
history (`Super+Ctrl+N`) starts empty (dunst 1.9 cannot keep it), and while
do-not-disturb holds back notifications, dunst keeps its old colours until the next
switch or login so none are lost. Typed in a terminal that is not on the Spark i3 display
(GNOME, SSH), `spark-theme apply` only renders the files and sets `THEME`, for the next
Spark i3 login; it starts no bar or compositor there. A theme file with a malformed colour
is refused before anything is written.

Under i3, GTK apps follow the theme's Yaru accent (`gtk_theme` and `icon_theme`: purple for
midnight and catppuccin, bark for gruvbox, GNOME's own Yaru-nvidia for spark).
`spark-theme check --verbose` lists every theme's contrast ratios.

### Light and dark

Every theme has a light version, on off-white paper rather than white. **`Super+X`, then
`D`** switches the whole desktop to the other one at once, and so do the palette's "Toggle:
Light / dark" and, in a terminal, `spark-theme light`, `dark` or `toggle`. The bar, frames,
menus, notifications, terminals, vim, tmux, PDFs in zathura, the lock screen and the
wallpaper change together, and apps are told: browsers, GTK and Electron apps that follow
the system switch along.

**Light by day, dark at night:** pick "Appearance: Auto" in the palette, or run `spark-theme
auto`. `DAYLIGHT` in `spark.conf` says when it is day:

| `DAYLIGHT=` | Light |
|---|---|
| `sun` (default) | from sunrise to sunset at the city your time zone is named after. This machine works the times out; nothing is looked up online |
| `48.86,2.35` | the same, for your own latitude and longitude |
| `07:30-19:00` | between fixed hours |

`Super+X` then `D` still switches by hand; the schedule takes over again at the next sunrise
or sunset. `spark-theme status` says what shows now, and until when.

- btop reads its colours only when it starts, so reopen it. Text that a program already
  printed in 24-bit colour keeps the colours it had.
- Terminals that don't wear the theme (over SSH, or an editor's) keep their own background.
  There, by day, btop brings the light theme's background along, and so does vim where it
  uses 24-bit colour; over plain SSH vim and printed text take that terminal's own colours.
- A white web page or document stays as white as its author made it (zathura's PDFs do take
  the theme's paper; `i` there shows the original).
- Apps read GNOME's own `color-scheme` setting, so the session borrows it and puts it back
  when you log out. If it could not (a power cut in the light), GNOME stays light until the
  next Spark i3 login and logout, or until you set its style in GNOME's Settings.
- A theme of your own gets a light version worked out from its colours the first time one is
  needed, as `themes/NAME-light.theme`, and again when you change the dark file. To adjust it
  by hand, edit it and delete its first line.

### Theme files

A theme is a `themes/NAME.theme` file of `key=value` lines. These templates use it:

| Template (`templates/`) | Generated file (`config/`) | Used by |
|---|---|---|
| `i3-theme.conf` | `i3/theme.conf` | i3 (`include`) |
| `polybar-colors.ini` | `polybar/colors.ini` | polybar (`include-file`) |
| `rofi-colors.rasi` | `rofi/colors.rasi` | every rofi menu (`@import`) |
| `alacritty-theme.toml` | `alacritty/theme.toml` | alacritty (`import`) |
| `dunstrc` | `dunst/dunstrc` | dunst (the whole config) |
| `zathura-theme` | `zathura/theme` | zathura (`include`) |
| `btop.theme` | `btop/themes/spark.theme` | btop (`color_theme`) |
| `xresources-colors` | `xresources/colors` | nsxiv, xterm (`xrdb`) |
| `picom.conf` | `picom/picom.conf` | picom v13 (corners, shadows, the focus glow) |
| `xsettingsd.conf` | `xsettingsd/xsettingsd.conf` | GTK apps (theme, icons, fonts) |
| `cava` | `cava/config` | cava |
| `vim-colors.vim` | `vim/colors/spark.vim` | vim (`colorscheme spark`, from the vimrc) |
| `tmux-theme.conf` | `tmux/spark-theme.conf` | tmux (the `source-file` line in `~/.tmux.conf`) |

`spark-theme render` and `apply` also draw the glyphs spark-desktop's own notifications
show, in the theme's colours, into `~/.cache/spark-desktop/notify-icons/`.

The generated files are rewritten by every render, so never edit them; change the
template instead. **To add a theme**, copy one and edit the colours:

```sh
cd ~/spark-desktop
cp themes/midnight.theme themes/mine.theme   # then edit name= and the colours
bin/spark-theme check                        # renders every theme into a temp dir
bin/spark-theme apply mine
```

Keys: `name`, `wallpaper_style`, `gtk_theme`, `icon_theme` (plain strings), then the
colours as `#rrggbb`: `bg`, `bg_dark`, `bg_alt`, `bg_hl`, `border`, `fg`, `fg_dim`, `muted`,
`accent`, `accent2`, `on_accent`, `urgent`, `warn`, `ok`, `info`, `color0`…`color15`,
`cursor`, `cursor_text`, `selection_bg`, `selection_fg`. Themes made from a picture also
have `wallpaper=<absolute path>`.

## Customising

**Settings first.** Most things people change are in `spark.conf` (above).

**i3 tweaks: `config.d`.** Put machine-local i3 changes in
`~/.config/i3/config.d/NN-name.conf` (the same folder as `config/i3/config.d/` in the
repo). Those files are read last, so their settings, rules and colours win, and pulling
updates stays conflict-free. i3 has no "unbind": to change a key the main config already
uses, edit `config/i3/config` itself. `config/i3/config.d/README` has examples. A comment
directly above a binding puts it in the cheatsheet:

```
#: Essentials | Open Chrome | browser web
bindsym $mod+Shift+b exec --no-startup-id google-chrome
```

The format is `#: Category | Description | optional search words`. `#:hide` hides the
binding below it, and `#:mode Label` names a mode block. Check with
`i3 -C -c ~/.config/i3/config` (it prints nothing when all is well), then press
`Super+Shift+C`.

**Other apps.** The files under `config/` are linked into `~/.config`, so edit them in
the repo: `alacritty/alacritty.toml`, `polybar/config.ini` (then `Super+Shift+R`: the bar
does not watch its file), `rofi/*.rasi` (the shared look
is in `spark.rasi`, whose top comment lists its sizes and colours; the launcher is
`launcher.rasi`), `zathura/zathurarc`, `ranger/rc.conf`. picom's config is generated: edit
`templates/picom.conf` (then `spark-theme render`), and `config/picom/animations.conf` for
the motion (picom reloads it when you save); `config/picom/picom-legacy.conf` is what the
apt picom runs. The palette's "Edit config" entries open the right files in `$EDITOR`.
Colours always come from `templates/`.

**Templates.** In `templates/*`, `{{key}}` is replaced by a theme colour:

| Placeholder | Becomes |
|---|---|
| `{{bg}}` | `#1a1b26` |
| `{{bg.hex}}` | `1a1b26` |
| `{{bg.rgb}}` | `26,27,38` |
| `{{bg.argb:e6}}` | `#e61a1b26` (polybar) |
| `{{bg.rgba:e6}}` | `#1a1b26e6` (rofi, dunst) |
| `{{theme}}`, `{{name}}` | the theme's id and display name |
| `{{gtk_theme}}` | a string key, as it is (`Yaru-purple-dark`) |

After editing a template, run `spark-theme render` (or `spark-theme apply NAME` to also
reload everything). An unknown key is an error, which `spark-theme check` reports. Each
template starts with a comment saying the generated file must not be edited.

**Wallpaper.** Keep `WALLPAPER=auto` and pick a style with `Super+Shift+W` (saved as
`WALLPAPER_STYLE`; `spark-wallpaper style theme` goes back to the theme's own), re-roll its
layout with the palette's "Wallpaper: New layout" (`spark-wallpaper new`) until you like
one, or set `WALLPAPER=/path/to/image.png` for your own picture. Every change also refreshes
the launcher's image panel and the picture `LOCK_STYLE=wallpaper` uses.
[wallpapers/README.md](wallpapers/README.md) describes the styles.

## Commands

Everything lives in `~/spark-desktop/bin`, which is on `PATH` inside the session. Every
command takes `-h`.

| Command | Does |
|---|---|
| `spark-theme [pick\|list\|current\|render\|apply NAME\|check\|from-image IMG]` | Themes: the picker (no argument), switch, render, validate (`check --verbose`: contrast), build one from a picture |
| `spark-theme light\|dark\|auto\|toggle\|status` | [Light and dark](#light-and-dark): switch, follow the sun, or print what shows now |
| `spark-keys [--page P] \| --print [P]` | The cheatsheet; `--print` writes plain text |
| `spark-palette` | The command palette |
| `spark-launch TARGET` | Launch a tool (`terminal`, `browser`, `files`, `monitor`, `gpu`, `visualizer`, `fetch`, `showcase`, `edit-config i3\|vim\|tmux\|...`, ...). A terminal always opens: when alacritty is missing or cannot start, x-terminal-emulator does, with a note saying why |
| `spark-display [auto\|status]` | Lay out the monitors, or show the layout |
| `spark-compositor toggle\|on\|off\|status\|reload\|animations [on\|off\|toggle]` | picom on or off (saved as `COMPOSITOR`), which picom runs (`status`), its motion (`ANIMATIONS`). A vendored picom that dies within a minute of starting is replaced by the apt one for that login; `on` tries it again |
| `spark-input [apply\|caps MODE\|caps-toggle\|mod [super\|alt\|toggle]\|status]` | Keyboard repeat, Caps Lock, mouse settings, and the main key (`mod`: print it, or switch i3 to Super or Alt at once) |
| `spark-ime [toggle\|status\|start\|engines]` | Input method (ibus); `engines` lists what `Super+Space` cycles through |
| `spark-wallpaper [set\|generate\|new\|styles\|style NAME\|pick]` | Set, render or re-roll the wallpaper, or choose its style (aurora, dunes, waves, nebula, contours) |
| `spark-shot full\|region\|window [--clip]` | Screenshots |
| `spark-lock` | Lock now: a clock in a glowing ring over the wallpaper (`LOCK_STYLE=wallpaper\|blur\|pixel` in spark.conf). If a menu or prompt holds the keyboard, it closes it or keeps trying for 2 minutes |
| `spark-osd volume up\|down\|mute\|mic-mute\|show` | Volume with an on-screen card (the media keys) |
| `spark-fetch [--no-logo\|--plain\|--hold\|--size]` | System info beside the spark mark (works over SSH) |
| `spark-showcase [open\|rebuild\|close]` | A screenshot layout: fetch, cava, vim and btop |
| `spark-wsnames [--restore\|--toggle\|--print]` | The daemon behind the workspace icons (`WS_ICONS`) |
| `spark-dnd toggle\|on\|off\|status` | Do-not-disturb |
| `spark-zen` | Zen mode on or off |
| `spark-mark set\|goto\|swap` | vim-style marks (one-key prompts) |
| `spark-clip [menu\|clear]` | Clipboard history |
| `spark-power [menu\|lock\|logout\|reboot\|poweroff]` | Power menu (confirms; no suspend) |
| `spark-dropdown` | The dropdown terminal |
| `spark-autotile [--toggle-center]` | Autotiling and ultrawide-centring daemon |
| `spark-session`, `spark-autostart`, `spark-hotplug`, `spark-daylight` | Session plumbing (started for you). `spark-daylight` switches light and dark by the clock |

## Troubleshooting

| Problem | Try |
|---|---|
| Black, frozen or garbled screen | `Super+Shift+Esc` turns the compositor off without any menu (saved as `COMPOSITOR=off`). Or `Ctrl+Alt+F3`, log in, `~/spark-desktop/bin/spark-compositor off` (or `pkill -x picom`), then `Ctrl+Alt+F1`/`F2` back |
| Tearing, lag or odd redraws | `spark-compositor off` (or the palette toggle). It sticks: `COMPOSITOR=off`. The bar then becomes one solid strip |
| Motion bothers you | `spark-compositor animations off` (or the palette's "Toggle: Animations"); saved as `ANIMATIONS=off`. Windows then only fade quickly |
| No animations, no glow, no lock clock | The vendored builds are not running: `spark-compositor status` says `v10 (apt)`. Run `./setup-system.sh` (their libraries), or `vendor/build.sh` if `vendor/bin` is empty, then `spark-compositor reload`. See [Vendored builds](#vendored-builds) |
| The lock screen looks plain, or wrong | `LOCK_STYLE=wallpaper\|blur\|pixel` in `spark.conf` (palette: "Lock screen: …"). Without the vendored i3lock-color (or if it ever fails) the apt i3lock locks instead, over the same picture; `spark.log` says which one ran |
| Workspace names look odd | `spark-wsnames --restore` puts the plain numbers back; `WS_ICONS=off` (or "Toggle: Workspace icons") keeps them so |
| What went wrong? | Logs are in `~/.local/state/spark-desktop/`: `spark.log`, `i3.log`, `polybar-<monitor>.log`, `picom.log`, `wsnames.log`. Session start-up errors: `journalctl -b \| grep spark` |
| Which key does what? | `~/spark-desktop/bin/spark-keys --print` (works over SSH, no X needed) |
| Red i3 error bar | `i3 -C -c ~/.config/i3/config` shows the line; fix it, then `Super+Shift+C` |
| Wrong monitor layout | `Super+Shift+P`; or arrange with arandr from the palette and save the `xrandr` command in `DISPLAY_CMD` |
| The bar is gone | `Super+B` toggles it; `Super+Shift+R` relaunches everything; see `polybar-<monitor>.log` |
| Icons show as boxes | The font is missing: `fc-list \| grep -i 'JetBrainsMono Nerd'`; re-run `./install.sh` |
| `Super+Space` does nothing | `ibus-daemon` must run (`spark-ime start`); `spark-ime engines` shows the list it cycles through (`IME_ENGINES`; with `auto`, GNOME's input sources: add a second one in GNOME's Settings, or set the list yourself) |
| The bar says あ but you still type latin letters | mozc starts in direct input unless told otherwise: set `active_on_launch: True` in `~/.config/mozc/ibus_config.textproto`, then `ibus write-cache; ibus restart` (GNOME reads that file too). `spark-ime toggle` reminds you once per login |
| vim's colours look off inside tmux | The theme line must be in `~/.tmux.conf` (it sets alacritty's 24-bit colour); `tmux source-file ~/.tmux.conf`, or start a new tmux server |
| `Space y` in vim does not reach the clipboard | `vim --version \| grep clipboard` must show `+clipboard`: install `vim-gtk3` (`./setup-system.sh`) |
| Caps Lock acts oddly | `CAPS` in `spark.conf`, or the palette's Caps Lock toggle |
| `MOD=alt` is set, but Super still drives i3 | Reload i3 (`Super+Shift+C`). If that changes nothing, restart it (`Super+Shift+R`) or log in again: a reload applies MOD through spark-autostart's reload watcher, a restart or a login always does. i3 reads the modifier from the X resources `spark.mod` and `spark.alt` (`xrdb -query \| grep spark`), which spark-session sets at login and spark-autostart at every start, restart and reload |
| "Spark i3" is not in the gear menu | `ls /usr/share/xsessions/spark-i3.desktop`; if missing, run `./setup-system.sh` |
| The session drops back to the login screen | Check that the repo is at `~/spark-desktop` and run `./install.sh` (it restores the scripts' execute bits); then `journalctl -b \| grep spark-i3-session`. A broken checkout falls back to plain i3 rather than failing |
| Something looks different in GNOME | Only the shared app configs (alacritty, rofi, btop, vim, tmux, ...) apply there. The session borrows one GNOME setting, light or dark (`color-scheme`), and puts it back at logout ([Light and dark](#light-and-dark)). Nothing here touches other gsettings, `mimeapps.list` or `~/.config/autostart`, and `./uninstall.sh` restores your old files. The packages themselves add launchers to GNOME's app grid (picom, Rofi, Rofi Theme Selector, ImageMagick, ARandR, CopyQ, btop, nvtop, ranger, Zathura, PulseAudio Volume Control, Alacritty, GVim), a system picom autostart that exits at once under GNOME (mutter already composites), and plain "i3" / "i3 (with debug log)" entries in the login gear menu: pick **Spark i3** instead. Notifications in GNOME stay GNOME's: the D-Bus file install.sh links starts dunst only under i3 (install.sh has the session bus re-read it; if it said the bus did not answer, run `systemctl --user reload dbus`) |

## File layout

```
spark-desktop/
├── README.md                  this guide
├── spark.conf                 your settings
├── packages.txt               apt packages (setup-system.sh)
├── setup-system.sh            the sudo part: packages + login entry
├── install.sh, uninstall.sh   user-level links (with backups) and their undo
├── system/                    spark-i3.desktop (GDM entry), spark-i3-session (wrapper)
├── bin/                       spark-* commands (on PATH inside the session)
├── lib/                       spark.sh, sparklib.py: shared helpers
├── config/                    app configs, linked into ~/.config
│   ├── i3/config.d/           your local i3 overrides
│   ├── picom/                 picom.conf (generated from templates/picom.conf),
│   │                          animations.conf, picom-legacy.conf (for the apt picom)
│   ├── vim/                   vimrc (~/.vimrc links here), colors/spark.vim (generated)
│   ├── tmux/                  spark-theme.conf (generated; ~/.tmux.conf sources it)
│   └── dbus/                  the notification service file (dunst only under i3)
├── themes/                    *.theme palettes; NAME-light.theme is NAME in the light
├── templates/                 colour templates → generated files in config/
├── cheatsheets/               static cheatsheet pages (*.tsv)
├── wallpapers/                rendered wallpapers (README.md: the styles)
├── vendor/                    build.sh: picom v13 and i3lock-color, built in Docker into bin/
├── backups/                   what install.sh moved aside (per run, by timestamp)
├── docs/                      DESIGN.md (the design spec), media/ (README pictures, demo video)
└── test/                      Docker test harness
```

Caches (previews, the launcher and lock pictures, the palette and notification glyphs) live
in `~/.cache/spark-desktop/` and can be deleted at any time.

## Uninstall

```sh
cd ~/spark-desktop
./uninstall.sh --dry-run      # show what would change
./uninstall.sh
```

It removes the `~/.config` links that point into the repo and puts back the newest
backup of each path. If you replaced a link with something of your own, that stays. It
also removes the `~/.vimrc` link and the one theme line in `~/.tmux.conf` (and a
`~/.tmux.conf` that install.sh created for that line alone; a link of yours stays a
link), leaving your own files byte for byte as they were; a file it cannot filter
exactly is left as it is, with a warning. Then it reloads systemd's user units and has
the D-Bus session bus re-read its service files. It never uses sudo: it
prints the commands that remove the login entry and, if you want, the packages, for you
to run yourself. Only packages that `./setup-system.sh` recorded as installed by itself
are offered, never libraries or fonts, as `sudo apt-mark auto …` followed by
`sudo apt-get autoremove --dry-run`: apt then removes only what nothing else needs, and
lists it first. (A box set up before that record existed gets no package list.) Do it
from GNOME rather than from inside Spark i3, so the running session does not lose its
config underneath you.

The repo, the font, older backups, your screenshots and the logs in
`~/.local/state/spark-desktop` stay where they are. `~/.config/btop/btop.conf` is
btop's own copy and stays too; btop falls back to its default theme.

## Ground rules

These hold everywhere in the repo:

- **Never on its own:** no automatic reboot, power-off, log-out or suspend. Only the
  power menu and System mode do these, after a key press, and they ask first. There is
  no suspend option at all, and no auto-suspend.
- **Networking is read-only.** The bar and status windows only read state (`ip link`,
  `tailscale status`, `spark-vpn` with no arguments). Nothing connects, disconnects or
  restarts a network service; `nmtui` is opened for you to drive.
- **sudo only in `setup-system.sh`**, which only installs packages and the two session
  files.
- **Reversible:** everything `install.sh` replaces is backed up first, and
  `uninstall.sh` puts it back. User data is never deleted.
- **GNOME stays as it is:** no edits to your `mimeapps.list`, no autostart entries, and no
  gsettings changes that outlive the session: only `color-scheme` (light or dark) is
  borrowed, since that is where apps look, and it is put back at logout. i3-only behaviour lives in i3-only files (the D-Bus file only keeps
  dunst out of GNOME).
- **Degrades quietly:** no NVIDIA GPU, Tailscale, ibus, audio or network just means a
  quieter bar, never an error loop.
