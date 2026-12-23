#!/usr/bin/python3
"""test/checks.py: static checks used by test/lint.sh (stdlib only, system python3).

usage: test/checks.py COMMAND [ARGS...]

  pyfile FILE...                  py_compile each FILE and check its imports resolve
  rofi-dupes DUMP                 keys bound to more than one kb-* action in a
                                  `rofi -dump-config` output (rofi only shows these
                                  in an error dialog, never on stderr)
  rofi-options DUMP RASI...       configuration{} options in RASI files that this rofi
                                  does not know (it ignores them silently)
  picom-keys CONF SAMPLE MAN.gz   top-level picom.conf options this picom does not know
                                  (picom also ignores those silently)
  rasi-vars FILE NAME...          FILE's `* { }` block defines exactly NAME...
  rofi-colors COLORS THEME        colors.rasi values are THEME's colours, #rrggbb[aa]
  i3-includes CONFIG              every i3 `include` resolves, and theme.conf is included
  keymap CONFIG TABLE             the i3 bindings match the canonical keymap in TABLE
                                  (test/fixtures/keymap.txt; format described there)
  i3-dupes CONFIG REPO MOD        no key is bound twice in one mode once MOD (super or alt)
                                  gives $mod and $alt their modifiers (REPO's sparklib)
  mod-keys REPO                   bash spark_keys and sparklib.keys agree on key texts for
                                  both MOD values (MOD=super leaves every text as it is)
  theme-keys FILE...              each theme defines every key of DESIGN.md sections 6 and
                                  17.4 (colours as #rrggbb; wallpaper, if set, absolute)
  conf-agree REPO                 lib/spark.sh and lib/sparklib.py read spark.conf alike

Problems are printed one per line ("note:" lines are informational). Exit status: 0 no
problems, 1 problems found, 2 usage error.
"""

from __future__ import annotations

import ast
import glob
import gzip
import importlib.util
import os
import py_compile
import re
import subprocess
import sys
import tempfile
from pathlib import Path

# --------------------------------------------------------------------------- python files

_OPTIONAL_EXC = {"ImportError", "ModuleNotFoundError", "Exception", "BaseException"}


def _guarded_import_lines(tree: ast.AST) -> set[int]:
    """Lines of imports inside `try:` blocks that catch ImportError (optional imports)."""
    lines: set[int] = set()
    for node in ast.walk(tree):
        if not isinstance(node, ast.Try):
            continue
        caught: set[str] = set()
        for handler in node.handlers:
            if handler.type is None:
                caught.add("BaseException")
                continue
            types = handler.type.elts if isinstance(handler.type, ast.Tuple) else [handler.type]
            for t in types:
                if isinstance(t, ast.Name):
                    caught.add(t.id)
                elif isinstance(t, ast.Attribute):
                    caught.add(t.attr)
        if caught & _OPTIONAL_EXC:
            for stmt in node.body:
                for sub in ast.walk(stmt):
                    if isinstance(sub, (ast.Import, ast.ImportFrom)):
                        lines.add(sub.lineno)
    return lines


def cmd_pyfile(files: list[str]) -> list[str]:
    problems = []
    repo = os.environ.get("SPARK_HOME") or os.getcwd()
    # Resolve imports the way the scripts do: sparklib comes from $SPARK/lib.
    sys.path[:0] = [os.path.join(repo, "lib")]
    for f in files:
        with tempfile.TemporaryDirectory() as tmp:
            try:
                py_compile.compile(f, cfile=os.path.join(tmp, "out.pyc"), doraise=True)
            except py_compile.PyCompileError as exc:
                msg = " ".join(str(exc.msg).split())
                problems.append(f"{f}: {msg}")
                continue
        try:
            tree = ast.parse(Path(f).read_bytes(), filename=f)
        except (SyntaxError, ValueError) as exc:  # py_compile passed, so unlikely
            problems.append(f"{f}: {exc}")
            continue
        optional = _guarded_import_lines(tree)
        local_dir = os.path.dirname(os.path.abspath(f))
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                names = [a.name for a in node.names]
            elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
                names = [node.module]
            else:
                continue
            if node.lineno in optional:
                continue
            for name in names:
                top = name.split(".")[0]
                if top == "__future__":
                    continue
                # find_spec on the top-level name only: it never imports anything
                found = importlib.util.find_spec(top) is not None or \
                    os.path.exists(os.path.join(local_dir, top + ".py"))
                if not found:
                    problems.append(f"{f}:{node.lineno}: cannot import '{name}' "
                                    "(system python3 has only stdlib + apt modules)")
    return problems


