#!/usr/bin/env python3
"""Cheap, dependency-free hygiene gate for CI.

Full formatting is handled by the team's editor/`swift-format` when available;
this catches the regressions that actually break review diffs and merges as
well as a few high-risk Swift constructs (force unwraps/casts, double
semicolons, conflict markers).
"""
from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCE = ROOT / "Sources"

RISKY_PATTERNS = [
    (re.compile(r"\btry!"), "force try"),
    (re.compile(r"\bas!"), "force cast"),
    (re.compile(r"\bfatalError\s*\("), "fatalError call"),
    (re.compile(r'URL\(string:\s*"[^"]*"\s*\)!'), "force-unwrapped URL literal"),
    (re.compile(r";;"), "double semicolon"),
]


def main() -> int:
    problems: list[str] = []
    for path in sorted(SOURCE.rglob("*.swift")):
        for number, line in enumerate(path.read_text().splitlines(), 1):
            stripped = line.rstrip("\n")
            if stripped != stripped.rstrip():
                problems.append(f"{path.relative_to(ROOT)}:{number}: trailing whitespace")
            if "<<<<<<<" in line or ">>>>>>>" in line:
                problems.append(f"{path.relative_to(ROOT)}:{number}: merge conflict marker")

            trimmed = line.strip()
            if trimmed.startswith("//") or trimmed.startswith("/*") or trimmed.startswith("*"):
                continue
            for pattern, label in RISKY_PATTERNS:
                if pattern.search(line):
                    problems.append(f"{path.relative_to(ROOT)}:{number}: {label}")
    if problems:
        print("\n".join(problems))
        return 1
    print("style: whitespace, conflict markers and risky constructs clean")
    return 0


if __name__ == "__main__":
    sys.exit(main())
