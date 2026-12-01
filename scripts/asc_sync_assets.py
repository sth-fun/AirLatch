#!/usr/bin/env python3
"""Validate and sync localized iOS App Store screenshots with App Store Connect."""

from __future__ import annotations

import argparse
import hashlib
import os
import re
import struct
import sys
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

from asc_sync_metadata import (  # noqa: E402
    ASCClient,
    LOCALE_RE,
    SyncError,
    _index_by_locale,
    _resolve_app,
    _resolve_ios_version,
    build_jwt,
    load_credentials_from_env,
    normalize_version,
)

DEFAULT_APP_STORE_ID = "6840903618"
DEFAULT_BUNDLE_ID = "app.sthfun.airlatch.ios"
DEFAULT_ASSETS_DIR = "packaging/appstore/screenshots"
MAX_SCREENSHOTS_PER_SET = 10
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
DISPLAY_TYPE_ENUM_RE = re.compile(r"^[A-Z0-9_]+$")

# App Store Connect website screenshot tabs -> API ScreenshotDisplayType enum values:
# - iPhone with Dynamic Island (medium display) (6.1" or 6.3"): APP_IPHONE_61
# - iPad 13" display: APP_IPAD_PRO_3GEN_129
DISPLAY_TYPE_MAP: dict[str, tuple[str, set[tuple[int, int]]]] = {
    "iphone-medium": (
        "APP_IPHONE_61",
        {(1206, 2622), (2622, 1206), (1179, 2556), (2556, 1179)},
    ),
    "ipad-13": (
        "APP_IPAD_PRO_3GEN_129",
        {(2064, 2752), (2752, 2064), (2048, 2732), (2732, 2048)},
    ),
}
DISPLAY_FOLDER_ORDER = ("iphone-medium", "ipad-13")


@dataclass(frozen=True)
class ScreenshotAsset:
    """Validated local PNG screenshot prepared for upload."""

    path: Path
    file_name: str
    file_size: int
    width: int
    height: int
    md5_hex: str


@dataclass(frozen=True)
class ScreenshotSetPlan:
    """Validated group of ordered PNG files for one (locale, displayType) slot."""

    locale: str
    display_folder: str
    display_type: str
    assets: tuple[ScreenshotAsset, ...]


UploadChunkFn = Callable[[str, str, bytes, dict[str, str]], None]
SleepFn = Callable[[float], None]


def inspect_png(path: Path) -> ScreenshotAsset:
    """Inspect a PNG file using stdlib only, rejecting alpha/tRNS transparency."""
    if not path.is_file():
        raise SyncError(f"Screenshot file does not exist: {path}")

    raw = path.read_bytes()
    if len(raw) < 33 or raw[:8] != PNG_SIGNATURE:
        raise SyncError(f"{path}: invalid PNG signature (only PNG files are supported).")

    offset = 8
    width = 0
    height = 0
    saw_ihdr = False
    has_trns = False
    color_type: int | None = None

    while offset + 8 <= len(raw):
        chunk_len, chunk_type = struct.unpack(">I4s", raw[offset : offset + 8])
        data_start = offset + 8
        data_end = data_start + chunk_len
        crc_end = data_end + 4
        if crc_end > len(raw):
            raise SyncError(f"{path}: truncated PNG chunk '{chunk_type.decode('ascii', 'replace')}'.")

        chunk_data = raw[data_start:data_end]
        if not saw_ihdr:
            if chunk_type != b"IHDR" or chunk_len < 13:
                raise SyncError(f"{path}: missing or invalid IHDR chunk.")
            width, height, _bit_depth, color_type = struct.unpack(">IIBB", chunk_data[:10])
            saw_ihdr = True
        elif chunk_type == b"tRNS":
            has_trns = True
        elif chunk_type == b"IEND":
            break

        offset = crc_end

    if not saw_ihdr or width <= 0 or height <= 0 or color_type is None:
        raise SyncError(f"{path}: failed to read PNG dimensions from IHDR.")
    if color_type in (4, 6):
        raise SyncError(
            f"{path}: PNG color_type={color_type} contains an alpha channel; export an opaque RGB PNG."
        )
    if has_trns:
        raise SyncError(
            f"{path}: PNG contains a tRNS transparency chunk; flatten transparency before upload."
        )

    return ScreenshotAsset(
        path=path,
        file_name=path.name,
        file_size=len(raw),
        width=width,
        height=height,
        md5_hex=hashlib.md5(raw).hexdigest(),  # noqa: S324 - ASC sourceFileChecksum uses MD5
    )