# --------------------------------------------------------------------------- rofi

_MODS_ROFI = {"control": "Control", "ctrl": "Control", "shift": "Shift", "alt": "Alt",
              "mod1": "Alt", "super": "Super", "mod4": "Super", "meta": "Meta",
              "hyper": "Hyper", "lock": "Lock"}
_KB_LINE = re.compile(r'^\s*(?:/\*\s*)?(kb-[a-z0-9-]+)\s*:\s*"([^"]*)"')


def _norm_rofi_key(spec: str) -> str:
    release = spec.startswith("!")
    parts = [p for p in spec.lstrip("!").split("+") if p]
    if not parts:
        return ""
    mods = sorted(_MODS_ROFI.get(p.lower(), p) for p in parts[:-1])
    return ("!" if release else "") + "+".join(mods + [parts[-1]])


def cmd_rofi_dupes(dump: str) -> list[str]:
    owners: dict[str, list[str]] = {}
    for line in Path(dump).read_text(errors="replace").splitlines():
        m = _KB_LINE.match(line)
        if not m:
            continue
        action, keys = m.groups()
        for spec in keys.split(","):
            key = _norm_rofi_key(spec.strip())
            if key:
                owners.setdefault(key, []).append(action)
    return [f"{key} is bound to {', '.join(acts)}"
            for key, acts in sorted(owners.items()) if len(acts) > 1]


def _strip_rasi_comments(text: str, blank_strings: bool = True) -> str:
    out, i, n, quoted = [], 0, len(text), False
    while i < n:
        c = text[i]
        if quoted:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if c == '"':
                quoted = False
            i += 1
            continue
        if c == '"':
            quoted = True
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            i = n if j < 0 else j + 2
            continue
        elif text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        out.append(c)
        i += 1
    if not blank_strings:
        return "".join(out)
    # blank string contents so braces, colons and semicolons inside them are inert
    return re.sub(r'"(?:[^"\\]|\\.)*"', '""', "".join(out))


def _rasi_blocks(text: str) -> list[tuple[str, str]]:
    """Top-level (selector, body) pairs of a comment-stripped rasi text."""
    blocks, depth, sel_start, body_start = [], 0, 0, 0
    for i, c in enumerate(text):
        if c == "{":
            if depth == 0:
                body_start = i + 1
                selector = text[sel_start:i]
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                sel = re.sub(r'@(?:import|theme)\s*""\s*;?', " ", selector)
                blocks.append((" ".join(sel.split()), text[body_start:i]))
                sel_start = i + 1
            elif depth < 0:
                depth, sel_start = 0, i + 1
        elif c == ";" and depth == 0:
            sel_start = i + 1
    return blocks


def _rasi_body_keys(body: str) -> tuple[list[str], list[str]]:
    """(keys, groups) defined directly in a block body."""
    flat, groups, depth, last = [], [], 0, 0
    for i, c in enumerate(body):
        if c == "{":
            if depth == 0:
                flat.append(body[last:i])
                name = re.search(r"([A-Za-z][\w-]*)\s*$", body[last:i])
                if name:
                    groups.append(name.group(1))
                flat.append(";")
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                last = i + 1
    if depth == 0:
        flat.append(body[last:])
    keys = []
    for stmt in "".join(flat).split(";"):
        if ":" in stmt:
            key = stmt.split(":", 1)[0].strip()
            if re.fullmatch(r"[A-Za-z][\w-]*", key):
                keys.append(key)
    return keys, groups


# Modes may have their own block inside configuration{} (`drun { fallback-icon: ...; }`,
# see rofi(1) "-display-{mode}"); script modes are named in modes/modi as "name:command".
_ROFI_MODES = {"window", "windowcd", "run", "ssh", "drun", "combi", "keys", "filebrowser",
               "recursivebrowser"}


