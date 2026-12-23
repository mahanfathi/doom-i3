# wallpapers/

Rendered wallpapers live here. None are checked in: `install.sh` renders the one for your
current theme, and `spark-wallpaper set` renders any other on first use (0.5–2 s at
3440x1440), so everything in this folder can be deleted at any time.

## Styles

Every style is drawn from the theme's own colours, has one luminous focal point, keeps
the strip under the bar dark and quiet, and stays mostly dark so windows sit calmly on
top. A fine film grain dithers away banding in the slow gradients.

| style | what it is | default for |
|---|---|---|
| `aurora` | curtains of light sweeping down to a mountain shore: a bright `accent2` hem, `accent` rays that widen where the arc comes near, the sky mirrored in a still lake | midnight |
| `dunes` | backlit ranges under a setting sun: hazy far peaks open a valley for it, glowing mist lies between them, long dark dunes in front | gruvbox |
| `waves` | glossy ribbons that pinch together at a glow and fan out into the dark, each with a gloss line and a soft shadow | |
| `nebula` | a gas cloud across a star field: thin gas glows `accent2`, dense gas `accent`, the hottest knots near white, dark dust drifting through | catppuccin |
| `contours` | a topographic map: hill-shaded relief with the summit glowing in `accent`, index lines shading from `accent2` to `accent` | spark |

A theme names its style with `wallpaper_style=` (`aurora` when it names none). Themes that
`spark-theme` builds from a picture say `wallpaper_style=image` and `wallpaper=<path>`:
they show that picture.

## Choosing

```sh
spark-wallpaper pick            # a grid of previews in rofi (Enter applies)
spark-wallpaper styles -v       # the styles, * marks the one on screen
spark-wallpaper style nebula    # show a style and remember it (WALLPAPER_STYLE in spark.conf)
spark-wallpaper style next      # cycle (prev goes back)
spark-wallpaper style theme     # back to the theme's own style or picture
spark-wallpaper new             # a fresh layout of the current style
spark-wallpaper                 # = set: apply it, rendering it first if needed
spark-wallpaper generate --theme gruvbox --size 2560x1440 --style dunes --seed 42 --force
```

What shows, first match wins:

1. `WALLPAPER=/path/to/picture` in `spark.conf` (`style`, `new` and `pick` then say so
   and change nothing; `WALLPAPER=auto` brings the styles back);
2. `WALLPAPER_STYLE=theme` and the theme has a picture: that picture;
3. a rendered style: `WALLPAPER_STYLE` if it names one, else the theme's `wallpaper_style`.

`pick` renders its previews once per theme and layout into
`~/.cache/spark-desktop/thumbs/` (about 1 s the first time, instant after).

## Files

| file | what |
|---|---|
| `<theme>-<style>-<W>x<H>.png` | the default layout, for the largest active monitor |
| `<theme>-<style>-<W>x<H>-s<seed>.png` | after `spark-wallpaper new` picked another layout |
| `~/.cache/spark-desktop/panel.png` | a 640x1000 portrait crop around the focal point, for the launcher's image panel |
| `~/.cache/spark-desktop/lock.png` | the wallpaper softly blurred and darkened at the monitor's size, for `LOCK_STYLE=wallpaper` |

The layout seed is stored in `~/.local/state/spark-desktop/wallpaper-seed` and shared by
every theme and style, so switching either keeps the composition. Only the 12 most
recently shown renders are kept, and `new` drops the renders of earlier layouts.
`panel.png` and `lock.png` follow whatever is on screen (a style, the theme's picture or
your own) and are refreshed by every `set`, `new` and `style`; they are only redrawn
when the picture changed, so a re-login costs about 0.1 s. When the generator's look
changes (its `VERSION`), old renders are dropped and drawn again. Pictures you put in
this folder yourself are never touched.

Rendering needs numpy and Pillow: `spark-wallpaper` uses the first of
`~/envs/default/.venv/bin/python` and `/usr/bin/python3` (with `python3-numpy` and
`python3-pil`) that can import both. Without them it shows the theme's plain `bg_dark`
colour and leaves the two derived pictures out (the launcher and lock screen fall back
to their own looks).

## Your own picture

Set `WALLPAPER=/path/to/image.jpg` in `spark.conf` (keep it outside this folder), then
press `Super+Shift+c`. The launcher panel and lock screen use it too.