def _parse_filter_tokens(raw: str | None) -> list[str]:
    cleaned = str(raw or "all").strip()
    if not cleaned or cleaned.lower() == "all":
        return []
    tokens = [part.strip() for part in cleaned.split(",") if part.strip()]
    if not tokens:
        raise SyncError(f"Empty filter list: {raw!r}.")
    return tokens


def parse_delete_display_types(raw: str | None) -> list[str]:
    """Parse and validate optional comma-separated ASC displayType enums to remove."""
    cleaned = str(raw or "").strip()
    if not cleaned:
        return []
    result: list[str] = []
    seen: set[str] = set()
    for part in cleaned.split(","):
        token = part.strip()
        if not token:
            raise SyncError(f"Invalid empty token in delete_display_types: {raw!r}.")
        if not DISPLAY_TYPE_ENUM_RE.fullmatch(token):
            raise SyncError(
                f"Invalid ASC ScreenshotDisplayType enum token {token!r}; expected [A-Z0-9_]+."
            )
        if token not in seen:
            seen.add(token)
            result.append(token)
    return result


def discover_screenshot_plan(
    assets_dir: str | Path = DEFAULT_ASSETS_DIR,
    locales_filter: str = "all",
    display_types_filter: str = "iphone-medium",
) -> list[ScreenshotSetPlan]:
    """Scan <assets_dir>/<locale>/<display_folder>/*.png and validate dimensions and PNG rules."""
    root = Path(assets_dir)
    if not root.is_dir():
        raise SyncError(f"Screenshot assets directory not found: {root}")

    requested_locales = _parse_filter_tokens(locales_filter)
    for loc in requested_locales:
        if not LOCALE_RE.fullmatch(loc):
            raise SyncError(f"Invalid locale filter token: {loc!r}")

    requested_displays = _parse_filter_tokens(display_types_filter)
    for disp in requested_displays:
        if disp not in DISPLAY_TYPE_MAP:
            supported = ", ".join(DISPLAY_FOLDER_ORDER)
            raise SyncError(f"Unsupported display folder {disp!r}. Supported: {supported}.")

    locale_dirs = sorted(
        (d for d in root.iterdir() if d.is_dir() and not d.name.startswith(".")),
        key=lambda p: p.name,
    )
    available_locales = {d.name: d for d in locale_dirs}

    if requested_locales:
        missing_locales = [loc for loc in requested_locales if loc not in available_locales]
        if missing_locales:
            raise SyncError(
                f"Requested locale directory missing under {root}: {', '.join(missing_locales)}"
            )
        selected_locales = [(loc, available_locales[loc]) for loc in requested_locales]
    else:
        selected_locales = [(d.name, d) for d in locale_dirs]

    if not selected_locales:
        raise SyncError(f"No locale directories found under {root}.")

    for loc, _ in selected_locales:
        if not LOCALE_RE.fullmatch(loc):
            raise SyncError(f"Invalid locale directory name under {root}: {loc!r}")

    display_order_index = {name: idx for idx, name in enumerate(DISPLAY_FOLDER_ORDER)}
    plans: list[ScreenshotSetPlan] = []
    errors: list[str] = []

    for locale, loc_dir in selected_locales:
        subdirs = sorted(
            (d for d in loc_dir.iterdir() if d.is_dir() and not d.name.startswith(".")),
            key=lambda p: (display_order_index.get(p.name, len(DISPLAY_FOLDER_ORDER)), p.name),
        )
        available_displays = {d.name: d for d in subdirs}

        if requested_displays:
            target_display_names = [d for d in requested_displays if d in available_displays]
            missing_disp = [d for d in requested_displays if d not in available_displays]
            if missing_disp:
                errors.append(
                    f"{locale}: missing requested display folder(s) {', '.join(missing_disp)}"
                )
                continue
        else:
            target_display_names = []
            for d in subdirs:
                if d.name not in DISPLAY_TYPE_MAP:
                    errors.append(
                        f"{locale}/{d.name}: unsupported display folder "
                        f"(supported: {', '.join(DISPLAY_FOLDER_ORDER)})"
                    )
                    continue
                target_display_names.append(d.name)

        for display_folder in target_display_names:
            display_dir = available_displays[display_folder]
            display_type, allowed_sizes = DISPLAY_TYPE_MAP[display_folder]
            png_files = sorted(
                (p for p in display_dir.iterdir() if p.is_file() and p.suffix.lower() == ".png"),
                key=lambda p: p.name,
            )
            if not png_files:
                errors.append(f"{locale}/{display_folder}: contains no .png screenshots")
                continue
            if len(png_files) > MAX_SCREENSHOTS_PER_SET:
                errors.append(
                    f"{locale}/{display_folder}: {len(png_files)} screenshots exceed App Store limit of {MAX_SCREENSHOTS_PER_SET}"
                )
                continue

            validated_assets: list[ScreenshotAsset] = []
            for png_path in png_files:
                try:
                    asset = inspect_png(png_path)
                except SyncError as exc:
                    errors.append(str(exc))
                    continue

                if (asset.width, asset.height) not in allowed_sizes:
                    allowed_str = ", ".join(f"{w}x{h}" for w, h in sorted(allowed_sizes))
                    errors.append(
                        f"{png_path}: {asset.width}x{asset.height} does not match "
                        f"{display_folder} ({display_type}; allowed: {allowed_str})"
                    )
                    continue

                validated_assets.append(asset)

            if len(validated_assets) == len(png_files):
                plans.append(
                    ScreenshotSetPlan(
                        locale=locale,
                        display_folder=display_folder,
                        display_type=display_type,
                        assets=tuple(validated_assets),
                    )
                )

    if errors:
        raise SyncError("Screenshot validation failed:\n- " + "\n- ".join(errors))
    if not plans:
        raise SyncError(f"No valid screenshot sets discovered under {root}.")
    return plans