def cmd_rofi_options(dump: str, rasis: list[str]) -> list[str]:
    known: set[str] = set()
    for line in Path(dump).read_text(errors="replace").splitlines():
        m = re.match(r"^\s*(?:/\*\s*)?([a-z][a-z0-9-]*)\s*(?::|\{)", line)
        if m:
            known.add(m.group(1))
    if not known:
        return [f"{dump}: no options found (did rofi -dump-config fail?)"]
    problems = []
    for f in rasis:
        raw = _strip_rasi_comments(Path(f).read_text(errors="replace"), blank_strings=False)
        modes = set(_ROFI_MODES)
        for m in re.finditer(r'\b(?:combi-)?mod(?:es|i)\s*:\s*"([^"]*)"', raw):
            modes |= {part.split(":", 1)[0].strip() for part in re.split(r"[,#]", m.group(1))}
        text = _strip_rasi_comments(raw)
        for selector, body in _rasi_blocks(text):
            if selector != "configuration":
                continue
            keys, groups = _rasi_body_keys(body)
            for k in keys:
                if k not in known:
                    problems.append(f"{f}: unknown configuration option '{k}' (rofi 1.7.5 ignores it)")
            for g in groups:
                if g not in known and g not in modes:
                    problems.append(f"{f}: unknown configuration block '{g} {{ }}' (not an option "
                                    "group or a mode; rofi 1.7.5 ignores it)")
    return problems


# config/rofi/colors.rasi variable -> theme key (DESIGN.md section 6)
_ROFI_COLOR_KEYS = {"bg": "bg", "bg-dark": "bg_dark", "bg-alt": "bg_alt", "bg-hl": "bg_hl",
                    "border-col": "border", "fg": "fg", "fg-dim": "fg_dim", "muted": "muted",
                    "accent": "accent", "accent2": "accent2", "on-accent": "on_accent",
                    "urgent": "urgent", "warn": "warn", "ok": "ok", "info": "info",
                    "bg-trans": "bg"}


def _rasi_star_values(path: str) -> dict[str, str]:
    text = _strip_rasi_comments(Path(path).read_text(errors="replace"), blank_strings=False)
    values: dict[str, str] = {}
    for selector, body in _rasi_blocks(text):
        if selector != "*":
            continue
        for stmt in body.split(";"):
            if ":" in stmt:
                key, value = stmt.split(":", 1)
                values[key.strip()] = value.strip()
    return values


def cmd_rofi_colors(path: str, theme_file: str) -> list[str]:
    """Each colour equals the theme's, written #rrggbb[aa] (rofi's order, alpha last)."""
    theme = {}
    for line in Path(theme_file).read_text().splitlines():
        if "=" in line and not line.lstrip().startswith("#"):
            k, v = line.split("=", 1)
            theme[k.strip()] = v.strip().lower()
    values = _rasi_star_values(path)
    problems = []
    for var, key in _ROFI_COLOR_KEYS.items():
        got, want = values.get(var), theme.get(key, "")
        if got is None:
            continue  # rasi-vars reports missing variables
        m = re.fullmatch(r"#([0-9A-Fa-f]{6})([0-9A-Fa-f]{2})?", got)
        if not m:
            problems.append(f"{path}: {var} = {got!r} is not #rrggbb or #rrggbbaa")
        elif "#" + m.group(1).lower() != want:
            # "#aarrggbb" (polybar's order) holds the right colour after the alpha byte
            hint = " (alpha first? rofi wants #rrggbbaa)" if got.lower()[3:] == want[1:] else ""
            problems.append(f"{path}: {var} = {got}, but {os.path.basename(theme_file)} has {key} = {want}{hint}")
        elif var == "bg-trans" and not m.group(2):
            problems.append(f"{path}: bg-trans = {got} has no alpha (contract: {{{{bg.rgba:f2}}}})")
    return problems


