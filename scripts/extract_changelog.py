#!/usr/bin/env python3
"""Extract release notes for a specific version tag from Keep-a-Changelog CHANGELOG.md."""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

HEADING_RE = re.compile(r"^##\s+\[([^\]]+)\](?:\s*-\s*.*|\s*)$")
FENCE_RE = re.compile(r"^\s*```")


def _normalize_tag(raw_tag: str) -> str:
    return str(raw_tag or "").strip().lstrip("vV")


def extract_changelog_section(
    markdown: str,
    raw_tag: str,
    allow_unreleased: bool = False,
) -> str:
    version = _normalize_tag(raw_tag)
    if not version:
        raise ValueError("Release tag/version must not be empty.")

    normalized_text = str(markdown or "").replace("\r\n", "\n").replace("\r", "\n")
    sections: dict[str, str] = {}
    current_key: str | None = None
    buffer: list[str] = []
    in_fence = False

    def flush() -> None:
        if current_key is not None:
            sections[current_key] = "\n".join(buffer).strip()

    for line in normalized_text.split("\n"):
        if FENCE_RE.match(line):
            in_fence = not in_fence
        if not in_fence:
            heading = HEADING_RE.match(line)
            if heading:
                flush()
                current_key = heading.group(1).strip()
                buffer = []
                continue
            if re.match(r"^##\s+", line):
                flush()
                current_key = None
                buffer = []
                continue
        if current_key is not None:
            buffer.append(line)

    flush()

    for key, body in sections.items():
        if _normalize_tag(key).lower() == version.lower():
            if body:
                return body
            break

    if allow_unreleased:
        for key, body in sections.items():
            if key.lower() == "unreleased" and body:
                return body

    raise ValueError(
        f"No non-empty CHANGELOG section found for version '{version}'. Update CHANGELOG.md before releasing."
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Extract changelog notes for a release tag")
    parser.add_argument("--tag", required=True, help="Release tag or version (e.g. v1.0.0)")
    parser.add_argument("--changelog", default="CHANGELOG.md", help="Path to CHANGELOG.md")
    parser.add_argument("--out", default="", help="Optional output file path")
    parser.add_argument("--allow-unreleased", action="store_true", help="Fallback to [Unreleased] section")
    args = parser.parse_args(argv)

    raw = Path(args.changelog).resolve().read_text(encoding="utf-8")
    section = extract_changelog_section(raw, args.tag, allow_unreleased=args.allow_unreleased)
    output = f"{section}\n"
    if args.out:
        out_path = Path(args.out).resolve()
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(output, encoding="utf-8")
    else:
        sys.stdout.write(output)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:  # pragma: no cover - CLI top-level error reporting
        sys.stderr.write(f"{exc}\n")
        raise SystemExit(1)
