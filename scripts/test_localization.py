"""Unit tests for AirLatch String Catalogs, localization coverage, and repository hygiene."""

from __future__ import annotations

import json
import plistlib
import re
import unittest
from collections import Counter
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

REQUIRED_LANGUAGES = ("ja", "zh-Hans", "zh-Hant")
INFOPLIST_LANGUAGES = ("en", "ja", "zh-Hans", "zh-Hant")
STRING_CATALOG_TARGETS = (
    ("AirLatchiOS", REPO_ROOT / "Apps" / "AirLatchiOS" / "Localizable.xcstrings", False),
    ("AirLatchiOS", REPO_ROOT / "Apps" / "AirLatchiOS" / "InfoPlist.xcstrings", True),
    ("AirLatchMac", REPO_ROOT / "Apps" / "AirLatchMac" / "Localizable.xcstrings", False),
    ("AirLatchMac", REPO_ROOT / "Apps" / "AirLatchMac" / "InfoPlist.xcstrings", True),
)

PLACEHOLDER_RE = re.compile(r"%(?:\d+\$)?(?:ll?[duix]|[@u])")
HAN_RE = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff]")
LOCALIZED_CALL_START_RE = re.compile(r'String\(\s*localized:\s*"')
SKIP_DIRS = {".build", ".git", "DerivedData", "dist"}


def normalize_placeholders(text: str) -> Counter[str]:
    """Return normalized printf/SwiftUI placeholder counts ignoring positional indices."""
    tokens = [re.sub(r"^%\d+\$", "%", token) for token in PLACEHOLDER_RE.findall(text)]
    return Counter(tokens)


def extract_localized_string_parts(source: str) -> list[list[str]]:
    """Extract String(localized: "...") literals split on balanced \\(...) interpolations."""
    results: list[list[str]] = []
    for match in LOCALIZED_CALL_START_RE.finditer(source):
        index = match.end()
        parts: list[str] = []
        current: list[str] = []
        length = len(source)

        while index < length:
            char = source[index]
            if char == '"':
                parts.append("".join(current))
                results.append(parts)
                break
            if char == "\\" and index + 1 < length:
                next_char = source[index + 1]
                if next_char == "(":
                    parts.append("".join(current))
                    current = []
                    index += 2
                    depth = 1
                    while index < length and depth > 0:
                        inner = source[index]
                        if inner == '"':
                            index += 1
                            while index < length:
                                if source[index] == "\\" and index + 1 < length:
                                    index += 2
                                    continue
                                if source[index] == '"':
                                    break
                                index += 1
                        elif inner == "(":
                            depth += 1
                        elif inner == ")":
                            depth -= 1
                        index += 1
                    continue
                if next_char == "n":
                    current.append("\n")
                elif next_char == "t":
                    current.append("\t")
                else:
                    current.append(next_char)
                index += 2
                continue
            current.append(char)
            index += 1

    return results


