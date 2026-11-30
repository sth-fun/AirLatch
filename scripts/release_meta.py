#!/usr/bin/env python3
"""Release metadata verification and version bumping utilities for AirLatch."""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path

SEMVER_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)(?:-[0-9A-Za-z.-]+)?$")
PBX_CONFIG_RE = re.compile(
    r"(6000000000000000000000(?:12|13|22|23)\s*/\*\s*(Debug|Release)\s*\*/\s*=\s*\{\s*"
    r"isa\s*=\s*XCBuildConfiguration;\s*buildSettings\s*=\s*\{[\s\S]*?\};[\s\S]*?\};)"
)
CASK_VERSION_RE = re.compile(r'^(\s*version\s+")([^",]+)(?:,(\d+))?(")', re.MULTILINE)
RELEASE_SH_VERSION_RE = re.compile(r'^(VERSION=")([^"]+)(")', re.MULTILINE)

TARGET_BUNDLE_IDS = {
    "app.sthfun.airlatch.mac": "AirLatchMac",
    "app.sthfun.airlatch.ios": "AirLatchiOS",
}


def normalize_version(raw: str) -> str:
    cleaned = str(raw or "").strip().lstrip("vV")
    if not SEMVER_RE.match(cleaned):
        raise ValueError(
            f"Invalid semantic version '{raw}'. Expected X.Y.Z (e.g. 1.0.0)."
        )
    return cleaned


def bump_semver(current: str, kind_or_version: str) -> str:
    cur_normalized = normalize_version(current)
    spec = str(kind_or_version or "").strip()
    if not spec:
        raise ValueError("Target version or bump kind (patch|minor|major) is required.")

    lower = spec.lower()
    if lower in {"patch", "minor", "major"}:
        match = SEMVER_RE.match(cur_normalized)
        assert match is not None
        maj, min_v, pat = int(match.group(1)), int(match.group(2)), int(match.group(3))
        if lower == "major":
            maj += 1
            min_v = 0
            pat = 0
        elif lower == "minor":
            min_v += 1
            pat = 0
        else:
            pat += 1
        return f"{maj}.{min_v}.{pat}"

    return normalize_version(spec)


def format_asset_prefix(version: str, build_number: str | int) -> str:
    normalized = normalize_version(version)
    build_str = str(build_number or "").strip()
    if not re.fullmatch(r"\d+", build_str):
        raise ValueError(
            f"Invalid build number '{build_number}'. Expected non-negative integer."
        )
    return f"AirLatch-v{normalized}-build{build_str}"


def _read_text(path: Path) -> str:
    if not path.is_file():
        raise FileNotFoundError(f"Missing required manifest file: {path}")
    return path.read_text(encoding="utf-8")


def _extract_pbxproj_target_versions(pbxproj_text: str, pbxproj_path: Path) -> dict[str, str]:
    versions: dict[str, str] = {}
    for block, cfg_name in PBX_CONFIG_RE.findall(pbxproj_text):
        bundle_match = re.search(
            r"PRODUCT_BUNDLE_IDENTIFIER\s*=\s*(app\.sthfun\.airlatch\.(?:mac|ios));",
            block,
        )
        ver_match = re.search(r"MARKETING_VERSION\s*=\s*([^;]+);", block)
        if not bundle_match or not ver_match:
            continue
        target_label = TARGET_BUNDLE_IDS[bundle_match.group(1)]
        versions[f"AirLatch.xcodeproj ({target_label} {cfg_name})"] = ver_match.group(1).strip()

    if len(versions) != 4:
        raise ValueError(
            f"Expected 4 target MARKETING_VERSION entries in {pbxproj_path}, found {len(versions)}."
        )
    return versions


