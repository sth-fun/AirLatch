#!/usr/bin/env python3
"""Unit tests for App Store Connect metadata validation, JWT signing, and sync logic."""

from __future__ import annotations

import base64
import copy
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any
from unittest.mock import patch

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import asc_sync_metadata as asc  # noqa: E402


def _b64url_decode(segment: str) -> bytes:
    padding = "=" * ((4 - len(segment) % 4) % 4)
    return base64.urlsafe_b64decode(segment + padding)


def _raw_p256_to_der(raw_sig: bytes) -> bytes:
    assert len(raw_sig) == 64

    def encode_int(coord: bytes) -> bytes:
        stripped = coord.lstrip(b"\x00") or b"\x00"
        if stripped[0] & 0x80:
            stripped = b"\x00" + stripped
        return bytes([0x02, len(stripped)]) + stripped

    body = encode_int(raw_sig[:32]) + encode_int(raw_sig[32:])
    return bytes([0x30, len(body)]) + body


def _make_sample_metadata() -> dict[str, Any]:
    return {
        "app": {
            "name": "AirLatch",
            "bundleId": "app.sthfun.airlatch.ios",
            "appStoreId": "6840903618",
            "marketingUrl": "https://airlatch.sthfun.app",
            "supportUrl": "https://airlatch.sthfun.app/support",
            "privacyPolicyUrl": "https://airlatch.sthfun.app/privacy",
        },
        "limits": {
            "name": 30,
            "subtitle": 30,
            "promotionalText": 170,
            "keywords": 100,
            "description": 4000,
            "whatsNew": 4000,
        },
        "localizations": {
            "en-US": {
                "name": "AirLatch",
                "subtitle": "Bluetooth Mac Lock & Unlock",
                "promotionalText": "100% local Bluetooth Mac lock and unlock.",
                "keywords": "mac lock,bluetooth,ble",
                "description": "Lock your Mac when you walk away.\nInstall Mac app at airlatch.sthfun.app.",
                "marketingUrl": "https://airlatch.sthfun.app",
                "supportUrl": "https://airlatch.sthfun.app/support",
                "privacyPolicyUrl": "https://airlatch.sthfun.app/privacy",
                "whatsNew": {
                    "1.0.1": "Added Need the Mac App guidance card.",
                },
            },
            "zh-Hant": {
                "name": "AirLatch",
                "subtitle": "Mac Bluetooth Companion",
                "promotionalText": "Local Bluetooth Mac lock and unlock companion.",
                "keywords": "mac,lock,ble",
                "description": "Install AirLatch on your Mac from airlatch.sthfun.app.",
                "marketingUrl": "https://airlatch.sthfun.app",
                "supportUrl": "https://airlatch.sthfun.app/support",
                "privacyPolicyUrl": "https://airlatch.sthfun.app/privacy",
                "whatsNew": {
                    "1.0.1": "Added Need the Mac App onboarding card.",
                },
            },
        },
    }


