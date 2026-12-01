#!/usr/bin/env python3
"""Sync AirLatch iOS App Store Connect metadata from local/bundled JSON."""

from __future__ import annotations

import argparse
import base64
import gzip
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Callable

SEMVER_RE = re.compile(r"^\d+\.\d+(?:\.\d+)?$")
LOCALE_RE = re.compile(r"^[A-Za-z]{2,3}(?:-[A-Za-z0-9]+)*$")

APP_INFO_FIELDS = ("name", "subtitle", "privacyPolicyUrl")
VERSION_LOC_FIELDS = (
    "description",
    "promotionalText",
    "keywords",
    "marketingUrl",
    "supportUrl",
    "whatsNew",
)

EDITABLE_APP_INFO_STATES = (
    "PREPARE_FOR_SUBMISSION",
    "DEVELOPER_REJECTED",
    "REJECTED",
    "METADATA_REJECTED",
    "WAITING_FOR_REVIEW",
    "IN_REVIEW",
    "PENDING_APPLE_RELEASE",
    "PENDING_DEVELOPER_RELEASE",
)

READONLY_STATES = {
    "READY_FOR_SALE",
    "READY_FOR_DISTRIBUTION",
    "REMOVED_FROM_SALE",
    "DEVELOPER_REMOVED_FROM_SALE",
    "REPLACED_WITH_NEW_VERSION",
}

DEFAULT_LIMITS = {
    "name": 30,
    "subtitle": 30,
    "promotionalText": 170,
    "keywords": 100,
    "description": 4000,
    "whatsNew": 4000,
    "reviewNotes": 4000,
}

REVIEW_DETAIL_STR_FIELDS = (
    "contactFirstName",
    "contactLastName",
    "contactPhone",
    "contactEmail",
    "demoAccountName",
    "demoAccountPassword",
    "notes",
)
REVIEW_DETAIL_BOOL_FIELDS = ("demoAccountRequired",)

BASE_URL = "https://api.appstoreconnect.apple.com/v1"


class SyncError(RuntimeError):
    """Raised when metadata validation or App Store Connect API calls fail."""


def normalize_version(raw: str | None) -> str:
    """Validate and normalize an App Store Connect version string (X.Y or X.Y.Z)."""
    cleaned = str(raw or "").strip()
    if cleaned.lower().startswith("v"):
        cleaned = cleaned[1:].strip()
    if not SEMVER_RE.fullmatch(cleaned):
        raise SyncError(
            f"Refusing to run without a valid --version (got {raw!r}; expected e.g. 1.0.1)."
        )
    return cleaned


def _normalize_text(value: Any) -> str:
    if value is None:
        return ""
    return str(value).replace("\r\n", "\n")


def encode_metadata_gzip_base64(data: dict[str, Any]) -> str:
    """Serialize metadata dict to compact UTF-8 JSON, gzip it, and base64-encode it."""
    raw_json = json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    compressed = gzip.compress(raw_json, compresslevel=9)
    return base64.b64encode(compressed).decode("ascii")


def decode_metadata_gzip_base64(encoded: str) -> dict[str, Any]:
    """Decode base64-encoded gzip JSON metadata payload."""
    cleaned = "".join(str(encoded or "").split())
    if not cleaned:
        raise SyncError("Empty metadata gzip-base64 payload.")
    try:
        compressed = base64.b64decode(cleaned, validate=True)
        raw_bytes = gzip.decompress(compressed)
        parsed = json.loads(raw_bytes.decode("utf-8"))
    except Exception as exc:  # noqa: BLE001
        raise SyncError(f"Failed to decode metadata gzip-base64 payload: {exc}") from exc
    if not isinstance(parsed, dict):
        raise SyncError("Decoded metadata payload must be a JSON object.")
    return parsed


def load_metadata(
    metadata_path: str | None = None,
    metadata_gzip_base64: str | None = None,
) -> dict[str, Any]:
    """Load metadata JSON either from a gzip+base64 payload or a JSON file."""
    b64_payload = (
        metadata_gzip_base64
        if metadata_gzip_base64
        else os.environ.get("ASC_PAYLOAD_GZIP_BASE64", "").strip()
    )
    if b64_payload and not metadata_path:
        return decode_metadata_gzip_base64(b64_payload)

    path = Path(metadata_path or "packaging/appstore/metadata.local.json")
    if not path.is_file():
        raise SyncError(f"Metadata JSON file not found: {path}")
    try:
        parsed = json.loads(path.read_text(encoding="utf-8"))
    except Exception as exc:  # noqa: BLE001
        raise SyncError(f"Invalid JSON in {path}: {exc}") from exc
    if not isinstance(parsed, dict):
        raise SyncError(f"Expected top-level JSON object in {path}.")
    return parsed


def _resolve_locale_field(
    loc_data: dict[str, Any],
    app_data: dict[str, Any],
    field: str,
) -> str:
    if field in loc_data and loc_data[field] is not None:
        return _normalize_text(loc_data[field])
    if field in app_data and app_data[field] is not None:
        return _normalize_text(app_data[field])
    return ""