def _validate_info_plist(plist_path: Path) -> None:
    if not plist_path.is_file():
        raise FileNotFoundError(f"Missing Info.plist: {plist_path}")
    with plist_path.open("rb") as fp:
        data = plistlib.load(fp)
    short_ver = data.get("CFBundleShortVersionString")
    bundle_ver = data.get("CFBundleVersion")
    if short_ver != "$(MARKETING_VERSION)":
        raise ValueError(
            f"{plist_path}: CFBundleShortVersionString must be '$(MARKETING_VERSION)', got '{short_ver}'."
        )
    if bundle_ver != "$(CURRENT_PROJECT_VERSION)":
        raise ValueError(
            f"{plist_path}: CFBundleVersion must be '$(CURRENT_PROJECT_VERSION)', got '{bundle_ver}'."
        )


def read_manifest_versions(repo_root: Path) -> dict[str, str]:
    pbxproj_path = repo_root / "AirLatch.xcodeproj" / "project.pbxproj"
    versions = _extract_pbxproj_target_versions(_read_text(pbxproj_path), pbxproj_path)

    _validate_info_plist(repo_root / "Apps" / "AirLatchMac" / "Info.plist")
    _validate_info_plist(repo_root / "Apps" / "AirLatchiOS" / "Info.plist")

    cask_path = repo_root / "packaging" / "homebrew" / "airlatch.rb"
    if cask_path.is_file():
        cask_match = CASK_VERSION_RE.search(_read_text(cask_path))
        if not cask_match:
            raise ValueError(f"Could not locate cask version in {cask_path}")
        versions["packaging/homebrew/airlatch.rb"] = cask_match.group(2)

    release_sh_path = repo_root / "scripts" / "release-macos.sh"
    if release_sh_path.is_file():
        sh_match = RELEASE_SH_VERSION_RE.search(_read_text(release_sh_path))
        if not sh_match:
            raise ValueError(f"Could not locate default VERSION in {release_sh_path}")
        versions["scripts/release-macos.sh"] = sh_match.group(2)

    return versions


def assert_consistent_versions(versions: dict[str, str], expected_tag: str = "") -> str:
    if not versions:
        raise ValueError("No manifest versions found.")

    normalized = [(label, normalize_version(raw)) for label, raw in versions.items()]
    expected = normalize_version(expected_tag) if expected_tag else normalized[0][1]
    mismatches = [(label, ver) for label, ver in normalized if ver != expected]

    if mismatches:
        details = "\n".join(f"  - {label}: {ver}" for label, ver in normalized)
        raise ValueError(f"Version mismatch detected (expected {expected}):\n{details}")

    return expected


def get_git_build_number(repo_root: Path) -> str:
    raw = subprocess.check_output(
        ["git", "-C", str(repo_root), "rev-list", "--count", "HEAD"],
        text=True,
    ).strip()
    if not re.fullmatch(r"\d+", raw):
        raise ValueError(f"Unexpected git rev-list commit count: '{raw}'")
    return raw


def _replace_required(pattern: re.Pattern[str], repl, text: str, label: str) -> str:
    updated, count = pattern.subn(repl, text)
    if count == 0:
        raise ValueError(f"Could not locate expected version pattern in {label}")
    return updated