def cmd_rasi_vars(path: str, names: list[str]) -> list[str]:
    text = _strip_rasi_comments(Path(path).read_text(errors="replace"))
    found: list[str] = []
    for selector, body in _rasi_blocks(text):
        if selector == "*":
            found += _rasi_body_keys(body)[0]
    if not found:
        return [f"{path}: no `* {{ }}` block with variables"]
    want, have = set(names), set(found)
    problems = [f"{path}: missing variable '{n}'" for n in names if n not in have]
    problems += [f"{path}: unexpected variable '{n}' (the contract lists exactly {len(want)})"
                 for n in sorted(have - want)]
    dupes = sorted({n for n in found if found.count(n) > 1})
    problems += [f"{path}: variable '{n}' defined twice" for n in dupes]
    return problems


# --------------------------------------------------------------------------- picom

def _libconfig_top_keys(text: str) -> list[str]:
    out, i, n, quoted = [], 0, len(text), False
    while i < n:  # drop comments (#, //, /* */) outside strings
        c = text[i]
        if quoted:
            if c == "\\":
                i += 2
                continue
            if c == '"':
                quoted = False
            i += 1
            continue
        if c == '"':
            quoted = True
            out.append('""')
            i += 1
            continue
        if c == "#" or text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        if text.startswith("/*", i):
            j = text.find("*/", i + 2)
            i = n if j < 0 else j + 2
            continue
        out.append(c)
        i += 1
    flat, depth = [], 0
    for c in "".join(out):
        if c in "{[(":
            depth += 1
        elif c in "}])":
            depth = max(0, depth - 1)
            continue
        flat.append(c if depth == 0 else " ")
    return re.findall(r"([A-Za-z][\w-]*)\s*[=:]", "".join(flat))


def cmd_picom_keys(conf: str, sample: str, man: str) -> list[str]:
    known: set[str] = set()
    if os.path.exists(sample):
        for line in Path(sample).read_text(errors="replace").splitlines():
            m = re.match(r"^\s*#?\s*([a-z][a-z0-9-]*)\s*[=:]", line)
            if m:
                known.add(m.group(1))
    if os.path.exists(man):
        opener = gzip.open if man.endswith(".gz") else open
        with opener(man, "rt", errors="replace") as fh:
            src = fh.read().replace("\\-", "-").replace("\\&", "")
        known |= set(re.findall(r"--([a-z][a-z0-9-]*)", src))
        known |= set(re.findall(r"(?m)^\s*([a-z][a-z0-9-]*)\s*[:=]", src))  # config-only groups (blur:)
    if not known:
        return ["no picom option list found (sample config and man page missing)"]
    return [f"{conf}: unknown option '{k}' (picom 10 ignores it silently)"
            for k in _libconfig_top_keys(Path(conf).read_text(errors="replace")) if k not in known]


# --------------------------------------------------------------------------- i3 config

_I3_MODS = {"mod4": "Mod4", "super": "Mod4", "mod1": "Mod1", "alt": "Mod1", "shift": "Shift",
            "ctrl": "Ctrl", "control": "Ctrl", "mod2": "Mod2", "mod3": "Mod3", "mod5": "Mod5",
            "lock": "Lock"}


def norm_key(key: str) -> str:
    """Canonical key combo: modifier aliases unified and sorted; `F` == `Shift+f`."""
    parts = [p for p in key.split("+") if p]
    if not parts:
        return key
    mods = {_I3_MODS.get(p.lower(), p) for p in parts[:-1]}
    last = parts[-1]
    if len(last) == 1 and last.isalpha():
        if last.isupper():
            mods.add("Shift")
        last = last.lower()
    return "+".join(sorted(mods) + [last])


def norm_cmd(cmd: str) -> str:
    """Canonical i3 command text: separators and spacing unified, needless quotes dropped."""
    s = re.sub(r"\s*[;,]\s*", "; ", cmd.strip())  # `a, b` and `a; b` chain the same way here
    s = re.sub(r'"([^"\s;,]*)"', r"\1", s)  # "1" == 1, "default" == default
    return " ".join(s.split()).rstrip(";").strip()


def expand_vars(text: str, variables: dict[str, str]) -> str:
    # longest name first, so $mode_resize is not read as $mod + "e_resize"
    for name in sorted(variables, key=len, reverse=True):
        text = text.replace(name, variables[name])
    return text


