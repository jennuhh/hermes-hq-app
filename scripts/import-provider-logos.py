#!/usr/bin/env python3
"""[provider-logos] Import model-provider brand marks from LobeHub Icons into the app's asset catalog.

Source: the MIT-licensed `@lobehub/icons-static-svg` npm package (https://github.com/lobehub/lobe-icons).

    npm pack @lobehub/icons-static-svg && tar xzf lobehub-icons-static-svg-*.tgz
    python3 scripts/import-provider-logos.py package/icons

Each logo becomes a vector imageset under App/Resources/Assets.xcassets/ProviderLogos/<brand>.imageset. Logos drawn
in `currentColor` get two appearances (near-black ink for Light, white for Dark) so they stay legible in both modes.
The brand keys here must match `ProviderBrand.assetName` in App/Chat/Render/ProviderLogo.swift.
"""

import json
import re
import shutil
import sys
from pathlib import Path

# ProviderBrand asset name -> LobeHub icon file (without .svg).
LOGOS = {
    "anthropic": "claude-color",
    "openai": "openai",
    "google": "gemini-color",
    "xai": "grok",
    "deepseek": "deepseek-color",
    "openrouter": "openrouter",
    "nous": "nousresearch",
    "copilot": "githubcopilot",
    "ollama": "ollama",
    "qwen": "qwen-color",
    "kimi": "kimi-color",
    "minimax": "minimax-color",
    "fireworks": "fireworks-color",
    "bedrock": "bedrock-color",
    "azure": "azure-color",
    "vercel": "vercel",
    "nvidia": "nvidia-color",
    "huggingface": "huggingface-color",
    "lmstudio": "lmstudio",
    "novita": "novita-color",
    "zai": "zai",
    "stepfun": "stepfun-color",
    "tencent": "tencent-color",
    "arcee": "arcee-color",
    "gmi": "gmicloud",
    "kilocode": "kilocode",
    "opencode": "opencode",
}

LIGHT_INK = "#111113"
DARK_INK = "#FFFFFF"

ROOT = Path(__file__).resolve().parent.parent
CATALOG = ROOT / "App/Resources/Assets.xcassets/ProviderLogos"


NUMBER = re.compile(r"[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?")
SPACE = " ,\t\n\r"


def expand_arcs(d: str) -> str:
    """Spell out arc commands for CoreSVG, which rejects the compact form that runs the two flags into the next
    number (`a14 14 0 01-4.45-3` means rx 14, ry 14, rotation 0, flags 0 and 1, then x -4.45, y -3)."""
    out = []
    i, n = 0, len(d)
    cmd = ""
    while i < n:
        c = d[i]
        if c in SPACE:
            i += 1
        elif c.isalpha():
            cmd = c
            out.append(c)
            i += 1
        elif cmd in ("A", "a"):
            for slot in range(7):
                while i < n and d[i] in SPACE:
                    i += 1
                if slot in (3, 4):
                    out.append(d[i])
                    i += 1
                else:
                    m = NUMBER.match(d, i)
                    out.append(m.group(0))
                    i = m.end()
        else:
            m = NUMBER.match(d, i)
            out.append(m.group(0))
            i = m.end()
    return " ".join(out)


def normalize(svg: str) -> str:
    svg = re.sub(r'\sd="([^"]*)"', lambda m: f' d="{expand_arcs(m.group(1))}"', svg)
    # CoreSVG resolves url(#id) only for gradients it has already read: put <defs> first.
    defs = re.search(r"<defs>.*?</defs>", svg, flags=re.S)
    if defs:
        svg = svg.replace(defs.group(0), "")
        svg = re.sub(r"(<svg\b[^>]*>)", lambda m: m.group(1) + defs.group(0), svg, count=1)
    svg = re.sub(r"<title>.*?</title>", "", svg, flags=re.S)

    def fix_root(m: re.Match) -> str:
        tag = m.group(0)
        tag = re.sub(r'\s(width|height)="[^"]*"', "", tag)
        tag = re.sub(r'\sstyle="[^"]*"', "", tag)
        return tag.replace("<svg", '<svg width="24" height="24"', 1)

    return re.sub(r"<svg\b[^>]*>", fix_root, svg, count=1)


def write_imageset(name: str, svg: str) -> None:
    folder = CATALOG / f"{name}.imageset"
    folder.mkdir(parents=True, exist_ok=True)
    images = []
    if "currentColor" in svg:
        (folder / f"{name}.svg").write_text(svg.replace("currentColor", LIGHT_INK))
        (folder / f"{name}-dark.svg").write_text(svg.replace("currentColor", DARK_INK))
        images.append({"filename": f"{name}.svg", "idiom": "universal"})
        images.append({
            "appearances": [{"appearance": "luminosity", "value": "dark"}],
            "filename": f"{name}-dark.svg",
            "idiom": "universal",
        })
    else:
        (folder / f"{name}.svg").write_text(svg)
        images.append({"filename": f"{name}.svg", "idiom": "universal"})
    contents = {
        "images": images,
        "info": {"author": "xcode", "version": 1},
        "properties": {"preserves-vector-representation": True, "template-rendering-intent": "original"},
    }
    (folder / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__)
        return 2
    source = Path(sys.argv[1])
    missing = [f for f in LOGOS.values() if not (source / f"{f}.svg").exists()]
    if missing:
        print("missing icons:", ", ".join(missing))
        return 1
    if CATALOG.exists():
        shutil.rmtree(CATALOG)
    CATALOG.mkdir(parents=True)
    (CATALOG / "Contents.json").write_text(json.dumps(
        {"info": {"author": "xcode", "version": 1}, "properties": {"provides-namespace": True}}, indent=2) + "\n")
    for name, icon in LOGOS.items():
        write_imageset(name, normalize((source / f"{icon}.svg").read_text()))
    print(f"imported {len(LOGOS)} provider logos into {CATALOG.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
