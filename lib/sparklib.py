"""spark-desktop: shared Python helpers (stdlib only, runs on /usr/bin/python3).

Scripts in bin/ use `#!/usr/bin/python3` and start with:

    import os, sys
    SPARK = os.environ.get("SPARK_HOME") or os.path.expanduser("~/spark-desktop")
    sys.path.insert(0, os.path.join(SPARK, "lib"))
    import sparklib

Everything here is side-effect free on import (apart from creating the state/run dirs).
"""

from __future__ import annotations

import html
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

SPARK = Path(os.environ.get("SPARK_HOME") or Path.home() / "spark-desktop")
STATE = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "spark-desktop"
RUN = Path(os.environ.get("XDG_RUNTIME_DIR") or f"/tmp/spark-{os.getuid()}") / "spark-desktop"
for _d in (STATE, RUN):
    try:
        _d.mkdir(parents=True, exist_ok=True)
    except OSError:
        pass

# Same defaults as lib/spark.sh; spark.conf overrides them.
DEFAULTS: dict[str, str] = {
    "THEME": "midnight",
    "WALLPAPER": "auto",
    "COMPOSITOR": "on",
    "CAPS": "esc-ctrl",
    "KEY_REPEAT": "300 40",
    "MOUSE_NATURAL_SCROLL": "on",
    "MOUSE_ACCEL": "-0.65",
    "CENTER_SINGLE": "0.62",
    "GAPS_INNER": "10",
    "GAPS_OUTER": "6",
    "IDLE_LOCK": "300",
    "DPMS_OFF": "600",
    "IME_ENGINES": "auto",
    "TERMINAL_CMD": "alacritty",
    "DISPLAY_CMD": "",
    "SCREENSHOT_DIR": "$HOME/Pictures/Screenshots",
    "ANIMATIONS": "on",
    "LOCK_STYLE": "wallpaper",
    "WS_ICONS": "on",
    "WALLPAPER_STYLE": "theme",
    "MOD": "super",
    "APPEARANCE": "dark",
    "DAYLIGHT": "sun",
}

_ASSIGN = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)=(.*)$")


def _parse_value(raw: str) -> str:
    """Value part of a KEY=value line: handles "quotes", 'quotes', trailing # comments, $VARS."""
    raw = raw.strip()
    if raw[:1] in ('"', "'"):
        q = raw[0]
        end = raw.find(q, 1)
        val = raw[1:end] if end != -1 else raw[1:]
        if q == '"':
            val = val.replace('\\"', '"')
            val = os.path.expandvars(val)
        return val
    val = re.split(r"\s+#", raw, maxsplit=1)[0].strip()
    return os.path.expandvars(os.path.expanduser(val))


def load_conf() -> dict[str, str]:
    """Settings from spark.conf merged over DEFAULTS (all values are strings)."""
    conf = {k: os.path.expandvars(v) for k, v in DEFAULTS.items()}
    path = SPARK / "spark.conf"
    try:
        lines = path.read_text().splitlines()
    except OSError:
        return conf
    for line in lines:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        m = _ASSIGN.match(line)
        if m:
            conf[m.group(1)] = _parse_value(m.group(2))
    return conf


def conf_set(key: str, value: str) -> None:
    """Persist KEY=value in spark.conf, replacing an existing line but keeping its trailing
    comment in the same column (like bash spark_conf_set, so the aligned file stays aligned)."""
    path = SPARK / "spark.conf"
    text = path.read_text() if path.exists() else ""
    rendered = value if re.fullmatch(r"[A-Za-z0-9_./:+@%,-]+", value or "") else '"' + value.replace('"', '\\"') + '"'
    out, done = [], False
    for line in text.splitlines():
        if not done and line.startswith(key + "="):
            rest = line[len(key) + 1:]
            hash_at = -1                       # where the comment's '#' sits in rest
            if rest.startswith('"'):
                end = rest.find('"', 1)
                m = re.match(r"[ \t]*#", rest[end + 1:]) if end != -1 else None
                if m:
                    hash_at = end + m.end()
            else:
                m = re.search(r"[ \t]+#", rest)
                if m:
                    hash_at = m.end() - 1
            if hash_at >= 0:
                pad = max(1, hash_at - len(rendered))
                out.append(f"{key}={rendered}{' ' * pad}{rest[hash_at:]}")
            else:
                out.append(f"{key}={rendered}")
            done = True
        else:
            out.append(line)
    if not done:
        out.append(f"{key}={rendered}")
    # write in place (keeps the inode and any symlink pointing at it)
    with open(path, "w") as fh:
        fh.write("\n".join(out) + "\n")