class I3Config:
    """Just enough of i3's config language to check it: variables, includes, modes, bindings."""

    MODE_RE = re.compile(r'^mode\s+(?:--pango_markup\s+)?("(?:[^"\\]|\\.)*"|\S+)\s*\{$')

    def __init__(self, path: str, resources: dict[str, str] | None = None):
        # X resources for set_from_resource (spark.mod, ...); the rest fall back to their default
        self.resources = resources or {}
        self.vars: dict[str, str] = {}
        self.bindings: list[dict] = []
        self.lines: list[str] = []
        self.files: list[str] = []
        self.problems: list[str] = []
        self._load(Path(path), 0)

    @staticmethod
    def _logical_lines(path: Path) -> list[tuple[int, str]]:
        out, buf, start = [], "", 0
        for no, raw in enumerate(path.read_text(errors="replace").splitlines(), 1):
            if not buf:
                start = no
            if raw.rstrip().endswith("\\"):
                buf += raw.rstrip()[:-1] + " "
                continue
            out.append((start, buf + raw))
            buf = ""
        if buf:
            out.append((start, buf))
        return out

    def _load(self, path: Path, depth: int) -> None:
        real = str(path.resolve())
        if real in self.files or depth > 10:
            return
        self.files.append(real)
        try:
            lines = self._logical_lines(path)
        except OSError as exc:
            self.problems.append(f"cannot read {path}: {exc.strerror}")
            return
        # i3 collects a file's `set` lines before expanding the rest of it.
        # set_from_resource falls back to its default here (no Xresources in a check),
        # unless the check gives the resource a value.
        for _, line in lines:
            m = re.match(r"^\s*set\s+(\$\S+)\s+(.*?)\s*$", line)
            if m:
                self.vars[m.group(1)] = expand_vars(m.group(2), self.vars)
                continue
            m = re.match(r"^\s*set_from_resource\s+(\$\S+)\s+(\S+)\s*(.*?)\s*$", line)
            if m:
                self.vars[m.group(1)] = expand_vars(self.resources.get(m.group(2), m.group(3)), self.vars)
        mode = "default"
        for no, line in lines:
            s = line.strip()
            if not s or s.startswith("#") or re.match(r"^set(_from_resource)?\s", s):
                continue
            s = expand_vars(s, self.vars)
            self.lines.append(" ".join(s.split()))
            if s.startswith("include ") or s == "include":
                self._include(path, s[len("include"):].strip(), no, depth)
                continue
            m = self.MODE_RE.match(s)
            if m:
                name = m.group(1)
                mode = name[1:-1].replace('\\"', '"') if name.startswith('"') else name
                continue
            if s == "}":
                mode = "default"
                continue
            tok = s.split()
            if tok[0] not in ("bindsym", "bindcode"):
                continue
            i, release = 1, False
            while i < len(tok) and tok[i].startswith("--"):
                release |= tok[i] == "--release"
                i += 1
            if i >= len(tok):
                continue
            key = tok[i]
            command = s.split(None, i + 1)[i + 1] if len(tok) > i + 1 else ""
            self.bindings.append({"mode": mode, "kind": tok[0], "key": norm_key(key), "raw": key,
                                  "command": command, "release": release,
                                  "where": f"{os.path.basename(str(path))}:{no}"})

    def _include(self, parent: Path, pattern: str, lineno: int, depth: int) -> None:
        where = f"{parent.name}:{lineno}"
        if not pattern:
            self.problems.append(f"{where}: include without a path")
            return
        expanded = os.path.expanduser(os.path.expandvars(pattern.strip('"')))
        if not os.path.isabs(expanded):
            expanded = os.path.join(str(parent.parent), expanded)
        matches = sorted(glob.glob(expanded))
        if not matches:
            if not glob.has_magic(expanded):
                self.problems.append(f"{where}: include {pattern} matches no file "
                                     "(i3 skips it silently)")
            return
        for m in matches:
            self._load(Path(m), depth + 1)


def cmd_i3_includes(config: str) -> list[str]:
    cfg = I3Config(config)
    problems = list(cfg.problems)
    if not any(f.endswith("/theme.conf") for f in cfg.files):
        problems.append(f"{config}: no include loads theme.conf (generated by spark-theme render)")
    return problems


