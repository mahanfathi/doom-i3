#!/usr/bin/python3
"""title.py: the focused window's title for the bar (custom/script with tail = true).

Why not polybar's internal/xwindow: polybar 3.7 parses formatting tags inside the title
it prints, so a title containing %{A1:cmd:}...%{A} turns into a click action that runs
cmd. Web pages and remote shells set window titles, so that is a command-injection hole
(verified in the test image). This prints the title with every "%{" defused (a
zero-width space after the %; polybar 3.7 has no escape for it), control characters
turned into spaces and the length capped at 60 characters (DESIGN.md section 10).
The app's icon goes first, in accent2: the same WM_CLASS table bin/spark-wsnames uses
for the workspace names (no icon if that file is missing).

The title sits in its own island after the workspaces, so it also never runs into the
clock island: from the bar width and the workspace names on this bar's monitor
(BAR_WIDTH, MONITOR and BAR_WS_ICONS, set by launch.sh) it works out how many characters
fit, counting East Asian wide characters double, and shortens the title to that (no
title at all when not even a few characters fit).

Event-driven over i3's IPC: reconnects when i3 restarts in place, and prints an empty
line (module hidden, its island included) when no window has focus. Without
python3-i3ipc it stays quiet.
"""

from __future__ import annotations

import importlib.util
import os
import sys
import time
import unicodedata
from importlib.machinery import SourceFileLoader
from pathlib import Path

MAX = 60
MIN = 8                                        # below this, show no title at all
BAR_DIR = Path(__file__).parent.parent         # config/polybar (~/.config/polybar links it)
SPARK = os.environ.get("SPARK_HOME") or os.path.expanduser("~/spark-desktop")

# Bar geometry in px (config.ini and the pills built by scripts/lib.sh): the left island
# is margin 16 + cap 15 + launcher 22 + pills + cap 15; a pill is 39 px plus 10 px per
# character of the name (36 + 10 without app icons); the title island adds a 10 px
# margin, caps of 15 and 2 px padding on each side and the icon with its space (20 px);
# text is 9 px a character, wide (CJK) characters about 15. The clock island reaches
# 115 px left of the centre at most (its long form, after a click), and keeps 10 px clear.
PX_CHAR, PX_WIDE = 9, 15
LEFT_FIXED = 16 + 15 + 22 + 15
TITLE_FIXED = 10 + 15 + 2 + 20 + 2 + 15
CLOCK_HALF, CLEAR = 115, 10


def colours() -> dict[str, str]:
    """[colors] of colors.ini (rendered by spark-theme): key -> #colour; {} if unreadable."""
    try:
        lines = (BAR_DIR / "colors.ini").read_text().splitlines()
    except OSError:
        return {}
    out = {}
    for line in lines:
        key, sep, val = line.partition("=")
        if sep and val.strip().startswith("#"):
            out[key.strip()] = val.strip()
    return out


def icon_lookup():
    """spark-wsnames' glyph_for(class, instance), or None when it cannot be loaded."""
    path = os.path.join(SPARK, "bin", "spark-wsnames")
    sys.dont_write_bytecode = True        # no bin/__pycache__ for a file without .py
    try:
        loader = SourceFileLoader("spark_wsnames", path)
        spec = importlib.util.spec_from_loader("spark_wsnames", loader)
        mod = importlib.util.module_from_spec(spec)
        loader.exec_module(mod)
        return mod.glyph_for
    except Exception:  # noqa: BLE001 - missing or broken file: titles without icons
        return None


def px(text: str) -> int:
    """Approximate width of text on the bar."""
    return sum(PX_WIDE if unicodedata.east_asian_width(c) in "WF" else PX_CHAR for c in text)


def room(conn) -> int:
    """Pixels of title text that fit between the left island and the clock on this bar."""
    try:
        width = int(os.environ.get("BAR_WIDTH", ""))
    except ValueError:
        return MAX * PX_CHAR
    monitor = os.environ.get("MONITOR", "")
    icons = os.environ.get("BAR_WS_ICONS", "on") == "on"
    pills = 0
    try:
        for ws in conn.get_workspaces():
            if not monitor or ws.output == monitor:
                pills += (39 if icons else 36) + 10 * len(ws.name)
    except Exception:  # noqa: BLE001 - i3 going away: keep the full length
        return MAX * PX_CHAR
    if not pills:                  # every output has a workspace: the names did not match
        pills = 480
    avail = width // 2 - CLOCK_HALF - CLEAR - LEFT_FIXED - pills - TITLE_FIXED
    return max(0, min(avail, MAX * PX_CHAR))


