#!/usr/bin/env python3
"""openclaw-themes: reads OpenClaw's Control UI themes (read only) and writes HermesKit/Theme/OpenClawSkinSeeds.generated.swift.

Usage: python3 scripts/fixtures/openclaw-theme-tokens.py [--ref "/Users/me/Projects/OpenClaw iOS"] [--check]
  --check  writes nothing; exits 1 when the committed Swift file differs from what the reference gives.
Sources (owner 2026-12-07, "the open claw side of the app needs to have open claw themes"):
  packages/gateway-protocol/src/theme-ids.ts   order of the 11 built-in themes
  packages/gateway-protocol/src/theme.ts       names and descriptions (cut to the first clause)
  ui/src/app/typography.ts                     UI typeface per theme (JetBrains Mono -> SF Mono)
  ui/src/styles/base.css                       Claw, and the defaults every theme inherits
  ui/public/themes/<id>.css                    each theme's dark and -light blocks
Each look is built the way the browser cascades it: base :root, then (light) the light-mode defaults, then the theme's
own block. var() and color-mix(in srgb, ...) are resolved; every slot is flattened over --bg to an opaque colour.
"""
import argparse, os, re, sys

KEYS = ["background", "foreground", "card", "muted", "mutedForeground", "popover", "primary", "secondary", "accent",
        "border", "input", "ring", "midground", "composerRing", "destructive", "sidebarBackground", "sidebarBorder",
        "userBubble", "userBubbleBorder"]

# SkinSeeds slot <- OpenClaw expression. accent is a soft surface in SkinSeeds (hovered/selected rows), so it is
# --accent-subtle over the page; the brand colour is midground. Sidebar and your-message box use the UI's own rules
# (layout.css .sidebar, chat/grouped.css .chat-group.user .chat-bubble); the bubble has no border there, so its
# border is the bubble itself.
DARK_SLOTS = {
    "background": "var(--bg)", "foreground": "var(--text)", "card": "var(--card)", "muted": "var(--bg-muted)",
    "mutedForeground": "var(--muted)", "popover": "var(--popover)", "primary": "var(--primary)",
    "secondary": "var(--secondary)", "accent": "var(--accent-subtle)", "border": "var(--border)",
    "input": "var(--input)", "ring": "var(--ring)", "midground": "var(--accent)", "composerRing": "var(--ring)",
    "destructive": "var(--destructive)",
    "sidebarBackground": "color-mix(in srgb, var(--bg) 96%, var(--bg-elevated) 4%)",
    "sidebarBorder": "var(--border)", "userBubble": "var(--accent-subtle)", "userBubbleBorder": "var(--accent-subtle)",
}
LIGHT_SLOTS = dict(DARK_SLOTS,
                   sidebarBackground="color-mix(in srgb, var(--panel) 98%, white 2%)",
                   userBubble="color-mix(in srgb, var(--accent) 15%, var(--bg))",
                   userBubbleBorder="color-mix(in srgb, var(--accent) 15%, var(--bg))")

# data-theme attribute per id and look (app/theme.ts); Claw is the base "dark"/"light", Knot ships as "openknot".
ATTR = {"claw": ("dark", "light"), "knot": ("openknot", "openknot-light")}
NAMED = {"black": (0, 0, 0, 1.0), "white": (255, 255, 255, 1.0), "transparent": (0, 0, 0, 0.0)}


def strip_comments(css):
    return re.sub(r"/\*.*?\*/", "", css, flags=re.S)


def rules(css):
    """(selector list, declarations at depth 1) for every top-level rule."""
    css = strip_comments(css)
    out, i = [], 0
    while True:
        o = css.find("{", i)
        if o < 0:
            return out
        sel = css[i:o].strip().split(";")[-1].strip()
        depth, j, decl, k = 1, o + 1, [], o + 1
        while depth:
            c = css[j]
            if c == "{":
                if depth == 1:
                    decl.append(css[k:j].rsplit(";", 1)[0] if ";" in css[k:j] else "")
                depth += 1
            elif c == "}":
                depth -= 1
                if depth == 1:
                    k = j + 1
            j += 1
        decl.append(css[k:j - 1])
        body = ";".join(decl)
        vals = {}
        for m in re.finditer(r"(--[\w-]+)\s*:\s*([^;]+)", body):
            vals[m.group(1)] = " ".join(m.group(2).split())
        out.append(([s.strip() for s in sel.split(",")], vals))
        i = j