def cmd_keymap(config: str, table: str) -> list[str]:
    cfg = I3Config(config)
    problems = list(cfg.problems)
    want_vars: dict[str, str] = {}
    want_lines: list[str] = []
    rows: list[tuple[str, str, str, str]] = []
    for no, line in enumerate(Path(table).read_text().splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        cols = [c.strip() for c in line.split(" :: ")]
        if cols[0] == "@set" and len(cols) >= 3:
            want_vars[cols[1]] = cols[2]
        elif cols[0] == "@line" and len(cols) >= 2:
            want_lines.append(cols[1])
        elif len(cols) >= 3:
            rows.append((cols[0], cols[1], cols[2], cols[3] if len(cols) > 3 else ""))
        else:
            problems.append(f"{table}:{no}: malformed row")

    for name, value in want_vars.items():
        got = cfg.vars.get(name)
        if got is None:
            problems.append(f"variable {name} is not set (want: set {name} {value})")
        elif norm_cmd(got) != norm_cmd(value):
            problems.append(f"variable {name} is {got!r}, want {value!r}")
    # Expand expected text with the config's own values where it has them, so one wrong
    # variable is reported once (above) instead of once per binding that uses it.
    variables = {**want_vars, **cfg.vars}
    for line in want_lines:
        if norm_cmd(expand_vars(line, variables)) not in {norm_cmd(x) for x in cfg.lines}:
            problems.append(f"missing config line: {line}")

    bound: dict[tuple[str, str], dict] = {}
    for b in cfg.bindings:
        bound.setdefault((b["mode"], b["key"]), b)
    modes_found = {b["mode"] for b in cfg.bindings}
    covered: set[tuple[str, str]] = set()
    reported_modes: set[str] = set()
    for mode_ref, keys, command, flags in rows:
        mode = "default" if mode_ref == "default" else expand_vars(mode_ref, variables)
        if mode != "default" and mode not in modes_found:
            if mode not in reported_modes:
                problems.append(f"mode {mode_ref} ({mode!r}) has no bindings in the config")
                reported_modes.add(mode)
            continue
        want_cmds = [norm_cmd(expand_vars(c, variables)) for c in command.split(" || ")]
        for slot in keys.split(" | "):
            alts = [norm_key(expand_vars(k.strip(), variables)) for k in slot.split(" ~ ")]
            hit = next((bound[(mode, a)] for a in alts if (mode, a) in bound), None)
            label = slot.strip() if mode == "default" else f"[{mode_ref}] {slot.strip()}"
            if hit is None:
                problems.append(f"missing binding {label} -> {command}")
                continue
            covered.add((mode, hit["key"]))
            got = norm_cmd(hit["command"])
            if got not in want_cmds:
                problems.append(f"{label} ({hit['where']}) runs '{got}', want '{want_cmds[0]}'")
            if "release" in flags and not hit["release"]:
                problems.append(f"{label} ({hit['where']}) should use bindsym --release")
    extra = [f"{b['raw']}" + ("" if b["mode"] == "default" else f" (mode {b['mode'][:12]}…)")
             for b in cfg.bindings if (b["mode"], b["key"]) not in covered]
    if extra:
        print(f"note: {len(extra)} binding(s) beyond the canonical keymap: {', '.join(extra[:12])}"
              + (" …" if len(extra) > 12 else ""))
    return problems


def _sparklib(repo: str):
    """REPO's lib/sparklib.py, imported with SPARK_HOME=REPO (it reads spark.conf from there)."""
    os.environ["SPARK_HOME"] = repo
    sys.path.insert(0, os.path.join(repo, "lib"))
    import sparklib  # noqa: E402  (needs SPARK_HOME set first)
    return sparklib


def cmd_i3_dupes(config: str, repo: str, which: str) -> list[str]:
    """Keys bound twice once MOD gives $mod and $alt their modifiers (the X resources
    spark.mod and spark.alt, as spark_mod_apply merges them): the same mode, kind (bindsym or
    bindcode), key and press or release. i3 keeps the first and shows a "Duplicate
    keybinding" error; `i3 -C` cannot see this case, since it never reads X resources."""
    lib = _sparklib(repo)
    if which not in lib.MOD_I3:
        return [f"MOD must be one of {', '.join(lib.MOD_I3)}, not {which!r}"]
    cfg = I3Config(config, lib.mod_resources(which))
    problems = list(cfg.problems)
    want = dict(zip(("$mod", "$alt"), lib.MOD_I3[which]))
    for name, value in want.items():
        if cfg.vars.get(name) != value:
            problems.append(f"MOD={which}: {name} is {cfg.vars.get(name)!r}, want {value!r}")
    seen: dict[tuple, dict] = {}
    for b in cfg.bindings:
        slot = (b["mode"], b["kind"], b["key"], b["release"])
        if slot in seen:
            problems.append(f"MOD={which}: {b['raw']} ({b['where']}) is already bound at "
                            f"{seen[slot]['where']}" + ("" if b["mode"] == "default" else f" (mode {b['mode'][:12]}…)"))
        else:
            seen[slot] = b
    print(f"note: MOD={which}: {len(cfg.bindings)} bindings in {len(cfg.files)} file(s): "
          f"{', '.join(os.path.basename(f) for f in cfg.files)}")
    return problems


def cmd_mod_keys(repo: str) -> list[str]:
    """bash spark_keys (lib/spark.sh) and sparklib.keys agree on texts that name keys the
    way the desktop shows them, for MOD=super and MOD=alt; super leaves every text as it is,
    and alt swaps Super and Alt only in key combinations that name Super, except Super+PrtSc
    (Alt+PrtSc is the kernel's SysRq chord)."""
    lib = _sparklib(repo)
    texts = ["Super+/", "Super+;", "Super+Enter", "Super+Alt+N", "Super+Ctrl+N", "Super+Shift+R",
             "Super+O \u25b8 Shift+V", "Super+X \u25b8 Shift+S", "Super+`", "Super+\\", "Super+'",
             "Escape,Control+g,Control+bracketleft,Super+slash",
             "Escape,Control+g,Control+bracketleft,Super+semicolon,Super+colon",
             "<b>Super+M</b> then a letter marks a window  \u00b7  <b>esc</b> closes",
             "PID 9 is not yours. Super+Q closes the window politely.", "Ctrl+Super+X",
             "Alt+B moves a word back", "Alt+Shift+F", "Ctrl+Alt+Del", "Shift+PrtSc", "Super",
             "XSuper+Y", "a+Super+b", "Super+1\u20260", "(Super+c).", "",
             "Super+PrtSc", "Super+Shift+PrtSc", "PrtSc, Super+PrtSc or Super+Y"]
    want_alt = {"Super+Alt+N": "Alt+Super+N", "Super+Ctrl+N": "Alt+Ctrl+N", "Super+/": "Alt+/",
                "Ctrl+Super+X": "Ctrl+Alt+X", "Alt+B moves a word back": "Alt+B moves a word back",
                "Ctrl+Alt+Del": "Ctrl+Alt+Del", "Super": "Super", "XSuper+Y": "XSuper+Y",
                "Escape,Control+g,Control+bracketleft,Super+slash":
                    "Escape,Control+g,Control+bracketleft,Alt+slash",
                "Super+PrtSc": "Super+PrtSc", "Super+Shift+PrtSc": "Super+Shift+PrtSc",
                "PrtSc, Super+PrtSc or Super+Y": "PrtSc, Super+PrtSc or Alt+Y"}
    script = ('. "$SPARK_HOME/lib/spark.sh"; MOD="$1"; shift; '
              'for t in "$@"; do spark_keys "$t"; printf "\\0"; done')
    problems = []
    for which in ("super", "alt"):
        res = subprocess.run(["bash", "-c", script, "mod-keys", which, *texts], capture_output=True,
                             env={**os.environ, "SPARK_HOME": repo}, check=False)
        in_bash = res.stdout.decode().split("\0")[:-1]
        if res.returncode != 0 or len(in_bash) != len(texts):
            return [f"MOD={which}: spark_keys failed: {res.stderr.decode(errors='replace').strip()[:100]}"]
        for text, sh in zip(texts, in_bash):
            py = lib.keys(text, which)
            if py != sh:
                problems.append(f"MOD={which}: {text!r}: bash gives {sh!r}, python {py!r}")
            elif which == "super" and py != text:
                problems.append(f"MOD=super changed {text!r} to {py!r}")
            elif which == "alt" and text in want_alt and py != want_alt[text]:
                problems.append(f"MOD=alt: {text!r} gives {py!r}, want {want_alt[text]!r}")
    return problems


# --------------------------------------------------------------------------- themes / conf

# DESIGN.md section 6, plus the string keys gtk_theme and icon_theme of section 17.4
THEME_STRING_KEYS = ("name", "wallpaper_style", "gtk_theme", "icon_theme")
THEME_KEYS = (list(THEME_STRING_KEYS)
              + ["bg", "bg_dark", "bg_alt", "bg_hl", "border", "fg", "fg_dim", "muted", "accent",
                 "accent2", "on_accent", "urgent", "warn", "ok", "info"]
              + [f"color{i}" for i in range(16)]
              + ["cursor", "cursor_text", "selection_bg", "selection_fg"])


def cmd_theme_keys(files: list[str]) -> list[str]:
    problems = []
    for f in files:
        data = {}
        for line in Path(f).read_text().splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                data[k.strip()] = v.strip()
        for k in THEME_KEYS:
            if k not in data:
                problems.append(f"{f}: missing key '{k}'")
            elif k not in THEME_STRING_KEYS and not re.fullmatch(r"#[0-9A-Fa-f]{6}", data[k]):
                problems.append(f"{f}: '{k}' = {data[k]!r} is not #rrggbb")
        # optional (themes made from a picture): an absolute path
        if "wallpaper" in data and not os.path.isabs(os.path.expanduser(data["wallpaper"])):
            problems.append(f"{f}: wallpaper = {data['wallpaper']!r} is not an absolute path")
    return problems


def cmd_conf_agree(repo: str) -> list[str]:
    os.environ["SPARK_HOME"] = repo
    sys.path.insert(0, os.path.join(repo, "lib"))
    import sparklib  # noqa: E402  (needs SPARK_HOME set first)

    keys = list(sparklib.DEFAULTS)
    script = '. "$SPARK_HOME/lib/spark.sh"; for k in "$@"; do printf "%s=%s\\0" "$k" "${!k-}"; done'
    res = subprocess.run(["bash", "-c", script, "spark-conf", *keys], capture_output=True,
                         env={**os.environ, "SPARK_HOME": repo}, check=False)
    if res.returncode != 0:
        return [f"sourcing lib/spark.sh failed: {res.stderr.decode(errors='replace').strip()}"]
    in_bash = dict(item.split("=", 1) for item in res.stdout.decode().split("\0") if "=" in item)
    in_py = sparklib.load_conf()
    return [f"{k}: bash reads {in_bash.get(k)!r}, python reads {in_py.get(k)!r}"
            for k in keys if in_bash.get(k) != in_py.get(k)]


# --------------------------------------------------------------------------- main

COMMANDS = {
    "pyfile": (1, lambda a: cmd_pyfile(a)),
    "rofi-dupes": (1, lambda a: cmd_rofi_dupes(a[0])),
    "rofi-options": (2, lambda a: cmd_rofi_options(a[0], a[1:])),
    "picom-keys": (3, lambda a: cmd_picom_keys(a[0], a[1], a[2])),
    "rasi-vars": (2, lambda a: cmd_rasi_vars(a[0], a[1:])),
    "rofi-colors": (2, lambda a: cmd_rofi_colors(a[0], a[1])),
    "i3-includes": (1, lambda a: cmd_i3_includes(a[0])),
    "keymap": (2, lambda a: cmd_keymap(a[0], a[1])),
    "i3-dupes": (3, lambda a: cmd_i3_dupes(a[0], a[1], a[2])),
    "mod-keys": (1, lambda a: cmd_mod_keys(a[0])),
    "theme-keys": (1, lambda a: cmd_theme_keys(a)),
    "conf-agree": (1, lambda a: cmd_conf_agree(a[0])),
}


def main(argv: list[str]) -> int:
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__.strip())
        return 0 if argv else 2
    entry = COMMANDS.get(argv[0])
    if entry is None or len(argv) - 1 < entry[0]:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    problems = entry[1](argv[1:])
    for p in problems:
        print(p)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