def upload_binary_chunk(
    method: str,
    url: str,
    chunk: bytes,
    headers: dict[str, str],
) -> None:
    """Upload one pre-signed asset chunk directly to Apple's storage URL (no Bearer header)."""
    req = urllib.request.Request(url, data=chunk, headers=dict(headers), method=method.upper())
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            resp.read()
    except urllib.error.HTTPError as exc:
        err_body = exc.read().decode("utf-8", errors="replace").strip()
        raise SyncError(
            f"Screenshot chunk upload {method.upper()} {url} failed with HTTP {exc.code}: {err_body}"
        ) from exc
    except urllib.error.URLError as exc:
        raise SyncError(
            f"Network error uploading screenshot chunk {method.upper()} {url}: {exc}"
        ) from exc


def _extract_delivery_state(item: dict[str, Any]) -> tuple[str, str]:
    attrs = item.get("attributes") or {}
    delivery = attrs.get("assetDeliveryState") or {}
    state = str(delivery.get("state") or "")
    errs = delivery.get("errors") or []
    detail = ""
    if isinstance(errs, list) and errs:
        parts = []
        for err in errs:
            if isinstance(err, dict):
                code = str(err.get("code") or "").strip()
                desc = str(err.get("description") or "").strip()
                parts.append(f"{code}: {desc}".strip(" :"))
        detail = "; ".join(p for p in parts if p)
    return state, detail


