#!/usr/bin/env python3
"""Unit tests for App Store Connect screenshot validation, upload chunking, and sync."""

from __future__ import annotations

import copy
import hashlib
import io
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib
from contextlib import redirect_stdout
from pathlib import Path
from typing import Any

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import asc_sync_assets as assets  # noqa: E402
from asc_sync_metadata import SyncError  # noqa: E402


def _png_chunk(chunk_type: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(chunk_type + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + chunk_type + data + struct.pack(">I", crc)


def _make_png(
    width: int,
    height: int,
    color_type: int = 2,
    payload: bytes = b"pixel-data",
    with_trns: bool = False,
) -> bytes:
    ihdr = struct.pack(">IIBBBBB", width, height, 8, color_type, 0, 0, 0)
    parts = [assets.PNG_SIGNATURE, _png_chunk(b"IHDR", ihdr)]
    if with_trns:
        parts.append(_png_chunk(b"tRNS", b"\x00"))
    parts.append(_png_chunk(b"IDAT", payload))
    parts.append(_png_chunk(b"IEND", b""))
    return b"".join(parts)


class FakeASCAssetsClient:
    """In-memory mock of App Store Connect screenshot endpoints."""

    def __init__(
        self,
        seed_en_count: int = 2,
        seed_legacy_67: bool = False,
        fail_processing: bool = False,
        tamper_readback_checksum: bool = False,
        missing_locales: set[str] | None = None,
    ) -> None:
        self.fail_processing = fail_processing
        self.tamper_readback_checksum = tamper_readback_checksum
        self.writes: list[tuple[str, str, dict[str, Any] | None]] = []
        self.max_observed_set_size = 0
        self.uploaded_chunks: dict[str, list[tuple[str, str, bytes, dict[str, str]]]] = {}
        self._next_id = 1000
        self._poll_counts: dict[str, int] = {}

        all_locs = [
            {
                "id": "vloc-en",
                "type": "appStoreVersionLocalizations",
                "attributes": {"locale": "en-US"},
            },
            {
                "id": "vloc-hant",
                "type": "appStoreVersionLocalizations",
                "attributes": {"locale": "zh-Hant"},
            },
        ]
        skip = missing_locales or set()
        self.ver_locs = [
            loc for loc in all_locs if loc["attributes"]["locale"] not in skip
        ]

        self.sets_by_loc: dict[str, list[dict[str, Any]]] = {"vloc-en": [], "vloc-hant": []}
        self.screenshots_by_set: dict[str, list[dict[str, Any]]] = {}

        if seed_en_count > 0:
            self.sets_by_loc["vloc-en"].append(
                {
                    "id": "set-en-61",
                    "type": "appScreenshotSets",
                    "attributes": {"screenshotDisplayType": "APP_IPHONE_61"},
                }
            )
            seeded: list[dict[str, Any]] = []
            for idx in range(seed_en_count):
                seeded.append(
                    {
                        "id": f"old-{idx}",
                        "type": "appScreenshots",
                        "attributes": {
                            "fileName": f"stale-{idx:02d}.png",
                            "sourceFileChecksum": f"{idx:032x}",
                            "assetDeliveryState": {"state": "COMPLETE", "errors": []},
                        },
                    }
                )
            self.screenshots_by_set["set-en-61"] = seeded
            self.max_observed_set_size = max(self.max_observed_set_size, len(seeded))

        if seed_legacy_67:
            self.sets_by_loc["vloc-en"].append(
                {
                    "id": "set-en-67",
                    "type": "appScreenshotSets",
                    "attributes": {"screenshotDisplayType": "APP_IPHONE_67"},
                }
            )
            self.screenshots_by_set["set-en-67"] = [
                {
                    "id": "legacy-0",
                    "type": "appScreenshots",
                    "attributes": {
                        "fileName": "legacy-00.png",
                        "sourceFileChecksum": "a" * 32,
                        "assetDeliveryState": {"state": "COMPLETE", "errors": []},
                    },
                },
                {
                    "id": "legacy-1",
                    "type": "appScreenshots",
                    "attributes": {
                        "fileName": "legacy-01.png",
                        "sourceFileChecksum": "b" * 32,
                        "assetDeliveryState": {"state": "COMPLETE", "errors": []},
                    },
                },
            ]

    def record_chunk(
        self, method: str, url: str, data: bytes, headers: dict[str, str]
    ) -> None:
        ss_id = url.split("/")[-2]
        self.uploaded_chunks.setdefault(ss_id, []).append(
            (method, url, data, dict(headers))
        )

    def _find_screenshot(self, ss_id: str) -> tuple[str, dict[str, Any]] | None:
        for set_id, items in self.screenshots_by_set.items():
            for item in items:
                if item["id"] == ss_id:
                    return set_id, item
        return None

    def request(
        self,
        method: str,
        path_or_url: str,
        payload: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        verb = method.upper()
        if verb == "GET":
            if path_or_url == "/apps/6840903618":
                return {
                    "data": {
                        "id": "6840903618",
                        "type": "apps",
                        "attributes": {
                            "name": "AirLatch",
                            "bundleId": "app.sthfun.airlatch.ios",
                        },
                    }
                }
            if path_or_url.startswith("/apps/6840903618/appStoreVersions"):
                return {
                    "data": [
                        {
                            "id": "ver-101",
                            "type": "appStoreVersions",
                            "attributes": {
                                "versionString": "1.0.1",
                                "appStoreState": "PREPARE_FOR_SUBMISSION",
                            },
                        }
                    ]
                }
            if path_or_url.startswith("/appStoreVersions/"):
                return {"data": self.ver_locs}
            if path_or_url.startswith("/appStoreVersionLocalizations/"):
                loc_id = path_or_url.split("/")[2]
                return {"data": list(self.sets_by_loc.get(loc_id, []))}
            if path_or_url.startswith("/appScreenshotSets/"):
                set_id = path_or_url.split("/")[2]
                return {"data": list(self.screenshots_by_set.get(set_id, []))}
            if path_or_url.startswith("/appScreenshots/"):
                ss_id = path_or_url.split("/")[2]
                found = self._find_screenshot(ss_id)
                assert found is not None, f"Unknown screenshot id: {ss_id}"
                _, item = found
                count = self._poll_counts.get(ss_id, 0) + 1
                self._poll_counts[ss_id] = count
                if self.fail_processing:
                    item["attributes"]["assetDeliveryState"] = {
                        "state": "FAILED",
                        "errors": [
                            {
                                "code": "IMAGE_ALPHA_NOT_ALLOWED",
                                "description": "Alpha channel rejected",
                            }
                        ],
                    }
                elif count >= 1:
                    item["attributes"]["assetDeliveryState"] = {
                        "state": "COMPLETE",
                        "errors": [],
                    }
                return {"data": copy.deepcopy(item)}
            raise AssertionError(f"Unexpected GET path: {path_or_url}")

        self.writes.append((verb, path_or_url, copy.deepcopy(payload)))

        if verb == "POST" and path_or_url == "/appScreenshotSets":
            assert payload is not None
            data = payload["data"]
            loc_id = data["relationships"]["appStoreVersionLocalization"]["data"]["id"]
            self._next_id += 1
            set_id = f"set-{self._next_id}"
            new_set = {
                "id": set_id,
                "type": "appScreenshotSets",
                "attributes": dict(data["attributes"]),
            }
            self.sets_by_loc.setdefault(loc_id, []).append(new_set)
            self.screenshots_by_set[set_id] = []
            return {"data": copy.deepcopy(new_set)}

        if verb == "POST" and path_or_url == "/appScreenshots":
            assert payload is not None
            data = payload["data"]
            set_id = data["relationships"]["appScreenshotSet"]["data"]["id"]
            file_name = data["attributes"]["fileName"]
            file_size = int(data["attributes"]["fileSize"])
            self._next_id += 1
            ss_id = f"ss-{self._next_id}"

            mid = file_size // 2
            upload_ops = [
                {
                    "method": "PUT",
                    "url": f"https://upload.example.invalid/{ss_id}/part1",
                    "offset": 0,
                    "length": mid,
                    "requestHeaders": [{"name": "X-Apple-Upload", "value": "chunk-1"}],
                },
                {
                    "method": "PUT",
                    "url": f"https://upload.example.invalid/{ss_id}/part2",
                    "offset": mid,
                    "length": file_size - mid,
                    "requestHeaders": [{"name": "X-Apple-Upload", "value": "chunk-2"}],
                },
            ]
            item = {
                "id": ss_id,
                "type": "appScreenshots",
                "attributes": {
                    "fileName": file_name,
                    "fileSize": file_size,
                    "sourceFileChecksum": None,
                    "assetDeliveryState": {"state": "AWAITING_UPLOAD", "errors": []},
                    "uploadOperations": upload_ops,
                },
            }
            items = self.screenshots_by_set.setdefault(set_id, [])
            items.append(item)
            self.max_observed_set_size = max(self.max_observed_set_size, len(items))
            return {"data": copy.deepcopy(item)}

        if verb == "PATCH" and path_or_url.startswith("/appScreenshots/"):
            assert payload is not None
            ss_id = path_or_url.split("/")[2]
            found = self._find_screenshot(ss_id)
            assert found is not None
            _, item = found
            attrs = payload["data"]["attributes"]
            checksum = (
                "0" * 32 if self.tamper_readback_checksum else attrs["sourceFileChecksum"]
            )
            item["attributes"]["sourceFileChecksum"] = checksum
            item["attributes"]["assetDeliveryState"] = {
                "state": "UPLOAD_COMPLETE",
                "errors": [],
            }
            return {"data": copy.deepcopy(item)}

        if verb == "DELETE" and path_or_url.startswith("/appScreenshots/"):
            ss_id = path_or_url.split("/")[2]
            found = self._find_screenshot(ss_id)
            assert found is not None
            set_id, item = found
            self.screenshots_by_set[set_id].remove(item)
            return {}

        if verb == "DELETE" and path_or_url.startswith("/appScreenshotSets/"):
            set_id = path_or_url.split("/")[2]
            removed = False
            for sets in self.sets_by_loc.values():
                for s in list(sets):
                    if s["id"] == set_id:
                        sets.remove(s)
                        removed = True
                        break
            assert removed, f"Unknown screenshot set id: {set_id}"
            self.screenshots_by_set.pop(set_id, None)
            return {}

        if verb == "PATCH" and path_or_url.endswith("/relationships/appScreenshots"):
            assert payload is not None
            set_id = path_or_url.split("/")[2]
            ordered_ids = [entry["id"] for entry in payload["data"]]
            by_id = {item["id"]: item for item in self.screenshots_by_set[set_id]}
            self.screenshots_by_set[set_id] = [by_id[sid] for sid in ordered_ids]
            return {}

        raise AssertionError(f"Unexpected write: {verb} {path_or_url}")

    def get_all(self, path: str) -> list[dict[str, Any]]:
        return list(self.request("GET", path).get("data") or [])


def _write_sample_tree(root: Path, files_per_set: int = 2) -> None:
    for locale in ("en-US", "zh-Hant"):
        dir_medium = root / locale / "iphone-medium"
        dir_ipad = root / locale / "ipad-13"
        dir_medium.mkdir(parents=True, exist_ok=True)
        dir_ipad.mkdir(parents=True, exist_ok=True)
        for idx in range(1, files_per_set + 1):
            (dir_medium / f"0{idx}-screen.png").write_bytes(
                _make_png(1206, 2622, payload=f"{locale}-medium-{idx}".encode("utf-8"))
            )
            (dir_ipad / f"0{idx}-screen.png").write_bytes(
                _make_png(2064, 2752, payload=f"{locale}-ipad-{idx}".encode("utf-8"))
            )


class ASCSyncAssetsTests(unittest.TestCase):
    def test_cli_requires_valid_version(self) -> None:
        proc = subprocess.run(
            [sys.executable, str(SCRIPTS_DIR / "asc_sync_assets.py"), "--validate-only"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 2)
        self.assertIn("--version", proc.stderr)

        with self.assertRaises(SyncError):
            assets.normalize_version("")

    def test_inspect_png_rejects_alpha_and_trns_and_accepts_rgb(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            good_path = tmp / "ok.png"
            good_bytes = _make_png(1206, 2622, color_type=2)
            good_path.write_bytes(good_bytes)
            info = assets.inspect_png(good_path)
            self.assertEqual((info.width, info.height), (1206, 2622))
            self.assertEqual(info.file_size, len(good_bytes))
            self.assertEqual(info.md5_hex, hashlib.md5(good_bytes).hexdigest())

            rgba_path = tmp / "rgba.png"
            rgba_path.write_bytes(_make_png(1206, 2622, color_type=6))
            with self.assertRaises(SyncError) as rgba_err:
                assets.inspect_png(rgba_path)
            self.assertIn("alpha channel", str(rgba_err.exception))

            trns_path = tmp / "trns.png"
            trns_path.write_bytes(_make_png(1206, 2622, color_type=3, with_trns=True))
            with self.assertRaises(SyncError) as trns_err:
                assets.inspect_png(trns_path)
            self.assertIn("tRNS", str(trns_err.exception))

    def test_discover_validates_filters_dimensions_and_ten_screenshot_cap(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            _write_sample_tree(root, files_per_set=2)

            plan_all = assets.discover_screenshot_plan(root, locales_filter="all", display_types_filter="all")
            self.assertEqual(len(plan_all), 4)
            self.assertEqual(
                [(p.locale, p.display_type) for p in plan_all],
                [
                    ("en-US", "APP_IPHONE_61"),
                    ("en-US", "APP_IPAD_PRO_3GEN_129"),
                    ("zh-Hant", "APP_IPHONE_61"),
                    ("zh-Hant", "APP_IPAD_PRO_3GEN_129"),
                ],
            )

            plan_filtered = assets.discover_screenshot_plan(
                root, locales_filter="zh-Hant", display_types_filter="iphone-medium"
            )
            self.assertEqual(len(plan_filtered), 1)
            self.assertEqual(plan_filtered[0].display_type, "APP_IPHONE_61")

            # Wrong dimensions inside iphone-medium fails cleanly
            (root / "en-US" / "iphone-medium" / "99-bad.png").write_bytes(_make_png(100, 100))
            with self.assertRaises(SyncError) as dim_err:
                assets.discover_screenshot_plan(root, locales_filter="en-US", display_types_filter="iphone-medium")
            self.assertIn("does not match iphone-medium", str(dim_err.exception))
            (root / "en-US" / "iphone-medium" / "99-bad.png").unlink()

            # Exceeding 10 screenshots fails cleanly
            for extra in range(3, 12):
                (root / "en-US" / "iphone-medium" / f"{extra:02d}-extra.png").write_bytes(
                    _make_png(1206, 2622)
                )
            with self.assertRaises(SyncError) as cap_err:
                assets.discover_screenshot_plan(root, locales_filter="en-US", display_types_filter="iphone-medium")
            self.assertIn("exceed App Store limit of 10", str(cap_err.exception))

    def test_sync_dry_run_apply_idempotency_and_readback_verification(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            _write_sample_tree(root, files_per_set=2)
            plan = assets.discover_screenshot_plan(
                root, locales_filter="all", display_types_filter="iphone-medium"
            )

            client = FakeASCAssetsClient(seed_en_count=2)
            dry_buf = io.StringIO()
            with redirect_stdout(dry_buf):
                dry_res = assets.sync_assets(
                    client,
                    plan,
                    "1.0.1",
                    apply=False,
                    upload_fn=client.record_chunk,
                    sleep_fn=lambda _: None,
                )
            self.assertFalse(dry_res["applied"])
            self.assertEqual(len(client.writes), 0)
            self.assertEqual(len(client.uploaded_chunks), 0)
            self.assertIn("[CREATE_SET] zh-Hant APP_IPHONE_61", dry_buf.getvalue())
            self.assertIn("[DELETE] en-US APP_IPHONE_61 stale-00.png", dry_buf.getvalue())

            apply_buf = io.StringIO()
            with redirect_stdout(apply_buf):
                apply_res = assets.sync_assets(
                    client,
                    plan,
                    "1.0.1",
                    apply=True,
                    upload_fn=client.record_chunk,
                    sleep_fn=lambda _: None,
                    poll_interval_seconds=0.0,
                )
            self.assertTrue(apply_res["applied"])
            self.assertTrue(apply_res["verified"])
            self.assertEqual(len(client.uploaded_chunks), 4)
            for ss_id, chunks in client.uploaded_chunks.items():
                self.assertEqual(len(chunks), 2)
                self.assertEqual(chunks[0][3]["X-Apple-Upload"], "chunk-1")
                self.assertEqual(chunks[1][3]["X-Apple-Upload"], "chunk-2")
            self.assertIn("[VERIFY] en-US APP_IPHONE_61: OK (2 screenshots, all COMPLETE)", apply_buf.getvalue())
            self.assertIn("[VERIFY] zh-Hant APP_IPHONE_61: OK (2 screenshots, all COMPLETE)", apply_buf.getvalue())

            # Second apply must be completely idempotent (0 writes).
            client.writes.clear()
            client.uploaded_chunks.clear()
            idem_buf = io.StringIO()
            with redirect_stdout(idem_buf):
                idem_res = assets.sync_assets(
                    client,
                    plan,
                    "1.0.1",
                    apply=True,
                    upload_fn=client.record_chunk,
                    sleep_fn=lambda _: None,
                )
            self.assertEqual(idem_res["planned_ops"], 0)
            self.assertEqual(len(client.writes), 0)
            self.assertEqual(len(client.uploaded_chunks), 0)
            self.assertIn("[UNCHANGED] en-US APP_IPHONE_61", idem_buf.getvalue())
            self.assertIn("[UNCHANGED] zh-Hant APP_IPHONE_61", idem_buf.getvalue())

    def test_pre_deletes_obsolete_screenshots_when_combined_total_exceeds_ten(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            _write_sample_tree(root, files_per_set=5)
            plan = assets.discover_screenshot_plan(
                root, locales_filter="en-US", display_types_filter="iphone-medium"
            )
            client = FakeASCAssetsClient(seed_en_count=10)
            with redirect_stdout(io.StringIO()):
                assets.sync_assets(
                    client,
                    plan,
                    "1.0.1",
                    apply=True,
                    upload_fn=client.record_chunk,
                    sleep_fn=lambda _: None,
                    poll_interval_seconds=0.0,
                )
            self.assertLessEqual(client.max_observed_set_size, 10)
            self.assertEqual(len(client.screenshots_by_set["set-en-61"]), 5)

    def test_missing_locale_and_processing_or_readback_failures_fail_cleanly(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            _write_sample_tree(root, files_per_set=1)
            plan = assets.discover_screenshot_plan(
                root, locales_filter="zh-Hant", display_types_filter="iphone-medium"
            )

            missing_loc_client = FakeASCAssetsClient(missing_locales={"zh-Hant"})
            with self.assertRaises(SyncError) as missing_err:
                assets.sync_assets(missing_loc_client, plan, "1.0.1", apply=False)
            self.assertIn("appstore-metadata-sync", str(missing_err.exception))

            fail_client = FakeASCAssetsClient(fail_processing=True)
            with redirect_stdout(io.StringIO()), self.assertRaises(SyncError) as fail_err:
                assets.sync_assets(
                    fail_client,
                    plan,
                    "1.0.1",
                    apply=True,
                    upload_fn=fail_client.record_chunk,
                    sleep_fn=lambda _: None,
                    poll_interval_seconds=0.0,
                )
            self.assertIn("IMAGE_ALPHA_NOT_ALLOWED", str(fail_err.exception))

            tamper_client = FakeASCAssetsClient(tamper_readback_checksum=True)
            with redirect_stdout(io.StringIO()), self.assertRaises(SyncError) as tamper_err:
                assets.sync_assets(
                    tamper_client,
                    plan,
                    "1.0.1",
                    apply=True,
                    upload_fn=tamper_client.record_chunk,
                    sleep_fn=lambda _: None,
                    poll_interval_seconds=0.0,
                )
            self.assertIn("checksum=", str(tamper_err.exception))

    def test_delete_obsolete_display_types_dry_run_apply_and_verify(self) -> None:
        self.assertEqual(assets.parse_delete_display_types(""), [])
        self.assertEqual(
            assets.parse_delete_display_types("APP_IPHONE_67, APP_IPHONE_67"),
            ["APP_IPHONE_67"],
        )
        with self.assertRaises(SyncError):
            assets.parse_delete_display_types("iphone-6.9")

        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            _write_sample_tree(root, files_per_set=2)
            plan = assets.discover_screenshot_plan(
                root, locales_filter="all", display_types_filter="iphone-medium"
            )
            client = FakeASCAssetsClient(seed_en_count=0, seed_legacy_67=True)

            with self.assertRaises(SyncError) as overlap_err:
                assets.sync_assets(
                    client,
                    plan,
                    "1.0.1",
                    apply=False,
                    delete_display_types=["APP_IPHONE_61"],
                )
            self.assertIn("already in sync plan", str(overlap_err.exception))

            dry_buf = io.StringIO()
            with redirect_stdout(dry_buf):
                dry_res = assets.sync_assets(
                    client,
                    plan,
                    "1.0.1",
                    apply=False,
                    delete_display_types=["APP_IPHONE_67"],
                )
            self.assertFalse(dry_res["applied"])
            self.assertEqual(len(client.writes), 0)
            self.assertIn("[DELETE_SET] en-US APP_IPHONE_67 (2 screenshots, id=set-en-67)", dry_buf.getvalue())

            apply_buf = io.StringIO()
            with redirect_stdout(apply_buf):
                apply_res = assets.sync_assets(
                    client,
                    plan,
                    "1.0.1",
                    apply=True,
                    upload_fn=client.record_chunk,
                    sleep_fn=lambda _: None,
                    poll_interval_seconds=0.0,
                    delete_display_types=["APP_IPHONE_67"],
                )
            self.assertTrue(apply_res["verified"])
            self.assertNotIn("set-en-67", client.screenshots_by_set)
            self.assertFalse(
                any(s["id"] == "set-en-67" for s in client.sets_by_loc["vloc-en"])
            )
            self.assertIn("[VERIFY] en-US APP_IPHONE_67: DELETED", apply_buf.getvalue())
            self.assertIn("[VERIFY] en-US APP_IPHONE_61: OK (2 screenshots, all COMPLETE)", apply_buf.getvalue())
            self.assertIn("[VERIFY] zh-Hant APP_IPHONE_61: OK (2 screenshots, all COMPLETE)", apply_buf.getvalue())


if __name__ == "__main__":
    unittest.main()