class FakeASCClient:
    """In-memory mock of App Store Connect v1 endpoints for unit tests."""

    def __init__(
        self,
        tamper_readback: bool = False,
        seed_review_detail: dict[str, Any] | None = None,
        tamper_review_readback: bool = False,
    ) -> None:
        self.tamper_readback = tamper_readback
        self.tamper_review_readback = tamper_review_readback
        self.review_detail: dict[str, Any] | None = copy.deepcopy(seed_review_detail)
        self.writes: list[tuple[str, str, dict[str, Any] | None]] = []
        self._next_id = 100
        self.app_infos: list[dict[str, Any]] = [
            {
                "id": "info-live",
                "type": "appInfos",
                "attributes": {"appStoreState": "READY_FOR_SALE"},
            },
            {
                "id": "info-draft",
                "type": "appInfos",
                "attributes": {"appStoreState": "PREPARE_FOR_SUBMISSION"},
            },
        ]
        self.info_locs: dict[str, list[dict[str, Any]]] = {
            "info-live": [
                {
                    "id": "iloc-live-en",
                    "type": "appInfoLocalizations",
                    "attributes": {"locale": "en-US", "name": "AirLatch", "subtitle": "Old Live"},
                }
            ],
            "info-draft": [
                {
                    "id": "iloc-draft-en",
                    "type": "appInfoLocalizations",
                    "attributes": {
                        "locale": "en-US",
                        "name": "AirLatch",
                        "subtitle": "Old Draft Subtitle",
                        "privacyPolicyUrl": "https://airlatch.sthfun.app/privacy",
                    },
                }
            ],
        }
        self.ver_locs: dict[str, list[dict[str, Any]]] = {
            "ver-101": [
                {
                    "id": "vloc-en",
                    "type": "appStoreVersionLocalizations",
                    "attributes": {
                        "locale": "en-US",
                        "description": "Old description",
                        "promotionalText": "Old promo",
                        "keywords": "old",
                        "marketingUrl": "https://airlatch.sthfun.app",
                        "supportUrl": "https://airlatch.sthfun.app/support",
                        "whatsNew": "",
                    },
                }
            ]
        }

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
                        "attributes": {"name": "AirLatch", "bundleId": "app.sthfun.airlatch.ios"},
                    }
                }
            if path_or_url.startswith("/apps/6840903618/appStoreVersions"):
                if "filter%5BversionString%5D=1.0.1" in path_or_url:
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
                return {"data": []}
            if path_or_url.startswith("/apps/6840903618/appInfos"):
                return {"data": self.app_infos}
            if path_or_url.startswith("/appInfos/"):
                info_id = path_or_url.split("/")[2]
                return {"data": self.info_locs.get(info_id, [])}
            if path_or_url.startswith("/appStoreVersions/"):
                ver_id = path_or_url.split("/")[2]
                if path_or_url.endswith("/appStoreReviewDetail"):
                    return {"data": copy.deepcopy(self.review_detail)}
                return {"data": self.ver_locs.get(ver_id, [])}
            raise AssertionError(f"Unexpected GET path: {path_or_url}")

        self.writes.append((verb, path_or_url, copy.deepcopy(payload)))
        assert payload is not None
        data = payload["data"]
        attrs = dict(data["attributes"])

        if verb == "POST" and path_or_url == "/appInfoLocalizations":
            info_id = data["relationships"]["appInfo"]["data"]["id"]
            self._next_id += 1
            item = {"id": f"iloc-{self._next_id}", "type": "appInfoLocalizations", "attributes": attrs}
            self.info_locs.setdefault(info_id, []).append(item)
            return {"data": item}

        if verb == "POST" and path_or_url == "/appStoreVersionLocalizations":
            ver_id = data["relationships"]["appStoreVersion"]["data"]["id"]
            self._next_id += 1
            item = {
                "id": f"vloc-{self._next_id}",
                "type": "appStoreVersionLocalizations",
                "attributes": attrs,
            }
            self.ver_locs.setdefault(ver_id, []).append(item)
            return {"data": item}

        if verb == "PATCH" and path_or_url.startswith("/appInfoLocalizations/"):
            target_id = path_or_url.split("/")[-1]
            for items in self.info_locs.values():
                for item in items:
                    if item["id"] == target_id:
                        item["attributes"].update(attrs)
                        return {"data": item}
            raise AssertionError(f"Unknown appInfoLocalization id: {target_id}")

        if verb == "PATCH" and path_or_url.startswith("/appStoreVersionLocalizations/"):
            target_id = path_or_url.split("/")[-1]
            for items in self.ver_locs.values():
                for item in items:
                    if item["id"] == target_id:
                        if self.tamper_readback and "whatsNew" in attrs:
                            attrs = dict(attrs)
                            attrs["whatsNew"] = "TAMPERED"
                        item["attributes"].update(attrs)
                        return {"data": item}
            raise AssertionError(f"Unknown appStoreVersionLocalization id: {target_id}")

        if verb == "POST" and path_or_url == "/appStoreReviewDetails":
            self._next_id += 1
            item = {
                "id": f"rev-{self._next_id}",
                "type": "appStoreReviewDetails",
                "attributes": attrs,
            }
            if self.tamper_review_readback and "notes" in attrs:
                item["attributes"] = dict(attrs)
                item["attributes"]["notes"] = "TAMPERED"
            self.review_detail = item
            return {"data": copy.deepcopy(item)}

        if verb == "PATCH" and path_or_url.startswith("/appStoreReviewDetails/"):
            target_id = path_or_url.split("/")[-1]
            assert self.review_detail is not None and self.review_detail["id"] == target_id
            if self.tamper_review_readback and "notes" in attrs:
                attrs = dict(attrs)
                attrs["notes"] = "TAMPERED"
            self.review_detail["attributes"].update(attrs)
            return {"data": copy.deepcopy(self.review_detail)}

        raise AssertionError(f"Unexpected write: {verb} {path_or_url}")

    def get_optional(self, path: str) -> dict[str, Any] | None:
        resp = self.request("GET", path)
        data = resp.get("data")
        return data if isinstance(data, dict) else None

    def get_all(self, path: str) -> list[dict[str, Any]]:
        resp = self.request("GET", path)
        return list(resp.get("data") or [])