# --- the main modifier: MOD=super | alt ---------------------------------------------------
# MOD (spark.conf) picks the key that drives the desktop. i3 takes it from two X resources
# (config/i3/config: `set_from_resource $mod spark.mod Mod4`, $alt alike), which bash
# spark_mod_apply merges at login and after each reload. Text that names keys is written
# for MOD=super ("Super+/", "Super+Alt+N"); keys() turns it into what to press.
MOD_KEYS = {"super": ("Super", "Alt"), "alt": ("Alt", "Super")}   # key names of $mod, $alt
MOD_I3 = {"super": ("Mod4", "Mod1"), "alt": ("Mod1", "Mod4")}     # i3's modifiers for $mod, $alt
MOD_RESOURCES = ("spark.mod", "spark.alt")                        # the X resources i3 reads them from
_KEY_RUN = re.compile(r"(?<![A-Za-z])((?:(?:Super|Alt|Ctrl|Control|Shift)\+)+)")
_MOD_CACHE: dict[int, str] = {}


def mod(conf: dict[str, str] | None = None) -> str:
    """MOD from spark.conf (or CONF): "super" or "alt", in any case; anything else means
    super, as bash spark_mod has it (spark_mod_apply logs such a value)."""
    if conf is None:
        try:
            stamp = (SPARK / "spark.conf").stat().st_mtime_ns
        except OSError:
            stamp = 0
        if stamp not in _MOD_CACHE:
            _MOD_CACHE.clear()
            _MOD_CACHE[stamp] = mod(load_conf())
        return _MOD_CACHE[stamp]
    value = (conf.get("MOD") or "").strip().lower()
    return value if value in MOD_KEYS else "super"


def mod_names(which: str | None = None) -> tuple[str, str]:
    """Key names of i3's $mod and $alt: ("Super", "Alt"), or ("Alt", "Super") with MOD=alt."""
    return MOD_KEYS[which or mod()]


def mod_resources(which: str | None = None) -> dict[str, str]:
    """The X resources the i3 config reads $mod and $alt from, with their values for MOD."""
    return dict(zip(MOD_RESOURCES, MOD_I3[which or mod()]))


def keys(text: str, which: str | None = None) -> str:
    """TEXT with the keys to press for MOD. TEXT names keys as for MOD=super ("Super+/",
    "Super+Alt+N"); with MOD=alt, Super and Alt trade places in every key combination that
    names Super ("Alt+/", "Alt+Super+N"). A combination without Super (an app's own Alt+B,
    tmux's M-h) stays as it is, and so does Super+PrtSc: the window screenshot keeps Super,
    since Alt+PrtSc is the kernel's SysRq chord. Bash spark_keys does the same."""
    if (which or mod()) != "alt":
        return text

    def swap(m: re.Match) -> str:
        names = m.group(1)[:-1].split("+")
        if "Super" not in names or m.string.startswith("PrtSc", m.end()):
            return m.group(1)
        return "+".join({"Super": "Alt", "Alt": "Super"}.get(n, n) for n in names) + "+"

    return _KEY_RUN.sub(swap, text)


# --- light and dark: APPEARANCE=dark | light | auto ---------------------------------------
# themes/NAME-light.theme is the light version of themes/NAME.theme; THEME names the pair.
# APPEARANCE (spark.conf) says which of the two to show, and with auto the time of day
# decides (lib/daylight.py). spark-theme renders every config from one of them and notes
# which in SHOWN. Menus, wallpaper and scripts all go by that note, not by the setting, so
# they always match the bar and the windows. Bash: spark_appearance, spark_shown,
# spark_theme_id, spark_theme_load.
APPEARANCES = ("dark", "light", "auto")
LIGHT = "-light"
SHOWN = STATE / "appearance"          # "light midnight 72%": what was rendered last, and soft()


def appearance(conf: dict[str, str] | None = None) -> str:
    """APPEARANCE from spark.conf (or CONF), in any case; anything unknown means dark."""
    value = ((load_conf() if conf is None else conf).get("APPEARANCE") or "").strip().lower()
    return value if value in APPEARANCES else "dark"