def apply_version_bump(repo_root: Path, next_version: str, next_build_number: str | None = None) -> str:
    normalized = normalize_version(next_version)
    pbxproj_path = repo_root / "AirLatch.xcodeproj" / "project.pbxproj"
    pbx_text = _read_text(pbxproj_path)

    def _update_config_block(match: re.Match[str]) -> str:
        block = match.group(1)
        block = re.sub(
            r"(MARKETING_VERSION\s*=\s*)[^;]+(;)",
            rf"\g<1>{normalized}\2",
            block,
        )
        if next_build_number is not None:
            block = re.sub(
                r"(CURRENT_PROJECT_VERSION\s*=\s*)[^;]+(;)",
                rf"\g<1>{next_build_number}\2",
                block,
            )
        return block

    updated_pbx = _replace_required(PBX_CONFIG_RE, _update_config_block, pbx_text, str(pbxproj_path))
    pbxproj_path.write_text(updated_pbx, encoding="utf-8")

    cask_path = repo_root / "packaging" / "homebrew" / "airlatch.rb"
    if cask_path.is_file():
        cask_text = _read_text(cask_path)

        def _update_cask(match: re.Match[str]) -> str:
            build_part = next_build_number if next_build_number is not None else match.group(3)
            suffix = f",{build_part}" if build_part else ""
            return f"{match.group(1)}{normalized}{suffix}{match.group(4)}"

        updated_cask = _replace_required(CASK_VERSION_RE, _update_cask, cask_text, str(cask_path))
        cask_path.write_text(updated_cask, encoding="utf-8")

    release_sh_path = repo_root / "scripts" / "release-macos.sh"
    if release_sh_path.is_file():
        sh_text = _read_text(release_sh_path)
        updated_sh = _replace_required(
            RELEASE_SH_VERSION_RE,
            rf"\g<1>{normalized}\3",
            sh_text,
            str(release_sh_path),
        )
        release_sh_path.write_text(updated_sh, encoding="utf-8")

    verified = assert_consistent_versions(read_manifest_versions(repo_root))
    if verified != normalized:
        raise ValueError(f"Post-bump verification failed: expected {normalized}, got {verified}")
    return verified


def _build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="AirLatch release metadata helper")
    subparsers = parser.add_subparsers(dest="command", required=True)

    verify_parser = subparsers.add_parser("verify", help="Verify version consistency and output metadata")
    verify_parser.add_argument("--tag", default="", help="Expected release tag (e.g. v1.0.0)")
    verify_parser.add_argument("--build-number", default="", help="Override build number")
    verify_parser.add_argument("--github-output", default="", help="Append key=value outputs to GITHUB_OUTPUT")
    verify_parser.add_argument("--repo-root", default="", help="Repository root override")

    bump_parser = subparsers.add_parser("bump", help="Bump semantic version across AirLatch manifests")
    bump_parser.add_argument("--version", required=True, help="Target version or patch|minor|major")
    bump_parser.add_argument("--build-number", default="", help="Optional fallback build number update")
    bump_parser.add_argument("--repo-root", default="", help="Repository root override")

    return parser


def main(argv: list[str] | None = None) -> int:
    args = _build_arg_parser().parse_args(argv)
    default_root = Path(__file__).resolve().parent.parent
    repo_root = Path(args.repo_root).resolve() if args.repo_root else default_root

    if args.command == "verify":
        versions = read_manifest_versions(repo_root)
        version = assert_consistent_versions(versions, expected_tag=args.tag)
        build_candidate = args.build_number.strip() or os.environ.get("AIRLATCH_BUILD_NUMBER", "").strip()
        build_number = build_candidate or get_git_build_number(repo_root)
        tag = f"v{version}"
        asset_prefix = format_asset_prefix(version, build_number)
        payload = {
            "version": version,
            "tag": tag,
            "build_number": build_number,
            "asset_prefix": asset_prefix,
        }
        if args.github_output:
            output_path = Path(args.github_output)
            with output_path.open("a", encoding="utf-8") as fp:
                for key, val in payload.items():
                    fp.write(f"{key}={val}\n")
        sys.stdout.write(json.dumps(payload, indent=2) + "\n")
        return 0

    if args.command == "bump":
        versions = read_manifest_versions(repo_root)
        previous = assert_consistent_versions(versions)
        next_version = bump_semver(previous, args.version)
        build_num = args.build_number.strip() or None
        updated = apply_version_bump(repo_root, next_version, next_build_number=build_num)
        sys.stdout.write(
            json.dumps({"previous": previous, "version": updated, "tag": f"v{updated}"}, indent=2) + "\n"
        )
        return 0

    return 1


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:  # pragma: no cover - CLI top-level error reporting
        sys.stderr.write(f"{exc}\n")
        raise SystemExit(1)
