"""spark-desktop: when is it light outside? (APPEARANCE=auto, stdlib only)

DAYLIGHT in spark.conf says how to tell:
  sun            from sunrise to sunset at the system time zone's reference city, which tzdata
                 lists with its coordinates: no network, no location service. Good to a
                 minute or two there, and to half an hour or so elsewhere in most zones;
  LAT,LON        the same for an exact place, e.g. 48.86,2.35;
  HH:MM-HH:MM    fixed local hours, e.g. 07:00-19:00.
A zone without a city (Etc/UTC) or a value that is none of these falls back to FALLBACK.

spark-theme asks wanted() which version of the theme to show; spark-daylight sleeps until
next_change(). A manual switch while APPEARANCE=auto is kept in HOLD until the next sunrise
or sunset; then the schedule takes over again.
"""

from __future__ import annotations

import functools
import math
import os
import re
import time
from pathlib import Path

import sparklib

FALLBACK = "07:00-19:00"
HOLD = sparklib.STATE / "appearance-hold"      # "dark 1766533440": version and until when (epoch)
ZONEINFO = Path("/usr/share/zoneinfo")
DAY = 86400.0
_HOURS = re.compile(r"([01]?\d|2[0-3]):([0-5]\d)\s*-\s*([01]?\d|2[0-4]):([0-5]\d)")
_PLACE = re.compile(r"([+-]?\d{1,2}(?:\.\d+)?)\s*,\s*([+-]?\d{1,3}(?:\.\d+)?)")
_TOLD: set[str] = set()                         # bad DAYLIGHT values already logged


# --- where ----------------------------------------------------------------------------------

def zone() -> str | None:
    """The time zone's name (America/New_York): $TZ, the /etc/localtime link, /etc/timezone."""
    tz = os.environ.get("TZ", "").lstrip(":")
    if tz and (ZONEINFO / tz).is_file():
        return tz
    try:
        path = os.path.realpath("/etc/localtime")
        if "/zoneinfo/" in path:
            return path.split("/zoneinfo/", 1)[1]
        return Path("/etc/timezone").read_text().strip() or None
    except OSError:
        return None


def _iso6709(text: str) -> tuple[float, float] | None:
    """'+4852+00220' or '+404251-0740023' (degrees, minutes, seconds) -> (40.71, -74.01)"""
    m = re.fullmatch(r"([+-])(\d{2})(\d{2})(\d{2})?([+-])(\d{3})(\d{2})(\d{2})?", text)
    if not m:
        return None
    s1, d1, m1, x1, s2, d2, m2, x2 = m.groups()
    lat = int(d1) + int(m1) / 60 + int(x1 or 0) / 3600
    lon = int(d2) + int(m2) / 60 + int(x2 or 0) / 3600
    return (-lat if s1 == "-" else lat, -lon if s2 == "-" else lon)


@functools.lru_cache(maxsize=4)
def place(name: str | None) -> tuple[float, float] | None:
    """(latitude, longitude) of zone NAME's reference city; None for a zone without one."""
    if not name:
        return None
    names = [name]
    try:    # an old name (US/Eastern, Asia/Calcutta) is a link to the one in the tables
        for line in (ZONEINFO / "tzdata.zi").read_text().splitlines():
            if line.startswith("L ") and line.split()[2:3] == [name]:
                names.append(line.split()[1])
    except OSError:
        pass
    for table in ("zone1970.tab", "zone.tab"):
        try:
            lines = (ZONEINFO / table).read_text().splitlines()
        except OSError:
            continue
        for line in lines:
            cols = line.split("\t")
            if len(cols) >= 3 and not line.startswith("#") and cols[2] in names:
                return _iso6709(cols[1])
    return None


# --- when -----------------------------------------------------------------------------------

def sun(day: int, lat: float, lon: float) -> tuple[float, float] | bool:
    """(sunrise, sunset) as epoch seconds on the day-th day since 1970 (UTC) at lat, lon; True
    when the sun stays up all that day, False when it stays down. The sunrise equation: upper
    limb on the horizon with standard refraction (-0.833 degrees), good to a minute or two."""
    rad, sin, cos = math.radians, math.sin, math.cos
    noon = day - 10957 - lon / 360                      # days since 2000-01-01 12:00, mean solar noon
    anomaly = rad((357.5291 + 0.98560028 * noon) % 360)
    centre = 1.9148 * sin(anomaly) + 0.02 * sin(2 * anomaly) + 0.0003 * sin(3 * anomaly)
    along = rad((math.degrees(anomaly) + centre + 180 + 102.9372) % 360)       # ecliptic longitude
    transit = noon + 0.0053 * sin(anomaly) - 0.0069 * sin(2 * along)
    tilt = math.asin(sin(along) * sin(rad(23.4397)))                           # declination
    lat = max(-89.9, min(89.9, lat))
    c = (sin(rad(-0.833)) - sin(rad(lat)) * sin(tilt)) / (cos(rad(lat)) * cos(tilt))
    if c <= -1:
        return True
    if c >= 1:
        return False
    half = math.degrees(math.acos(c)) / 360
    epoch = 946728000.0                                                         # 2000-01-01 12:00 UTC
    return epoch + (transit - half) * DAY, epoch + (transit + half) * DAY