def shown() -> str:
    """The version on screen, "light" or "dark": what spark-theme rendered last."""
    try:
        which = SHOWN.read_text().split()[0]
    except (OSError, IndexError):
        which = ""
    return which if which in ("light", "dark") else "light" if appearance() == "light" else "dark"


def soft() -> str:
    """The Pango alpha of secondary text in menus: at least 4.5:1 on a selected row of the
    theme on screen (72% unless a light theme needs more). Bash: spark_soft."""
    try:
        alpha = SHOWN.read_text().split()[2]
    except (OSError, IndexError):
        alpha = ""
    return alpha if re.fullmatch(r"\d{2,3}%", alpha) else "72%"


def theme_names() -> list[str]:
    """The themes THEME can name. A light version (NAME-light next to NAME) is not one."""
    stems = {p.stem for p in (SPARK / "themes").glob("*.theme")}
    return sorted(s for s in stems if not (s.endswith(LIGHT) and s[:-len(LIGHT)] in stems))


def theme_id(name: str | None = None, which: str | None = None) -> str:
    """The file in themes/ for theme NAME (default THEME) in version WHICH (default: the one
    on screen): "NAME-light" for light when there is one, else "NAME"."""
    name = name or load_conf()["THEME"]
    if (which or shown()) == "light" and (SPARK / "themes" / f"{name}{LIGHT}.theme").is_file():
        return name + LIGHT
    return name


def load_theme(name: str | None = None, which: str | None = None) -> dict[str, str]:
    """key -> value of theme NAME (default THEME) in version WHICH (default: on screen now)."""
    return read_theme(theme_id(name, which))


def read_theme(name: str) -> dict[str, str]:
    """key -> value from exactly themes/NAME.theme; "theme" is NAME."""
    path = SPARK / "themes" / f"{name}.theme"
    data: dict[str, str] = {"theme": name}
    for line in path.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        data[k.strip()] = v.strip()
    return data


def have(cmd: str) -> bool:
    return shutil.which(cmd) is not None


def own_terminal() -> bool:
    """Whether this runs directly in this desktop's alacritty, the one terminal sure to wear
    the theme. An SSH login lacks alacritty's variable; tmux, screen and an editor's terminal
    can inherit it, but may be showing in a terminal of any colour."""
    env = os.environ.get
    return bool(env("ALACRITTY_WINDOW_ID")) and not (env("TMUX") or env("STY") or env("TERM_PROGRAM"))


def colour_mode() -> str:
    """How to colour text for the terminal: "none" (NO_COLOR, TERM=dumb), "true" (24-bit: the
    theme's colours) or "16" (ANSI: the terminal's own). 24-bit only when COLORTERM says so
    (ssh does not pass it on) and, by day, only in the desktop's own terminal: elsewhere the
    light theme's dark colours could land on a dark background."""
    if os.environ.get("NO_COLOR") or os.environ.get("TERM") == "dumb":
        return "none"
    if os.environ.get("COLORTERM", "").lower() in ("truecolor", "24bit") and (shown() == "dark" or own_terminal()):
        return "true"
    return "16"


# --- processes of this session --------------------------------------------------------
# By uid alone, pgrep and pkill also see the processes of containers that run as the
# same uid (the test image's user is uid 1000 too): only this PID namespace counts.

def _pidns(pid: int | str) -> str | None:
    try:
        return os.readlink(f"/proc/{pid}/ns/pid")
    except OSError:
        return None


def pids(name: str) -> list[int]:
    """Live (not zombie) processes called NAME (/proc comm) of this user, in this PID
    namespace."""
    uid, mine, out = os.getuid(), _pidns("self"), []
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        try:
            if os.stat(f"/proc/{entry}").st_uid != uid:
                continue
            with open(f"/proc/{entry}/stat", "rb") as fh:
                stat = fh.read().decode("utf-8", "replace")
        except OSError:
            continue
        comm, _, rest = stat.partition("(")[2].rpartition(")")
        if comm != name or rest.split()[:1] == ["Z"] or _pidns(entry) != mine:
            continue
        out.append(int(entry))
    return out


def running(name: str) -> bool:
    return bool(pids(name))