def collect(sheets, selector):
    vals = {}
    for css in sheets:
        for sels, v in rules(css):
            if selector in sels:
                vals.update(v)
    return vals


def args(s):
    """Split a function's arguments on top-level commas."""
    parts, depth, cur = [], 0, ""
    for c in s:
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
        if c == "," and depth == 0:
            parts.append(cur.strip())
            cur = ""
        else:
            cur += c
    parts.append(cur.strip())
    return parts


def colour(expr, env, seen=()):
    expr = expr.strip()
    m = re.fullmatch(r"var\((--[\w-]+)\s*(?:,(.*))?\)", expr)
    if m:
        name = m.group(1)
        if name in env and name not in seen:
            return colour(env[name], env, seen + (name,))
        if m.group(2):
            return colour(m.group(2), env, seen)
        raise SystemExit(f"unresolved {name}")
    if expr.startswith("#"):
        h = expr[1:]
        if len(h) in (3, 4):
            h = "".join(c * 2 for c in h)
        a = int(h[6:8], 16) / 255 if len(h) == 8 else 1.0
        return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16), a)
    if expr in NAMED:
        return NAMED[expr]
    m = re.fullmatch(r"rgba?\((.*)\)", expr)
    if m:
        p = re.split(r"[\s,/]+", m.group(1).strip())
        a = p[3] if len(p) > 3 else "1"
        a = float(a[:-1]) / 100 if a.endswith("%") else float(a)
        return (float(p[0]), float(p[1]), float(p[2]), a)
    m = re.fullmatch(r"color-mix\(in srgb,(.*)\)", expr, flags=re.S)
    if m:
        (c1, p1), (c2, p2) = [split_pct(x) for x in args(m.group(1))]
        if p1 is None and p2 is None:
            p1 = p2 = 0.5
        elif p1 is None:
            p1 = 1 - p2
        elif p2 is None:
            p2 = 1 - p1
        a, b = colour(c1, env, seen), colour(c2, env, seen)
        alpha = a[3] * p1 + b[3] * p2
        if alpha == 0:
            return (0, 0, 0, 0.0)
        rgb = [(a[i] * a[3] * p1 + b[i] * b[3] * p2) / alpha for i in range(3)]
        return (*rgb, alpha * min(1.0, p1 + p2))
    raise SystemExit(f"cannot read colour: {expr!r}")


def split_pct(part):
    m = re.fullmatch(r"(.*?)\s+([\d.]+)%", part.strip(), flags=re.S)
    return (m.group(1), float(m.group(2)) / 100) if m else (part, None)


def over(c, bg):
    a = c[3]
    return tuple(round(c[i] * a + bg[i] * (1 - a)) for i in range(3)) + (1.0,)


def palette(env, slots):
    bg = colour(env["--bg"], env)
    return {k: over(colour(slots[k], env), bg) for k in KEYS}


def lum(c):
    def ch(v):
        v /= 255
        return v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4
    return 0.2126 * ch(c[0]) + 0.7152 * ch(c[1]) + 0.0722 * ch(c[2])


def contrast(a, b):
    la, lb = sorted((lum(a), lum(b)), reverse=True)
    return (la + 0.05) / (lb + 0.05)


