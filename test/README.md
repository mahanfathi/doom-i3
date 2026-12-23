# spark-desktop test harness

Checks the whole desktop headlessly in Docker: static checks on every file (`lint`), then
a real session on a virtual 3440x1440 screen driven key by key (`scenario`). Nothing
runs against your live desktop.

```sh
test/run.sh                    # lint + scenario; prints where the results went
test/run.sh -o /tmp/sd-out     # choose the results directory
test/run.sh --lint-only        # ~1 min: shellcheck, py_compile, config loads
test/run.sh --scenario-only    # ~3 min: the key walk with screenshots
test/run.sh --rebuild          # rebuild the image (after test/Dockerfile or the package list changes)
test/run.sh --shell            # a shell in the same container setup, for poking around
test/run.sh --keep             # keep the temporary repo copy for inspection
test/run.sh --mod alt          # the scenario walks the keymap with MOD=alt (SPARK_TEST_MOD=alt)
```

Exit status: `0` all passed, `1` lint failures, `2` scenario failures, `3` both,
`4` the harness itself failed (Docker missing, image build failed, a part crashed).

If Docker says "permission denied", the shell predates your `docker` group membership:
run `sg docker -c 'test/run.sh'` or log in again. The image is labelled with a hash of
`test/Dockerfile` and the package names in `packages.txt` (comments do not count); `run.sh`
warns when they changed since the build.

## What it touches

