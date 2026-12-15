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
    r'\b(?:Text|Button|Label|Toggle|Menu|TextField|SecureField|'
    r'confirmationDialog|alert|navigationTitle|LocalizedStringKey|'
    r'ProgressView|ContentUnavailableView|'
    r'SettingsCard|SettingsActionRow|'
    r'SettingsShortcutRow|SettingsInfoCard|SettingsInfoRow|SettingsPickerRow|'
    r'SidebarSectionRow|settingsSection)\(\s*(?:title:\s*)?"((?:[^"\\]|\\.)*)"'
)
HELP = re.compile(r'\.help\(\s*"((?:[^"\\]|\\.)*)"')
KEY_LINE = re.compile(r'^"((?:[^"\\]|\\.)*)"\s*=')

# Values that are examples rather than interface copy.
IGNORED_KEYS = {
    "",
    "·",
    "esc",
    "feature/my-change",
    "https://github.com/owner/repo.git",
}


def used_keys() -> set[str]:
    keys: set[str] = set()
    for path in SOURCE.rglob("*.swift"):
        text = path.read_text()
        for regex in (L10N, LITERAL, HELP):
            for match in regex.finditer(text):
                key = match.group(1).replace('\\"', '"')
                if "\\(" not in key and key not in IGNORED_KEYS:
                    keys.add(key)
    return keys


def table(path: pathlib.Path) -> dict[str, str]:
    result: dict[str, str] = {}
    for line in path.read_text().splitlines():
        match = KEY_LINE.match(line)
        if match:
            key = match.group(1)
            value = line[match.end():].strip().rstrip(";").strip()
            if value.startswith('"') and value.endswith('"'):
                value = value[1:-1]
            result[key] = value
    return result


def duplicate_keys(path: pathlib.Path) -> list[str]:
    seen: set[str] = set()
    duplicates: set[str] = set()
    for line in path.read_text().splitlines():
        match = KEY_LINE.match(line)
        if not match:
            continue
        key = match.group(1)
        if key in seen:
            duplicates.add(key)
        seen.add(key)
    return sorted(duplicates)


def main() -> int:
    keys = used_keys()
    failed = False
    for language, path in STRINGS.items():
        duplicates = duplicate_keys(path)
        if duplicates:
            failed = True
            print(f"{language}: {len(duplicates)} duplicate key(s): {duplicates!r}")
        entries = table(path)
        missing = sorted(key for key in keys if key not in entries)
        if missing:
            failed = True
            print(f"{language}: {len(missing)} missing key(s)")
            for key in missing:
                print(f"  {key!r}")
        if language == "en":
            wrong = sorted(
                key for key, value in entries.items()
                if not re.search(r"[\u4e00-\u9fff]", key)
                and re.search(r"[\u4e00-\u9fff]", value)
            )
            if wrong:
                failed = True
                print(f"en: {len(wrong)} English key(s) still contain Chinese copy")
                for key in wrong:
                    print(f"  {key!r} = {entries[key]!r}")
    print(f"localization: {len(keys)} user-facing keys checked")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
