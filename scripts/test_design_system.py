"""Design-system hygiene checks ensuring views reuse shared UI primitives."""

from __future__ import annotations

import pathlib
import re
import unittest

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent

FORBIDDEN_RAW_CONTROL_RE = re.compile(r"\b(?:Picker|Toggle|Slider)\s*\(|\.pickerStyle\s*\(")
FORBIDDEN_MAC_INPUT_RE = re.compile(r"\b(?:TextField|SecureField)\s*\(")
DESIGN_SYSTEM_FILES = {"MacDesignSystem.swift", "IOSDesignSystem.swift"}


class DesignSystemTests(unittest.TestCase):
    def test_no_raw_swiftui_controls_outside_design_system(self) -> None:
        mac_views = REPO_ROOT / "Apps" / "AirLatchMac" / "Views"
        ios_views = REPO_ROOT / "Apps" / "AirLatchiOS" / "Views"

        violations: list[str] = []
        checked_files = 0
        for root in (mac_views, ios_views):
            self.assertTrue(root.is_dir(), f"Missing view directory: {root}")
            for swift_file in sorted(root.rglob("*.swift")):
                if swift_file.name in DESIGN_SYSTEM_FILES:
                    continue
                checked_files += 1
                is_mac_view = root == mac_views
                text = swift_file.read_text(encoding="utf-8")
                for line_no, line in enumerate(text.splitlines(), start=1):
                    if FORBIDDEN_RAW_CONTROL_RE.search(line) or (
                        is_mac_view and FORBIDDEN_MAC_INPUT_RE.search(line)
                    ):
                        rel = swift_file.relative_to(REPO_ROOT)
                        violations.append(f"{rel}:{line_no}: {line.strip()}")

        self.assertGreater(checked_files, 0)
        self.assertEqual(
            violations,
            [],
            "Raw SwiftUI controls must live in *DesignSystem.swift:\n"
            + "\n".join(violations),
        )


if __name__ == "__main__":
    unittest.main()
