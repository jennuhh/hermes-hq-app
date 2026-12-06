#!/usr/bin/env python3
"""The design scale's gate (owner 2026-12-05, Grok Bot design study step 1).

The app has one scale per kind of number, written down in `App/Theme/HQScale.swift`:

    spacing  gaps, paddings, insets, Auto Layout constants
    radius   corner radii
    text     literal font sizes (text styles are already on the ramp)
    alpha    transparency: `.opacity(…)`, `withAlphaComponent(…)`, `alpha: …`

This script finds numbers in `App/` that are off those scales. Most of them were typed before the scale existed, so
the check is a ratchet: `scripts/scale-baseline.json` holds each file's count, and a file may only go down. New
files start at zero. A number that has to stay off the scale says why on its line with `scale-ok: <reason>`.

    python3 scripts/scale-check.py                     check (run by lint-check.py)
    python3 scripts/scale-check.py --report            counts per kind and the worst files
    python3 scripts/scale-check.py --snap FILE…        move FILE's off-scale numbers to the nearest step
    python3 scripts/scale-check.py --update-baseline   write today's counts (only after a migration lowered them)

Keep the steps here and in HQScale.swift the same (`ScaleTests` reads both).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from collections import Counter
from pathlib import Path

SPACING = [0, 1, 2, 4, 6, 8, 10, 12, 14, 16, 20, 24, 28, 32, 40, 48, 56, 64, 80, 96]
RADIUS = [0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 28, 32, 40]
RADIUS_PILL = 41  # Above 40: "fully round" (a pill or a circle), any value.
SPACING_SIZE = 30  # 30 and up: a layout size (a row's height, a column's width), not a gap. Not policed.
TEXT = [9, 10, 11, 12, 13, 14, 15, 17, 20, 22, 26, 28, 34]
TEXT_DISPLAY = 40  # 40 and up: display glyphs (faces, emoji, hero numbers), any value.
ALPHA = [0, 0.04, 0.06, 0.08, 0.10, 0.12, 0.18, 0.24, 0.32, 0.40, 0.56, 0.68, 0.80, 0.92, 1]

KINDS = {"spacing": SPACING, "radius": RADIUS, "text": TEXT, "alpha": ALPHA}

NUM = r"(-?\d+(?:\.\d+)?|-?\.\d+)"
RE_DP = re.compile(r"(?<![\w.])dp\(\s*" + NUM + r"\s*\)")
RE_SCALED = re.compile(r"HQFont\.scaled\(\s*" + NUM + r"\s*\)")
RE_RAW_SIZE = re.compile(r"(?:ofSize|pointSize|size):\s*" + NUM + r"(?=\s*[,)])")
RE_RAW_SPACING = re.compile(r"(?<![\w.])spacing:\s*" + NUM + r"(?=\s*[,)])")
RE_RAW_PADDING = re.compile(r"\.padding\((?:\.[a-zA-Z]+,\s*|\[[^\]]*\],\s*)?" + NUM + r"\)")
RE_RAW_RADIUS = re.compile(r"(?:cornerRadius|[rR]adius)\s*(?::|=)\s*" + NUM + r"(?=\s*[,)\n]|\s*$)")
# A radius that is not a corner: a shadow's or a blur's softness, an arc's or a circle's geometry (a unit circle's
# `radius: 1` became 2 in the first snap and bent every face drawn from SVG arcs). Not on the corner scale.
RE_NOT_CORNER = re.compile(r"(?:shadow|[sS]hadowRadius|blur|[aA]rc\(|Arc\(|Circle\(|ellipse|[gG]low|[sS]pread)[^;]*$")
RE_ALPHA = re.compile(r"(?:\.opacity\(|withAlphaComponent\(|(?<![\w.])alpha:\s*)" + NUM + r"(?=\s*\))")

# The word that says what a `dp(N)` is: the last of these before it on the line, close enough to own it.
RE_ROLE = re.compile(
    r"(cornerRadius|[rR]adius|ofSize|pointSize|size|[sS]pacing|padding|constant|[iI]nsets?|"
    r"top|leading|bottom|trailing|left|right|horizontal|vertical|gap|[gG]utter|margin|"
    r"width|height|[wW]idth|[hH]eight|offset|x|y|dx|dy)\b"
)
SPACING_WORDS = {"spacing", "Spacing", "padding", "constant", "inset", "insets", "Inset", "Insets", "top", "leading",
                 "bottom", "trailing", "left", "right", "horizontal", "vertical", "gap", "gutter", "Gutter", "margin"}


def resolve_root() -> Path:
    if os.environ.get("HQ_REPO"):
        return Path(os.environ["HQ_REPO"]).resolve()
    return Path(__file__).resolve().parent.parent


def code_part(line: str) -> str:
    """The line without a trailing `//` comment (a `//` inside a string literal is rare enough here)."""
    in_str = False
    for i, ch in enumerate(line):
        if ch == '"' and (i == 0 or line[i - 1] != "\\"):
            in_str = not in_str
        elif not in_str and line.startswith("//", i):
            return line[:i]
    return line


def is_font(prefix: str) -> bool:
    if re.search(r"HeadImage|SymbolConfiguration|Image\(", prefix):
        return False
    return bool(re.search(r"(?:systemFont|\.system\(|UIFont|HQFont\.system|withSize|ofSize)", prefix))


def role_of_dp(prefix: str) -> str | None:
    """`spacing`, `radius`, `text` or None (a size or position: not policed by this step)."""
    tail = prefix[-48:]
    words = RE_ROLE.findall(tail)
    if not words:
        return None
    word = words[-1]
    if word in ("cornerRadius", "radius", "Radius"):
        return "radius"
    if word in ("ofSize", "pointSize", "size"):
        return "text" if is_font(tail) else None
    if word in SPACING_WORDS:
        return "spacing"
    return None


def on_scale(kind: str, value: float) -> bool:
    v = abs(value)
    if kind == "radius" and v >= RADIUS_PILL:
        return True
    if kind == "text" and v >= TEXT_DISPLAY:
        return True
    if kind == "spacing" and v >= SPACING_SIZE:
        return True  # Large lengths are layout sizes, not gaps.
    if kind == "text" and v == 0:
        return True  # `withSize(0)`: keep the font's own size.
    return any(abs(v - step) < 1e-9 for step in KINDS[kind])


def nearest(kind: str, value: float) -> float:
    """The closest step; halfway goes to the larger one (owner 2026-11-28 wanted more room to breathe). A radius
    always goes up: many odd radii are half a dot's or a circle's side, and a larger radius is clamped to the same
    circle, where a smaller one would square it off."""
    steps = KINDS[kind]
    sign = -1 if value < 0 else 1
    v = abs(value)
    if kind == "radius":
        return sign * min(s for s in steps if s >= v)
    best = min(steps, key=lambda s: (abs(s - v), -s))
    return sign * best


def fmt(kind: str, original: str, value: float) -> str:
    if kind == "alpha":
        text = f"{value:.2f}".rstrip("0")
        if text.endswith("."):
            text += "0"
        return text if not original.startswith(".") else text.lstrip("0")
    if float(value).is_integer():
        return str(int(value))
    return str(value)


def findings(line: str) -> list[tuple[str, int, int, str]]:
    """(kind, start, end, number text) for every off-scale number on a line."""
    if "scale-ok" in line or line.lstrip().startswith("//"):
        return []
    code = code_part(line)
    out: list[tuple[str, int, int, str]] = []
    seen: set[int] = set()

    def add(kind: str | None, m: re.Match, group: int = 1) -> None:
        if kind is None or m.start(group) in seen:
            return
        seen.add(m.start(group))
        if not on_scale(kind, float(m.group(group))):
            out.append((kind, m.start(group), m.end(group), m.group(group)))

    for m in RE_DP.finditer(code):
        role = role_of_dp(code[: m.start()])
        if role == "radius" and RE_NOT_CORNER.search(code[: m.start()]):
            continue
        add(role, m)
    # Text only: a face's size (`HeadImage(size:)`) and a symbol's (`SymbolConfiguration(pointSize:)`) are not text.
    for m in RE_SCALED.finditer(code):
        prefix = code[: m.start()][-60:]
        if re.search(r"(size|ofSize):\s*$", prefix) and is_font(prefix):
            add("text", m)
    for m in RE_RAW_SIZE.finditer(code):
        if is_font(code[: m.start()][-60:]):
            add("text", m)
    for m in RE_RAW_SPACING.finditer(code):
        add("spacing", m)
    for m in RE_RAW_PADDING.finditer(code):
        add("spacing", m)
    for m in RE_RAW_RADIUS.finditer(code):
        if RE_NOT_CORNER.search(code[: m.start(1)]):
            continue
        add("radius", m)
    for m in RE_ALPHA.finditer(code):
        add("alpha", m)
    return out


def scan(root: Path) -> dict[str, list[tuple[int, str, str]]]:
    result: dict[str, list[tuple[int, str, str]]] = {}
    for path in sorted((root / "App").rglob("*.swift")):
        rel = path.relative_to(root).as_posix()
        # Backdrop artwork (gradients, paintings, posters) is a picture, not interface.
        if rel.startswith("App/Theme/HQScale.swift") or "/Debug/" in rel or rel.startswith("App/Theme/Backdrop"):
            continue
        hits = []
        for idx, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
            for kind, _, _, number in findings(line):
                hits.append((idx, kind, number))
        if hits:
            result[rel] = hits
    return result


def snap_file(path: Path) -> Counter:
    changed: Counter = Counter()
    lines = path.read_text(encoding="utf-8").split("\n")
    for i, line in enumerate(lines):
        hits = findings(line)
        for kind, start, end, number in sorted(hits, key=lambda h: -h[1]):
            if kind == "text":
                continue  # Text sizes are moved by hand: a size names a role, not a nudge.
            new = fmt(kind, number, nearest(kind, float(number)))
            line = line[:start] + new + line[end:]
            changed[kind] += 1
        lines[i] = line
    path.write_text("\n".join(lines), encoding="utf-8")
    return changed


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--report", action="store_true")
    parser.add_argument("--snap", nargs="+", metavar="FILE")
    parser.add_argument("--update-baseline", action="store_true")
    args = parser.parse_args()
    root = resolve_root()
    baseline_path = root / "scripts" / "scale-baseline.json"

    if args.snap:
        total: Counter = Counter()
        for name in args.snap:
            c = snap_file((root / name) if not os.path.isabs(name) else Path(name))
            total += c
            print(f"{name}: {dict(c) or 'already on the scale'}")
        print(f"snapped {sum(total.values())} number(s): {dict(total)}")
        return 0

    found = scan(root)
    counts = {rel: len(hits) for rel, hits in found.items()}

    if args.update_baseline:
        old = json.loads(baseline_path.read_text()) if baseline_path.exists() else {}
        grown = [rel for rel, n in counts.items() if n > old.get(rel, n if not old else 0)]
        if old and grown:
            print("refusing: these files went UP since the baseline: " + ", ".join(grown), file=sys.stderr)
            return 1
        baseline_path.write_text(json.dumps(dict(sorted(counts.items())), indent=1) + "\n")
        print(f"baseline: {sum(counts.values())} off-scale number(s) in {len(counts)} file(s)")
        return 0

    if args.report:
        kinds = Counter(kind for hits in found.values() for _, kind, _ in hits)
        print(f"{sum(counts.values())} off-scale number(s) in {len(counts)} file(s): {dict(kinds)}")
        for rel, n in sorted(counts.items(), key=lambda kv: -kv[1])[:25]:
            print(f"  {n:4d}  {rel}")
        return 0

    baseline = json.loads(baseline_path.read_text()) if baseline_path.exists() else {}
    errors = []
    for rel, hits in found.items():
        allowed = baseline.get(rel, 0)
        if len(hits) > allowed:
            sample = "; ".join(f"{rel}:{ln} {kind} {num}" for ln, kind, num in hits[:6])
            errors.append(f"[Scale] {rel}: {len(hits)} off-scale number(s), baseline {allowed}. "
                          f"Use a step from App/Theme/HQScale.swift (`scripts/scale-check.py --snap {rel}`), "
                          f"or mark the line `scale-ok: <why>`. {sample}")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"scale-check PASSED: {sum(counts.values())} off-scale number(s) left (baseline "
          f"{sum(baseline.values())}).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
