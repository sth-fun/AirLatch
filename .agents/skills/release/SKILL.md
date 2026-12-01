---
name: release
description: >-
  Automates preparing, validating, tagging, directly publishing AirLatch
  releases to GitHub without manual draft confirmation, and syncing release
  metadata to SthFun-Site. Use whenever the user asks to cut, bump, prepare,
  tag, or publish an AirLatch release.
---

# AirLatch Autonomous Release Runbook

Use this project-level skill when cutting an **AirLatch** release. All version bumps, changelog updates, verification gates, tagging, and GitHub Release publication run end-to-end without waiting on a manual Draft approval step.

Always use `zsh` on macOS, use `/opt/homebrew/bin/python3` for Python commands, and keep working paths anchored at the `AirLatch` repository root.

---

## Steps

### 1. Pre-flight Checks

Verify you are on `main`, synced with `origin/main`, and have a clean working tree:

```zsh
git status --short
git branch --show-current
git fetch origin main --tags
git rev-list --left-right --count HEAD...origin/main
```

Stop and resolve uncommitted work or branch divergence before continuing. Ensure `DESIGN.md` remains untracked (`git ls-files DESIGN.md` must be empty).

### 2. Resolve Target Version & Bump Manifests (If Needed)

Check current manifest versions and existing tags:

```zsh
/opt/homebrew/bin/python3 scripts/release_meta.py verify
git tag --list "v*" --sort=-v:refname
```

- **If releasing the current manifest version** (for example `1.0.0` when tag `v1.0.0` does not yet exist): skip `bump` and keep `X.Y.Z` as is.
- **If bumping** (`patch`, `minor`, `major`, or explicit `X.Y.Z` supplied by the user): predict the next commit count (`CURRENT_PLUS_ONE=$(( $(git rev-list --count HEAD) + 1 ))`) and update `AirLatch.xcodeproj/project.pbxproj`, `packaging/homebrew/airlatch.rb`, and `scripts/release-macos.sh` in one command:

```zsh
/opt/homebrew/bin/python3 scripts/release_meta.py bump --version <patch|minor|major|X.Y.Z> --build-number "$(( $(git rev-list --count HEAD) + 1 ))"
```

### 3. Generate / Update `CHANGELOG.md`

Inspect commits since the previous `v*` tag (or full history for the initial release):

```zsh
prev_tag=$(git tag --list "v*" --sort=-v:refname | head -n 1)
if [[ -n "$prev_tag" ]]; then
  git log --no-merges --oneline "${prev_tag}..HEAD"
else
  git log --no-merges --oneline
fi
```

Update [CHANGELOG.md](../../../CHANGELOG.md):
- Keep an empty `## [Unreleased]` heading at the top.
- Add or update `## [X.Y.Z] - YYYY-MM-DD` grouped under `### Added`, `### Changed`, or `### Fixed`.
- **User-facing changelog rule (strict)**:
  - Include ONLY user-visible features, behavior changes, or notable user-impacting fixes written in plain, non-technical English.
  - Do **not** list internal refactors, CI/workflow/build/packaging/script changes, test suites, dependency pinning, or internal symbol/module names.
  - Condense all internal refactors, optimizations, ops/tooling work, and minor bug fixes into a single bullet under `### Fixed`: `- Fixed various bugs and improved stability.`
- Verify extraction succeeds:

```zsh
/opt/homebrew/bin/python3 scripts/extract_changelog.py --tag vX.Y.Z
```

*(CI falls back to `git log` if a changelog entry is missing, but every tagged release should have curated notes in `CHANGELOG.md`.)*

### 4. Run Full Verification Gates

Execute every local test and build check before committing or tagging:

```zsh
/opt/homebrew/bin/python3 -m unittest discover -s scripts -p "test_*.py" -v
/opt/homebrew/bin/python3 scripts/release_meta.py verify
cd Packages/AirLatchCore && swift test && cd ../..
xcodebuild -project AirLatch.xcodeproj -scheme AirLatchMac -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO build
xcodebuild -project AirLatch.xcodeproj -scheme AirLatchiOS -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO build
```

### 5. Commit Prep Changes, Tag, and Push

Stage and commit any version bump or `CHANGELOG.md` updates (if `git status --short` is non-empty):

```zsh
git add -- AirLatch.xcodeproj/project.pbxproj packaging/homebrew/airlatch.rb scripts/release-macos.sh CHANGELOG.md
git commit -m "chore(release): prepare vX.Y.Z"
```

Verify final version and build number (`git rev-list --count HEAD`) against the tag:

```zsh
/opt/homebrew/bin/python3 scripts/release_meta.py verify --tag vX.Y.Z
```

Create the annotated tag and push both `main` and `vX.Y.Z`:

```zsh
git tag -a vX.Y.Z -m "Release vX.Y.Z"
git push origin main
git push origin vX.Y.Z
```

### 6. Monitor GitHub Actions & Verify Public Release

Watch [`.github/workflows/release.yml`](../../../.github/workflows/release.yml) and verify attached macOS artifacts:

```zsh
gh run list --workflow release.yml --limit 3
gh run watch <run-id> --exit-status
gh release view vX.Y.Z --json tagName,name,isDraft,url,assets --jq '{tag: .tagName, name: .name, draft: .isDraft, url: .url, assets: [.assets[] | {name, size, digest, url}]}'
```

