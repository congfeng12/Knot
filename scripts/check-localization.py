#!/usr/bin/env python3
"""Fail if a user-facing L10n/Text key has no en or zh-Hans entry."""
from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCE = ROOT / "Sources"
STRINGS = {
    "en": ROOT / "Resources/en.lproj/Localizable.strings",
    "zh-Hans": ROOT / "Resources/zh-Hans.lproj/Localizable.strings",
}

L10N = re.compile(r'L10n\.t(?:Format)?\(\s*"((?:[^"\\]|\\.)*)"')
LITERAL = re.compile(
    r'\b(?:Text|Button|Label|Toggle|SettingsCard|SettingsActionRow|'
    r'SettingsShortcutRow|SettingsInfoCard|SettingsInfoRow|SettingsPickerRow|'
    r'SidebarSectionRow|settingsSection)\(\s*(?:title:\s*)?"((?:[^"\\]|\\.)*)"'
)
HELP = re.compile(r'\.help\(\s*"((?:[^"\\]|\\.)*)"')
KEY_LINE = re.compile(r'^"((?:[^"\\]|\\.)*)"\s*=')


def used_keys() -> set[str]:
    keys: set[str] = set()
    for path in SOURCE.rglob("*.swift"):
        text = path.read_text()
        for regex in (L10N, LITERAL, HELP):
            for match in regex.finditer(text):
                key = match.group(1).replace('\\"', '"')
                if "\\(" not in key and key not in {"·", "esc"}:
                    keys.add(key)
    return keys


def table(path: pathlib.Path) -> set[str]:
    result: set[str] = set()
    for line in path.read_text().splitlines():
        match = KEY_LINE.match(line)
        if match:
            result.add(match.group(1))
    return result


def main() -> int:
    keys = used_keys()
    failed = False
    for language, path in STRINGS.items():
        missing = sorted(key for key in keys if key not in table(path))
        if missing:
            failed = True
            print(f"{language}: {len(missing)} missing key(s)")
            for key in missing:
                print(f"  {key!r}")
    print(f"localization: {len(keys)} user-facing keys checked")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