def _execute_upload_operations(
    asset: ScreenshotAsset,
    reservation: dict[str, Any],
    upload_fn: UploadChunkFn,
) -> None:
    raw_bytes = asset.path.read_bytes()
    attrs = reservation.get("attributes") or {}
    ops = attrs.get("uploadOperations") or []
    if not isinstance(ops, list) or not ops:
        raise SyncError(
            f"App Store Connect returned no uploadOperations for screenshot {asset.file_name} (id={reservation.get('id')})."
        )

    for op in ops:
        if not isinstance(op, dict):
            raise SyncError(f"Malformed uploadOperation entry for {asset.file_name}: {op!r}")
        method = str(op.get("method") or "PUT").upper()
        url = str(op.get("url") or "").strip()
        offset = int(op.get("offset") or 0)
        length = int(op.get("length") or 0)
        if not url or length <= 0:
            raise SyncError(
                f"Invalid uploadOperation url/length for {asset.file_name}: {op!r}"
            )
        chunk = raw_bytes[offset : offset + length]
        if len(chunk) != length:
            raise SyncError(
                f"Upload chunk slice out of bounds for {asset.file_name}: offset={offset}, length={length}, file_size={len(raw_bytes)}"
            )
        headers: dict[str, str] = {}
        raw_headers = op.get("requestHeaders")
        if isinstance(raw_headers, list):
            for header in raw_headers:
                if isinstance(header, dict) and header.get("name"):
                    headers[str(header["name"])] = str(header.get("value") or "")
        elif isinstance(raw_headers, dict):
            headers = {str(k): str(v) for k, v in raw_headers.items()}
        upload_fn(method, url, chunk, headers)


def _upload_and_commit_screenshot(
    client: Any,
    set_id: str,
    asset: ScreenshotAsset,
    upload_fn: UploadChunkFn,
    sleep_fn: SleepFn,
    poll_timeout_seconds: float,
    poll_interval_seconds: float,
) -> dict[str, Any]:
    reserve_resp = client.request(
        "POST",
        "/appScreenshots",
        {
            "data": {
                "type": "appScreenshots",
                "attributes": {
                    "fileName": asset.file_name,
                    "fileSize": asset.file_size,
                },
                "relationships": {
                    "appScreenshotSet": {
                        "data": {"type": "appScreenshotSets", "id": set_id}
                    }
                },
            }
        },
    )
    reservation = reserve_resp.get("data") or {}
    ss_id = str(reservation.get("id") or "")
    if not ss_id:
        raise SyncError(f"Failed to reserve appScreenshot ID for {asset.file_name}.")

    _execute_upload_operations(asset, reservation, upload_fn)

    commit_resp = client.request(
        "PATCH",
        f"/appScreenshots/{ss_id}",
        {
            "data": {
                "type": "appScreenshots",
                "id": ss_id,
                "attributes": {
                    "uploaded": True,
                    "sourceFileChecksum": asset.md5_hex,
                },
            }
        },
    )
    latest = commit_resp.get("data") or {}
    state, err_detail = _extract_delivery_state(latest)
    deadline = time.monotonic() + poll_timeout_seconds

    while state != "COMPLETE":
        if state == "FAILED":
            raise SyncError(
                f"App Store Connect processing FAILED for {asset.file_name} (id={ss_id}): {err_detail or 'unknown error'}"
            )
        if time.monotonic() >= deadline:
            raise SyncError(
                f"Timed out waiting for App Store Connect processing of {asset.file_name} (id={ss_id}, last state={state or 'UNKNOWN'})."
            )
        sleep_fn(poll_interval_seconds)
        poll_resp = client.request("GET", f"/appScreenshots/{ss_id}")
        latest = poll_resp.get("data") or {}
        state, err_detail = _extract_delivery_state(latest)

    return latest