def _local(now: float, shift: int, hhmm: tuple[int, int]) -> float:
    """HH:MM local time on the day `shift` days from now's (DST-safe), as epoch seconds."""
    t = time.localtime(now)
    return time.mktime((t.tm_year, t.tm_mon, t.tm_mday + shift, hhmm[0], hhmm[1], 0, 0, 0, -1))


def rule(value: str | None = None) -> tuple[str, object]:
    """DAYLIGHT parsed: ("sun", (lat, lon)) or ("hours", ((h, m), (h, m)))."""
    value = (sparklib.load_conf().get("DAYLIGHT", "sun") if value is None else value).strip()
    m = _HOURS.fullmatch(value)
    if m:
        a, b, c, d = map(int, m.groups())
        if (a, b) != (c, d) and (c, d) <= (24, 0):
            return "hours", ((a, b), (c, d))
    m = _PLACE.fullmatch(value)
    if m and abs(float(m[1])) <= 90 and abs(float(m[2])) <= 180:
        return "sun", (float(m[1]), float(m[2]))
    if value.lower() in ("", "sun"):
        here = place(zone())
        if here:
            return "sun", here
    elif value not in _TOLD:
        _TOLD.add(value)
        sparklib.log(f"DAYLIGHT='{value}' is not sun, LAT,LON or HH:MM-HH:MM; using {FALLBACK}")
    return "hours", tuple((int(h), int(m)) for h, m in (p.split(":") for p in FALLBACK.split("-")))


def spans(now: float, value: str | None = None) -> list[tuple[float, float]]:
    """The light spans (start, end) around now, in order: yesterday's to the day after tomorrow's."""
    kind, arg = rule(value)
    out: list[tuple[float, float]] = []
    if kind == "hours":
        start, end = arg
        for shift in range(-1, 3):
            out.append((_local(now, shift, start), _local(now, shift + (end <= start), end)))
        return out
    lat, lon = arg
    today = int(now // DAY)
    for day in range(today - 1, today + 3):
        times = sun(day, lat, lon)
        if times is True:                               # midnight sun: the whole day around its noon
            noon = day * DAY + DAY / 2 - lon / 360 * DAY
            times = (noon - DAY / 2, noon + DAY / 2)
        if times:
            if out and times[0] - out[-1][1] < 60:      # the sun did not really set in between
                out[-1] = (out[-1][0], times[1])
            else:
                out.append(times)
    return out


def is_light(now: float | None = None, value: str | None = None) -> bool:
    now = time.time() if now is None else now
    return any(a <= now < b for a, b in spans(now, value))


def next_change(now: float | None = None, value: str | None = None) -> float | None:
    """When light turns to dark or back next (epoch), or None: not within the next day or so."""
    now = time.time() if now is None else now
    edges = [t for span in spans(now, value) for t in span if t > now]
    light = is_light(now, value)
    return next((t for t in sorted(edges) if is_light(t + 1, value) != light), None) if edges else None


# --- what to show ---------------------------------------------------------------------------

def held(now: float | None = None) -> tuple[str, float] | None:
    """(version, until) of a manual switch that still holds under APPEARANCE=auto."""
    now = time.time() if now is None else now
    try:
        which, until = HOLD.read_text().split()
        until = float(until)
    except (OSError, ValueError):
        return None
    # `until` lies at most a day or two ahead; further means the clock was set back since
    return (which, until) if which in ("light", "dark") and now < until < now + 3 * DAY else None


def hold(which: str | None, now: float | None = None) -> None:
    """Show WHICH until the next sunrise or sunset; None: back to the schedule."""
    now = time.time() if now is None else now
    if which is None or which == ("light" if is_light(now) else "dark"):
        HOLD.unlink(missing_ok=True)
        return
    until = next_change(now) or now + DAY
    sparklib.atomic_write(HOLD, f"{which} {until:.0f}\n")


def wanted(conf: dict[str, str] | None = None, now: float | None = None) -> str:
    """The version APPEARANCE asks for right now: "light" or "dark"."""
    conf = conf or sparklib.load_conf()
    setting = sparklib.appearance(conf)
    if setting != "auto":
        return setting
    keep = held(now)
    if keep:
        return keep[0]
    return "light" if is_light(now, conf.get("DAYLIGHT", "sun")) else "dark"


def clock(when: float) -> str:
    return time.strftime("%H:%M", time.localtime(when))


def event(value: str | None = None, light: bool = False) -> str:
    """What the next change is called: "sunset" when it ends the light, or "" for fixed hours."""
    return ("sunset" if light else "sunrise") if rule(value)[0] == "sun" else ""


def describe(conf: dict[str, str] | None = None) -> str:
    """The state in a few words: "dark", or "auto: light until 16:44 (sunset)"."""
    conf = conf or sparklib.load_conf()
    if sparklib.appearance(conf) != "auto":
        return sparklib.appearance(conf)
    value, now = conf.get("DAYLIGHT", "sun"), time.time()
    by_day, change = is_light(now, value), next_change(now, value)
    text = f"auto: {wanted(conf, now)}"
    if change:
        what = event(value, by_day)
        text += f" until {clock(change)}" + (f" ({what})" if what else "")
    return text + (", switched by hand" if held(now) else "")