class ASCSyncMetadataTests(unittest.TestCase):
    def test_version_gate_requires_valid_version(self) -> None:
        self.assertEqual(asc.normalize_version("1.0.1"), "1.0.1")
        self.assertEqual(asc.normalize_version("v1.0.1"), "1.0.1")

        for bad in (None, "", "   ", "latest", "1.0.1.2"):
            with self.assertRaises(asc.SyncError):
                asc.normalize_version(bad)

        with self.assertRaises(SystemExit):
            asc.main(["--validate-only"])

    def test_validate_metadata_and_limits(self) -> None:
        sample = _make_sample_metadata()
        summary = asc.validate_metadata(sample, "1.0.1")
        self.assertIn("en-US", summary)
        self.assertIn("zh-Hant", summary)

        # Missing target version fails by default unless allow_missing_whats_new=True
        with self.assertRaises(asc.SyncError):
            asc.validate_metadata(sample, "1.0.2")
        asc.validate_metadata(sample, "1.0.2", allow_missing_whats_new=True)

        # Over-limit field fails clearly
        over_limit = copy.deepcopy(sample)
        over_limit["localizations"]["en-US"]["subtitle"] = "X" * 31
        with self.assertRaises(asc.SyncError):
            asc.validate_metadata(over_limit, "1.0.1")

    def test_gzip_base64_roundtrip(self) -> None:
        sample = _make_sample_metadata()
        encoded = asc.encode_metadata_gzip_base64(sample)
        decoded = asc.decode_metadata_gzip_base64(encoded)
        self.assertEqual(decoded, sample)

        with self.assertRaises(asc.SyncError):
            asc.decode_metadata_gzip_base64("not-valid-base64!!!")

    def test_es256_jwt_cryptographic_roundtrip(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            priv_path = tmp / "priv.p8"
            pub_path = tmp / "pub.pem"

            gen = subprocess.run(
                ["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(priv_path)],
                capture_output=True,
                check=False,
            )
            self.assertEqual(gen.returncode, 0, gen.stderr.decode("utf-8", errors="replace"))

            pub = subprocess.run(
                ["openssl", "ec", "-in", str(priv_path), "-pubout", "-out", str(pub_path)],
                capture_output=True,
                check=False,
            )
            self.assertEqual(pub.returncode, 0, pub.stderr.decode("utf-8", errors="replace"))

            token = asc.build_jwt(
                issuer_id="00000000-0000-0000-0000-000000000000",
                key_id="KEY1234567",
                private_key_pem=priv_path.read_bytes(),
                now=1_700_000_000,
                lifetime_seconds=900,
            )
            parts = token.split(".")
            self.assertEqual(len(parts), 3)

            header = json.loads(_b64url_decode(parts[0]).decode("utf-8"))
            payload = json.loads(_b64url_decode(parts[1]).decode("utf-8"))
            self.assertEqual(header, {"alg": "ES256", "kid": "KEY1234567", "typ": "JWT"})
            self.assertEqual(payload["aud"], "appstoreconnect-v1")
            self.assertEqual(payload["exp"] - payload["iat"], 900)

            raw_sig = _b64url_decode(parts[2])
            self.assertEqual(len(raw_sig), 64)

            der_sig_path = tmp / "sig.der"
            der_sig_path.write_bytes(_raw_p256_to_der(raw_sig))
            verify = subprocess.run(
                ["openssl", "dgst", "-sha256", "-verify", str(pub_path), "-signature", str(der_sig_path)],
                input=f"{parts[0]}.{parts[1]}".encode("ascii"),
                capture_output=True,
                check=False,
            )
            self.assertEqual(verify.returncode, 0, verify.stderr.decode("utf-8", errors="replace"))

    def test_sync_dry_run_apply_and_readback_verification(self) -> None:
        sample = _make_sample_metadata()

        # 1. Dry-run performs zero writes
        dry_client = FakeASCClient()
        dry_result = asc.sync_metadata(dry_client, sample, "1.0.1", apply=False)
        self.assertFalse(dry_result["applied"])
        self.assertGreater(dry_result["planned_ops"], 0)
        self.assertEqual(dry_client.writes, [])

        # 2. Apply creates missing zh-Hant, patches draft en-US (not live!), and passes read-back
        apply_client = FakeASCClient()
        apply_result = asc.sync_metadata(apply_client, sample, "1.0.1", apply=True)
        self.assertTrue(apply_result["applied"])
        self.assertTrue(apply_result["verified"])

        # Ensure draft appInfo was targeted rather than READY_FOR_SALE
        live_en = apply_client.info_locs["info-live"][0]["attributes"]["subtitle"]
        self.assertEqual(live_en, "Old Live")
        draft_locs = {x["attributes"]["locale"]: x["attributes"] for x in apply_client.info_locs["info-draft"]}
        self.assertEqual(draft_locs["en-US"]["subtitle"], "Bluetooth Mac Lock & Unlock")
        self.assertIn("zh-Hant", draft_locs)

        # Ensure a second run is completely idempotent (0 writes)
        noop_result = asc.sync_metadata(apply_client, sample, "1.0.1", apply=True)
        self.assertEqual(noop_result["planned_ops"], 0)

        # 3. Post-sync read-back mismatch triggers SyncError
        tampered_client = FakeASCClient(tamper_readback=True)
        with self.assertRaises(asc.SyncError):
            asc.sync_metadata(tampered_client, sample, "1.0.1", apply=True)

    def test_load_credentials_prefers_app_manager_env(self) -> None:
        manager_pem = b"-----BEGIN PRIVATE KEY-----\nMANAGER\n-----END PRIVATE KEY-----\n"
        upload_pem = b"-----BEGIN PRIVATE KEY-----\nUPLOAD\n-----END PRIVATE KEY-----\n"
        env = {
            "ASC_ISSUER_ID": "team-issuer-uuid",
            "ASC_KEY_ID": "DEV_UPLOAD_KEY",
            "ASC_PRIVATE_KEY_BASE64": base64.b64encode(upload_pem).decode("ascii"),
            "ASC_APP_MANAGER_KEY_ID": "APP_MGR_KEY",
            "ASC_APP_MANAGER_PRIVATE_KEY_BASE64": base64.b64encode(manager_pem).decode("ascii"),
        }
        with patch.dict(os.environ, env, clear=True):
            issuer_id, key_id, priv_pem = asc.load_credentials_from_env()
            self.assertEqual(issuer_id, "team-issuer-uuid")
            self.assertEqual(key_id, "APP_MGR_KEY")
            self.assertEqual(priv_pem, manager_pem)

    def test_validate_review_detail_notes_and_limits(self) -> None:
        sample = _make_sample_metadata()
        sample["reviewDetail"] = {
            "demoAccountRequired": False,
            "notes": {"1.0.1": "Install free Mac companion from https://airlatch.sthfun.app."},
        }
        asc.validate_metadata(sample, "1.0.1")

        # Plain string notes is also accepted
        plain = copy.deepcopy(sample)
        plain["reviewDetail"]["notes"] = "No login required."
        asc.validate_metadata(plain, "1.0.1")

        # Missing target version inside per-version notes dict fails
        with self.assertRaises(asc.SyncError):
            asc.validate_metadata(sample, "1.0.2", allow_missing_whats_new=True)

        # Notes exceeding 4000 characters fails
        too_long = copy.deepcopy(sample)
        too_long["reviewDetail"]["notes"]["1.0.1"] = "N" * 4001
        with self.assertRaises(asc.SyncError):
            asc.validate_metadata(too_long, "1.0.1")

        # Non-boolean demoAccountRequired fails
        bad_bool = copy.deepcopy(sample)
        bad_bool["reviewDetail"]["demoAccountRequired"] = "false"
        with self.assertRaises(asc.SyncError):
            asc.validate_metadata(bad_bool, "1.0.1")

    def test_sync_review_detail_create_patch_idempotent_and_verify(self) -> None:
        sample = _make_sample_metadata()
        sample["reviewDetail"] = {
            "demoAccountRequired": False,
            "notes": {
                "1.0.1": "Mac companion app at https://airlatch.sthfun.app. No sign-in needed.",
            },
        }

        # 1. Dry-run when reviewDetail is absent on ASC performs zero writes
        dry_client = FakeASCClient(seed_review_detail=None)
        dry_res = asc.sync_metadata(dry_client, sample, "1.0.1", apply=False)
        self.assertFalse(dry_res["applied"])
        self.assertEqual(dry_client.writes, [])

        # 2. Apply creates missing appStoreReviewDetail
        create_client = FakeASCClient(seed_review_detail=None)
        create_res = asc.sync_metadata(create_client, sample, "1.0.1", apply=True)
        self.assertTrue(create_res["verified"])
        self.assertIsNotNone(create_client.review_detail)
        assert create_client.review_detail is not None
        self.assertEqual(
            create_client.review_detail["attributes"]["notes"],
            sample["reviewDetail"]["notes"]["1.0.1"],
        )
        self.assertFalse(create_client.review_detail["attributes"]["demoAccountRequired"])

        # 3. Apply patches notes/demoAccountRequired while preserving existing contact info
        existing = {
            "id": "rev-existing",
            "type": "appStoreReviewDetails",
            "attributes": {
                "contactFirstName": "Alex",
                "contactLastName": "Chen",
                "contactEmail": "alex@sthfun.app",
                "contactPhone": "+15550001234",
                "demoAccountRequired": True,
                "notes": "Old 1.0.0 review note.",
            },
        }
        patch_client = FakeASCClient(seed_review_detail=existing)
        patch_res = asc.sync_metadata(patch_client, sample, "1.0.1", apply=True)
        self.assertTrue(patch_res["verified"])
        assert patch_client.review_detail is not None
        attrs = patch_client.review_detail["attributes"]
        self.assertEqual(attrs["contactEmail"], "alex@sthfun.app")
        self.assertEqual(attrs["contactPhone"], "+15550001234")
        self.assertFalse(attrs["demoAccountRequired"])
        self.assertEqual(attrs["notes"], sample["reviewDetail"]["notes"]["1.0.1"])

        # 4. Second apply is idempotent (0 writes)
        patch_client.writes.clear()
        noop_res = asc.sync_metadata(patch_client, sample, "1.0.1", apply=True)
        self.assertEqual(noop_res["planned_ops"], 0)
        self.assertEqual(patch_client.writes, [])

        # 5. Read-back mismatch raises SyncError
        tamper_client = FakeASCClient(seed_review_detail=existing, tamper_review_readback=True)
        with self.assertRaises(asc.SyncError):
            asc.sync_metadata(tamper_client, sample, "1.0.1", apply=True)


if __name__ == "__main__":
    unittest.main()