def _index_sets_by_display_type(items: list[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    indexed: dict[str, dict[str, Any]] = {}
    for item in items:
        display_type = str((item.get("attributes") or {}).get("screenshotDisplayType") or "").strip()
        if display_type:
            indexed[display_type] = item
    return indexed


def _plan_set_diff(
    remote_screenshots: list[dict[str, Any]],
    assets: tuple[ScreenshotAsset, ...],
) -> tuple[list[dict[str, Any] | None], list[ScreenshotAsset], list[dict[str, Any]], bool]:
    """Match desired ordered assets against existing COMPLETE remote screenshots."""
    matched_slots: list[dict[str, Any] | None] = []
    to_upload: list[ScreenshotAsset] = []
    used_remote_ids: set[str] = set()

    complete_by_key: dict[tuple[str, str], list[dict[str, Any]]] = {}
    for item in remote_screenshots:
        attrs = item.get("attributes") or {}
        state, _ = _extract_delivery_state(item)
        if state != "COMPLETE":
            continue
        file_name = str(attrs.get("fileName") or "")
        checksum = str(attrs.get("sourceFileChecksum") or "").lower()
        if file_name and checksum:
            complete_by_key.setdefault((checksum, file_name), []).append(item)

    for asset in assets:
        candidates = complete_by_key.get((asset.md5_hex, asset.file_name), [])
        reused = next((c for c in candidates if str(c["id"]) not in used_remote_ids), None)
        if reused is not None:
            used_remote_ids.add(str(reused["id"]))
            matched_slots.append(reused)
        else:
            matched_slots.append(None)
            to_upload.append(asset)

    to_delete = [item for item in remote_screenshots if str(item["id"]) not in used_remote_ids]
    current_ids = [str(item["id"]) for item in remote_screenshots]
    matched_ids = [str(item["id"]) for item in matched_slots if item is not None]
    needs_reorder = bool(to_upload) or (matched_ids != current_ids)
    return matched_slots, to_upload, to_delete, needs_reorder


def sync_assets(
    client: Any,
    plan: list[ScreenshotSetPlan],
    version: str,
    app_id: str = DEFAULT_APP_STORE_ID,
    bundle_id: str = DEFAULT_BUNDLE_ID,
    apply: bool = False,
    upload_fn: UploadChunkFn = upload_binary_chunk,
    sleep_fn: SleepFn = time.sleep,
    poll_timeout_seconds: float = 180.0,
    poll_interval_seconds: float = 2.0,
    delete_display_types: tuple[str, ...] | list[str] = (),
) -> dict[str, Any]:
    """Plan, optionally upload/sync, and verify iOS screenshots in App Store Connect."""
    delete_list = [d.strip() for d in delete_display_types if d and d.strip()]
    for dtype in delete_list:
        if not DISPLAY_TYPE_ENUM_RE.fullmatch(dtype):
            raise SyncError(
                f"Invalid ASC ScreenshotDisplayType enum token {dtype!r}; expected [A-Z0-9_]+."
            )
    planned_display_types = {entry.display_type for entry in plan}
    overlap = sorted(planned_display_types & set(delete_list))
    if overlap:
        raise SyncError(
            f"Cannot delete displayType(s) already in sync plan: {', '.join(overlap)}."
        )

    normalized_version = normalize_version(version)
    app_item = _resolve_app(client, {"appStoreId": app_id, "bundleId": bundle_id})
    resolved_app_id = str(app_item["id"])
    app_name = (app_item.get("attributes") or {}).get("name") or bundle_id or resolved_app_id

    ver_item = _resolve_ios_version(client, resolved_app_id, normalized_version)
    ver_id = str(ver_item["id"])
    ver_attrs = ver_item.get("attributes") or {}
    ver_state = str(
        ver_attrs.get("appStoreState") or ver_attrs.get("appVersionState") or "UNKNOWN"
    )

    print(
        f"Target App: {app_name} (id={resolved_app_id}) | "
        f"iOS Version: {normalized_version} (id={ver_id}, state={ver_state})"
    )

    remote_ver_locs = _index_by_locale(
        client.get_all(f"/appStoreVersions/{ver_id}/appStoreVersionLocalizations?limit=50")
    )

    missing_locs = sorted({s.locale for s in plan if s.locale not in remote_ver_locs})
    if missing_locs:
        raise SyncError(
            f"Locale(s) missing on App Store Connect version {normalized_version}: {', '.join(missing_locs)}. "
            "Run appstore-metadata-sync first to create those version localizations."
        )

    planned_ops = 0
    synced_sets: list[tuple[ScreenshotSetPlan, str]] = []
    deleted_sets: list[tuple[str, str, str]] = []

    for entry in plan:
        loc_id = str(remote_ver_locs[entry.locale]["id"])
        remote_sets = _index_sets_by_display_type(
            client.get_all(f"/appStoreVersionLocalizations/{loc_id}/appScreenshotSets?limit=50")
        )
        existing_set = remote_sets.get(entry.display_type)
        if existing_set is None:
            remote_screenshots: list[dict[str, Any]] = []
            set_id = ""
        else:
            set_id = str(existing_set["id"])
            remote_screenshots = client.get_all(f"/appScreenshotSets/{set_id}/appScreenshots?limit=50")

        matched_slots, to_upload, to_delete, needs_reorder = _plan_set_diff(
            remote_screenshots, entry.assets
        )

        if existing_set is not None and not to_upload and not to_delete and not needs_reorder:
            print(
                f"[UNCHANGED] {entry.locale} {entry.display_type} ({len(entry.assets)} screenshots)"
            )
            synced_sets.append((entry, set_id))
            continue

        if existing_set is None:
            planned_ops += 1
            print(f"[CREATE_SET] {entry.locale} {entry.display_type} ({entry.display_folder})")

        for idx, (asset, slot) in enumerate(zip(entry.assets, matched_slots), start=1):
            if slot is not None:
                print(
                    f"[KEEP] {entry.locale} {entry.display_type} #{idx} {asset.file_name} (id={slot['id']})"
                )
            else:
                planned_ops += 1
                print(
                    f"[UPLOAD] {entry.locale} {entry.display_type} #{idx} "
                    f"{asset.file_name} ({asset.width}x{asset.height}, {asset.file_size} B, md5={asset.md5_hex[:8]}...)"
                )

        for obsolete in to_delete:
            planned_ops += 1
            obsolete_name = str((obsolete.get("attributes") or {}).get("fileName") or "?")
            print(
                f"[DELETE] {entry.locale} {entry.display_type} {obsolete_name} (id={obsolete['id']})"
            )

        if needs_reorder:
            planned_ops += 1
            print(
                f"[REORDER] {entry.locale} {entry.display_type} -> "
                f"{[a.file_name for a in entry.assets]}"
            )

        if not apply:
            continue

        if existing_set is None:
            created = client.request(
                "POST",
                "/appScreenshotSets",
                {
                    "data": {
                        "type": "appScreenshotSets",
                        "attributes": {"screenshotDisplayType": entry.display_type},
                        "relationships": {
                            "appStoreVersionLocalization": {
                                "data": {
                                    "type": "appStoreVersionLocalizations",
                                    "id": loc_id,
                                }
                            }
                        },
                    }
                },
            )
            set_id = str((created.get("data") or {}).get("id") or "")
            if not set_id:
                raise SyncError(
                    f"Failed to create appScreenshotSet for {entry.locale} {entry.display_type}."
                )

        # Enforce Apple's 10-screenshot-per-set cap before uploading if existing + new > 10.
        need_pre_delete = len(remote_screenshots) + len(to_upload) > MAX_SCREENSHOTS_PER_SET
        deleted_ids: set[str] = set()
        if need_pre_delete and to_delete:
            for obsolete in to_delete:
                obs_id = str(obsolete["id"])
                client.request("DELETE", f"/appScreenshots/{obs_id}")
                deleted_ids.add(obs_id)

        final_ids: list[str] = []
        for asset, slot in zip(entry.assets, matched_slots):
            if slot is not None:
                final_ids.append(str(slot["id"]))
            else:
                uploaded_item = _upload_and_commit_screenshot(
                    client=client,
                    set_id=set_id,
                    asset=asset,
                    upload_fn=upload_fn,
                    sleep_fn=sleep_fn,
                    poll_timeout_seconds=poll_timeout_seconds,
                    poll_interval_seconds=poll_interval_seconds,
                )
                final_ids.append(str(uploaded_item["id"]))

        for obsolete in to_delete:
            obs_id = str(obsolete["id"])
            if obs_id not in deleted_ids:
                client.request("DELETE", f"/appScreenshots/{obs_id}")
                deleted_ids.add(obs_id)

        client.request(
            "PATCH",
            f"/appScreenshotSets/{set_id}/relationships/appScreenshots",
            {"data": [{"type": "appScreenshots", "id": sid} for sid in final_ids]},
        )
        synced_sets.append((entry, set_id))

    if delete_list:
        target_locales = list(dict.fromkeys(entry.locale for entry in plan))
        for locale in target_locales:
            loc_id = str(remote_ver_locs[locale]["id"])
            remote_sets = _index_sets_by_display_type(
                client.get_all(f"/appStoreVersionLocalizations/{loc_id}/appScreenshotSets?limit=50")
            )
            for dtype in delete_list:
                del_set = remote_sets.get(dtype)
                if del_set is None:
                    continue
                del_set_id = str(del_set["id"])
                del_items = client.get_all(f"/appScreenshotSets/{del_set_id}/appScreenshots?limit=50")
                planned_ops += 1
                print(
                    f"[DELETE_SET] {locale} {dtype} ({len(del_items)} screenshots, id={del_set_id})"
                )
                if not apply:
                    continue
                for item in del_items:
                    client.request("DELETE", f"/appScreenshots/{item['id']}")
                client.request("DELETE", f"/appScreenshotSets/{del_set_id}")
                deleted_sets.append((locale, loc_id, dtype))

    if not apply:
        print(f"Dry run complete: {planned_ops} operation(s) planned. No remote writes performed.")
        return {"applied": False, "planned_ops": planned_ops, "verified": False}

    # Mandatory post-sync read-back verification
    mismatches: list[str] = []
    for entry, set_id in synced_sets:
        verified_items = client.get_all(f"/appScreenshotSets/{set_id}/appScreenshots?limit=50")
        set_ok = True
        if len(verified_items) != len(entry.assets):
            set_ok = False
            mismatches.append(
                f"{entry.locale} {entry.display_type}: count={len(verified_items)} != expected={len(entry.assets)}"
            )
        else:
            for idx, (remote_item, expected_asset) in enumerate(
                zip(verified_items, entry.assets), start=1
            ):
                attrs = remote_item.get("attributes") or {}
                state, err_detail = _extract_delivery_state(remote_item)
                remote_name = str(attrs.get("fileName") or "")
                remote_md5 = str(attrs.get("sourceFileChecksum") or "").lower()
                if state != "COMPLETE":
                    set_ok = False
                    mismatches.append(
                        f"{entry.locale} {entry.display_type} #{idx} ({remote_name}): state={state or 'UNKNOWN'} {err_detail}".strip()
                    )
                if remote_name != expected_asset.file_name:
                    set_ok = False
                    mismatches.append(
                        f"{entry.locale} {entry.display_type} #{idx}: fileName={remote_name!r} != expected={expected_asset.file_name!r}"
                    )
                if remote_md5 != expected_asset.md5_hex:
                    set_ok = False
                    mismatches.append(
                        f"{entry.locale} {entry.display_type} #{idx} ({remote_name}): checksum={remote_md5!r} != expected={expected_asset.md5_hex!r}"
                    )

        if set_ok:
            print(
                f"[VERIFY] {entry.locale} {entry.display_type}: OK ({len(entry.assets)} screenshots, all COMPLETE)"
            )
        else:
            print(f"[VERIFY] {entry.locale} {entry.display_type}: MISMATCH")

    for locale, loc_id, dtype in deleted_sets:
        remaining_sets = _index_sets_by_display_type(
            client.get_all(f"/appStoreVersionLocalizations/{loc_id}/appScreenshotSets?limit=50")
        )
        if dtype in remaining_sets:
            mismatches.append(f"{locale} {dtype}: screenshot set still exists after deletion")
            print(f"[VERIFY] {locale} {dtype}: MISMATCH")
        else:
            print(f"[VERIFY] {locale} {dtype}: DELETED")

    if mismatches:
        raise SyncError(
            "Post-sync screenshot read-back verification failed:\n- " + "\n- ".join(mismatches)
        )

    print("Screenshot sync and read-back verification succeeded with zero mismatches.")
    return {"applied": True, "planned_ops": planned_ops, "verified": True}


def build_arg_parser() -> argparse.ArgumentParser:
    """Create the CLI argument parser for asc_sync_assets.py."""
    parser = argparse.ArgumentParser(
        description="Validate and sync localized AirLatch iOS screenshots with App Store Connect."
    )
    parser.add_argument(
        "--version",
        required=True,
        help="Target iOS App Store version (X.Y or X.Y.Z, e.g. 1.0.1).",
    )
    parser.add_argument(
        "--assets-dir",
        default=DEFAULT_ASSETS_DIR,
        help=f"Root directory containing <locale>/<display>/*.png (default: {DEFAULT_ASSETS_DIR}).",
    )
    parser.add_argument(
        "--locales",
        default="all",
        help="Comma-separated locales or 'all' (default: all).",
    )
    parser.add_argument(
        "--display-types",
        default="iphone-medium",
        help="Comma-separated display folders (iphone-medium, ipad-13) or 'all' (default: iphone-medium).",
    )
    parser.add_argument(
        "--delete-display-types",
        default="",
        help="Optional comma-separated obsolete ASC ScreenshotDisplayType enums to remove (e.g. APP_IPHONE_67).",
    )
    parser.add_argument(
        "--app-id",
        default=DEFAULT_APP_STORE_ID,
        help=f"App Store Connect numeric App ID (default: {DEFAULT_APP_STORE_ID}).",
    )
    parser.add_argument(
        "--bundle-id",
        default=DEFAULT_BUNDLE_ID,
        help=f"Fallback iOS Bundle ID if --app-id is cleared (default: {DEFAULT_BUNDLE_ID}).",
    )
    mode_group = parser.add_mutually_exclusive_group()
    mode_group.add_argument(
        "--validate-only",
        action="store_true",
        help="Validate local PNGs, dimensions, and limits without calling App Store Connect.",
    )
    mode_group.add_argument(
        "--dry-run",
        action="store_true",
        help="Compare local screenshots against App Store Connect without writing changes (default).",
    )
    mode_group.add_argument(
        "--apply",
        action="store_true",
        help="Upload screenshots to App Store Connect, reorder sets, and verify read-back.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    try:
        version = normalize_version(args.version)
        plan = discover_screenshot_plan(
            assets_dir=args.assets_dir,
            locales_filter=args.locales,
            display_types_filter=args.display_types,
        )
        delete_types = parse_delete_display_types(args.delete_display_types)

        if args.validate_only:
            total_files = sum(len(s.assets) for s in plan)
            print(
                f"Validated screenshots for iOS {version} ({len(plan)} set(s), {total_files} file(s)):"
            )
            for item in plan:
                sizes = {f"{a.width}x{a.height}" for a in item.assets}
                print(
                    f"  {item.locale}/{item.display_folder} -> {item.display_type}: "
                    f"{len(item.assets)} file(s), {', '.join(sorted(sizes))}"
                )
            return 0

        issuer_id, key_id, private_key_pem = load_credentials_from_env()
        client = ASCClient(
            token_provider=lambda: build_jwt(issuer_id, key_id, private_key_pem)
        )
        sync_assets(
            client=client,
            plan=plan,
            version=version,
            app_id=args.app_id,
            bundle_id=args.bundle_id,
            apply=bool(args.apply),
            delete_display_types=delete_types,
        )
        return 0
    except SyncError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