def clean(title: str, budget: int = MAX * PX_CHAR) -> str:
    """The title sanitised and cut to fit in `budget` px (MAX characters at most); "" when
    it does not fit and there is not even room for MIN characters."""
    text = " ".join("".join(c if c.isprintable() else " " for c in title).split())
    if len(text) > MAX or px(text) > budget:
        if budget < MIN * PX_CHAR:
            return ""
        out, used = [], PX_CHAR                # room for the "…"
        for c in text[: MAX - 1]:
            used += px(c)
            if used > budget:
                break
            out.append(c)
        text = "".join(out).rstrip() + "…"
    return text.replace("%{", "%\u200b{")


def say(text: str) -> None:
    try:
        print(text, flush=True)
    except BrokenPipeError:  # the bar went away
        sys.exit(0)


def connection_class(i3ipc):
    """lib/sparklib.py's Connection: i3ipc 2.2.1's own spins at 100 % CPU when i3 closes
    the socket mid-message (a restart while a reply is in flight). i3ipc's if that file
    cannot be loaded."""
    try:
        sys.path.insert(0, os.path.join(SPARK, "lib"))
        import sparklib
        return sparklib.make_connection_class()
    except Exception:  # noqa: BLE001 - a missing or broken lib: the stock class still works
        return i3ipc.Connection


def watch(i3ipc, glyph_for, colour: dict[str, str]) -> None:
    """Print the title on every relevant i3 event until the connection drops."""
    last: list[str | None] = [None]
    conn = connection_class(i3ipc)(auto_reconnect=False)
    # The icon in accent2, then back to the label's fg-dim (%{F-} would mean the bar's fg).
    tint = f"%{{F{colour['accent2']}}}" if "accent2" in colour else ""
    back = f"%{{F{colour['fg-dim']}}}" if "fg-dim" in colour else "%{F-}"

    def emit(c, event=None) -> None:
        # A background window renaming itself (a busy terminal) changes nothing here.
        if event is not None and getattr(event, "change", "") == "title" and \
                not getattr(event.container, "focused", False):
            return
        try:
            focused = c.get_tree().find_focused()
            budget = room(c)
        except Exception:  # noqa: BLE001 - i3 going away mid-event
            return
        title = focused.name if focused is not None and focused.window and focused.name else ""
        text = clean(title, budget)
        if text and glyph_for is not None:
            glyph = glyph_for(focused.window_class, focused.window_instance)
            # The space stays in the icon's run (same font and colour): the icon is wider
            # than its advance, and a new run would paint its background over the spill.
            text = f"%{{T2}}{tint}{glyph} {back}%{{T-}}{text}"
        if text != last[0]:
            last[0] = text
            say(text)

    conn.on(i3ipc.Event.WINDOW, emit)                # focus, title, new, close, move, ...
    conn.on(i3ipc.Event.WORKSPACE, emit)             # focus (an empty one has no title),
    emit(conn)                                       # and renames change the room left
    conn.main()


def main() -> int:
    if sys.argv[1:2] in (["-h"], ["--help"]):
        print("usage: title.py   (polybar module: the focused window's title, sanitised)")
        return 0
    try:
        import i3ipc
    except ImportError:
        say("")
        while True:  # stay alive, or polybar would restart us every few seconds
            time.sleep(3600)
    glyph_for, colour = icon_lookup(), colours()
    delay = 1.0
    while True:
        try:
            watch(i3ipc, glyph_for, colour)
            delay = 1.0          # i3 restarted in place: reconnect promptly
        except Exception:  # noqa: BLE001 - no i3 (yet), or the socket closed
            delay = min(delay * 2, 10.0)
        say("")
        time.sleep(delay)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(0)