- `run.sh` copies the repo (without `.git`, `backups/` and generated `wallpapers/*.png`)
  to a `mktemp -d` directory, so the checkout is never modified. It also copies
  `~/.local/share/fonts/JetBrainsMonoNerdFont` and `~/.tmux.conf` (key bindings only;
  it feeds the cheatsheet's tmux page). Nothing else is read from `$HOME`.
- The container (`spark-desktop-test`, built from `test/Dockerfile`) gets exactly three
  mounts: the repo copy at `~/spark-desktop`, the fonts read-only at
  `~/.local/share/fonts`, and the results directory at `/out`. It runs with
  `--network none` and has no access to the host's X server, D-Bus or files.
- X runs on a private Xvfb (GLX through Mesa llvmpipe, RANDR, 96 DPI) with a private
  D-Bus session bus. `systemctl` is a logging shim (`test/shims/`) because the container
  has no systemd user manager.
- `run.sh` refuses a non-empty results directory it did not create, and only ever
  deletes its own subdirectories there.

## Results

```
OUTDIR/
├── lint/summary.txt          PASS/FAIL/SKIP per check (+ one log per check in lint/)
├── lint/*.png                rofi, polybar and dunst as rendered by the lint checks
├── scenario-summary.txt      PASS/FAIL/SKIP per scenario step
├── shots/NN-name.png         one screenshot per step (3440x1440)
└── logs/                     install log, ~/.local/state/spark-desktop (i3, polybar, picom,
                              …), i3 tree/workspaces/outputs JSON, ps listing, xwininfo,
                              dunst history, every rofi call (rofi.log), systemctl and wpctl
                              calls, the output of commands the walk ran (commands.txt)
```

SKIP means the file under test does not exist yet (or a tool is missing), so partial
trees still give useful results.

## lint (`test/lint.sh`)

| check | what it does |
|---|---|
| inventory | lists which files from DESIGN.md sections 3, 17.3 and 18.5 exist, by owner, and whether `vendor/bin`'s picom and i3lock-color are usable (information only) |
| exec-bits | every `bin/` file, and every other script with a shebang, is executable |
| shellcheck | every bash/sh script (by shebang or `.sh`), default severity, `-x -P SCRIPTDIR` |
| python | `py_compile` plus "every non-optional import resolves on the system python3" |
| help | every `bin/` command answers `-h` with exit 0 and some text, without X or D-Bus |
| theme | all themes define every key (colours, plus the strings `name`, `wallpaper_style`, `gtk_theme`, `icon_theme`); `spark-theme check` and `render`; a malformed colour is refused before anything is written; each of the 13 generated files has its "generated from" header and no `{{…}}` left; `colors.rasi` defines exactly the 16 contract colours plus the menus' 6 tokens, with the theme's colours in rofi's `#rrggbbaa` order |
| conf | `lib/spark.sh` and `lib/sparklib.py` read `spark.conf` to the same values |
| i3 | `i3 -C`; every `include` resolves and `theme.conf` is included |
| keymap | the i3 config against DESIGN.md section 7, binding by binding (`test/fixtures/keymap.txt`) |
| keys | `spark-keys --print` for every page; median time of `--print all` under 150 ms; no crash on odd i3/tmux configs (`test/fixtures/*-odd.conf`) or with neither file |
| mod | `MOD=alt` (DESIGN.md section 19), on a copy whose spark.conf says so: bash and python read MOD alike and an unknown value means super (logged); `spark_keys` and `sparklib.keys` agree, and super changes no text; `i3 -C` on the config as i3 loads it with Alt (`i3 -C` never reads X resources); no key bound twice in one mode with super or alt (`checks.py i3-dupes`); the cheatsheet, palette and `-h` texts say Alt (rofi's own `Super+1…0` and the window screenshot's `Super+PrtSc` stay); exactly the three app keys i3 then takes are marked "taken by i3" (none with super); the rofi close keys spark-keys and spark-palette pass are Alt's; spark-mark's notifications and footer, spark-launch's force-kill notice and spark-theme's message say Alt (stand-ins record them). On Xvfb: `spark_mod_apply` merges `spark.mod`/`spark.alt` once; a real i3 with the real config loads Alt (with `Mod4+Print`, no Alt+PrtSc chord), then Super after MOD=super and a reload; rofi takes the Alt close keys. The toggle (section 19.5): `spark-input mod` without a display prints, saves (keeping spark.conf's comment column) and toggles MOD, names the reload key that still runs and refuses a bad value; the palette's "Toggle: Main key" row and the cheatsheet's System-mode `m` row show the right key and state for super and alt |
| appearance | light and dark (DESIGN.md section 20): `checks.py terminals` starts real vims in pseudo-terminals of other colours (dark, white, silent, tmux, an editor's, plain SSH) and checks what they paint, btop's background and which text may use 24-bit colour; `checks.py daylight` compares `lib/daylight.py` with almanac sunrises and sunsets in four cities, and checks polar day and night, fixed hours over midnight and over a clock change, the time zone's city, bad values and how long a hand switch holds; every theme has a light version, and `spark-theme check` has no warning about one; `spark-theme light`, `toggle`, `auto` and `status` without a display, on a copy; light and back leaves all 13 generated files as they were; `spark-theme sync` follows an edited spark.conf, then finds nothing to do; the palette's rows and the cheatsheet's System-mode `d` row |
| display | `spark-display status` on captured `xrandr` output (`test/fixtures/xrandr-*.txt`) |
| spec | the small files (desktop entry, session wrapper, systemd target, portals, mimeapps, xsettingsd, Xresources) contain the lines DESIGN.md sections 13 and 15 require (xsettingsd's GTK and icon themes are the theme's Yaru variant) |
| install | `install.sh --no-fonts --no-wallpaper` in a scratch HOME: links point into the repo (`~/.config/cava` included), the user's old config is backed up, `~/.vimrc` is linked (there was none) and the user's `~/.tmux.conf` gets exactly one theme line, a second run backs up nothing and adds no second line, `uninstall.sh` restores it all (the `~/.tmux.conf`, which has a Latin-1 byte and no final newline, byte for byte: `cmp`); a `~/.tmux.conf` linking to nothing is left alone by both scripts |
| ime | `spark-ime engines` with `IME_ENGINES=auto`: GNOME's input sources (a `gsettings` stand-in) mapped to ibus engines through `test/fixtures/ibus-simple.xml` (us + ir, mozc, a variant, none) |
| vim, tmux | the vimrc's mappings are all `<Leader>` keys (at most 12), each on `cheatsheets/vim.tsv`; the rendered tmux theme sets no key binding and no behaviour option; for every theme, tmux 3.4 sources the rendered theme twice without a message and `vim -Nu config/vim/vimrc -es +q` is silent with `colorscheme spark` loaded |
| cava | the generated `config/cava/config` loads (cava reads from a fifo here, there is no sound server) |
| fetch | `spark-fetch --plain` with no X and no TTY: at least 8 lines, median under 150 ms |
| osd | `spark-osd volume up` with no wpctl: exit 0, no output, no popup (hard rule 7) |
| alacritty | `alacritty -vv` with the config: no warnings or unused keys, `theme.toml` imported |
| rofi | no key bound twice (rofi only reports that in a dialog); no unknown `configuration{}` options; each theme parses (spark, launcher, keys, palette, menu, clip, power, confirm, themes, wallpaper, mark, colors); a live `rofi -show drun` (and each theme that changes options) opens a menu, not the error dialog |
| polybar | each `[bar/…]` starts under i3 and draws, with no errors or warnings |
| picom | `picom-legacy.conf`: options known to picom 10, and the apt picom runs it; the rendered `picom.conf` runs under the vendored v13 with and without animations (SKIP when `vendor/bin/picom` cannot run here); the vendored build has every patch in `vendor/patches`, and no rule cuts the windows' shadows at the bar |
| dunst | starts with the generated dunstrc and shows notifications, no config warnings |
| dbus | on private session buses: a notification starts dunst under i3 and nothing under GNOME's environment; also when install.sh linked the service file into a bus that was already running (it must ask the bus to reload) |
| on-i3 | `spark_on_i3` and `sparklib.on_i3` ask the X server: an X display without i3 is not i3's whatever `XDG_CURRENT_DESKTOP` says (and `spark-compositor on` refuses there), one with i3 is (and `spark-input caps-reapply` acts under `XDG_CURRENT_DESKTOP=ubuntu:GNOME`); without X the environment decides |
| xsettings, xrdb, zathura, ranger | each loads its config without errors |

## scenario (`test/scenario.sh`)

Installs with `./install.sh --no-fonts` into the container's HOME, starts Xvfb at
3440x1440 (the Dell ultrawide), runs `bin/spark-session` in one `dbus-run-session`
with the test driver, checks what autostart brought up (the vendored picom v13 through
`spark-compositor` when it runs here, `spark-wsnames` with `WS_ICONS=on`, and from i3's
window events that CopyQ's server starts mapped no window), then walks:
desktop → `Super+Return` (twice: the lone window is centred at `CENTER_SINGLE` and its
workspace is named `1 <icon>`; two windows split in halves) → `Super+/` cheatsheet, type
`split`, `Ctrl+l` next page, `Esc` → `Super+;` palette, type `theme` → `Super+d` (the
launcher with its image panel) → `Super+r` resize mode → `Super+o` open mode →
`` Super+` `` dropdown twice → `notify-send` → `Super+F12` volume card (`spark-osd`) →
`spark-showcase` (open, open again, close) → the power menu → `Super+Shift+w` wallpaper
picker → the theme picker (`Esc` changes nothing) → `Super+c` clipboard (after `copyq add`)
→ `spark-theme apply spark` (bar redrawn, picom still v13) → `Super+z` zen and back →
`Super+x` system mode → `Super+x`, `m` switches the main key to the other one, and that key's `x`, `m` switches back → `Super+x`, `d` switches everything to light (measured on the screen, and in what apps are told), and nothing outlines the bar there (no step where the windows' shadows meet it, none on its items), then `spark-theme auto` with `DAYLIGHT` moved to other hours: `spark-daylight` turns it dark by itself → `Super+Shift+x` lock (i3lock-color, or i3lock without the vendored
build), then `pkill -x 'i3lock(-color)?'` → at the very end i3 exits, and `color-scheme` must be
what GNOME had before.

With `SPARK_TEST_MOD=alt` (or `run.sh --mod alt`) the scenario first sets `MOD=alt` in the
copy's spark.conf, then presses Alt wherever the walk above presses Super, and adds six
checks: spark-session merged the X resources before i3 started (its spark.log line; i3
loaded Mod1 bindings and `config/i3/mod-Mod1.conf`), spark-autostart then had no reload to
do, the welcome card says `Alt+/`, `Alt+;` and `Alt+Enter`, `Super+Return` in a terminal
neither runs the typed command nor opens a terminal, `Alt+;` closes the palette, and
`Super+PrtSc` takes a window screenshot (it stays Super's: `Alt+PrtSc` is the kernel's SysRq
chord). Without it the walk is exactly as above.

Both parts pin `MOD` in the repo copy, whose spark.conf is copied from yours: lint sets it to
`super` (its MOD=alt checks make their own copy, and an `INFO` line says when it had to),
the scenario to `SPARK_TEST_MOD` (`super` unless set). So `MOD=alt` in your spark.conf does
not change a default run. `APPEARANCE` is pinned to `dark` in both for the same reason: with
`auto` the results would depend on the hour.

Each verdict comes from real state, not the screenshot: i3's tree, binding state and
workspace rects, visible X windows (`xdotool search`), processes, the session bus and
dunst. rofi draws binding and option errors as a dialog instead of the menu; that
window is titled plain `rofi` (a menu is `rofi - <mode>`), so a dialog fails the step.
At the end it checks that i3 is alive, no daemon runs twice, the i3 and polybar logs
are clean, nothing popped up an error notification (hard rule 7: the container has no
GPU, Tailscale, ibus or audio), and no rofi call (or the mode script behind it) wrote a
warning or traceback to stderr (`logs/rofi.log`, recorded by `shims/rofi`).

## Differences from the real machine

These show up in logs, and the checks allow them:

- No Wi-Fi interface and no PulseAudio: polybar disables `net` and `pulseaudio`.
- No Yaru icon theme: dunst logs "Could not find theme Yaru" and uses Papirus-Dark
  (librsvg2-common is installed, so Papirus' SVG icons do load).
- No vsync on Xvfb: picom logs "Failed to enable vsync".
- **The scenario runs picom with `--backend xrender`**: the vendored v13 gets it from
  `SPARK_TEST_PICOM_BACKEND=xrender`, which `scenario.sh` exports and `spark-compositor`
  honours (adding `--no-use-damage --blur-method none`: on Xvfb, xrender with damage
  tracking leaves windows blank, and it cannot blur); the apt picom gets it from
  `shims/picom`. The configs are otherwise unchanged, and lint still runs them with their
  glx backend. On Xvfb, picom's glx backend runs on Mesa llvmpipe, which (1) draws rofi
  with red and blue swapped, because Mesa offers BGR-ordered 32-bit visuals and rofi picks
  one, (2) leaves a polybar window that `launch.sh` relaunches blank until something else
  redraws it, and (3) cannot show GL clients such as alacritty at all. NVIDIA's GLX offers
  RGB-ordered visuals and is not expected to do any of this, but that is untested here.
  So screenshots show corners, shadows, the focus glow, opacity and the v13 animations, but
  no blur. `SPARK_TEST_PICOM_BACKEND=glx` (set inside `run.sh --shell`, then run
  `test/scenario.sh`) shows the raw behaviour.
- No PipeWire: `shims/wpctl` (scenario only) fakes one sink and one source so the volume
  keys' card can be shown; lint runs `spark-osd` without it, as the real no-audio case.
- vim (`vim-gtk3` from packages.txt) and tmux are in the image, so the showcase's middle
  pane is vim with the themed colorscheme, as on the host after `./setup-system.sh`.
- The scenario also checks that the bar is *drawn*, not just mapped: it counts the bright
  (label and icon) pixels inside the bar window's area of the screen.

## Running pieces by hand

Inside `test/run.sh --shell` (the repo copy is the working directory):

```sh
test/lint.sh -o /out --no-x         # static checks only
test/scenario.sh -o /out            # the key walk
test/scenario.sh -o /out -s 2560x1440x24   # the same walk on the 16:9 monitor (no centring)
test/xvfb.sh -s 1920x1080x24 --dbus -- rofi -show drun   # any command on a private X
python3 test/checks.py keymap config/i3/config test/fixtures/keymap.txt
```

The image keeps man pages, but `man` is Ubuntu's "minimized" stub there; use
`MANPAGER=cat man.REAL picom`, `rofi -dump-config`, `i3 -C -c FILE`, or the files in
`/usr/share/doc/<package>/` to read the exact docs for these versions.

## Files

| file | role |
|---|---|
| `run.sh` | host side: image, temp copy, containers, summary |
| `entry.sh` | container entry: fixes the mount dirs' owner, lends the repo copy and `/out` to `tester` (uid 1999, a uid the host user does not have, so the tests never use up its per-uid limits such as inotify instances, nor show up in its `pgrep`), drops to `tester`, runs a part, then gives both back to the host user |
| `lint.sh`, `scenario.sh` | the two parts |
| `xvfb.sh` | starts a private Xvfb (sourced by both parts, or run a command under it) |
| `checks.py` | static checkers used by lint (keymap, rofi bindings/options, picom options, …) |
| `shims/` | `systemctl` (logs and succeeds), `rofi` (records argv, exit status and stderr of each call), `picom` (scenario only: the apt picom with the xrender backend, see above), `wpctl` (scenario only: a fake sink and source for `spark-osd`), `gsettings` (scenario only: keeps GNOME's `color-scheme` in a file, any other key fails) |
| `fixtures/` | canonical keymap, odd configs for spark-keys, captured `xrandr` outputs, an excerpt of ibus's `simple.xml` |

When DESIGN.md section 7 changes, update `fixtures/keymap.txt` in the same commit.
