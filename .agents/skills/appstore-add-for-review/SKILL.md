---
name: appstore-add-for-review
description: >-
  Strictly verifies every App Store Connect submission prerequisite for a target
  iOS version (build validity and export compliance, copyright, category and age
  rating, localized metadata and WhatsNew, COMPLETE screenshots, App Review
  contact and Notes, live URLs, and absence of conflicting submissions), stops
  and reports all issues without modifying anything if any check fails, and
  submits for App Review via GitHub Actions only when every check passes.
  Refuses execution if no version is given.
---

# App Store Connect Add-for-Review Gate Runbook

Use this project-level skill to run an automated pre-submission audit and submit an iOS App Store version via the App Store Connect REST API (`reviewSubmissions` and `reviewSubmissionItems`) without storing private keys locally.

Always use `zsh` on macOS, use `/opt/homebrew/bin/python3` for Python commands, set proxy environment variables when needed for GitHub CLI commands, and anchor working commands at the `AirLatch` repository root.

---

## Rule 0: Mandatory Version Gate (Do Not Bypass)

You MUST require an explicit target iOS App Store version (`X.Y` or `X.Y.Z`, e.g. `1.0.1`) in the user request before running any workflow.

- If the user did **not** specify a target version, **refuse to execute immediately**, ask the user to supply the exact version number (e.g. `1.0.1`), and stop.
- Never guess or auto-increment the version when none was provided.

## Rule 1: Read-Only Check & Strict Stop-on-Failure Gate

This skill is strictly a **verify-and-submit gate**:
- NEVER edit `metadata.local.json`, localized strings, review notes, screenshots, or builds inside this skill.
- Always execute `mode=check-only` first and inspect the full log before triggering `mode=submit`.
- If **any** readiness check fails (`[FAIL]`): **stop immediately**, summarize every failed item cleanly for the user, and point them to the proper remediation tool:
  - Missing/outdated localization fields, `whatsNew`, or `appStoreReviewDetail.notes`: run `/appstore-metadata-sync <version>`.
  - Missing or non-`COMPLETE` screenshots: run `/appstore-assets-sync <version>`.
  - Unattached/expired build, unanswered export compliance, missing copyright, primary category, age rating, or contact info: fix in App Store Connect (or attach the build) first.
- Never bypass or waive failed checks without explicit user confirmation (e.g. if `--skip-url-checks` or `--allow-empty-whats-new` would ever be needed, ask first).

---

## Steps

### 1. Preflight Workflow Availability & Organization Secrets

Confirm `.github/workflows/submit-appstore-review.yml` and `scripts/asc_submit_review.py` exist on `origin/main` and that the required App Manager secrets are configured in `sth-fun`:

```zsh
git status --short
gh workflow view submit-appstore-review.yml
gh secret list --org sth-fun
```

Required secrets:
- Issuer ID: `ASC_APP_MANAGER_ISSUER_ID` -> fallback `ASC_ISSUER_ID`
- Key ID (App Manager): `ASC_APP_MANAGER_KEY_ID`
- Private Key (base64 `.p8`, App Manager): `ASC_APP_MANAGER_PRIVATE_KEY_BASE64`

If the workflow/script is not pushed to `origin/main` yet, or any secret is missing, stop and inform the user.

### 2. Run Strict `check-only` Readiness Gate

Trigger `submit-appstore-review.yml` with `mode=check-only` (which performs zero App Store Connect writes):

```zsh
OUT=$(gh workflow run submit-appstore-review.yml \
  -f version="<version>" \
  -f mode=check-only \
  -f required_locales="en-US,ja,zh-Hans,zh-Hant" \
  -f required_display_types="APP_IPHONE_61" 2>&1)
echo "$OUT"
CHECK_RUN_ID=$(printf "%s" "$OUT" | grep --color=never -Eo "actions/runs/[0-9]+" | head -n 1 | cut -d/ -f3 | tr -cd "0-9")
if [ -z "$CHECK_RUN_ID" ]; then
  sleep 3
  CHECK_RUN_ID=$(gh run list --workflow submit-appstore-review.yml --limit 1 --json databaseId -q ".[0].databaseId" | tr -cd "0-9")
fi
gh run watch "$CHECK_RUN_ID" --exit-status
```