def _resolve_limits(data: dict[str, Any]) -> dict[str, int]:
    raw_limits = data.get("limits")
    limits = dict(DEFAULT_LIMITS)
    if raw_limits is not None:
        if not isinstance(raw_limits, dict):
            raise SyncError("Metadata 'limits' must be an object when present.")
        for key, value in raw_limits.items():
            if isinstance(value, int) and not isinstance(value, bool) and value > 0:
                limits[key] = value
    return limits


def resolve_review_detail(
    data: dict[str, Any],
    version: str,
    limits: dict[str, int] | None = None,
    errors: list[str] | None = None,
) -> dict[str, Any] | None:
    """Validate and resolve optional appStoreReviewDetail attributes for a version."""
    raw = data.get("reviewDetail")
    if raw is None:
        return None

    normalized_version = normalize_version(version)
    limit_map = limits or DEFAULT_LIMITS
    local_errors: list[str] = [] if errors is None else errors

    if not isinstance(raw, dict):
        local_errors.append("Metadata 'reviewDetail' must be an object when present.")
        if errors is None:
            raise SyncError("Metadata validation failed:\n- " + "\n- ".join(local_errors))
        return None

    resolved: dict[str, Any] = {}

    for bool_field in REVIEW_DETAIL_BOOL_FIELDS:
        if bool_field in raw and raw[bool_field] is not None:
            val = raw[bool_field]
            if not isinstance(val, bool):
                local_errors.append(f"reviewDetail.{bool_field}: must be a boolean")
            else:
                resolved[bool_field] = val

    for str_field in REVIEW_DETAIL_STR_FIELDS:
        if str_field == "notes":
            continue
        if str_field in raw and raw[str_field] is not None:
            val = raw[str_field]
            if not isinstance(val, str):
                local_errors.append(f"reviewDetail.{str_field}: must be a string")
            else:
                resolved[str_field] = _normalize_text(val).strip()

    if "notes" in raw and raw["notes"] is not None:
        raw_notes = raw["notes"]
        max_notes_len = limit_map.get("reviewNotes", DEFAULT_LIMITS["reviewNotes"])
        if isinstance(raw_notes, dict):
            ver_note = raw_notes.get(normalized_version)
            if ver_note is None:
                local_errors.append(
                    f"reviewDetail.notes['{normalized_version}']: missing entry for version {normalized_version}"
                )
            elif not isinstance(ver_note, str):
                local_errors.append(
                    f"reviewDetail.notes['{normalized_version}']: value must be a string"
                )
            else:
                cleaned_note = _normalize_text(ver_note).strip()
                if not cleaned_note:
                    local_errors.append(
                        f"reviewDetail.notes['{normalized_version}']: review notes cannot be empty"
                    )
                elif len(cleaned_note) > max_notes_len:
                    local_errors.append(
                        f"reviewDetail.notes['{normalized_version}']: "
                        f"length {len(cleaned_note)} exceeds {max_notes_len}"
                    )
                else:
                    resolved["notes"] = cleaned_note
        elif isinstance(raw_notes, str):
            cleaned_note = _normalize_text(raw_notes).strip()
            if not cleaned_note:
                local_errors.append("reviewDetail.notes: review notes cannot be empty")
            elif len(cleaned_note) > max_notes_len:
                local_errors.append(
                    f"reviewDetail.notes: length {len(cleaned_note)} exceeds {max_notes_len}"
                )
            else:
                resolved["notes"] = cleaned_note
        else:
            local_errors.append(
                "reviewDetail.notes: must be a string or an object mapping version -> string"
            )

    if resolved.get("demoAccountRequired") is True:
        for cred_field in ("demoAccountName", "demoAccountPassword"):
            if cred_field in resolved and not resolved[cred_field]:
                local_errors.append(
                    f"reviewDetail.{cred_field}: cannot be empty when demoAccountRequired is true"
                )

    if errors is None and local_errors:
        raise SyncError("Metadata validation failed:\n- " + "\n- ".join(local_errors))

    return resolved or None


