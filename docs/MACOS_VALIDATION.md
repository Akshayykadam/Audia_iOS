# Mac build validation

Validated locally on 13 December 2026 with Xcode 27.2 (27B52) on an Apple silicon
Mac. This is a local development validation record, not a claim that every
supported Mac/OS combination has been tested.

## Passed

- Catalyst arm64 FFmpegKit source build, pinned to v9.0.0 revision
  `a724ed99583dcfe2af497c794fdd6b24ddd54a4e`.
- Catalyst Debug compilation and the `build_mac.sh --build-only` path.
- Catalyst Release compilation and complete `build_mac.sh` packaging.
- Standalone app launch without login, provisioning, or an Apple identity.
- Guest search populated live results and guest streaming reached native audio
  playback with advancing elapsed time.
- Downloaded a complete Opus song and remuxed it into a 4.2 MB `.mka` file.
- Relaunched the Release app and played that downloaded song through the native
  engine. Logs confirmed a `file://` source; elapsed time advanced to nine seconds.
- Native Playback menu paused the downloaded song.
- Native application Settings command opened Settings.
- File → Open Music Link displayed the link-entry dialog and Cancel dismissed it.
- Sidebar, wide-window player pane, local download listing, queue restoration,
  and local storage count were visible in the running app.
- All embedded frameworks had versioned Mac bundle layouts, arm64 binaries,
  and resolvable `@rpath` framework dependencies.
- `codesign --verify --deep --strict` passed for the ad-hoc signed app.
- Main executable is arm64 with `MACCATALYST` platform metadata.
- Exported app reports minimum macOS 13.0 and version 0.0.6 (build 6).
- DMG integrity verification and both SHA-256 checksums passed.
- Existing iOS device Debug target compiled successfully after the changes.

## Still needs broader device testing

- Oldest supported macOS and additional M-series models.
- A fresh downloaded/quarantined copy on a separate Mac, including Gatekeeper's
  per-app approval flow. Ad-hoc signing does not provide notarization.
- USB/Bluetooth/AirPlay output switching, hardware media keys, sleep/wake,
  external monitors, camera permissions, and extended playback sessions.
- Podcast playback, video switching/rendering, EQ/spatial modes, full accessibility
  testing, and Listen Together between physical devices.
- Safari/share extension registration and operation under ad-hoc signing.
- The GitHub Actions workflow has been written but has not run remotely.

The Mac package excludes the iOS widget extension and mobile Live Activities.
Mac desktop widgets, automatic updates, and account library sync are not included.
Mac account sign-in and account-sync settings are disabled as requested.

## Artifacts and release workflow

The local deliverables are `build/mac/Audia-macOS-arm64.dmg`,
`build/mac/Audia-macOS-arm64.zip`, and `build/mac/SHA256SUMS.txt`.
The first packaged artifacts were approximately 34 MB (DMG) and 30 MB (ZIP).

Run the **Build Mac app** GitHub Actions workflow manually to obtain downloadable
build artifacts. Pushing a `mac-v*` tag builds the app and creates a **draft**
GitHub Release with the DMG, ZIP, and checksums. It does not mark the Mac release
as the repository's latest release, preserving existing iOS latest-download links.
Review the draft and attach the installation/validation notes before publishing.

No tag, commit, push, remote workflow run, or public release was created during
this local implementation.
