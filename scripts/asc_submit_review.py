#!/usr/bin/env python3
"""Verify App Store Connect readiness and submit an iOS version for App Review."""

from __future__ import annotations

import argparse
import sys
import urllib.error
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

from asc_sync_assets import (  # noqa: E402
    DEFAULT_APP_STORE_ID,
    DEFAULT_BUNDLE_ID,
    MAX_SCREENSHOTS_PER_SET,
    _extract_delivery_state,
    _index_sets_by_display_type,
)
from asc_sync_metadata import (  # noqa: E402
    DEFAULT_LIMITS,
    LOCALE_RE,
    ASCClient,
    SyncError,
    _fetch_review_detail,
    _index_by_locale,
    _resolve_app,
    _resolve_ios_version,
    build_jwt,
    load_credentials_from_env,
    normalize_version,
    select_editable_app_info,
)

SUBMITTABLE_VERSION_STATES = frozenset(
    {
        "PREPARE_FOR_SUBMISSION",
        "DEVELOPER_REJECTED",
        "REJECTED",
        "METADATA_REJECTED",
    }
)
ACTIVE_SUBMISSION_STATES = frozenset(
    {
        "WAITING_FOR_REVIEW",
        "IN_REVIEW",
        "CANCELING",
    }
)
REUSABLE_SUBMISSION_STATES = frozenset(
    {
        "READY_FOR_REVIEW",
        "UNRESOLVED_ISSUES",
    }
)
HISTORICAL_RELEASE_STATES = frozenset(
    {
        "READY_FOR_SALE",
        "READY_FOR_DISTRIBUTION",
        "REPLACED_WITH_NEW_VERSION",
        "DEVELOPER_REMOVED_FROM_SALE",
        "REMOVED_FROM_SALE",
    }
)
DEFAULT_REQUIRED_DISPLAY_TYPES = ("APP_IPHONE_61",)

UrlCheckFn = Callable[[str], tuple[bool, str]]


@dataclass(frozen=True)
class CheckItem:
    """Result of one pre-submission readiness check."""

    name: str
    passed: bool
    detail: str


@dataclass(frozen=True)
class ReadinessReport:
    """Aggregated readiness report for one iOS App Store version."""

    app_id: str
    app_name: str
    version: str
    version_id: str
    version_state: str
    build_version: str
    reusable_submission_id: str | None
    checks: tuple[CheckItem, ...]

    @property
    def all_passed(self) -> bool:
        return all(item.passed for item in self.checks)


def _parse_csv_tokens(raw: str | tuple[str, ...] | list[str] | None) -> list[str]:
    if raw is None:
        return []
    if isinstance(raw, (list, tuple)):
        tokens = [str(part).strip() for part in raw if str(part).strip()]
    else:
        tokens = [part.strip() for part in str(raw).split(",") if part.strip()]
    deduped: list[str] = []
    for token in tokens:
        if token not in deduped:
            deduped.append(token)
    return deduped


def _fetch_optional_response(client: Any, path: str) -> dict[str, Any] | None:
    if hasattr(client, "get_optional_response"):
        return client.get_optional_response(path)
    resp = client.request("GET", path)
    return resp if isinstance(resp, dict) else None


def _fetch_optional(client: Any, path: str) -> dict[str, Any] | None:
    if hasattr(client, "get_optional"):
        return client.get_optional(path)
    resp = client.request("GET", path)
    data = resp.get("data") if isinstance(resp, dict) else None
    return data if isinstance(data, dict) else None


def _is_http_url(value: str) -> bool:
    lowered = value.lower()
    return lowered.startswith("https://") or lowered.startswith("http://")