def validate_metadata(
    data: dict[str, Any],
    version: str,
    allow_missing_whats_new: bool = False,
) -> dict[str, dict[str, str]]:
    """Validate metadata schema, field limits, and per-version whatsNew notes.

    Returns normalized per-locale summaries: {locale: summary_string}.
    """
    normalized_version = normalize_version(version)

    app_data = data.get("app")
    if not isinstance(app_data, dict):
        raise SyncError("Metadata must include an 'app' object.")
    app_store_id = str(app_data.get("appStoreId") or "").strip()
    bundle_id = str(app_data.get("bundleId") or "").strip()
    if not app_store_id and not bundle_id:
        raise SyncError("Metadata 'app' must include 'appStoreId' or 'bundleId'.")

    limits = _resolve_limits(data)

    localizations = data.get("localizations")
    if not isinstance(localizations, dict) or not localizations:
        raise SyncError("Metadata must include a non-empty 'localizations' object.")

    errors: list[str] = []
    summaries: dict[str, dict[str, str]] = {}

    for locale, loc_data in localizations.items():
        if not isinstance(locale, str) or not LOCALE_RE.fullmatch(locale):
            errors.append(f"Invalid locale key: {locale!r}")
            continue
        if not isinstance(loc_data, dict):
            errors.append(f"{locale}: localization entry must be an object")
            continue

        resolved_name = _resolve_locale_field(loc_data, app_data, "name")
        if not resolved_name:
            errors.append(f"{locale}.name: required and cannot be empty")

        for field in ("name", "subtitle", "promotionalText", "keywords", "description"):
            value = _resolve_locale_field(loc_data, app_data, field)
            max_len = limits[field]
            if len(value) > max_len:
                errors.append(f"{locale}.{field}: length {len(value)} exceeds {max_len}")

        whats_new_map = loc_data.get("whatsNew")
        if not isinstance(whats_new_map, dict):
            errors.append(
                f"{locale}.whatsNew: must be an object mapping version -> string "
                f"(missing entry for {normalized_version})"
            )
            whats_new_text = ""
        else:
            raw_whats_new = whats_new_map.get(normalized_version)
            if raw_whats_new is None:
                if not allow_missing_whats_new:
                    errors.append(
                        f"{locale}.whatsNew['{normalized_version}']: missing entry for version {normalized_version}"
                    )
                whats_new_text = ""
            elif not isinstance(raw_whats_new, str):
                errors.append(
                    f"{locale}.whatsNew['{normalized_version}']: value must be a string"
                )
                whats_new_text = ""
            else:
                whats_new_text = _normalize_text(raw_whats_new).strip()
                if not whats_new_text and not allow_missing_whats_new:
                    errors.append(
                        f"{locale}.whatsNew['{normalized_version}']: release notes cannot be empty"
                    )
                if len(whats_new_text) > limits["whatsNew"]:
                    errors.append(
                        f"{locale}.whatsNew['{normalized_version}']: "
                        f"length {len(whats_new_text)} exceeds {limits['whatsNew']}"
                    )

        summaries[locale] = {
            "name": f"{len(resolved_name)}/{limits['name']}",
            "subtitle": f"{len(_resolve_locale_field(loc_data, app_data, 'subtitle'))}/{limits['subtitle']}",
            "promotionalText": (
                f"{len(_resolve_locale_field(loc_data, app_data, 'promotionalText'))}/{limits['promotionalText']}"
            ),
            "keywords": f"{len(_resolve_locale_field(loc_data, app_data, 'keywords'))}/{limits['keywords']}",
            "description": f"{len(_resolve_locale_field(loc_data, app_data, 'description'))}/{limits['description']}",
            "whatsNew": f"{len(whats_new_text)}/{limits['whatsNew']}",
        }

    resolve_review_detail(data, normalized_version, limits=limits, errors=errors)

    if errors:
        raise SyncError("Metadata validation failed:\n- " + "\n- ".join(errors))

    return summaries


def _b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _read_der_length(buf: bytes, idx: int) -> tuple[int, int]:
    if idx >= len(buf):
        raise SyncError("Truncated DER signature while reading length.")
    first = buf[idx]
    idx += 1
    if first < 0x80:
        return first, idx
    num_bytes = first & 0x7F
    if num_bytes == 0 or idx + num_bytes > len(buf):
        raise SyncError("Invalid DER length encoding in ECDSA signature.")
    length = int.from_bytes(buf[idx : idx + num_bytes], "big")
    return length, idx + num_bytes


def der_signature_to_raw_p256(der_bytes: bytes) -> bytes:
    """Convert an ASN.1 DER-encoded ECDSA P-256 signature to 64-byte IEEE P1363 (r || s)."""
    if len(der_bytes) < 8 or der_bytes[0] != 0x30:
        raise SyncError("Invalid DER ECDSA signature: missing SEQUENCE tag.")
    seq_len, idx = _read_der_length(der_bytes, 1)
    if idx + seq_len != len(der_bytes):
        raise SyncError("Invalid DER ECDSA signature: trailing or truncated bytes.")

    coords: list[bytes] = []
    for _ in range(2):
        if idx >= len(der_bytes) or der_bytes[idx] != 0x02:
            raise SyncError("Invalid DER ECDSA signature: missing INTEGER tag.")
        int_len, idx = _read_der_length(der_bytes, idx + 1)
        if int_len <= 0 or idx + int_len > len(der_bytes):
            raise SyncError("Invalid DER ECDSA signature: invalid INTEGER length.")
        raw_int = der_bytes[idx : idx + int_len].lstrip(b"\x00")
        idx += int_len
        if len(raw_int) > 32:
            raise SyncError("Invalid DER ECDSA signature: coordinate exceeds 32 bytes.")
        coords.append(raw_int.rjust(32, b"\x00"))

    if idx != len(der_bytes):
        raise SyncError("Invalid DER ECDSA signature: unexpected extra elements.")

    return coords[0] + coords[1]


