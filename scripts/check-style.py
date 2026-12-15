#!/usr/bin/env python3
"""Cheap, dependency-free hygiene gate for CI.

Full formatting is handled by the team's editor/`swift-format` when available;
this catches the regressions that actually break review diffs and merges.
"""
from __future__ import annotations

import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCE = ROOT / "Sources"


def main() -> int:
    problems: list[str] = []
    for path in sorted(SOURCE.rglob("*.swift")):
        for number, line in enumerate(path.read_text().splitlines(), 1):
            stripped = line.rstrip("\n")
            if stripped != stripped.rstrip():
                problems.append(f"{path.relative_to(ROOT)}:{number}: trailing whitespace")
            if "<<<<<<<" in line or ">>>>>>>" in line:
                problems.append(f"{path.relative_to(ROOT)}:{number}: merge conflict marker")
    if problems:
        print("\n".join(problems))
        return 1
    print("style: no trailing whitespace or conflict markers")
    return 0


if __name__ == "__main__":
    sys.exit(main())
