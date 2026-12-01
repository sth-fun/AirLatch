---
name: appstore-metadata-sync
description: >-
  Generates per-version WhatsNew and App Review Notes in
  packaging/appstore/metadata.local.json, validates App Store Connect limits,
  triggers the manual GitHub Actions workflow using organization secrets to sync
  iOS localizations and appStoreReviewDetail to App Store Connect, and verifies
  the post-sync read-back result. Refuses execution if no version is given.
---

# App Store Connect Metadata Sync Runbook

Use this project-level skill to update localized iOS App Store metadata (`name`, `subtitle`, `promotionalText`, `keywords`, `description`, `marketingUrl`, `supportUrl`, `privacyPolicyUrl`, and `whatsNew[version]`) plus `appStoreReviewDetail` (`notes[version]`, `demoAccountRequired`, and optional contact fields) via the App Store Connect REST API without storing private keys on the local machine.

Always use `zsh` on macOS, use `/opt/homebrew/bin/python3` for Python commands, set proxy environment variables when needed for GitHub CLI commands, and anchor working commands at the `AirLatch` repository root.

---

## Rule 0: Mandatory Version Gate (Do Not Bypass)

You MUST require an explicit target iOS App Store version (`X.Y` or `X.Y.Z`, e.g. `1.0.1`) in the user request before modifying files or triggering any workflow.

- If the user did **not** specify a target version, **refuse to execute immediately**, ask the user to supply the exact version number (e.g. `1.0.1`), and stop.
- Never guess or auto-increment the version when none was provided.

---

## Steps

### 1. Generate or Update `whatsNew[version]` and `reviewDetail.notes[version]` in Local JSON

Inspect `CHANGELOG.md` and recent git/working-tree iOS changes (under `Apps/AirLatchiOS/` and `Packages/AirLatchCore/`) to draft accurate user-facing release notes and concise App Review instructions for `<version>`:

```zsh
git status --short
git log --no-merges -n 20 --oneline
```

Update `packaging/appstore/metadata.local.json` (gitignored):
- Preserve the existing object structure under `localizations.<locale>.whatsNew`, setting or updating the `"<version>"` key with concise, plain user-facing release notes in each locale's language (`en-US`, `zh-Hans`, `zh-Hant`, `ja`, and any newly added locales).
- Set or update `reviewDetail` with `"demoAccountRequired": false` and `"notes": { "<version>": "..." }`:
  - Explain clearly for Apple App Review how to test `<version>` (e.g., no account/sign-in required, iOS app is a local Bluetooth LE companion for the free notarized AirLatch Mac app downloadable at `https://airlatch.sthfun.app`, plus any new UI/flow changed in `<version>`).
  - Omit `contactFirstName`/`contactLastName`/`contactPhone`/`contactEmail` unless intentionally updating them, so existing review contact details on App Store Connect stay untouched.
- If the user asked to add a new language, add a complete object under `localizations.<locale>` containing `displayName`, `name`, `subtitle`, `promotionalText`, `keywords`, `description`, `marketingUrl`, `supportUrl`, `privacyPolicyUrl`, and `whatsNew["<version>"]`.
- Keep all strings strictly within `limits` (`name <= 30`, `subtitle <= 30`, `promotionalText <= 170`, `keywords <= 100`, `description <= 4000`, `whatsNew <= 4000`, `reviewNotes <= 4000`).

Run offline validation (must exit `0` before touching GitHub Actions):

```zsh
/opt/homebrew/bin/python3 scripts/asc_sync_metadata.py \
  --version "<version>" \
  --metadata packaging/appstore/metadata.local.json \
  --validate-only
```

### 2. Preflight Organization Secrets & Workflow Availability

1. Check that [`.github/workflows/sync-appstore-metadata.yml`](../../../.github/workflows/sync-appstore-metadata.yml) and `scripts/asc_sync_metadata.py` exist on the repository's default remote branch (`origin/main`), since manual `workflow_dispatch` runs execute from the remote default branch:

```zsh
git ls-remote --heads origin main
gh workflow view sync-appstore-metadata.yml
```

If the workflow or sync script is not yet pushed on `origin/main`, stop and ask the user whether to commit and push them first.

2. Verify required secrets are present in the `sth-fun` organization (or repository) without ever attempting to read or extract secret plaintext:

```zsh
gh secret list --org sth-fun
gh secret list
```

Secret resolution inside `sync-appstore-metadata.yml` keeps the TestFlight Developer key (`ASC_KEY_ID` / `ASC_PRIVATE_KEY_BASE64`) strictly isolated from the App Manager key:
- Issuer ID: `ASC_APP_MANAGER_ISSUER_ID` -> fallback `ASC_ISSUER_ID` (reuses existing team org secret)
- Key ID (App Manager): `ASC_APP_MANAGER_KEY_ID`
- Private Key (base64 `.p8`, App Manager): `ASC_APP_MANAGER_PRIVATE_KEY_BASE64`

If any required secret (`ASC_ISSUER_ID`, `ASC_APP_MANAGER_KEY_ID`, `ASC_APP_MANAGER_PRIVATE_KEY_BASE64`) is missing, stop and instruct the user which secret(s) to create.

### 3. Encode Local JSON & Trigger `dry-run` Then `apply`

1. Compress `packaging/appstore/metadata.local.json` with gzip + base64 and confirm the payload length is well under GitHub `workflow_dispatch`'s 65,535-character limit:

```zsh
PAYLOAD=$(/opt/homebrew/bin/python3 -c 'import sys; sys.path.insert(0, "scripts"); import asc_sync_metadata as asc; print(asc.encode_metadata_gzip_base64(asc.load_metadata("packaging/appstore/metadata.local.json")))')
echo "payload_chars=${#PAYLOAD}"
```

2. Always trigger a `dry-run` first so the exact diff against live App Store Connect state is inspected before writing:

```zsh
gh workflow run sync-appstore-metadata.yml \
  -f version="<version>" \
  -f mode=dry-run \
  -f metadata_gzip_base64="$PAYLOAD"
```

Wait for the `dry-run` run to finish and review its output (`[CREATE]`, `[UPDATE]`, `[UNCHANGED]`):

```zsh
RUN_ID=$(gh run list --workflow sync-appstore-metadata.yml --limit 1 --json databaseId --jq '.[0].databaseId')
gh run watch "$RUN_ID" --exit-status
gh run view "$RUN_ID" --log
```

3. After verifying the `dry-run` diff matches expectations (and checking with the user if any unexpected destructive/live change is shown), trigger `apply`:

```zsh
gh workflow run sync-appstore-metadata.yml \
  -f version="<version>" \
  -f mode=apply \
  -f metadata_gzip_base64="$PAYLOAD"
```

### 4. Verify Post-Sync Read-Back & Report Results

Watch the `apply` workflow run to completion and inspect its logs:

```zsh
APPLY_RUN_ID=$(gh run list --workflow sync-appstore-metadata.yml --limit 1 --json databaseId --jq '.[0].databaseId')
gh run watch "$APPLY_RUN_ID" --exit-status
gh run view "$APPLY_RUN_ID" --log
```

Confirm:
- Every locale prints `[VERIFY] <locale>: appInfo=OK, version=OK`.
- When `reviewDetail` is configured in `metadata.local.json`, logs print `[VERIFY] appStoreReviewDetail: OK`.
- The job ends with `Sync and read-back verification succeeded with zero mismatches.`

Report a concise summary to the user listing the synced version, updated/created locales, and the GitHub Actions run link.

---

## Troubleshooting

- **HTTP `403` on API calls**: Verify that `ASC_APP_MANAGER_KEY_ID` and `ASC_APP_MANAGER_PRIVATE_KEY_BASE64` belong to an API key with the **App Manager** (or **Admin**) role in App Store Connect (*Users and Access → Integrations → App Store Connect API → Team Keys*), kept separate from the TestFlight `ASC_KEY_ID` / `ASC_PRIVATE_KEY_BASE64` secrets.
- **Target iOS version missing**: `scripts/asc_sync_metadata.py` refuses cleanly if `<version>` has not been created yet in App Store Connect. Create `<version>` in App Store Connect first, then re-run `dry-run` and `apply`.
- **`appInfoLocalizations` read-only / HTTP `409`**: App-level fields (`name`, `subtitle`, `privacyPolicyUrl`) can only be modified when an editable `appInfo` (`PREPARE_FOR_SUBMISSION` / `DEVELOPER_REJECTED` / `REJECTED`) exists alongside an editable version submission.