def build_jwt(
    issuer_id: str,
    key_id: str,
    private_key_pem: bytes,
    now: int | None = None,
    lifetime_seconds: int = 900,
) -> str:
    """Build an ES256 App Store Connect API JWT signed with openssl."""
    issued_at = int(time.time()) if now is None else int(now)
    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    payload = {
        "iss": issuer_id,
        "iat": issued_at,
        "exp": issued_at + lifetime_seconds,
        "aud": "appstoreconnect-v1",
    }
    signing_input = (
        f"{_b64url(json.dumps(header, separators=(',', ':')).encode('utf-8'))}."
        f"{_b64url(json.dumps(payload, separators=(',', ':')).encode('utf-8'))}"
    )

    with tempfile.TemporaryDirectory() as tmpdir:
        key_path = Path(tmpdir) / "AuthKey.p8"
        key_path.write_bytes(private_key_pem)
        os.chmod(key_path, 0o600)
        proc = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", str(key_path)],
            input=signing_input.encode("ascii"),
            capture_output=True,
            check=False,
        )
        if proc.returncode != 0:
            stderr = proc.stderr.decode("utf-8", errors="replace").strip()
            raise SyncError(f"openssl ES256 signing failed: {stderr}")

    raw_sig = der_signature_to_raw_p256(proc.stdout)
    return f"{signing_input}.{_b64url(raw_sig)}"


def _decode_private_key_from_env() -> bytes:
    raw_b64 = (
        os.environ.get("ASC_APP_MANAGER_PRIVATE_KEY_BASE64")
        or os.environ.get("ASC_PRIVATE_KEY_BASE64")
        or ""
    ).strip()
    if raw_b64:
        if "-----BEGIN" in raw_b64:
            return raw_b64.encode("utf-8")
        cleaned = "".join(raw_b64.split())
        try:
            decoded = base64.b64decode(cleaned, validate=True)
        except Exception as exc:  # noqa: BLE001
            raise SyncError(f"Invalid base64 in ASC private key secret: {exc}") from exc
        if b"-----BEGIN" not in decoded:
            raise SyncError("Decoded ASC private key secret does not look like a PEM .p8 file.")
        return decoded

    key_path = os.environ.get("ASC_PRIVATE_KEY_PATH", "").strip()
    if key_path:
        path = Path(key_path)
        if not path.is_file():
            raise SyncError(f"ASC_PRIVATE_KEY_PATH does not exist: {path}")
        return path.read_bytes()

    raise SyncError(
        "Missing ASC private key: set ASC_APP_MANAGER_PRIVATE_KEY_BASE64 or ASC_PRIVATE_KEY_BASE64 "
        "(or ASC_PRIVATE_KEY_PATH for local runs)."
    )


def load_credentials_from_env() -> tuple[str, str, bytes]:
    """Load App Store Connect API credentials from environment variables."""
    issuer_id = (
        os.environ.get("ASC_APP_MANAGER_ISSUER_ID")
        or os.environ.get("ASC_ISSUER_ID")
        or ""
    ).strip()
    key_id = (
        os.environ.get("ASC_APP_MANAGER_KEY_ID")
        or os.environ.get("ASC_KEY_ID")
        or ""
    ).strip()

    missing: list[str] = []
    if not issuer_id:
        missing.append("ASC_ISSUER_ID (or ASC_APP_MANAGER_ISSUER_ID)")
    if not key_id:
        missing.append("ASC_APP_MANAGER_KEY_ID (or ASC_KEY_ID)")
    if missing:
        raise SyncError("Missing App Store Connect credential(s): " + ", ".join(missing))

    private_key_pem = _decode_private_key_from_env()
    return issuer_id, key_id, private_key_pem