Expected assets for build `#N`:
- `AirLatch-vX.Y.Z-buildN-macos.dmg`
- `appcast.xml` (signed with `SPARKLE_EDDSA_PRIVATE_KEY` when configured)

- If iOS TestFlight secrets are configured in GitHub Actions, `release.yml` also archives `AirLatchiOS` and uploads the build to App Store Connect / TestFlight automatically.

### 7. Sync Website Metadata in `SthFun-Site`

After `gh release view vX.Y.Z` confirms the release is published (`draft: false`) and returns the DMG `size`, 64-character `sha256` digest, and `url`, sync the sibling `SthFun-Site` repository so `https://airlatch.sthfun.app` and its Worker fallback reflect `vX.Y.Z` (`build #N`) immediately:

1. Locate and fast-forward `SthFun-Site` (defaulting to sibling `../SthFun-Site`):

```zsh
STHFUN_SITE_DIR="${STHFUN_SITE_DIR:-../SthFun-Site}"
if [[ ! -d "$STHFUN_SITE_DIR/.git" ]]; then
  echo "SthFun-Site checkout not found at $STHFUN_SITE_DIR; update SthFun-Site manually."
fi
git -C "$STHFUN_SITE_DIR" status --short
git -C "$STHFUN_SITE_DIR" switch main
git -C "$STHFUN_SITE_DIR" pull --ff-only origin main
```

   If `SthFun-Site` is unavailable locally, remind the user to update `SthFun-Site` manually.

2. Update the files below using the published `vX.Y.Z`, build `#N`, DMG filename (`AirLatch-vX.Y.Z-buildN-macos.dmg`), byte `size` and formatted MB (`(bytes / (1024 * 1024)).toFixed(2)`), Cloudflare proxy download URL `https://airlatch.sthfun.app/downloads/vX.Y.Z/AirLatch-vX.Y.Z-buildN-macos.dmg`, `releaseUrl` (`https://github.com/sth-fun/AirLatch/releases/tag/vX.Y.Z`), and 64-char `sha256` (stripping any `sha256:` prefix):
   - `src/worker.js` — update `AIRLATCH_FALLBACK` (`tag`, `version`, `buildNumber`, `published: true`, `releaseUrl`, `assets.dmg.{name, size, url, sha256}`).
   - `sites/airlatch/index.html` — update static pre-hydration elements (`#hero-version-text`, `#hero-dl-dmg` `href` and `#hero-dl-dmg-label`, `#release-badge`, `#file-dmg`, `#size-dmg`, `#sha-dmg`, `#card-dl-dmg` `href`, `#release-notes-link` `href`).
   - `sites/home/index.html` — update the `#airlatch-version` pill whenever `vX.Y.Z` changes.

3. Build, commit, and push `SthFun-Site` (keeping `dist/` untracked):

```zsh
npm --prefix "$STHFUN_SITE_DIR" run build
git -C "$STHFUN_SITE_DIR" add -- src/worker.js sites/airlatch/index.html
# Add sites/home/index.html as well if modified:
git -C "$STHFUN_SITE_DIR" add -- sites/home/index.html
git -C "$STHFUN_SITE_DIR" commit -m "chore(airlatch): update vX.Y.Z build N release metadata"
git -C "$STHFUN_SITE_DIR" push origin main
```

4. After Cloudflare Workers Builds finishes auto-deploying (~30s), verify all live endpoints (including Sparkle `appcast.xml` version/signature and proxied DMG download) return `vX.Y.Z` (`build #N`):

```zsh
curl -sS https://airlatch.sthfun.app/api/latest-release
curl -sS https://airlatch.sthfun.app/ | grep -E "AirLatch-vX\.Y\.Z-buildN-macos\.dmg|<sha256>"
curl -fsS https://airlatch.sthfun.app/appcast.xml | grep -E "sparkle:version|sparkle:shortVersionString|sparkle:edSignature|AirLatch-vX\.Y\.Z-buildN-macos\.dmg"
curl -fsSI https://airlatch.sthfun.app/downloads/vX.Y.Z/AirLatch-vX.Y.Z-buildN-macos.dmg | head -n 10
```

### 8. Optional: Local Developer ID Notarization, Homebrew Cask & TestFlight

- For locally notarized Developer ID `.dmg` packaging (instead of CI), run `./scripts/release-macos.sh --version X.Y.Z --team-id YOUR_TEAM_ID --notary-profile AirLatchNotary` and update `sha256` + upload to the release.
- Update [packaging/homebrew/airlatch.rb](../../../packaging/homebrew/airlatch.rb) with the published `.dmg` SHA-256 when distributing via Homebrew.
- For TestFlight-only verification without cutting a GitHub Release tag, run the `Release` workflow manually via `workflow_dispatch` with an empty `tag` and `upload_ios_testflight=true`. Promote verified TestFlight builds directly to App Store review in App Store Connect without re-uploading.

---

## Rollback (If a Published Release Has Issues)

Since releases publish directly without Draft staging, delete a broken release and clean its remote/local tag cleanly via:

```zsh
gh release delete vX.Y.Z -y --cleanup-tag
git tag -d vX.Y.Z
```