def check_url_reachable(url: str, timeout: float = 10.0) -> tuple[bool, str]:
    """Verify a URL responds with 2xx/3xx via HTTP HEAD (falling back to GET)."""
    headers = {"User-Agent": "AirLatch-AppStore-Check/1.0"}
    for method in ("HEAD", "GET"):
        req = urllib.request.Request(url, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                status = getattr(resp, "status", 200)
                if 200 <= status < 400:
                    return True, f"HTTP {status}"
                return False, f"HTTP {status}"
        except urllib.error.HTTPError as exc:
            if method == "HEAD" and exc.code in (403, 405, 501):
                continue
            return False, f"HTTP {exc.code}"
        except urllib.error.URLError as exc:
            return False, f"{exc.reason}"
        except Exception as exc:  # noqa: BLE001
            return False, str(exc)
    return False, "unreachable"


def _extract_pre_release_version(
    client: Any,
    build_item: dict[str, Any],
    build_resp: dict[str, Any] | None,
) -> str:
    included = (build_resp or {}).get("included") or []
    rel_data = ((build_item.get("relationships") or {}).get("preReleaseVersion") or {}).get("data")
    rel_id = str(rel_data.get("id") or "") if isinstance(rel_data, dict) else ""

    for inc in included:
        if not isinstance(inc, dict) or inc.get("type") != "preReleaseVersions":
            continue
        if rel_id and str(inc.get("id") or "") != rel_id:
            continue
        ver = str((inc.get("attributes") or {}).get("version") or "").strip()
        if ver:
            return ver

    build_id = str(build_item.get("id") or "").strip()
    if build_id:
        pre = _fetch_optional(client, f"/builds/{build_id}/preReleaseVersion")
        if pre is not None:
            return str((pre.get("attributes") or {}).get("version") or "").strip()
    return ""


def _resolve_submission_item_version_id(item: dict[str, Any]) -> str:
    rels = item.get("relationships") or {}
    for rel_key in ("appStoreVersion", "appStoreVersionExperiment", "appStoreVersionExperimentTreatment"):
        rel_data = (rels.get(rel_key) or {}).get("data")
        if isinstance(rel_data, dict) and rel_data.get("id"):
            return str(rel_data["id"])
    return ""


def run_readiness_checks(
    client: Any,
    version: str,
    app_id: str = DEFAULT_APP_STORE_ID,
    bundle_id: str = DEFAULT_BUNDLE_ID,
    required_locales: str | tuple[str, ...] | list[str] = (),
    required_display_types: str | tuple[str, ...] | list[str] = DEFAULT_REQUIRED_DISPLAY_TYPES,
    expected_build: str | None = None,
    allow_empty_whats_new: bool = False,
    check_urls: bool = True,
    url_check_fn: UrlCheckFn = check_url_reachable,
) -> ReadinessReport:
    """Evaluate all App Store submission prerequisites without mutating remote state."""
    normalized_version = normalize_version(version)
    req_locales = [tok for tok in _parse_csv_tokens(required_locales) if tok.lower() != "all"]
    for loc in req_locales:
        if not LOCALE_RE.fullmatch(loc):
            raise SyncError(f"Invalid required locale token: {loc!r}")

    req_display_types = [
        tok for tok in _parse_csv_tokens(required_display_types) if tok.lower() != "none"
    ]

    app_item = _resolve_app(client, {"appStoreId": app_id, "bundleId": bundle_id})
    resolved_app_id = str(app_item["id"])
    app_name = (app_item.get("attributes") or {}).get("name") or bundle_id or resolved_app_id

    ver_item = _resolve_ios_version(client, resolved_app_id, normalized_version)
    ver_id = str(ver_item["id"])
    ver_attrs = ver_item.get("attributes") or {}
    ver_state = str(
        ver_attrs.get("appStoreState") or ver_attrs.get("appVersionState") or "UNKNOWN"
    )

    checks: list[CheckItem] = []

    # 1. Version state
    if ver_state in SUBMITTABLE_VERSION_STATES:
        checks.append(
            CheckItem(
                "version_state",
                True,
                f"iOS {normalized_version} is in submittable state {ver_state}",
            )
        )
    else:
        checks.append(
            CheckItem(
                "version_state",
                False,
                f"iOS {normalized_version} state is {ver_state}; expected {', '.join(sorted(SUBMITTABLE_VERSION_STATES))}",
            )
        )

    # 2. Copyright
    copyright_text = str(ver_attrs.get("copyright") or "").strip()
    checks.append(
        CheckItem(
            "copyright",
            bool(copyright_text),
            copyright_text if copyright_text else "Version copyright is missing",
        )
    )

    # 3. Release type
    release_type = str(ver_attrs.get("releaseType") or "").strip()
    checks.append(
        CheckItem(
            "release_type",
            bool(release_type),
            f"releaseType={release_type}" if release_type else "Version releaseType is missing",
        )
    )

    # 4. Attached build & export compliance
    build_resp = _fetch_optional_response(
        client, f"/appStoreVersions/{ver_id}/build?include=preReleaseVersion"
    )
    build_item = build_resp.get("data") if isinstance(build_resp, dict) else None
    build_version = ""
    if not isinstance(build_item, dict):
        checks.append(
            CheckItem(
                "attached_build",
                False,
                f"No build is attached to iOS {normalized_version}",
            )
        )
    else:
        b_attrs = build_item.get("attributes") or {}
        b_id = str(build_item.get("id") or "")
        build_version = str(b_attrs.get("version") or "").strip()
        processing_state = str(b_attrs.get("processingState") or "").strip()
        expired = b_attrs.get("expired")
        uses_non_exempt = b_attrs.get("usesNonExemptEncryption")
        pre_ver = _extract_pre_release_version(client, build_item, build_resp)

        build_issues: list[str] = []
        if processing_state != "VALID":
            build_issues.append(f"processingState={processing_state or 'UNKNOWN'} (expected VALID)")
        if expired is True:
            build_issues.append("attached build is expired")
        if uses_non_exempt is None:
            build_issues.append("usesNonExemptEncryption export compliance is unanswered")
        if pre_ver and pre_ver != normalized_version:
            build_issues.append(
                f"build preReleaseVersion {pre_ver!r} != {normalized_version!r}"
            )
        expected_build_clean = str(expected_build or "").strip()
        if expected_build_clean and build_version != expected_build_clean:
            build_issues.append(
                f"attached build number {build_version!r} != expected {expected_build_clean!r}"
            )

        if build_issues:
            checks.append(CheckItem("attached_build", False, "; ".join(build_issues)))
        else:
            ver_label = f"{pre_ver or normalized_version} ({build_version or b_id})"
            checks.append(
                CheckItem(
                    "attached_build",
                    True,
                    f"build {ver_label}, VALID, expired={expired}, usesNonExemptEncryption={uses_non_exempt}",
                )
            )

    # 5. App Info, primary category & age rating
    app_infos = client.get_all(f"/apps/{resolved_app_id}/appInfos?limit=10")
    app_info_item = select_editable_app_info(app_infos)
    app_info_id = str(app_info_item["id"])
    primary_cat = _fetch_optional(client, f"/appInfos/{app_info_id}/primaryCategory")
    age_rating = _fetch_optional(client, f"/appInfos/{app_info_id}/ageRatingDeclaration")

    meta_struct_issues: list[str] = []
    if primary_cat is None:
        meta_struct_issues.append("appInfo primaryCategory is missing")
    if age_rating is None:
        meta_struct_issues.append("appInfo ageRatingDeclaration is missing")

    if meta_struct_issues:
        checks.append(
            CheckItem(
                "app_info_category_and_age_rating",
                False,
                "; ".join(meta_struct_issues),
            )
        )
    else:
        assert primary_cat is not None and age_rating is not None
        checks.append(
            CheckItem(
                "app_info_category_and_age_rating",
                True,
                f"primaryCategory={primary_cat.get('id')}, ageRatingDeclaration={age_rating.get('id')}",
            )
        )

    # 6. Localizations (App Info + Version)
    all_ios_versions = client.get_all(
        f"/apps/{resolved_app_id}/appStoreVersions?filter[platform]=IOS&limit=20"
    )
    has_prior_release = any(
        (v.get("attributes") or {}).get("appStoreState") in HISTORICAL_RELEASE_STATES
        for v in all_ios_versions
        if str(v.get("id")) != ver_id
    )
    is_update = has_prior_release or (
        len(all_ios_versions) <= 1 and normalized_version not in ("1.0", "1.0.0")
    )
    require_whats_new = is_update and not allow_empty_whats_new

    remote_info_locs = _index_by_locale(
        client.get_all(f"/appInfos/{app_info_id}/appInfoLocalizations?limit=50")
    )
    remote_ver_locs = _index_by_locale(
        client.get_all(f"/appStoreVersions/{ver_id}/appStoreVersionLocalizations?limit=50")
    )

    loc_issues: list[str] = []
    urls_to_check: list[str] = []

    if not remote_ver_locs:
        loc_issues.append("No appStoreVersionLocalizations found")
    for req_loc in req_locales:
        if req_loc not in remote_ver_locs:
            loc_issues.append(f"{req_loc}: missing appStoreVersionLocalization")
        if req_loc not in remote_info_locs:
            loc_issues.append(f"{req_loc}: missing appInfoLocalization")

    checked_locales = sorted(remote_ver_locs.keys())
    for locale in checked_locales:
        v_attrs = remote_ver_locs[locale].get("attributes") or {}
        info_loc = remote_info_locs.get(locale)
        if info_loc is None:
            if locale not in req_locales:
                loc_issues.append(f"{locale}: missing matching appInfoLocalization")
        else:
            i_attrs = info_loc.get("attributes") or {}
            name_val = str(i_attrs.get("name") or "").strip()
            subtitle_val = str(i_attrs.get("subtitle") or "").strip()
            privacy_url = str(i_attrs.get("privacyPolicyUrl") or "").strip()
            if not name_val:
                loc_issues.append(f"{locale}: appInfo name is empty")
            elif len(name_val) > DEFAULT_LIMITS["name"]:
                loc_issues.append(f"{locale}: appInfo name exceeds {DEFAULT_LIMITS['name']} chars")
            if len(subtitle_val) > DEFAULT_LIMITS["subtitle"]:
                loc_issues.append(
                    f"{locale}: appInfo subtitle exceeds {DEFAULT_LIMITS['subtitle']} chars"
                )
            if not privacy_url or not _is_http_url(privacy_url):
                loc_issues.append(f"{locale}: privacyPolicyUrl is missing or invalid ({privacy_url!r})")
            else:
                urls_to_check.append(privacy_url)

        desc_val = str(v_attrs.get("description") or "").strip()
        kw_val = str(v_attrs.get("keywords") or "").strip()
        promo_val = str(v_attrs.get("promotionalText") or "").strip()
        support_url = str(v_attrs.get("supportUrl") or "").strip()
        marketing_url = str(v_attrs.get("marketingUrl") or "").strip()
        whats_new_val = str(v_attrs.get("whatsNew") or "").strip()

        if not desc_val:
            loc_issues.append(f"{locale}: description is empty")
        elif len(desc_val) > DEFAULT_LIMITS["description"]:
            loc_issues.append(
                f"{locale}: description exceeds {DEFAULT_LIMITS['description']} chars"
            )
        if not kw_val:
            loc_issues.append(f"{locale}: keywords is empty")
        elif len(kw_val) > DEFAULT_LIMITS["keywords"]:
            loc_issues.append(f"{locale}: keywords exceeds {DEFAULT_LIMITS['keywords']} chars")
        if len(promo_val) > DEFAULT_LIMITS["promotionalText"]:
            loc_issues.append(
                f"{locale}: promotionalText exceeds {DEFAULT_LIMITS['promotionalText']} chars"
            )
        if not support_url or not _is_http_url(support_url):
            loc_issues.append(f"{locale}: supportUrl is missing or invalid ({support_url!r})")
        else:
            urls_to_check.append(support_url)
        if marketing_url:
            if not _is_http_url(marketing_url):
                loc_issues.append(f"{locale}: marketingUrl is invalid ({marketing_url!r})")
            else:
                urls_to_check.append(marketing_url)

        if require_whats_new and not whats_new_val:
            loc_issues.append(f"{locale}: whatsNew is empty for update version {normalized_version}")
        elif len(whats_new_val) > DEFAULT_LIMITS["whatsNew"]:
            loc_issues.append(f"{locale}: whatsNew exceeds {DEFAULT_LIMITS['whatsNew']} chars")

    if loc_issues:
        checks.append(CheckItem("localizations", False, "; ".join(loc_issues)))
    else:
        checks.append(
            CheckItem(
                "localizations",
                True,
                f"{len(checked_locales)} locale(s) complete ({', '.join(checked_locales)})",
            )
        )

    # 7. Screenshots
    ss_issues: list[str] = []
    total_complete_screenshots = 0
    for locale in checked_locales:
        loc_id = str(remote_ver_locs[locale]["id"])
        sets = client.get_all(f"/appStoreVersionLocalizations/{loc_id}/appScreenshotSets?limit=50")
        sets_by_type = _index_sets_by_display_type(sets)

        for req_dtype in req_display_types:
            if req_dtype not in sets_by_type:
                ss_issues.append(f"{locale}: missing required screenshot set {req_dtype}")

        locale_non_empty_sets = 0
        for s in sets:
            dtype = str((s.get("attributes") or {}).get("screenshotDisplayType") or "UNKNOWN")
            items = client.get_all(f"/appScreenshotSets/{s['id']}/appScreenshots?limit=50")
            if len(items) > MAX_SCREENSHOTS_PER_SET:
                ss_issues.append(
                    f"{locale} {dtype}: {len(items)} screenshots exceed limit {MAX_SCREENSHOTS_PER_SET}"
                )
            if not items:
                if dtype in req_display_types:
                    ss_issues.append(f"{locale} {dtype}: screenshot set is empty")
                continue

            locale_non_empty_sets += 1
            for item in items:
                item_name = str((item.get("attributes") or {}).get("fileName") or item.get("id") or "?")
                state, err_detail = _extract_delivery_state(item)
                if state != "COMPLETE":
                    detail_suffix = f" ({err_detail})" if err_detail else ""
                    ss_issues.append(
                        f"{locale} {dtype} {item_name}: state={state or 'UNKNOWN'}{detail_suffix}"
                    )
                else:
                    total_complete_screenshots += 1

        if locale_non_empty_sets == 0 and not req_display_types:
            ss_issues.append(f"{locale}: no non-empty screenshot sets")

    if ss_issues:
        checks.append(CheckItem("screenshots", False, "; ".join(ss_issues)))
    else:
        req_desc = ", ".join(req_display_types) if req_display_types else "all present"
        checks.append(
            CheckItem(
                "screenshots",
                True,
                f"{total_complete_screenshots} COMPLETE screenshot(s) across {len(checked_locales)} locale(s) ({req_desc})",
            )
        )

    # 8. App Review Detail
    review_item = _fetch_review_detail(client, ver_id)
    if review_item is None:
        checks.append(
            CheckItem(
                "review_detail",
                False,
                "appStoreReviewDetail not found for this iOS version",
            )
        )
    else:
        r_attrs = review_item.get("attributes") or {}
        review_issues: list[str] = []
        for field in ("contactFirstName", "contactLastName", "contactPhone", "contactEmail"):
            if not str(r_attrs.get(field) or "").strip():
                review_issues.append(f"{field} is empty")
        notes_val = str(r_attrs.get("notes") or "").strip()
        if not notes_val:
            review_issues.append("notes is empty")
        elif len(notes_val) > DEFAULT_LIMITS["reviewNotes"]:
            review_issues.append(f"notes exceeds {DEFAULT_LIMITS['reviewNotes']} chars")
        demo_required = r_attrs.get("demoAccountRequired")
        if demo_required is True:
            if not str(r_attrs.get("demoAccountName") or "").strip():
                review_issues.append("demoAccountName is empty while demoAccountRequired=true")
            if not str(r_attrs.get("demoAccountPassword") or "").strip():
                review_issues.append("demoAccountPassword is empty while demoAccountRequired=true")

        if review_issues:
            checks.append(CheckItem("review_detail", False, "; ".join(review_issues)))
        else:
            checks.append(
                CheckItem(
                    "review_detail",
                    True,
                    f"contact={r_attrs.get('contactEmail')}, demoAccountRequired={demo_required}, notes={len(notes_val)} chars",
                )
            )

    # 9. URL reachability
    unique_urls = list(dict.fromkeys(urls_to_check))
    if not check_urls:
        checks.append(CheckItem("url_reachability", True, "Skipped (--skip-url-checks)"))
    elif not unique_urls:
        checks.append(
            CheckItem("url_reachability", False, "No valid http(s) URLs found to verify")
        )
    else:
        url_results: list[str] = []
        url_failures: list[str] = []
        for url in unique_urls:
            ok, detail = url_check_fn(url)
            if ok:
                url_results.append(f"{url} ({detail})")
            else:
                url_failures.append(f"{url} ({detail})")
        if url_failures:
            checks.append(CheckItem("url_reachability", False, "; ".join(url_failures)))
        else:
            checks.append(CheckItem("url_reachability", True, "; ".join(url_results)))

    # 10. Existing iOS review submissions
    submissions = client.get_all(
        f"/apps/{resolved_app_id}/reviewSubmissions?filter[platform]=IOS&limit=20"
    )
    active_conflicts: list[str] = []
    reusable_sub_id: str | None = None
    for sub in submissions:
        sub_id = str(sub.get("id") or "")
        sub_state = str((sub.get("attributes") or {}).get("state") or "")
        if sub_state in ACTIVE_SUBMISSION_STATES:
            active_conflicts.append(f"{sub_id} ({sub_state})")
        elif sub_state in REUSABLE_SUBMISSION_STATES and reusable_sub_id is None and sub_id:
            reusable_sub_id = sub_id

    if active_conflicts:
        checks.append(
            CheckItem(
                "existing_submissions",
                False,
                f"Conflicting active review submission(s): {', '.join(active_conflicts)}",
            )
        )
    else:
        checks.append(
            CheckItem(
                "existing_submissions",
                True,
                f"No active submission conflict (reusable={reusable_sub_id or 'none'})",
            )
        )

    return ReadinessReport(
        app_id=resolved_app_id,
        app_name=app_name,
        version=normalized_version,
        version_id=ver_id,
        version_state=ver_state,
        build_version=build_version,
        reusable_submission_id=reusable_sub_id,
        checks=tuple(checks),
    )


def submit_for_review(
    client: Any,
    version: str,
    app_id: str = DEFAULT_APP_STORE_ID,
    bundle_id: str = DEFAULT_BUNDLE_ID,
    required_locales: str | tuple[str, ...] | list[str] = (),
    required_display_types: str | tuple[str, ...] | list[str] = DEFAULT_REQUIRED_DISPLAY_TYPES,
    expected_build: str | None = None,
    allow_empty_whats_new: bool = False,
    check_urls: bool = True,
    url_check_fn: UrlCheckFn = check_url_reachable,
    submit: bool = False,
) -> dict[str, Any]:
    """Run all readiness checks, abort on any failure, and optionally submit for review."""
    report = run_readiness_checks(
        client=client,
        version=version,
        app_id=app_id,
        bundle_id=bundle_id,
        required_locales=required_locales,
        required_display_types=required_display_types,
        expected_build=expected_build,
        allow_empty_whats_new=allow_empty_whats_new,
        check_urls=check_urls,
        url_check_fn=url_check_fn,
    )

    print(
        f"Target App: {report.app_name} (id={report.app_id}) | "
        f"iOS Version: {report.version} (id={report.version_id}, state={report.version_state}) | "
        f"Build: {report.build_version or 'none'}"
    )
    for item in report.checks:
        tag = "PASS" if item.passed else "FAIL"
        print(f"[{tag}] {item.name}: {item.detail}")

    failed = [item for item in report.checks if not item.passed]
    if failed:
        print(
            f"Readiness summary: {len(failed)} check(s) failed out of {len(report.checks)}:"
        )
        for item in failed:
            print(f"  - {item.name}: {item.detail}")
        raise SyncError(
            f"Readiness check failed with {len(failed)} issue(s); "
            f"refusing to submit iOS {report.version} for review."
        )

    if not submit:
        print(
            f"ALL CHECKS PASSED ({len(report.checks)}/{len(report.checks)}): "
            f"iOS {report.version} (build {report.build_version}) is ready to submit for App Review. "
            "(check-only mode; no submission performed)"
        )
        return {
            "passed": True,
            "submitted": False,
            "submission_id": None,
            "checks": len(report.checks),
        }

    # All checks passed -> create or reuse reviewSubmission, link version, submit
    if report.reusable_submission_id:
        sub_id = report.reusable_submission_id
        print(f"[REUSE] reviewSubmission {sub_id}")
    else:
        created = client.request(
            "POST",
            "/reviewSubmissions",
            {
                "data": {
                    "type": "reviewSubmissions",
                    "attributes": {"platform": "IOS"},
                    "relationships": {
                        "app": {"data": {"type": "apps", "id": report.app_id}}
                    },
                }
            },
        )
        sub_id = str((created.get("data") or {}).get("id") or "")
        if not sub_id:
            raise SyncError("Failed to create reviewSubmission in App Store Connect.")
        print(f"[CREATE] reviewSubmission {sub_id}")

    existing_items = client.get_all(f"/reviewSubmissions/{sub_id}/items?limit=50")
    already_linked = any(
        _resolve_submission_item_version_id(it) == report.version_id for it in existing_items
    )
    if already_linked:
        print(f"[KEEP] iOS {report.version} ({report.version_id}) already in reviewSubmission {sub_id}")
    else:
        client.request(
            "POST",
            "/reviewSubmissionItems",
            {
                "data": {
                    "type": "reviewSubmissionItems",
                    "relationships": {
                        "reviewSubmission": {
                            "data": {"type": "reviewSubmissions", "id": sub_id}
                        },
                        "appStoreVersion": {
                            "data": {"type": "appStoreVersions", "id": report.version_id}
                        },
                    },
                }
            },
        )
        print(f"[LINK] iOS {report.version} ({report.version_id}) -> reviewSubmission {sub_id}")

    client.request(
        "PATCH",
        f"/reviewSubmissions/{sub_id}",
        {
            "data": {
                "type": "reviewSubmissions",
                "id": sub_id,
                "attributes": {"submitted": True},
            }
        },
    )
    print(f"[SUBMIT] reviewSubmission {sub_id} (submitted=True)")

    # Post-submit read-back verification
    sub_read = (client.request("GET", f"/reviewSubmissions/{sub_id}").get("data") or {})
    sub_state = str((sub_read.get("attributes") or {}).get("state") or "UNKNOWN")

    ver_read = (client.request("GET", f"/appStoreVersions/{report.version_id}").get("data") or {})
    ver_attrs_after = ver_read.get("attributes") or {}
    ver_state_after = str(
        ver_attrs_after.get("appStoreState")
        or ver_attrs_after.get("appVersionState")
        or "UNKNOWN"
    )

    print(
        f"[VERIFY] reviewSubmission {sub_id}: state={sub_state} | "
        f"iOS {report.version}: state={ver_state_after}"
    )

    submitted_states = {"WAITING_FOR_REVIEW", "IN_REVIEW"}
    if sub_state not in submitted_states and ver_state_after not in submitted_states:
        raise SyncError(
            f"Post-submit verification failed for reviewSubmission {sub_id}: "
            f"submission state={sub_state}, version state={ver_state_after}."
        )

    print("Review submission completed and verified.")
    return {
        "passed": True,
        "submitted": True,
        "submission_id": sub_id,
        "submission_state": sub_state,
        "version_state": ver_state_after,
        "checks": len(report.checks),
    }


def build_arg_parser() -> argparse.ArgumentParser:
    """Create CLI argument parser for asc_submit_review.py."""
    parser = argparse.ArgumentParser(
        description="Verify AirLatch iOS App Store readiness and submit for App Review."
    )
    parser.add_argument(
        "--version",
        required=True,
        help="Target iOS App Store version (X.Y or X.Y.Z, e.g. 1.0.1).",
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
    parser.add_argument(
        "--required-locales",
        default="",
        help="Comma-separated required locales (empty verifies all locales present on version).",
    )
    parser.add_argument(
        "--required-display-types",
        default="APP_IPHONE_61",
        help="Comma-separated required ASC ScreenshotDisplayType enums (default: APP_IPHONE_61).",
    )
    parser.add_argument(
        "--expected-build",
        default="",
        help="Optional expected CFBundleVersion / build number (e.g. 41).",
    )
    parser.add_argument(
        "--allow-empty-whats-new",
        action="store_true",
        help="Allow empty whatsNew on update versions.",
    )
    parser.add_argument(
        "--skip-url-checks",
        action="store_true",
        help="Skip live HTTP reachability checks for privacy/support/marketing URLs.",
    )
    mode_group = parser.add_mutually_exclusive_group()
    mode_group.add_argument(
        "--check-only",
        action="store_true",
        help="Run all readiness checks without submitting for review (default).",
    )
    mode_group.add_argument(
        "--submit",
        action="store_true",
        help="Run all readiness checks and submit to App Review only if all checks pass.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    try:
        version = normalize_version(args.version)
        issuer_id, key_id, private_key_pem = load_credentials_from_env()
        client = ASCClient(
            token_provider=lambda: build_jwt(issuer_id, key_id, private_key_pem)
        )
        submit_for_review(
            client=client,
            version=version,
            app_id=args.app_id,
            bundle_id=args.bundle_id,
            required_locales=args.required_locales,
            required_display_types=args.required_display_types,
            expected_build=args.expected_build,
            allow_empty_whats_new=bool(args.allow_empty_whats_new),
            check_urls=not bool(args.skip_url_checks),
            submit=bool(args.submit),
        )
        return 0
    except SyncError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