class ASCClient:
    """Minimal App Store Connect v1 REST client using stdlib urllib."""

    def __init__(
        self,
        token_provider: Callable[[], str],
        base_url: str = BASE_URL,
    ) -> None:
        self._token_provider = token_provider
        self._base_url = base_url.rstrip("/")

    def _perform_request(
        self,
        method: str,
        path_or_url: str,
        payload: dict[str, Any] | None = None,
        allow_not_found: bool = False,
    ) -> dict[str, Any] | None:
        url = (
            path_or_url
            if path_or_url.startswith("http://") or path_or_url.startswith("https://")
            else f"{self._base_url}/{path_or_url.lstrip('/')}"
        )
        body = (
            json.dumps(payload, ensure_ascii=False).encode("utf-8")
            if payload is not None
            else None
        )
        headers = {
            "Authorization": f"Bearer {self._token_provider()}",
            "Accept": "application/json",
        }
        if body is not None:
            headers["Content-Type"] = "application/json"

        req = urllib.request.Request(url, data=body, headers=headers, method=method.upper())
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                raw = resp.read().decode("utf-8")
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as exc:
            if allow_not_found and exc.code == 404:
                return None
            err_body = exc.read().decode("utf-8", errors="replace")
            raise SyncError(
                _format_http_error(method.upper(), url, exc.code, err_body)
            ) from exc
        except urllib.error.URLError as exc:
            raise SyncError(f"Network error calling {method.upper()} {url}: {exc}") from exc

    def request(
        self,
        method: str,
        path_or_url: str,
        payload: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        resp = self._perform_request(method, path_or_url, payload, allow_not_found=False)
        return resp if resp is not None else {}

    def get_optional_response(self, path: str) -> dict[str, Any] | None:
        return self._perform_request("GET", path, allow_not_found=True)

    def get_optional(self, path: str) -> dict[str, Any] | None:
        resp = self.get_optional_response(path)
        if resp is None:
            return None
        data = resp.get("data")
        return data if isinstance(data, dict) else None

    def get_all(self, path: str) -> list[dict[str, Any]]:
        items: list[dict[str, Any]] = []
        next_url: str | None = path
        while next_url:
            resp = self.request("GET", next_url)
            chunk = resp.get("data")
            if isinstance(chunk, list):
                items.extend(chunk)
            elif isinstance(chunk, dict):
                items.append(chunk)
            links = resp.get("links") or {}
            next_url = links.get("next") if isinstance(links, dict) else None
        return items


def _format_http_error(method: str, url: str, status: int, body: str) -> str:
    detail = body.strip()
    try:
        parsed = json.loads(body)
        errs = parsed.get("errors")
        if isinstance(errs, list) and errs:
            detail = "; ".join(
                f"{e.get('code', '')}: {e.get('title', '')} — {e.get('detail', '')}".strip(" :")
                for e in errs
                if isinstance(e, dict)
            )
    except Exception:  # noqa: BLE001
        pass

    hint = ""
    if status == 401:
        hint = (
            " Hint: verify ASC_ISSUER_ID, Key ID, and .p8 private key match an active App Store Connect API key."
        )
    elif status == 403:
        hint = (
            " Hint: this API key likely lacks permission to edit App Store metadata "
            "(role must be App Manager or Admin). Verify your App Manager key in "
            "ASC_APP_MANAGER_KEY_ID and ASC_APP_MANAGER_PRIVATE_KEY_BASE64."
        )
    return f"App Store Connect API {method} {url} failed with HTTP {status}: {detail}.{hint}"


def _resolve_app(client: Any, app_data: dict[str, Any]) -> dict[str, Any]:
    app_store_id = str(app_data.get("appStoreId") or "").strip()
    bundle_id = str(app_data.get("bundleId") or "").strip()

    if app_store_id:
        resp = client.request("GET", f"/apps/{urllib.parse.quote(app_store_id)}")
        item = resp.get("data")
        if isinstance(item, dict):
            return item
        raise SyncError(f"App not found for appStoreId={app_store_id}.")

    query = urllib.parse.urlencode({"filter[bundleId]": bundle_id, "limit": 5})
    items = client.get_all(f"/apps?{query}")
    if not items:
        raise SyncError(f"App not found for bundleId={bundle_id}.")
    return items[0]


def _resolve_ios_version(client: Any, app_id: str, version: str) -> dict[str, Any]:
    query = urllib.parse.urlencode(
        {"filter[platform]": "IOS", "filter[versionString]": version, "limit": 10}
    )
    matches = client.get_all(f"/apps/{app_id}/appStoreVersions?{query}")
    if matches:
        return matches[0]

    all_versions = client.get_all(
        f"/apps/{app_id}/appStoreVersions?filter[platform]=IOS&limit=20"
    )
    existing = ", ".join(
        f"{v.get('attributes', {}).get('versionString', '?')} "
        f"({v.get('attributes', {}).get('appStoreState') or v.get('attributes', {}).get('appVersionState') or '?'})"
        for v in all_versions
    )
    raise SyncError(
        f"iOS App Store version '{version}' does not exist in App Store Connect yet. "
        f"Create version '{version}' in App Store Connect first. "
        f"Existing iOS versions: [{existing or 'none'}]."
    )


def _app_info_state(item: dict[str, Any]) -> str:
    attrs = item.get("attributes") or {}
    return str(attrs.get("appStoreState") or attrs.get("state") or "")


def select_editable_app_info(app_infos: list[dict[str, Any]]) -> dict[str, Any]:
    """Select the most editable appInfo record, preferring non-live draft states."""
    if not app_infos:
        raise SyncError("No appInfos found for this app in App Store Connect.")

    priority = {state: idx for idx, state in enumerate(EDITABLE_APP_INFO_STATES)}
    ranked = sorted(
        app_infos,
        key=lambda item: priority.get(_app_info_state(item), len(EDITABLE_APP_INFO_STATES)),
    )
    return ranked[0]


def _desired_app_info_attrs(loc_data: dict[str, Any], app_data: dict[str, Any]) -> dict[str, str]:
    attrs: dict[str, str] = {}
    for field in APP_INFO_FIELDS:
        attrs[field] = _resolve_locale_field(loc_data, app_data, field)
    return attrs


def _desired_version_attrs(
    loc_data: dict[str, Any],
    app_data: dict[str, Any],
    version: str,
    allow_missing_whats_new: bool,
) -> dict[str, str]:
    attrs: dict[str, str] = {}
    for field in ("description", "promotionalText", "keywords", "marketingUrl", "supportUrl"):
        attrs[field] = _resolve_locale_field(loc_data, app_data, field)

    whats_new_map = loc_data.get("whatsNew") or {}
    whats_new_val = _normalize_text(whats_new_map.get(version) or "").strip()
    if whats_new_val or not allow_missing_whats_new:
        attrs["whatsNew"] = whats_new_val
    return attrs


def _compute_field_diff(
    desired: dict[str, str],
    remote_attrs: dict[str, Any],
    omit_empty_keys: tuple[str, ...] = (),
) -> dict[str, tuple[str, str]]:
    changes: dict[str, tuple[str, str]] = {}
    for key, want in desired.items():
        if not want and key in omit_empty_keys:
            continue
        have = _normalize_text(remote_attrs.get(key))
        if have != want:
            changes[key] = (have, want)
    return changes


def _preview(value: Any, limit: int = 72) -> str:
    if isinstance(value, bool) or value is None:
        return repr(value)
    single = str(value).replace("\n", "\\n")
    if len(single) <= limit:
        return repr(single)
    return repr(single[: limit - 3] + "...")


def _compute_review_detail_diff(
    desired: dict[str, Any],
    remote_attrs: dict[str, Any],
) -> dict[str, tuple[Any, Any]]:
    changes: dict[str, tuple[Any, Any]] = {}
    for key, want in desired.items():
        if isinstance(want, bool):
            have = remote_attrs.get(key)
            if have is not want:
                changes[key] = (have, want)
        else:
            have = _normalize_text(remote_attrs.get(key)).strip()
            if have != want:
                changes[key] = (have, want)
    return changes


def _fetch_review_detail(client: Any, ver_id: str) -> dict[str, Any] | None:
    path = f"/appStoreVersions/{ver_id}/appStoreReviewDetail"
    if hasattr(client, "get_optional"):
        return client.get_optional(path)
    resp = client.request("GET", path)
    data = resp.get("data")
    return data if isinstance(data, dict) else None


def _index_by_locale(items: list[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    indexed: dict[str, dict[str, Any]] = {}
    for item in items:
        locale = str((item.get("attributes") or {}).get("locale") or "").strip()
        if locale:
            indexed[locale] = item
    return indexed


def sync_metadata(
    client: Any,
    data: dict[str, Any],
    version: str,
    apply: bool = False,
    allow_missing_whats_new: bool = False,
) -> dict[str, Any]:
    """Plan, optionally apply, and verify metadata sync against App Store Connect."""
    normalized_version = normalize_version(version)
    summaries = validate_metadata(
        data, normalized_version, allow_missing_whats_new=allow_missing_whats_new
    )
    limits = _resolve_limits(data)
    desired_review = resolve_review_detail(data, normalized_version, limits=limits)

    app_data = data["app"]
    app_item = _resolve_app(client, app_data)
    app_id = str(app_item["id"])
    app_name = (app_item.get("attributes") or {}).get("name") or app_data.get("name") or app_id

    ver_item = _resolve_ios_version(client, app_id, normalized_version)
    ver_id = str(ver_item["id"])
    ver_attrs = ver_item.get("attributes") or {}
    ver_state = str(
        ver_attrs.get("appStoreState") or ver_attrs.get("appVersionState") or "UNKNOWN"
    )

    app_infos = client.get_all(f"/apps/{app_id}/appInfos?limit=10")
    app_info_item = select_editable_app_info(app_infos)
    app_info_id = str(app_info_item["id"])
    app_info_state = _app_info_state(app_info_item) or "UNKNOWN"

    print(
        f"Target App: {app_name} (id={app_id}) | "
        f"iOS Version: {normalized_version} (id={ver_id}, state={ver_state}) | "
        f"AppInfo: id={app_info_id}, state={app_info_state}"
    )

    remote_info_locs = _index_by_locale(
        client.get_all(f"/appInfos/{app_info_id}/appInfoLocalizations?limit=50")
    )
    remote_ver_locs = _index_by_locale(
        client.get_all(f"/appStoreVersions/{ver_id}/appStoreVersionLocalizations?limit=50")
    )

    localizations = data["localizations"]
    planned_ops = 0

    for locale, loc_data in localizations.items():
        desired_info = _desired_app_info_attrs(loc_data, app_data)
        desired_ver = _desired_version_attrs(
            loc_data, app_data, normalized_version, allow_missing_whats_new
        )

        # 1. appInfoLocalizations
        existing_info = remote_info_locs.get(locale)
        if existing_info is None:
            planned_ops += 1
            print(f"[CREATE] {locale} appInfoLocalizations ({summaries[locale]['subtitle']})")
            if apply:
                if app_info_state in READONLY_STATES:
                    raise SyncError(
                        f"Cannot create appInfoLocalization for {locale}: appInfo state is {app_info_state}."
                    )
                post_attrs = {"locale": locale, "name": desired_info["name"]}
                for opt in ("subtitle", "privacyPolicyUrl"):
                    if desired_info[opt]:
                        post_attrs[opt] = desired_info[opt]
                client.request(
                    "POST",
                    "/appInfoLocalizations",
                    {
                        "data": {
                            "type": "appInfoLocalizations",
                            "attributes": post_attrs,
                            "relationships": {
                                "appInfo": {
                                    "data": {"type": "appInfos", "id": app_info_id}
                                }
                            },
                        }
                    },
                )
        else:
            info_diff = _compute_field_diff(
                desired_info,
                existing_info.get("attributes") or {},
                omit_empty_keys=("subtitle", "privacyPolicyUrl"),
            )
            if not info_diff:
                print(f"[UNCHANGED] {locale} appInfoLocalizations")
            else:
                planned_ops += 1
                print(
                    f"[UPDATE] {locale} appInfoLocalizations fields={list(info_diff.keys())}"
                )
                for field, (have, want) in info_diff.items():
                    print(f"  - {field}: {_preview(have)} -> {_preview(want)}")
                if apply:
                    if app_info_state in READONLY_STATES:
                        raise SyncError(
                            f"Cannot patch appInfoLocalizations for {locale}: appInfo state is {app_info_state}."
                        )
                    client.request(
                        "PATCH",
                        f"/appInfoLocalizations/{existing_info['id']}",
                        {
                            "data": {
                                "type": "appInfoLocalizations",
                                "id": existing_info["id"],
                                "attributes": {k: v[1] for k, v in info_diff.items()},
                            }
                        },
                    )

        # 2. appStoreVersionLocalizations
        existing_ver = remote_ver_locs.get(locale)
        omit_ver_empty = ("whatsNew",) if allow_missing_whats_new else ()
        if existing_ver is None:
            planned_ops += 1
            print(f"[CREATE] {locale} appStoreVersionLocalizations")
            if apply:
                post_attrs = {"locale": locale}
                for field, val in desired_ver.items():
                    if val or field not in omit_ver_empty:
                        post_attrs[field] = val
                client.request(
                    "POST",
                    "/appStoreVersionLocalizations",
                    {
                        "data": {
                            "type": "appStoreVersionLocalizations",
                            "attributes": post_attrs,
                            "relationships": {
                                "appStoreVersion": {
                                    "data": {"type": "appStoreVersions", "id": ver_id}
                                }
                            },
                        }
                    },
                )
        else:
            ver_diff = _compute_field_diff(
                desired_ver,
                existing_ver.get("attributes") or {},
                omit_empty_keys=omit_ver_empty,
            )
            if not ver_diff:
                print(f"[UNCHANGED] {locale} appStoreVersionLocalizations")
            else:
                planned_ops += 1
                print(
                    f"[UPDATE] {locale} appStoreVersionLocalizations fields={list(ver_diff.keys())}"
                )
                for field, (have, want) in ver_diff.items():
                    print(f"  - {field}: {_preview(have)} -> {_preview(want)}")
                if apply:
                    client.request(
                        "PATCH",
                        f"/appStoreVersionLocalizations/{existing_ver['id']}",
                        {
                            "data": {
                                "type": "appStoreVersionLocalizations",
                                "id": existing_ver["id"],
                                "attributes": {k: v[1] for k, v in ver_diff.items()},
                            }
                        },
                    )

    if desired_review is not None:
        existing_review = _fetch_review_detail(client, ver_id)
        if existing_review is None:
            planned_ops += 1
            print(f"[CREATE] appStoreReviewDetail fields={list(desired_review.keys())}")
            for field, want in desired_review.items():
                print(f"  - {field}: None -> {_preview(want)}")
            if apply:
                client.request(
                    "POST",
                    "/appStoreReviewDetails",
                    {
                        "data": {
                            "type": "appStoreReviewDetails",
                            "attributes": desired_review,
                            "relationships": {
                                "appStoreVersion": {
                                    "data": {"type": "appStoreVersions", "id": ver_id}
                                }
                            },
                        }
                    },
                )
        else:
            review_diff = _compute_review_detail_diff(
                desired_review, existing_review.get("attributes") or {}
            )
            if not review_diff:
                print("[UNCHANGED] appStoreReviewDetail")
            else:
                planned_ops += 1
                print(f"[UPDATE] appStoreReviewDetail fields={list(review_diff.keys())}")
                for field, (have, want) in review_diff.items():
                    print(f"  - {field}: {_preview(have)} -> {_preview(want)}")
                if apply:
                    client.request(
                        "PATCH",
                        f"/appStoreReviewDetails/{existing_review['id']}",
                        {
                            "data": {
                                "type": "appStoreReviewDetails",
                                "id": existing_review["id"],
                                "attributes": {k: v[1] for k, v in review_diff.items()},
                            }
                        },
                    )

    if not apply:
        print(f"Dry run complete: {planned_ops} operation(s) planned. No remote writes performed.")
        return {"applied": False, "planned_ops": planned_ops, "verified": False}

    # Mandatory read-back verification after apply
    verify_info_locs = _index_by_locale(
        client.get_all(f"/appInfos/{app_info_id}/appInfoLocalizations?limit=50")
    )
    verify_ver_locs = _index_by_locale(
        client.get_all(f"/appStoreVersions/{ver_id}/appStoreVersionLocalizations?limit=50")
    )

    mismatches: list[str] = []
    for locale, loc_data in localizations.items():
        desired_info = _desired_app_info_attrs(loc_data, app_data)
        desired_ver = _desired_version_attrs(
            loc_data, app_data, normalized_version, allow_missing_whats_new
        )

        remote_info = verify_info_locs.get(locale)
        info_status = "OK"
        if remote_info is None:
            info_status = "MISMATCH"
            mismatches.append(f"{locale} appInfoLocalizations missing after sync")
        else:
            remaining_info = _compute_field_diff(
                desired_info,
                remote_info.get("attributes") or {},
                omit_empty_keys=("subtitle", "privacyPolicyUrl"),
            )
            if remaining_info:
                info_status = "MISMATCH"
                for k, (have, want) in remaining_info.items():
                    mismatches.append(
                        f"{locale} appInfo.{k}: remote={_preview(have)} != expected={_preview(want)}"
                    )

        remote_ver = verify_ver_locs.get(locale)
        ver_status = "OK"
        omit_ver_empty = ("whatsNew",) if allow_missing_whats_new else ()
        if remote_ver is None:
            ver_status = "MISMATCH"
            mismatches.append(f"{locale} appStoreVersionLocalizations missing after sync")
        else:
            remaining_ver = _compute_field_diff(
                desired_ver,
                remote_ver.get("attributes") or {},
                omit_empty_keys=omit_ver_empty,
            )
            if remaining_ver:
                ver_status = "MISMATCH"
                for k, (have, want) in remaining_ver.items():
                    mismatches.append(
                        f"{locale} version.{k}: remote={_preview(have)} != expected={_preview(want)}"
                    )

        print(f"[VERIFY] {locale}: appInfo={info_status}, version={ver_status}")

    if desired_review is not None:
        verify_review = _fetch_review_detail(client, ver_id)
        if verify_review is None:
            print("[VERIFY] appStoreReviewDetail: MISMATCH")
            mismatches.append("appStoreReviewDetail missing after sync")
        else:
            remaining_review = _compute_review_detail_diff(
                desired_review, verify_review.get("attributes") or {}
            )
            if remaining_review:
                print("[VERIFY] appStoreReviewDetail: MISMATCH")
                for k, (have, want) in remaining_review.items():
                    mismatches.append(
                        f"reviewDetail.{k}: remote={_preview(have)} != expected={_preview(want)}"
                    )
            else:
                print("[VERIFY] appStoreReviewDetail: OK")

    if mismatches:
        raise SyncError(
            "Post-sync read-back verification failed:\n- " + "\n- ".join(mismatches)
        )

    print("Sync and read-back verification succeeded with zero mismatches.")
    return {"applied": True, "planned_ops": planned_ops, "verified": True}


def build_arg_parser() -> argparse.ArgumentParser:
    """Create the CLI argument parser for asc_sync_metadata.py."""
    parser = argparse.ArgumentParser(
        description="Validate and sync AirLatch iOS metadata with App Store Connect."
    )
    parser.add_argument(
        "--version",
        required=True,
        help="Target iOS App Store version (X.Y or X.Y.Z, e.g. 1.0.1).",
    )
    parser.add_argument(
        "--metadata",
        default=None,
        help="Path to metadata JSON file (defaults to packaging/appstore/metadata.local.json).",
    )
    parser.add_argument(
        "--metadata-gzip-base64",
        default=None,
        help="Gzipped + base64-encoded metadata JSON (or use ASC_PAYLOAD_GZIP_BASE64 env var).",
    )
    mode_group = parser.add_mutually_exclusive_group()
    mode_group.add_argument(
        "--validate-only",
        action="store_true",
        help="Validate JSON schema, field limits, and whatsNew[version] without calling ASC.",
    )
    mode_group.add_argument(
        "--dry-run",
        action="store_true",
        help="Compare local metadata against App Store Connect without writing changes (default).",
    )
    mode_group.add_argument(
        "--apply",
        action="store_true",
        help="Apply changes to App Store Connect and verify via post-sync read-back.",
    )
    parser.add_argument(
        "--allow-missing-whats-new",
        action="store_true",
        help="Allow missing whatsNew[version] (useful only for initial 1.0.0 release).",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    try:
        version = normalize_version(args.version)
        data = load_metadata(
            metadata_path=args.metadata,
            metadata_gzip_base64=args.metadata_gzip_base64,
        )
        summaries = validate_metadata(
            data,
            version,
            allow_missing_whats_new=args.allow_missing_whats_new,
        )

        if args.validate_only:
            print(f"Validated metadata for iOS {version} ({len(summaries)} locales):")
            for locale, counts in summaries.items():
                summary_line = ", ".join(f"{k}={v}" for k, v in counts.items())
                print(f"  {locale}: {summary_line}")
            limits = _resolve_limits(data)
            review_detail = resolve_review_detail(data, version, limits=limits)
            if review_detail is not None:
                notes_len = len(review_detail.get("notes", ""))
                fields_str = ", ".join(review_detail.keys())
                print(
                    f"  reviewDetail: notes={notes_len}/{limits['reviewNotes']}, fields=[{fields_str}]"
                )
            return 0

        issuer_id, key_id, private_key_pem = load_credentials_from_env()
        client = ASCClient(
            token_provider=lambda: build_jwt(issuer_id, key_id, private_key_pem)
        )
        sync_metadata(
            client,
            data,
            version,
            apply=bool(args.apply),
            allow_missing_whats_new=bool(args.allow_missing_whats_new),
        )
        return 0
    except SyncError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