Even if `gh run watch` exits non-zero (which happens intentionally whenever any `[FAIL]` check triggers exit code `1`), inspect the full log output:

```zsh
gh run view "$CHECK_RUN_ID" --log
```

Evaluate the output:
- Look for every `[PASS]` and `[FAIL]` line across:
  1. `version_state` (`PREPARE_FOR_SUBMISSION` / rejected editable states)
  2. `copyright`
  3. `release_type`
  4. `attached_build` (`VALID`, not expired, `usesNonExemptEncryption` answered, marketing version match)
  5. `app_info_category_and_age_rating` (`primaryCategory` and `ageRatingDeclaration` present)
  6. `localizations` (`en-US`, `ja`, `zh-Hans`, `zh-Hant` complete with `name`, `subtitle`, `description`, `keywords`, `privacyPolicyUrl`, `supportUrl`, and `whatsNew` on updates)
  7. `screenshots` (`APP_IPHONE_61` sets present per locale, all `COMPLETE`)
  8. `review_detail` (`contactFirstName`, `contactLastName`, `contactPhone`, `contactEmail`, non-empty `notes`, valid demo account credentials if required)
  9. `url_reachability` (live HTTP 2xx/3xx for `privacyPolicyUrl`, `supportUrl`, `marketingUrl`)
  10. `existing_submissions` (no conflicting `WAITING_FOR_REVIEW` / `IN_REVIEW` / `CANCELING` submission)
- **If ANY check failed**: STOP HERE. Do NOT run `mode=submit`. Report every `[PASS]`/`[FAIL]` item and exact remediation steps to the user.

### 3. Submit to App Review (Only After All Checks Pass)

Once `check-only` reports `ALL CHECKS PASSED`, trigger `mode=submit`:

```zsh
OUT=$(gh workflow run submit-appstore-review.yml \
  -f version="<version>" \
  -f mode=submit \
  -f required_locales="en-US,ja,zh-Hans,zh-Hant" \
  -f required_display_types="APP_IPHONE_61" 2>&1)
echo "$OUT"
SUBMIT_RUN_ID=$(printf "%s" "$OUT" | grep --color=never -Eo "actions/runs/[0-9]+" | head -n 1 | cut -d/ -f3 | tr -cd "0-9")
if [ -z "$SUBMIT_RUN_ID" ]; then
  sleep 3
  SUBMIT_RUN_ID=$(gh run list --workflow submit-appstore-review.yml --limit 1 --json databaseId -q ".[0].databaseId" | tr -cd "0-9")
fi
gh run watch "$SUBMIT_RUN_ID" --exit-status
gh run view "$SUBMIT_RUN_ID" --log
```

Confirm in the full log:
- `[VERIFY] reviewSubmission <id>: state=WAITING_FOR_REVIEW | iOS <version>: state=WAITING_FOR_REVIEW` (or `IN_REVIEW`)
- `Review submission completed and verified.`

Report a concise summary to the user with the submitted version, build number, submission ID/state, and GitHub Actions run URL.

---

## Troubleshooting

- **HTTP `403` on submission endpoints**: Confirm `ASC_APP_MANAGER_KEY_ID` and `ASC_APP_MANAGER_PRIVATE_KEY_BASE64` belong to an API key with the **App Manager** or **Admin** role.
- **`notes` or `contactEmail` missing**: Run `/appstore-metadata-sync <version>` with `reviewDetail` populated in `packaging/appstore/metadata.local.json`, or fill missing contact info in App Store Connect first.
- **`UNRESOLVED_ISSUES` returned after `submitted=true`**: Apple's server-side validation detected a store requirement outside the preflight checks (such as paid app agreement, tax/banking, pricing territory availability, or build compliance); inspect the App Store Connect API error detail in the workflow log or web UI.
