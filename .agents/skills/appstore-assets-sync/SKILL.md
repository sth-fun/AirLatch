---
name: appstore-assets-sync
description: >-
  Validates localized iOS App Store screenshots under packaging/appstore/screenshots,
  triggers the manual GitHub Actions workflow using organization secrets to upload
  and order App Store Connect screenshot sets, and verifies post-sync COMPLETE
  read-back status. Refuses execution if no version is given.
---

# App Store Connect Assets Sync Runbook

Use this project-level skill to validate, upload, reorder, and verify localized iOS App Store screenshots aligned with App Store Connect website categories (`iphone-medium` for `iPhone with Dynamic Island (medium display)` -> `APP_IPHONE_61`, `ipad-13` for `iPad 13" display` -> `APP_IPAD_PRO_3GEN_129`) via the App Store Connect REST API without storing private keys on the local machine.

Always use `zsh` on macOS, use `/opt/homebrew/bin/python3` for Python commands, set proxy environment variables when needed for GitHub CLI commands, and anchor working commands at the `AirLatch` repository root.

---

## Rule 0: Mandatory Version Gate (Do Not Bypass)

You MUST require an explicit target iOS App Store version (`X.Y` or `X.Y.Z`, e.g. `1.0.1`) in the user request before touching files or triggering any workflow.

- If the user did **not** specify a target version, **refuse to execute immediately**, ask the user to supply the exact version number (e.g. `1.0.1`), and stop.
- Never guess or auto-increment the version when none was provided.

---

## Steps

### 1. (Optional) Regenerate Screenshots & Validate Locally

If UI views or localized copy changed since screenshots were last generated, regenerate the PNG sets first:

```zsh
swift scripts/generate-showcase-assets.swift --screenshots-only
```

Run offline validation against `packaging/appstore/screenshots/<locale>/<display>/*.png` (must exit `0` before triggering GitHub Actions):

```zsh
/opt/homebrew/bin/python3 scripts/asc_sync_assets.py \
  --version "<version>" \
  --assets-dir packaging/appstore/screenshots \
  --display-types all \
  --locales all \
  --validate-only
```

This checks:
- Directory structure matches `<assets-dir>/<locale>/<display-folder>/*.png`
- Every PNG is opaque RGB/grayscale (no RGBA alpha channel or `tRNS` chunk)
- Dimensions match App Store Connect category requirements (`iphone-medium` `1206x2622` / `1179x2556`, `ipad-13` `2064x2752` / `2048x2732`)
- Set size is between `1` and `10` screenshots

### 2. Preflight Git Sync, Organization Secrets & Workflow Availability

1. Manual `workflow_dispatch` runs execute on GitHub Actions from `origin/main`. Confirm that [`.github/workflows/sync-appstore-assets.yml`](../../../.github/workflows/sync-appstore-assets.yml), `scripts/asc_sync_assets.py`, and all updated PNG files under `packaging/appstore/screenshots/` are committed and pushed to `origin/main`:

```zsh
git status --short
git rev-list --left-right --count HEAD...origin/main
gh workflow view sync-appstore-assets.yml
```

If screenshots or sync files are modified or untracked locally, stop and ask the user whether to commit and push them to `origin/main` first.

2. Verify required App Manager secrets are configured in the `sth-fun` organization without attempting to extract plaintext:

```zsh
gh secret list --org sth-fun
```

Required secrets:
- Issuer ID: `ASC_APP_MANAGER_ISSUER_ID` -> fallback `ASC_ISSUER_ID`
- Key ID (App Manager): `ASC_APP_MANAGER_KEY_ID`
- Private Key (base64 `.p8`, App Manager): `ASC_APP_MANAGER_PRIVATE_KEY_BASE64`

If any required secret is missing, stop and instruct the user which secret(s) to create.

### 3. Trigger `dry-run` First, Review Diff, Then `apply`

1. Always run `dry-run` first (defaulting to `iphone-medium`, which matches App Store Connect's default `iPhone with Dynamic Island (medium display)` / `APP_IPHONE_61` tab; optionally pass `-f delete_display_types=APP_IPHONE_67` to clean up obsolete sets):

```zsh
gh workflow run sync-appstore-assets.yml \
  -f version="<version>" \
  -f mode=dry-run \
  -f display_types=iphone-medium \
  -f locales=all
```

2. Watch the `dry-run` run to completion and inspect its planned diff (`[CREATE_SET]`, `[KEEP]`, `[UPLOAD]`, `[DELETE]`, `[DELETE_SET]`, `[REORDER]`, `[UNCHANGED]`):

```zsh
gh run list --workflow sync-appstore-assets.yml --limit 3
gh run watch <dry-run-id> --exit-status
gh run view <dry-run-id> --log
```

3. After confirming the `dry-run` plan matches expectations, trigger `apply`:

```zsh
gh workflow run sync-appstore-assets.yml \
  -f version="<version>" \
  -f mode=apply \
  -f display_types=iphone-medium \
  -f locales=all
```

### 4. Verify Post-Sync Read-Back & Report Results

Watch the `apply` workflow run and inspect its logs:

```zsh
gh run list --workflow sync-appstore-assets.yml --limit 3
gh run watch <apply-run-id> --exit-status
gh run view <apply-run-id> --log
```

Confirm:
- Every synced `(locale, displayType)` prints `[VERIFY] <locale> <displayType>: OK (<N> screenshots, all COMPLETE)`.
- Any removed obsolete displayType prints `[VERIFY] <locale> <displayType>: DELETED`.
- The job ends with `Screenshot sync and read-back verification succeeded with zero mismatches.`

Report a concise summary to the user listing the synced version, locales, display types, and GitHub Actions run URL.

---

## Troubleshooting

- **Missing locale on App Store Connect**: `asc_sync_assets.py` refuses cleanly if a local screenshot locale is missing from `appStoreVersionLocalizations`. Run `/appstore-metadata-sync <version>` first so all target version localizations exist.
- **`IMAGE_ALPHA_NOT_ALLOWED`**: Re-generate screenshots with `scripts/generate-showcase-assets.swift` (which flattens onto an opaque sRGB canvas) or strip alpha channels before committing.
- **Display category mapping**: `iphone-medium` uploads native `1206x2622` assets directly to App Store Connect's `iPhone with Dynamic Island (medium display)` (`APP_IPHONE_61`) tab, and `ipad-13` maps to `iPad 13" display` (`APP_IPAD_PRO_3GEN_129`, `2064x2752` / `2048x2732`). If an obsolete set (such as `APP_IPHONE_67`) was previously uploaded, pass `-f delete_display_types=APP_IPHONE_67` to remove it cleanly alongside syncing.
- **HTTP `403` on API calls**: Verify `ASC_APP_MANAGER_KEY_ID` and `ASC_APP_MANAGER_PRIVATE_KEY_BASE64` belong to an App Store Connect API key with the **App Manager** (or **Admin**) role.