def pkill(name: str, sig: int = 15) -> bool:
    """Send SIG to every process called NAME of this user in this PID namespace; True if
    there was one."""
    sent = False
    for pid in pids(name):
        try:
            os.kill(pid, sig)
            sent = True
        except OSError:
            pass
    return sent


def on_i3() -> bool | None:
    """Whether i3 runs this display, like bash `spark_on_i3`: the X server named by $DISPLAY
    decides (i3's socket on its root window, as `i3 --get-socketpath` reads it), not the
    environment, which a long-lived tmux server keeps from the desktop it was started in.
    Without a display, XDG_CURRENT_DESKTOP decides (unset means i3). None: the X server did
    not answer within 2 s."""
    if os.environ.get("DISPLAY"):
        try:
            res = subprocess.run(["i3", "--get-socketpath"], capture_output=True, text=True,
                                 timeout=2, check=False)
        except subprocess.TimeoutExpired:
            return None
        except OSError:
            return False
        # an i3 that exited leaves the root window's property behind, not its socket
        sock = res.stdout.strip()
        try:
            return res.returncode == 0 and bool(sock) and Path(sock).is_socket()
        except OSError:
            return False
    desk = os.environ.get("XDG_CURRENT_DESKTOP") or "i3"
    return "i3" in desk.lower().split(":")


def vendor_bin(name: str) -> str | None:
    """Path of $SPARK/vendor/bin/NAME if it is usable here, else None.

    Same rule and cache as bash `spark_vendor_bin`: executable, ldd finds every library,
    and `NAME --version` exits 0 within 3 s; the verdict is cached in RUN, keyed by the
    file's mtime and dpkg's status mtime (installing the libraries re-checks at once).
    """
    path = SPARK / "vendor" / "bin" / name
    try:
        stamp = str(int(path.stat().st_mtime))
    except OSError:
        return None
    try:
        stamp += f"-{int(os.stat('/var/lib/dpkg/status').st_mtime)}"
    except OSError:
        stamp += "-0"
    if not os.access(path, os.X_OK):
        return None
    cache = RUN / f"vendor-{name}.{stamp}"
    if Path(f"{cache}.ok").exists():
        return str(path)
    if Path(f"{cache}.bad").exists():
        return None
    for old in RUN.glob(f"vendor-{name}.*"):
        try:
            old.unlink()
        except OSError:
            pass
    ok = False
    try:
        libs = subprocess.run(["ldd", str(path)], capture_output=True, text=True, timeout=5)
        if "not found" not in libs.stdout:
            ok = subprocess.run([str(path), "--version"], stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, timeout=3).returncode == 0
    except (OSError, subprocess.SubprocessError):
        ok = False
    try:
        Path(f"{cache}.{'ok' if ok else 'bad'}").touch()
    except OSError:
        pass
    if not ok:
        log(f"vendor/bin/{name} is not usable here (missing libraries? run ./setup-system.sh); "
            "using the apt version")
    return str(path) if ok else None


def log(msg: str) -> None:
    path = STATE / "spark.log"
    try:
        if path.exists() and path.stat().st_size > 1_048_576:
            path.replace(path.with_suffix(".log.1"))
        with open(path, "a") as fh:
            fh.write(f"{time.strftime('%F %T')} [{Path(sys.argv[0]).name}] {msg}\n")
    except OSError:
        pass


def notify(summary: str, body: str = "", urgency: str = "normal", icon: str | None = None,
           timeout_ms: int | None = None) -> None:
    if not have("notify-send"):
        return
    cmd = ["notify-send", "-a", "spark-desktop", "-u", urgency]
    if icon:
        cmd += ["-i", notify_icon(icon)]
    if timeout_ms is not None:
        cmd += ["-t", str(timeout_ms)]
    cmd += [summary] + ([body] if body else [])
    subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)


