"""Unit tests for AirLatch release metadata and changelog extraction scripts."""

from __future__ import annotations

import shutil
import tempfile
import unittest
from pathlib import Path

from extract_changelog import extract_changelog_section
from release_meta import (
    apply_version_bump,
    assert_consistent_versions,
    bump_semver,
    format_asset_prefix,
    normalize_version,
    read_manifest_versions,
)


class ReleaseMetaTests(unittest.TestCase):
    def test_normalize_and_bump_semver(self) -> None:
        self.assertEqual(normalize_version("v1.0.0"), "1.0.0")
        self.assertEqual(bump_semver("1.0.0", "patch"), "1.0.1")
        self.assertEqual(bump_semver("1.0.9", "minor"), "1.1.0")
        self.assertEqual(bump_semver("1.4.2", "major"), "2.0.0")
        self.assertEqual(bump_semver("1.0.0", "v2.3.4"), "2.3.4")
        with self.assertRaises(ValueError):
            normalize_version("invalid")

    def test_format_asset_prefix(self) -> None:
        self.assertEqual(format_asset_prefix("v1.0.0", 12), "AirLatch-v1.0.0-build12")
        with self.assertRaises(ValueError):
            format_asset_prefix("1.0.0", "abc")

    def _create_fixture_repo(self, root: Path) -> None:
        (root / "AirLatch.xcodeproj").mkdir(parents=True)
        (root / "Apps" / "AirLatchMac").mkdir(parents=True)
        (root / "Apps" / "AirLatchiOS").mkdir(parents=True)
        (root / "packaging" / "homebrew").mkdir(parents=True)
        (root / "scripts").mkdir(parents=True)

        pbx = """\
\t\t600000000000000000000012 /* Debug */ = {
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {
\t\t\t\tCURRENT_PROJECT_VERSION = 11;
\t\t\t\tMARKETING_VERSION = 1.0.0;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = app.sthfun.airlatch.mac;
\t\t\t};
\t\t\tname = Debug;
\t\t};
\t\t600000000000000000000013 /* Release */ = {
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {
\t\t\t\tCURRENT_PROJECT_VERSION = 11;
\t\t\t\tMARKETING_VERSION = 1.0.0;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = app.sthfun.airlatch.mac;
\t\t\t};
\t\t\tname = Release;
\t\t};
\t\t600000000000000000000022 /* Debug */ = {
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {
\t\t\t\tCURRENT_PROJECT_VERSION = 11;
\t\t\t\tMARKETING_VERSION = 1.0.0;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = app.sthfun.airlatch.ios;
\t\t\t};
\t\t\tname = Debug;
\t\t};
\t\t600000000000000000000023 /* Release */ = {
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {
\t\t\t\tCURRENT_PROJECT_VERSION = 11;
\t\t\t\tMARKETING_VERSION = 1.0.0;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = app.sthfun.airlatch.ios;
\t\t\t};
\t\t\tname = Release;
\t\t};
"""
        (root / "AirLatch.xcodeproj" / "project.pbxproj").write_text(pbx, encoding="utf-8")

        plist_xml = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleShortVersionString</key><string>$(MARKETING_VERSION)</string>
  <key>CFBundleVersion</key><string>$(CURRENT_PROJECT_VERSION)</string>
</dict></plist>
"""
        (root / "Apps" / "AirLatchMac" / "Info.plist").write_text(plist_xml, encoding="utf-8")
        (root / "Apps" / "AirLatchiOS" / "Info.plist").write_text(plist_xml, encoding="utf-8")
        (root / "packaging" / "homebrew" / "airlatch.rb").write_text(
            'cask "airlatch" do\n  version "1.0.0,11"\nend\n',
            encoding="utf-8",
        )
        (root / "scripts" / "release-macos.sh").write_text(
            '#!/usr/bin/env bash\nVERSION="1.0.0"\n',
            encoding="utf-8",
        )

    def test_verify_and_bump_fixture_repo(self) -> None:
        tmp = Path(tempfile.mkdtemp(prefix="airlatch-meta-"))
        self.addCleanup(lambda: shutil.rmtree(tmp, ignore_errors=True))
        self._create_fixture_repo(tmp)

        versions = read_manifest_versions(tmp)
        self.assertEqual(assert_consistent_versions(versions, expected_tag="v1.0.0"), "1.0.0")

        with self.assertRaises(ValueError):
            assert_consistent_versions(versions, expected_tag="v1.0.1")

        bumped = apply_version_bump(tmp, "1.1.0", next_build_number="15")
        self.assertEqual(bumped, "1.1.0")
        self.assertIn('version "1.1.0,15"', (tmp / "packaging" / "homebrew" / "airlatch.rb").read_text())
        self.assertIn("CURRENT_PROJECT_VERSION = 15;", (tmp / "AirLatch.xcodeproj" / "project.pbxproj").read_text())
        self.assertIn('VERSION="1.1.0"', (tmp / "scripts" / "release-macos.sh").read_text())


class ExtractChangelogTests(unittest.TestCase):
    SAMPLE = """# Changelog

## [Unreleased]

- Pending note

## [1.0.0] - 2026-11-30

### Added
- Initial release.

```markdown
## [0.9.0] - 2026-11-01
Inside code block should be ignored.
```

## [0.1.0] - 2026-11-20

### Added
- Early preview.
"""

    def test_extracts_matching_tag_and_ignores_fences(self) -> None:
        section = extract_changelog_section(self.SAMPLE, "v1.0.0")
        self.assertIn("### Added", section)
        self.assertIn("Inside code block should be ignored.", section)
        with self.assertRaises(ValueError):
            extract_changelog_section(self.SAMPLE, "v0.9.0")

    def test_unreleased_fallback(self) -> None:
        section = extract_changelog_section(self.SAMPLE, "v2.0.0", allow_unreleased=True)
        self.assertIn("Pending note", section)
        with self.assertRaises(ValueError):
            extract_changelog_section(self.SAMPLE, "v2.0.0", allow_unreleased=False)


if __name__ == "__main__":
    unittest.main()
