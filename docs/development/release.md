# Release workflow

Run `make release-check` before packaging. This verifies the local Release
build and tests without changing versions, submitting to Apple or publishing.
Review skipped tests, the changelog and screenshots for changed UI.
Only run the packaging script for an intended release. Replace X.Y.Z with
the chosen version. The local check does not verify access to Developer ID,
Sparkle or notary credentials. Confirm those separately on the release Mac.

```sh
scripts/release.sh X.Y.Z
```

- **What it does.** Sets the version, builds an archive and exports it for
  Developer ID. It notarizes and staples the app, packs a DMG, then signs,
  notarizes and staples that too. It signs the DMG for Sparkle and writes
  everything into `releases/<version>/` (gitignored): `Termstead.dmg`,
  `appcast.xml`, `notes.html` and the Homebrew cask `termstead.rb`.
- **Apple can hold a submission for days** (the first ones were held a week, and
  cleared after a thread in the developer forums' Notarization section). A script
  left waiting that long gets killed with the session that started it. Check
  `xcrun notarytool history --keychain-profile termstead-notary` instead, and
  once the submission is accepted, `scripts/release.sh <version> --resume` reuses
  `releases/<version>/export`: Gatekeeper already passes that build online, so
  it is stapled rather than sent again, and the script carries on with the DMG.
- **Nothing is published by it.** Publishing is manual and happens only when
  Pavel says so:
  1. Commit and tag `v<version>`, then push.
  2. Create a GitHub release on that tag with `Termstead.dmg` **and**
     `appcast.xml`.
  3. Copy the cask to `Casks/` in `pkhorenyan/homebrew-tap` and push it.
- **Versions.** The version lives in `project.yml` and in README's version
  badge; the script sets both. The build number (`CURRENT_PROJECT_VERSION`)
  is what Sparkle compares, so it only ever goes up. The `Unreleased` section of
  CHANGELOG.md becomes the version's section and the release notes.
- **Needs, on the Mac that releases:**
  - the "Developer ID Application" certificate (team `YHQLC8PBT3`);
  - notarytool credentials saved as the keychain profile `termstead-notary`;
  - Sparkle's EdDSA private key in the login keychain. Its public half is
    `SUPublicEDKey` in Info.plist.
  - macOS asks once whether `codesign` and `sign_update` may use those keys.
- **The EdDSA key cannot be replaced** without breaking updates for everyone
  already installed. Keep a backup of it: `generate_keys -x <file>`, from
  `build/SourcePackages/artifacts/sparkle/Sparkle/bin/`.
- **The appcast is a release asset.** `SUFeedURL` is
  `releases/latest/download/appcast.xml`, so it always reads the newest
  release's copy. A release without it strands every installed copy on the
  previous version.
- **The updater never starts in a developer's launch** (`AppUpdater`: Debug
  builds, tests, any `-sb-*` flag). Otherwise it would offer to replace the
  build under test with the published one.