# --- glyph icons: one Nerd Font glyph drawn as a PNG in a theme colour ------------------
# Papirus' full-colour icons ignore the theme (a blue theme icon in gruvbox, an orange
# lock). spark-desktop's own surfaces draw an nf-md glyph instead: the palette's rows
# (spark-palette) and its own notification cards (render_notify_icons, run by spark-theme
# render and apply, so they always match the theme). Without PIL or the font, callers
# keep the icon names, and everything looks as before.
CACHE = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "spark-desktop"
NOTIFY_ICONS = CACHE / "notify-icons"
NOTIFY_ICON_PX = 48            # dunst's icon size (templates/dunstrc)
# notify icon name -> (nf-md glyph, theme colour key)
NOTIFY_GLYPHS: dict[str, tuple[str, str]] = {
    "preferences-desktop-theme": ("\U000f0e0c", "accent2"),               # palette
    "preferences-desktop-wallpaper": ("\U000f0976", "accent2"),           # image
    "preferences-desktop-keyboard-shortcuts": ("\U000f030c", "accent2"),  # keyboard
    "system-lock-screen": ("\U000f0341", "accent2"),                      # lock
    "video-display": ("\U000f0379", "accent2"),                           # monitor
    "input-keyboard": ("\U000f097b", "accent2"),                          # keyboard variant
    "edit-paste": ("\U000f014c", "accent2"),                              # clipboard
    "edit-clear-all": ("\U000f00e2", "accent2"),                          # broom
    "bookmark-new": ("\U000f00c3", "accent2"),                            # bookmark
    "preferences-system-notifications": ("\U000f009c", "accent2"),        # bell
    "utilities-terminal": ("\U000f018d", "accent2"),                      # console
    "view-grid": ("\U000f0570", "accent2"),                               # view grid
    "view-restore": ("\U000f084c", "accent2"),                            # centred
    "dialog-information": ("\U000f02fd", "info"),
    "dialog-warning": ("\U000f002a", "warn"),
    "dialog-error": ("\U000f05d6", "urgent"),
    "process-stop": ("\U000f015c", "urgent"),
}
_GLYPH_FONT: list[str | None] = []


def glyph_font() -> str | None:
    """File of JetBrainsMono Nerd Font Regular (fc-match), or None when fontconfig does not
    have it (its fallback font would draw boxes)."""
    if not _GLYPH_FONT:
        path = ""
        try:
            path = subprocess.run(["fc-match", "--format=%{file}", "JetBrainsMono Nerd Font:style=Regular"],
                                  capture_output=True, text=True, timeout=2).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            pass
        _GLYPH_FONT.append(path if "nerdfont" in path.lower().replace(" ", "") else None)
    return _GLYPH_FONT[0]


def glyph_png(glyph: str, colour: str, px: int, out: Path | str, em: float = 0.86) -> bool:
    """Draw GLYPH centred on a transparent PX x PX square in COLOUR (#rrggbb), EM of the
    square tall, into OUT (atomically). False, and nothing written, without PIL or the font."""
    font = glyph_font()
    if not font or not re.fullmatch(r"#[0-9a-fA-F]{6}", colour or ""):
        return False
    out = Path(out)
    try:
        from PIL import Image, ImageDraw, ImageFont
        ft = ImageFont.truetype(font, max(1, round(px * em)))
        x0, y0, x1, y1 = ft.getbbox(glyph)
        mask = Image.new("L", (px, px), 0)
        ImageDraw.Draw(mask).text(((px - (x1 - x0)) / 2 - x0, (px - (y1 - y0)) / 2 - y0), glyph,
                                  font=ft, fill=255)
        img = Image.new("RGBA", (px, px), tuple(int(colour[i:i + 2], 16) for i in (1, 3, 5)) + (0,))
        img.putalpha(mask)
        out.parent.mkdir(parents=True, exist_ok=True)
        tmp = out.with_name(f".{out.name}.{os.getpid()}.tmp")
        img.save(tmp, "PNG")
        os.replace(tmp, out)
        return True
    except (ImportError, OSError, ValueError):
        return False


def render_notify_icons(theme: dict[str, str]) -> int:
    """Draw NOTIFY_GLYPHS in THEME's colours into NOTIFY_ICONS (spark-theme render and
    apply). How many were written: 0 without PIL or the font."""
    return sum(glyph_png(glyph, theme.get(key, ""), NOTIFY_ICON_PX, NOTIFY_ICONS / f"{name}.png", em=0.72)
               for name, (glyph, key) in NOTIFY_GLYPHS.items())


def notify_icon(name: str) -> str:
    """The themed glyph PNG spark-theme drew for icon NAME, else NAME itself."""
    path = NOTIFY_ICONS / f"{name}.png"
    return str(path) if name in NOTIFY_GLYPHS and path.is_file() else name


def run(cmd: list[str], input: str | None = None, timeout: float | None = None,
        check: bool = False) -> subprocess.CompletedProcess:
    """subprocess.run with text I/O captured."""
    return subprocess.run(cmd, input=input, text=True, capture_output=True, timeout=timeout, check=check)


