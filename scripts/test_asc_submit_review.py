#!/usr/bin/env python3
"""Unit tests for App Store Connect readiness checks and App Review submission."""

from __future__ import annotations

import copy
import io
import subprocess
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from typing import Any

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import asc_submit_review as review  # noqa: E402
from asc_sync_metadata import SyncError  # noqa: E402


class FakeASCReviewClient:
    """In-memory mock of App Store Connect review readiness and submission endpoints."""

    def __init__(self) -> None:
        self.writes: list[tuple[str, str, dict[str, Any] | None]] = []
        self._next_sub_id = 1

        self.target_version: dict[str, Any] = {
            "id": "ver-101",
            "type": "appStoreVersions",
            "attributes": {
                "versionString": "1.0.1",
                "appStoreState": "PREPARE_FOR_SUBMISSION",
                "copyright": "2026 AirLatch",
                "releaseType": "AFTER_APPROVAL",
            },
        }
        self.prior_versions: list[dict[str, Any]] = [
            {
                "id": "ver-100",
                "type": "appStoreVersions",
                "attributes": {
                    "versionString": "1.0.0",
                    "appStoreState": "READY_FOR_SALE",
                },
            }
        ]

        self.build_data: dict[str, Any] | None = {
            "id": "build-41",
            "type": "builds",
            "attributes": {
                "version": "41",
                "processingState": "VALID",
                "expired": False,
                "usesNonExemptEncryption": False,
            },
        }
        self.pre_release_version: dict[str, Any] | None = {
            "id": "pre-101",
            "type": "preReleaseVersions",
            "attributes": {"version": "1.0.1"},
        }

        self.app_info: dict[str, Any] = {
            "id": "info-draft",
            "type": "appInfos",
            "attributes": {"appStoreState": "PREPARE_FOR_SUBMISSION"},
        }
        self.primary_category: dict[str, Any] | None = {
            "id": "UTILITIES",
            "type": "appCategories",
        }
        self.age_rating: dict[str, Any] | None = {
            "id": "age-101",
            "type": "ageRatingDeclarations",
        }

        self.info_locs: list[dict[str, Any]] = [
            {
                "id": f"iloc-{loc}",
                "type": "appInfoLocalizations",
                "attributes": {
                    "locale": loc,
                    "name": "AirLatch",
                    "subtitle": "Bluetooth Mac Lock",
                    "privacyPolicyUrl": "https://airlatch.sthfun.app/privacy",
                },
            }
            for loc in ("en-US", "ja", "zh-Hans", "zh-Hant")
        ]
        self.ver_locs: list[dict[str, Any]] = [
            {
                "id": f"vloc-{loc}",
                "type": "appStoreVersionLocalizations",
                "attributes": {
                    "locale": loc,
                    "description": "Local Bluetooth Mac lock & unlock.",
                    "keywords": "mac,lock,ble",
                    "promotionalText": "Zero cloud proximity lock.",
                    "supportUrl": "https://airlatch.sthfun.app/support",
                    "marketingUrl": "https://airlatch.sthfun.app",
                    "whatsNew": "Localized release notes for 1.0.1.",
                },
            }
            for loc in ("en-US", "ja", "zh-Hans", "zh-Hant")
        ]

        self.sets_by_vloc: dict[str, list[dict[str, Any]]] = {
            f"vloc-{loc}": [
                {
                    "id": f"set-{loc}-61",
                    "type": "appScreenshotSets",
                    "attributes": {"screenshotDisplayType": "APP_IPHONE_61"},
                }
            ]
            for loc in ("en-US", "ja", "zh-Hans", "zh-Hant")
        }
        self.screenshots_by_set: dict[str, list[dict[str, Any]]] = {
            f"set-{loc}-61": [
                {
                    "id": f"ss-{loc}-{idx}",
                    "type": "appScreenshots",
                    "attributes": {
                        "fileName": f"0{idx}-screen.png",
                        "assetDeliveryState": {"state": "COMPLETE", "errors": []},
                    },
                }
                for idx in range(1, 6)
            ]
            for loc in ("en-US", "ja", "zh-Hans", "zh-Hant")
        }

        self.review_detail: dict[str, Any] | None = {
            "id": "rev-101",
            "type": "appStoreReviewDetails",
            "attributes": {
                "contactFirstName": "Alex",
                "contactLastName": "Chen",
                "contactPhone": "+15550001234",
                "contactEmail": "support@sthfun.app",
                "demoAccountRequired": False,
                "demoAccountName": "",
                "demoAccountPassword": "",
                "notes": "No login required. Companion Mac app at https://airlatch.sthfun.app.",
            },
        }

        self.submissions: list[dict[str, Any]] = []
        self.submission_items: dict[str, list[dict[str, Any]]] = {}

    def get_optional_response(self, path: str) -> dict[str, Any] | None:
        base_path = path.split("?", 1)[0]
        if base_path == "/appStoreVersions/ver-101/build":
            assert "include=" not in path, f"Illegal include param on /build endpoint: {path}"
            if self.build_data is None:
                return None
            return {"data": copy.deepcopy(self.build_data)}
        if base_path == "/builds/build-41/preReleaseVersion":
            if self.pre_release_version is None:
                return None
            return {"data": copy.deepcopy(self.pre_release_version)}
        if base_path == "/appStoreVersions/ver-101/appStoreReviewDetail":
            if self.review_detail is None:
                return None
            return {"data": copy.deepcopy(self.review_detail)}
        if base_path == "/appInfos/info-draft/primaryCategory":
            if self.primary_category is None:
                return None
            return {"data": copy.deepcopy(self.primary_category)}
        if base_path == "/appInfos/info-draft/ageRatingDeclaration":
            if self.age_rating is None:
                return None
            return {"data": copy.deepcopy(self.age_rating)}
        return self.request("GET", path)

    def get_optional(self, path: str) -> dict[str, Any] | None:
        resp = self.get_optional_response(path)
        if resp is None:
            return None
        data = resp.get("data")
        return data if isinstance(data, dict) else None

    def request(
        self,
        method: str,
        path_or_url: str,
        payload: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        verb = method.upper()
        base_path = path_or_url.split("?", 1)[0]
        if verb == "GET":
            if base_path == "/apps/6840903618":
                return {
                    "data": {
                        "id": "6840903618",
                        "type": "apps",
                        "attributes": {"name": "AirLatch", "bundleId": "app.sthfun.airlatch.ios"},
                    }
                }
            if base_path == "/apps/6840903618/appStoreVersions":
                if "filter%5BversionString%5D=1.0.1" in path_or_url:
                    return {"data": [copy.deepcopy(self.target_version)]}
                return {"data": copy.deepcopy(self.prior_versions + [self.target_version])}
            if base_path == "/appStoreVersions/ver-101":
                return {"data": copy.deepcopy(self.target_version)}
            if base_path == "/apps/6840903618/appInfos":
                return {"data": [copy.deepcopy(self.app_info)]}
            if base_path == "/appInfos/info-draft/appInfoLocalizations":
                return {"data": copy.deepcopy(self.info_locs)}
            if base_path == "/appStoreVersions/ver-101/appStoreVersionLocalizations":
                return {"data": copy.deepcopy(self.ver_locs)}
            if base_path.startswith("/appStoreVersionLocalizations/") and base_path.endswith(
                "/appScreenshotSets"
            ):
                vloc_id = base_path.split("/")[2]
                return {"data": copy.deepcopy(self.sets_by_vloc.get(vloc_id, []))}
            if base_path.startswith("/appScreenshotSets/") and base_path.endswith("/appScreenshots"):
                set_id = base_path.split("/")[2]
                return {"data": copy.deepcopy(self.screenshots_by_set.get(set_id, []))}
            if base_path == "/apps/6840903618/reviewSubmissions":
                return {"data": copy.deepcopy(self.submissions)}
            if base_path.startswith("/reviewSubmissions/") and base_path.endswith("/items"):
                sub_id = base_path.split("/")[2]
                return {"data": copy.deepcopy(self.submission_items.get(sub_id, []))}
            if base_path.startswith("/reviewSubmissions/"):
                sub_id = base_path.split("/")[2]
                for sub in self.submissions:
                    if sub["id"] == sub_id:
                        return {"data": copy.deepcopy(sub)}
                raise AssertionError(f"Unknown submission id: {sub_id}")
            raise AssertionError(f"Unexpected GET path: {path_or_url}")

        self.writes.append((verb, path_or_url, copy.deepcopy(payload)))
        assert payload is not None
        data = payload["data"]

        if verb == "POST" and base_path == "/reviewSubmissions":
            self._next_sub_id += 1
            sub_id = f"sub-{self._next_sub_id}"
            new_sub = {
                "id": sub_id,
                "type": "reviewSubmissions",
                "attributes": {
                    "platform": data["attributes"]["platform"],
                    "state": "READY_FOR_REVIEW",
                },
            }
            self.submissions.append(new_sub)
            self.submission_items[sub_id] = []
            return {"data": copy.deepcopy(new_sub)}

        if verb == "POST" and base_path == "/reviewSubmissionItems":
            rels = data["relationships"]
            sub_id = rels["reviewSubmission"]["data"]["id"]
            ver_id = rels["appStoreVersion"]["data"]["id"]
            item = {
                "id": f"item-{sub_id}-{ver_id}",
                "type": "reviewSubmissionItems",
                "relationships": {
                    "appStoreVersion": {"data": {"type": "appStoreVersions", "id": ver_id}}
                },
            }
            self.submission_items.setdefault(sub_id, []).append(item)
            return {"data": copy.deepcopy(item)}

        if verb == "PATCH" and base_path.startswith("/reviewSubmissions/"):
            sub_id = base_path.split("/")[2]
            if data["attributes"].get("submitted") is True:
                for sub in self.submissions:
                    if sub["id"] == sub_id:
                        sub["attributes"]["state"] = "WAITING_FOR_REVIEW"
                self.target_version["attributes"]["appStoreState"] = "WAITING_FOR_REVIEW"
                return {"data": copy.deepcopy(next(s for s in self.submissions if s["id"] == sub_id))}

        raise AssertionError(f"Unexpected write: {verb} {path_or_url}")

    def get_all(self, path: str) -> list[dict[str, Any]]:
        resp = self.request("GET", path)
        return list(resp.get("data") or [])


def _always_ok_url(_url: str) -> tuple[bool, str]:
    return True, "HTTP 200"


class ASCSubmitReviewTests(unittest.TestCase):
    def test_cli_requires_valid_version(self) -> None:
        proc = subprocess.run(
            [sys.executable, str(SCRIPTS_DIR / "asc_submit_review.py"), "--check-only"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 2)
        self.assertIn("--version", proc.stderr)

        with self.assertRaises(SyncError):
            review.normalize_version("latest")

    def test_check_only_passes_with_zero_writes(self) -> None:
        client = FakeASCReviewClient()
        buf = io.StringIO()
        with redirect_stdout(buf):
            res = review.submit_for_review(
                client,
                version="1.0.1",
                required_locales="en-US,ja,zh-Hans,zh-Hant",
                expected_build="41",
                url_check_fn=_always_ok_url,
                submit=False,
            )
        self.assertTrue(res["passed"])
        self.assertFalse(res["submitted"])
        self.assertEqual(client.writes, [])
        self.assertIn("ALL CHECKS PASSED", buf.getvalue())
        self.assertIn("[PASS] attached_build", buf.getvalue())
        self.assertIn("[PASS] review_detail", buf.getvalue())

    def test_submit_creates_submission_links_version_and_verifies_readback(self) -> None:
        client = FakeASCReviewClient()
        buf = io.StringIO()
        with redirect_stdout(buf):
            res = review.submit_for_review(
                client,
                version="1.0.1",
                required_locales="en-US,ja,zh-Hans,zh-Hant",
                expected_build="41",
                url_check_fn=_always_ok_url,
                submit=True,
            )
        self.assertTrue(res["submitted"])
        self.assertEqual(res["submission_state"], "WAITING_FOR_REVIEW")
        self.assertEqual(res["version_state"], "WAITING_FOR_REVIEW")
        self.assertEqual(
            [(m, p) for m, p, _ in client.writes],
            [
                ("POST", "/reviewSubmissions"),
                ("POST", "/reviewSubmissionItems"),
                ("PATCH", f"/reviewSubmissions/{res['submission_id']}"),
            ],
        )
        self.assertIn("Review submission completed and verified.", buf.getvalue())

    def test_reuses_existing_ready_submission_without_creating_duplicate(self) -> None:
        client = FakeASCReviewClient()
        client.submissions.append(
            {
                "id": "sub-existing",
                "type": "reviewSubmissions",
                "attributes": {"platform": "IOS", "state": "READY_FOR_REVIEW"},
            }
        )
        client.submission_items["sub-existing"] = [
            {
                "id": "item-1",
                "type": "reviewSubmissionItems",
                "relationships": {
                    "appStoreVersion": {"data": {"type": "appStoreVersions", "id": "ver-101"}}
                },
            }
        ]
        buf = io.StringIO()
        with redirect_stdout(buf):
            res = review.submit_for_review(
                client,
                version="1.0.1",
                url_check_fn=_always_ok_url,
                submit=True,
            )
        self.assertEqual(res["submission_id"], "sub-existing")
        self.assertEqual(
            [(m, p) for m, p, _ in client.writes],
            [("PATCH", "/reviewSubmissions/sub-existing")],
        )
        self.assertIn("[REUSE] reviewSubmission sub-existing", buf.getvalue())
        self.assertIn("[KEEP] iOS 1.0.1 (ver-101) already in reviewSubmission sub-existing", buf.getvalue())

    def test_any_failed_readiness_check_aborts_before_any_remote_write(self) -> None:
        scenarios: list[tuple[str, Any, dict[str, Any]]] = [
            (
                "non_submittable_state",
                lambda c: c.target_version["attributes"].update({"appStoreState": "WAITING_FOR_REVIEW"}),
                {},
            ),
            (
                "missing_copyright",
                lambda c: c.target_version["attributes"].update({"copyright": ""}),
                {},
            ),
            (
                "missing_build",
                lambda c: setattr(c, "build_data", None),
                {},
            ),
            (
                "processing_build",
                lambda c: c.build_data["attributes"].update({"processingState": "PROCESSING"}),
                {},
            ),
            (
                "expired_build",
                lambda c: c.build_data["attributes"].update({"expired": True}),
                {},
            ),
            (
                "missing_export_compliance",
                lambda c: c.build_data["attributes"].update({"usesNonExemptEncryption": None}),
                {},
            ),
            (
                "build_marketing_version_mismatch",
                lambda c: c.pre_release_version["attributes"].update({"version": "1.0.0"}),
                {},
            ),
            (
                "expected_build_mismatch",
                lambda c: None,
                {"expected_build": "99"},
            ),
            (
                "missing_primary_category",
                lambda c: setattr(c, "primary_category", None),
                {},
            ),
            (
                "missing_age_rating",
                lambda c: setattr(c, "age_rating", None),
                {},
            ),
            (
                "missing_required_locale",
                lambda c: c.ver_locs.pop(),
                {"required_locales": "en-US,ja,zh-Hans,zh-Hant"},
            ),
            (
                "empty_whats_new_on_update",
                lambda c: c.ver_locs[0]["attributes"].update({"whatsNew": ""}),
                {},
            ),
            (
                "empty_description",
                lambda c: c.ver_locs[0]["attributes"].update({"description": ""}),
                {},
            ),
            (
                "missing_required_screenshot_set",
                lambda c: c.sets_by_vloc["vloc-en-US"].clear(),
                {},
            ),
            (
                "incomplete_screenshot_delivery_state",
                lambda c: c.screenshots_by_set["set-en-US-61"][0]["attributes"].update(
                    {"assetDeliveryState": {"state": "FAILED", "errors": [{"code": "BAD"}]}}
                ),
                {},
            ),
            (
                "missing_review_detail",
                lambda c: setattr(c, "review_detail", None),
                {},
            ),
            (
                "empty_review_notes",
                lambda c: c.review_detail["attributes"].update({"notes": ""}),
                {},
            ),
            (
                "empty_review_contact_email",
                lambda c: c.review_detail["attributes"].update({"contactEmail": ""}),
                {},
            ),
            (
                "demo_account_missing_password",
                lambda c: c.review_detail["attributes"].update(
                    {
                        "demoAccountRequired": True,
                        "demoAccountName": "reviewer",
                        "demoAccountPassword": "",
                    }
                ),
                {},
            ),
            (
                "unreachable_url",
                lambda c: None,
                {
                    "url_check_fn": lambda u: (False, "HTTP 404")
                    if u.endswith("/privacy")
                    else (True, "HTTP 200")
                },
            ),
            (
                "conflicting_active_submission",
                lambda c: c.submissions.append(
                    {
                        "id": "sub-active",
                        "type": "reviewSubmissions",
                        "attributes": {"platform": "IOS", "state": "IN_REVIEW"},
                    }
                ),
                {},
            ),
        ]

        for name, mutator, kwargs in scenarios:
            with self.subTest(scenario=name):
                client = FakeASCReviewClient()
                mutator(client)
                call_kwargs = {"url_check_fn": _always_ok_url, "submit": True}
                call_kwargs.update(kwargs)
                buf = io.StringIO()
                with redirect_stdout(buf), self.assertRaises(SyncError) as err:
                    review.submit_for_review(client, version="1.0.1", **call_kwargs)
                self.assertIn("refusing to submit", str(err.exception))
                self.assertIn("[FAIL]", buf.getvalue())
                self.assertEqual(client.writes, [])


if __name__ == "__main__":
    unittest.main()