class LocalizationTests(unittest.TestCase):
    def test_xcstrings_schema_translations_and_placeholders(self) -> None:
        for app_name, catalog_path, is_infoplist in STRING_CATALOG_TARGETS:
            with self.subTest(app=app_name, catalog=catalog_path.name):
                self.assertTrue(catalog_path.is_file(), f"Missing String Catalog: {catalog_path}")
                payload = json.loads(catalog_path.read_text(encoding="utf-8"))
                self.assertEqual(payload.get("version"), "1.0")
                self.assertEqual(payload.get("sourceLanguage"), "en")

                strings = payload.get("strings")
                self.assertIsInstance(strings, dict)
                self.assertGreater(len(strings), 0)

                expected_langs = INFOPLIST_LANGUAGES if is_infoplist else REQUIRED_LANGUAGES
                for key, entry in strings.items():
                    if entry.get("shouldTranslate") is False:
                        continue
                    localizations = entry.get("localizations", {})
                    if is_infoplist:
                        source_text = (
                            localizations.get("en", {}).get("stringUnit", {}).get("value", "")
                        )
                        self.assertTrue(
                            source_text.strip(),
                            f"Missing non-empty English value for {key!r} in {catalog_path}",
                        )
                    else:
                        source_text = key

                    expected_placeholders = normalize_placeholders(source_text)
                    for language in expected_langs:
                        unit = localizations.get(language, {}).get("stringUnit", {})
                        self.assertEqual(
                            unit.get("state"),
                            "translated",
                            f"{catalog_path.name} missing translated state for {language}: {key!r}",
                        )
                        value = unit.get("value", "")
                        self.assertTrue(
                            value.strip(),
                            f"{catalog_path.name} empty value for {language}: {key!r}",
                        )
                        self.assertEqual(
                            normalize_placeholders(value),
                            expected_placeholders,
                            f"{catalog_path.name} placeholder mismatch for {language}: {key!r} -> {value!r}",
                        )

    def test_infoplist_usage_descriptions_covered(self) -> None:
        for app_name in ("AirLatchiOS", "AirLatchMac"):
            with self.subTest(app=app_name):
                plist_path = REPO_ROOT / "Apps" / app_name / "Info.plist"
                catalog_path = REPO_ROOT / "Apps" / app_name / "InfoPlist.xcstrings"
                plist = plistlib.loads(plist_path.read_bytes())
                catalog = json.loads(catalog_path.read_text(encoding="utf-8"))["strings"]

                usage_keys = [
                    key
                    for key in plist
                    if key.startswith("NS") and key.endswith("UsageDescription")
                ]
                self.assertGreater(len(usage_keys), 0)
                for key in usage_keys:
                    self.assertIn(
                        key,
                        catalog,
                        f"Usage description key {key} missing from {catalog_path}",
                    )

    def test_xcode_project_known_regions_and_development_language(self) -> None:
        pbxproj_path = REPO_ROOT / "AirLatch.xcodeproj" / "project.pbxproj"
        text = pbxproj_path.read_text(encoding="utf-8")
        self.assertIn("developmentRegion = en;", text)
        match = re.search(r"knownRegions\s*=\s*\((.*?)\);", text, re.DOTALL)
        self.assertIsNotNone(match, "knownRegions block missing in project.pbxproj")
        regions_block = match.group(1)
        for region in ("en", '"zh-Hans"', '"zh-Hant"', "ja"):
            self.assertIn(region, regions_block)

    def test_swift_localized_calls_match_catalog_keys(self) -> None:
        for app_name in ("AirLatchiOS", "AirLatchMac"):
            with self.subTest(app=app_name):
                app_dir = REPO_ROOT / "Apps" / app_name
                catalog = json.loads(
                    (app_dir / "Localizable.xcstrings").read_text(encoding="utf-8")
                )["strings"]
                call_count = 0

                for swift_file in sorted(app_dir.rglob("*.swift")):
                    literals = extract_localized_string_parts(swift_file.read_text(encoding="utf-8"))
                    for parts in literals:
                        call_count += 1
                        if len(parts) == 1:
                            self.assertIn(
                                parts[0],
                                catalog,
                                f"Unmapped String(localized:) key in {swift_file}: {parts[0]!r}",
                            )
                        else:
                            pattern = re.compile(
                                "^"
                                + r"(?:%@|%ll[du]|%[du])".join(re.escape(part) for part in parts)
                                + "$"
                            )
                            self.assertTrue(
                                any(pattern.match(key) for key in catalog),
                                f"Unmapped interpolated String(localized:) in {swift_file}: {parts!r}",
                            )

                self.assertGreater(call_count, 0)

    def test_zero_han_characters_outside_xcstrings(self) -> None:
        scan_roots = (
            REPO_ROOT / "Apps",
            REPO_ROOT / "Packages",
            REPO_ROOT / "scripts",
            REPO_ROOT / ".github",
            REPO_ROOT / "AirLatch.xcodeproj" / "project.pbxproj",
            REPO_ROOT / "AGENTS.md",
        )
        checked_suffixes = {".swift", ".py", ".md", ".yml", ".pbxproj"}

        for target in scan_roots:
            candidates = [target] if target.is_file() else sorted(target.rglob("*"))
            for path in candidates:
                if not path.is_file() or path.suffix not in checked_suffixes:
                    continue
                if any(part in SKIP_DIRS for part in path.parts):
                    continue
                content = path.read_text(encoding="utf-8")
                self.assertIsNone(
                    HAN_RE.search(content),
                    f"Han characters are prohibited outside *.xcstrings: {path}",
                )


if __name__ == "__main__":
    unittest.main()