def defer(cmd: list[str] | str, delay: float = 0.15) -> None:
    """Run cmd detached after `delay` seconds (lets a rofi menu release the keyboard first)."""
    shell_cmd = cmd if isinstance(cmd, str) else shlex.join(cmd)
    # Drop rofi's script-mode variables, so a deferred rofi script does not think rofi called it.
    env = {k: v for k, v in os.environ.items()
           if k not in ("ROFI_RETV", "ROFI_INFO", "ROFI_DATA", "ROFI_OUTSIDE")}
    subprocess.Popen(["setsid", "-f", "sh", "-c", f"sleep {delay}; {shell_cmd}"],
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True, env=env)


def i3msg(command: str) -> list[dict]:
    """Run an i3 command; returns i3's JSON reply list ([{"success": bool, "error": ...}, ...])."""
    res = run(["i3-msg", "--", command])
    try:
        return json.loads(res.stdout or "[]")
    except json.JSONDecodeError:
        return [{"success": False, "error": (res.stderr or res.stdout).strip()}]


def i3_get(kind: str) -> object:
    """i3-msg -t KIND (get_tree, get_workspaces, get_outputs, get_marks, ...) as parsed JSON."""
    res = run(["i3-msg", "-t", kind])
    return json.loads(res.stdout or "null")


def make_connection_class():
    """i3ipc.Connection with a safe reader (raises ImportError without python3-i3ipc).

    i3ipc 2.2.1's _ipc_recv loops on `data += sock.recv(msg_length)`: once i3 closes the
    socket mid-message (a restart, a crash) recv returns b'' forever and the loop spins at
    100 % CPU; after a short read it also asks for the whole length again and can read
    into the next message. This reads exact lengths, returns ("", 0) at a clean EOF (the
    event loop then ends) and raises ConnectionError on a torn message."""
    import struct

    import i3ipc

    class Connection(i3ipc.Connection):
        @staticmethod
        def _read(sock, n: int) -> bytes:
            buf = b""
            while len(buf) < n:
                chunk = sock.recv(n - len(buf))
                if not chunk:
                    if buf:
                        raise ConnectionError("i3 closed the IPC socket mid-message")
                    return b""
                buf += chunk
            return buf

        def _ipc_recv(self, sock):
            header = self._read(sock, self._struct_header_size)
            if not header:
                return "", 0                        # EOF: i3 restarted or exited
            _magic, length, msg_type = struct.unpack(self._struct_header, header)
            payload = self._read(sock, length) if length else b""
            if length and not payload:
                raise ConnectionError("i3 closed the IPC socket mid-message")
            return payload.decode("utf-8", "replace"), msg_type

        def close(self) -> None:
            for attr in ("_sub_socket", "_cmd_socket"):
                sock = getattr(self, attr, None)
                if sock is not None:
                    try:
                        sock.close()
                    except OSError:
                        pass

    return Connection


def pango(text: str) -> str:
    """Escape text for Pango markup (rofi -markup-rows, dunst)."""
    return html.escape(text, quote=False)


def rofi_theme(name: str) -> str:
    """Path of a rofi theme file in ~/.config/rofi (e.g. rofi_theme('keys'))."""
    return str(Path.home() / ".config" / "rofi" / f"{name}.rasi")


def term_cmd(command: list[str] | None = None, float_: bool = False, hold: bool = False,
             title: str | None = None, cwd: str | None = None) -> list[str]:
    """argv that opens a terminal (TERMINAL_CMD, alacritty) through lib/spark.sh's
    spark_term, so a missing or broken alacritty falls back to x-terminal-emulator."""
    opts = (["--float"] if float_ else []) + (["--hold"] if hold else [])
    if title:
        opts += ["--title", title]
    if cwd and os.path.isdir(cwd):
        opts += ["--cwd", cwd]
    return ["bash", "-c", '. "$0/lib/spark.sh" && spark_term "$@"', str(SPARK), *opts,
            "--", *(command or [])]


def atomic_write(path: Path, data: str) -> None:
    """Write a file atomically (temp file + rename) unless it is a symlink (then in place)."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.is_symlink():
        path.write_text(data)
        return
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
    with os.fdopen(fd, "w") as fh:
        fh.write(data)
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)
