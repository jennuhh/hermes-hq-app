"""Read-only Windows publish inventory. Run after scripts/build.ps1 for each architecture.

    python windows/scripts/analyze-publish.py windows/build/HermesHQ-{x64,arm64}

Compare the JSON results with cold-start traces collected on the respective devices.
Identical files may be required in multiple locations by the runtime or resource loader.
"""
import argparse
from collections import defaultdict
from hashlib import sha256
import json
from pathlib import Path
import re


def inspect(directory: Path) -> dict:
    by_size = defaultdict(list)
    resources = defaultdict(int)
    symbols = []
    total = 0
    files = 0
    for path in sorted(directory.rglob("*")):
        if path.is_symlink() or not path.is_file():
            continue
        name = path.relative_to(directory)
        size = path.stat().st_size
        total += size
        files += 1
        by_size[size].append(name)
        if path.suffix.lower() in (".pdb", ".dbg", ".map"):
            symbols.append({"path": name.as_posix(), "bytes": size})
        if len(name.parts) > 1 and re.fullmatch(r"[a-z]{2,3}(?:-[A-Za-z0-9]+)*", name.parts[0]):
            resources[name.parts[0]] += size

    duplicates = []
    for size, paths in by_size.items():
        if size == 0 or len(paths) < 2:
            continue
        by_digest = defaultdict(list)
        for name in paths:
            digest = sha256()
            with (directory / name).open("rb") as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    digest.update(chunk)
            by_digest[digest.digest()].append(name.as_posix())
        for matches in by_digest.values():
            if len(matches) > 1:
                duplicates.append({"paths": matches, "repeated_bytes": size * (len(matches) - 1)})

    archive = directory.with_name(directory.name + ".zip")
    return {
        "publish": directory.name, "files": files, "installed_bytes": total,
        "zip_bytes": archive.stat().st_size if archive.is_file() else None,
        "symbols": symbols, "symbol_bytes": sum(p["bytes"] for p in symbols),
        "possible_locale_bytes": resources,
        "identical_files": sorted(duplicates, key=lambda row: -row["repeated_bytes"]),
        "repeated_bytes": sum(row["repeated_bytes"] for row in duplicates),
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directories", nargs="+", type=Path)
    args = parser.parse_args()
    for directory in args.directories:
        if not directory.is_dir():
            parser.error(f"missing publish directory {directory}")
    print(json.dumps([inspect(directory) for directory in args.directories], indent=2))