def read(ref):
    gp = os.path.join(ref, "packages/gateway-protocol/src")
    ids = re.findall(r'"([a-z]+)"', open(os.path.join(gp, "theme-ids.ts")).read().split("BUILTIN_THEME_IDS")[1].split("]")[0])
    meta_src = open(os.path.join(gp, "theme.ts")).read()
    typo = open(os.path.join(ref, "ui/src/app/typography.ts")).read()
    base = open(os.path.join(ref, "ui/src/styles/base.css")).read()
    skins = []
    for tid in ids:
        m = re.search(r'id: "%s",\s*name: "([^"]+)",\s*description:\s*"([^"]+)"' % tid, meta_src)
        name, desc = m.group(1), m.group(2)
        desc = re.split(r",\s+(?:with|bold)\b|\.", desc)[0].strip()
        ui = re.search(r"\b%s: \{ ui: \"([\w-]+)\"" % tid, typo).group(1)
        sans = "Skin.monospacedFamily" if ui == "jetbrains-mono" else "nil"
        sheet = [] if tid == "claw" else [open(os.path.join(ref, "ui/public/themes/%s.css" % tid)).read()]
        dark_attr, light_attr = ATTR.get(tid, (tid, tid + "-light"))
        dark_env = collect([base], ":root")
        dark_env.update(collect([base] + sheet, ':root[data-theme="%s"]' % dark_attr))
        light_env = collect([base], ":root")
        light_env.update(collect([base], ':root:where([data-theme-mode="light"])'))
        light_env.update(collect([base] + sheet, ':root[data-theme="%s"]' % light_attr))
        has_dark = "--bg" in collect([base] + sheet, ':root[data-theme="%s"]' % dark_attr) or tid == "claw"
        has_light = "--bg" in collect([base] + sheet, ':root[data-theme="%s"]' % light_attr) or tid == "claw"
        dark = palette(dark_env, DARK_SLOTS) if has_dark else None
        light = palette(light_env, LIGHT_SLOTS) if has_light else None
        if light is None:  # one look: it goes in light, dark is nil (Skin.hasOneLook)
            light, dark = dark, None
        skins.append(("oc-" + tid, name, desc, sans, light, dark))
    return skins


def fmt(x):
    return ("%.4f" % x).rstrip("0").rstrip(".")


def swift(c):
    return "SkinSeeds(" + ", ".join(
        "%s: RGBA(%s)" % (k, ", ".join(fmt(v) for v in c[k])) for k in KEYS) + ")"


def render(skins):
    lines = ["// GENERATED by scripts/fixtures/openclaw-theme-tokens.py from OpenClaw's Control UI themes (theme-ids.ts,",
             "// theme.ts, typography.ts, base.css and public/themes/*.css).",
             "// Do not edit by hand: change the script or the reference and run it again.", "",
             "nonisolated extension SkinCatalog {",
             "    /// [openclaw-themes] OpenClaw's built-in themes in its own order (owner 2026-12-07, \"open claw themes, not the",
             "    /// same themes that are on the Hermes agent side\"). Ids carry \"oc-\" so they never meet a Hermes skin id.",
             "    static let openClawMeta: [(id: String, label: String, description: String, sans: String?)] = ["]
    for sid, name, desc, sans, _, _ in skins:
        lines.append('        (id: "%s", label: "%s", description: "%s", sans: %s),' % (sid, name, desc, sans))
    lines += ["    ]", "",
              "    /// (light or only palette, dark palette) by skin id. Channels 0…255, alpha 0…1.",
              "    static let openClawSeeds: [String: (light: SkinSeeds, dark: SkinSeeds?)] = ["]
    for sid, _, _, _, light, dark in skins:
        lines.append('        "%s": (' % sid)
        lines.append("            light: %s," % swift(light))
        lines.append("            dark: %s" % (swift(dark) if dark else "nil"))
        lines.append("        ),")
    lines += ["    ]", "}", ""]
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ref", default="/Users/me/Projects/OpenClaw iOS")
    ap.add_argument("--check", action="store_true")
    a = ap.parse_args()
    out = os.path.join(os.path.dirname(__file__), "../../HermesKit/Theme/OpenClawSkinSeeds.generated.swift")
    skins = read(a.ref)
    for sid, _, _, _, light, dark in skins:
        for look, p in (("light", light), ("dark", dark)):
            if p:
                r = contrast(p["foreground"], p["background"])
                print("%-14s %-5s text %.1f:1  muted %.1f:1" % (sid, look, r, contrast(p["mutedForeground"], p["background"])))
    text = render(skins)
    if a.check:
        same = os.path.exists(out) and open(out).read() == text
        print("seeds match the reference" if same else "seeds DIFFER from the reference")
        sys.exit(0 if same else 1)
    open(out, "w").write(text)
    print("wrote", os.path.normpath(out))


if __name__ == "__main__":
    main()
