# Audia on Apple silicon Macs: implementation plan

Prepared 13 December 2026. Updated after implementation: the Catalyst Debug and Release apps now build, and local GitHub-ready DMG/ZIP artifacts have been generated. See [validation results](MACOS_VALIDATION.md) and [installation instructions](MACOS_INSTALL.md).

**Scope update requested by the user:** GitHub distribution only, no Apple account or signing credentials, and no in-app account sign-in. The implementation uses ad-hoc signing; Developer ID/notarization and App Store work below are optional future distribution options. The iOS widget extension is excluded, and native Mac widget parity is deferred. The original broader roadmap is retained below for reference.

## Recommended direction

Ship an **arm64 Mac Catalyst app** through GitHub Releases as an ad-hoc signed `.dmg` and `.zip`, without Apple account setup. Keep the iPhone/iPad app and share its services, database, playback engines, and most views. Target Apple silicon Macs generally, including MacBook Air/Pro, Mac mini, iMac, and Mac Studio. One arm64 build covers compatible M-series machines; separate builds per chip generation are unnecessary.

The exported app declares **macOS 13.0 as its minimum**; oldest-OS hardware testing remains pending. Raise the minimum if necessary rather than assuming an iOS version translates directly to the same macOS version. Intel/universal builds are outside the first release scope.

| Route | What it gives us | Assessment |
|---|---|---|
| iPhone/iPad app on Apple silicon | Existing iOS app through Apple's Mac App Store compatibility route | Smallest adaptation effort, but depends on App Store distribution and offers limited desktop adaptation. Does not turn our IPA release into a normal Mac installer. |
| Mac Catalyst | A Mac application using the existing UIKit/SwiftUI app | Recommended balance of reuse, desktop behavior, and direct distribution. |
| Native macOS SwiftUI/AppKit target | Most control over Mac interaction and system integration | Viable later; substantial work replacing UIKit views, image types, lifecycle, and platform integrations. |

## Findings in this repository

- `Audia.xcodeproj/project.pbxproj` currently defines Audia plus share, Safari, and widget extensions. The project uses the iOS SDK, iOS 16 deployment target, and iPhone/iPad device families. No explicit Catalyst enablement was found.
- `Audia/ContentView.swift` already has an iPad sidebar at 680 points and an optional player pane at 1,060 points. This is a useful desktop foundation, but its `UIDevice` idiom gate needs a Mac-aware layout decision.
- `build_ipa.sh` explicitly disables `arm64-mac-catalyst` and `x86-64-mac-catalyst` when building FFmpegKit. All eight local FFmpegKit XCFramework manifests currently contain only iOS device and simulator arm64 slices. This blocks linking them into a Catalyst app.
- Cached MPVKit artifacts include arm64 Catalyst and macOS slices, including Libmpv. This is encouraging, but a successful full app link and runtime playback remain unverified.
- The dependency lockfile records MPVKit 1.0.0, GRDB 6.29.3, Nuke 12.9.0, and Marquee 0.3.0. Vendored SwiftyTube declares iOS 16 and macOS 13. Platform declarations alone do not prove Catalyst compatibility.
- `NativeAudioEngine.swift` uses MPVKit's Libav modules. `DownloadManager.swift` also imports `ffmpegkit` and calls `FFmpegKit.execute`. Removing the custom frameworks requires a replacement for that execution path; it is not just a project setting change.
- `PlayerController`, `PodcastPlayerController`, `Equalizer`, `DriftCorrector`, and the volume UI depend on iOS audio-session behavior. Video uses a UIKit host for a Metal layer.
- Widgets use UIKit images and ActivityKit guards. Sharing, camera QR scanning, haptics, clipboard access, and download background tasks also require platform checks.
- Current entitlements contain an App Group and Keychain group. The Mac app's signing, sandbox decisions, and extension access must be configured and tested separately.

## Phase 1: prove the toolchain and binary dependencies

Estimated effort: 2–4 engineering days, with additional time if FFmpeg needs upstream changes.

- [ ] Use an isolated branch. Record the working iOS build configuration and preserve the existing dependency pins.
- [ ] Select and document the Xcode version, SDKs, provisional minimum macOS version, arm64 architecture, and Catalyst UI idiom.
- [ ] Enable Catalyst for the app and create a shared `Audia-Mac` scheme. Use conditional settings/configuration for Mac signing, plist keys, entitlements, framework embedding, and extension dependencies.
- [ ] Initially exclude unported extensions from the Mac scheme while keeping them available to iOS. Build the app shell first; extensions are separate deliverables below.
- [ ] Extend the FFmpeg build to include arm64 Catalyst. Preserve iOS device and simulator slices in the resulting artifacts. Do not reuse a cached directory just because it exists: validate required platform slices and build configuration.
- [ ] Preserve the existing `fk_` framework renaming and install-name handling that avoids collisions with MPVKit's FFmpeg libraries. Validate dependencies with `otool`, platform metadata with `vtool`, and architectures with `lipo`.
- [ ] Confirm every linked/transitively embedded framework supports Catalyst arm64 and the deployment target. Pin/checksum reproducible binary inputs.
- [ ] If the custom FFmpegKit route fails, evaluate replacing its download/remux operation with direct libav calls or AVFoundation where the formats permit. Compare stream copy, metadata, cancellation, error reporting, codec support, and downloaded-file compatibility before choosing.
- [ ] Compile a Catalyst Debug app and demonstrate one online audio track, one downloaded track, and a video on an actual Apple silicon Mac.

**Exit condition:** reproducible local arm64 Catalyst build with working basic playback and a known dependency strategy. Re-estimate the remaining schedule after this gate.

## Phase 2: platform behavior and feature parity

Estimated effort: 4–7 engineering days.

- [ ] Introduce small platform adapters where behavior differs: audio session/output, feedback, sharing, file access, and app lifecycle. Use `targetEnvironment(macCatalyst)` when distinguishing Catalyst from iOS; `canImport(UIKit)` also succeeds on Catalyst.
- [ ] Audit each AVAudioSession API for Catalyst availability and behavior. Keep compatible APIs; replace or guard unsupported category, activation, interruption, routing, and notification assumptions.
- [ ] Test speaker, wired/USB interface, Bluetooth/AirPods, and output changes during playback. Recover from sample-rate changes and audio-engine reconfiguration.
- [ ] Separate app playback gain from system output volume. Replace unsupported MPVolumeView behavior with app volume; provide only supported route selection. Avoid private system-volume mechanisms.
- [ ] Preserve music/podcast ownership of playback and Now Playing information. Verify media keys, headset controls, play/pause, seek, skip, artwork, and position reporting.
- [ ] Validate EQ, limiter, normalization, spatial processing, playback speed, gapless transitions, and saved device profiles. Adapt output identifiers rather than mapping every desktop device to an iPhone category.
- [ ] Validate video rendering, Retina scaling, window resizing, external displays, full screen, and transitions between audio and video. Review mpv's hardware decoding and exclusive-audio defaults for Mac behavior.
- [ ] Adapt download lifecycle without depending on iOS background-task guarantees. Support cancellation, partial-file cleanup, retry, offline restart, and shutdown. Window minimization is distinct from app termination and system sleep.
- [ ] Test SwiftyTube WebKit cipher/PoToken resources, signed-out streaming, sign-in sheets, redirects, cookies, refresh, logout, and Keychain persistence. Do not assume iPhone sessions transfer to the Mac.
- [ ] Confirm SQLite migrations, library/history/queue restoration, podcast subscriptions and episode position, Spotify/YouTube playlist imports, lyrics, and locale settings.
- [ ] Use appropriate sandbox storage locations. Decide the default download folder and support user-selected import/export folders with persistent permissions where needed. Avoid hardcoded iOS container assumptions.
- [ ] Validate custom URL schemes and link routing on cold launch and while running. Audit universal-link setup separately; a custom scheme does not establish universal links.
- [ ] Test Listen Together discovery, hosting, joining, Bonjour, WebSocket reconnect, drift correction, and firewall/local-network permission behavior between Mac and iPhone/iPad.
- [ ] Make camera scanning optional, with manual room code/link entry always available. Provide camera usage configuration and any required entitlement only if scanning ships.
- [ ] Make haptics a harmless no-op where unavailable; validate clipboard actions, share popovers, alerts, and file pickers.

**Exit condition:** all core features work on Mac, with explicit user-facing fallbacks for platform-specific functions.

## Phase 3: desktop interface

Estimated effort: 3–5 engineering days.

- [ ] Reuse the sidebar and player pane, but base presentation on available window space and Mac environment. Avoid relying solely on `.pad` checks.
- [ ] Define default/minimum window size, restore window geometry, handle full screen, and test compact, medium, and wide windows plus external displays.
- [ ] Start with one main window to match the singleton playback/router architecture. Define what closing the window does, how Dock activation reopens it, and how Quit stops playback and saves state.
- [ ] Add application menus and commands for search, settings, navigation, playback, queue, and window actions. Suggested shortcuts: Command-F search, Command-comma settings, Space playback when text input is not focused, and documented previous/next commands.
- [ ] Provide visible alternatives for swipe-only operations and long-press menus. Test right-click menus, trackpad scrolling, hover states, keyboard focus, tab traversal, and queue reordering.
- [ ] Adapt sheets, popovers, title bars/toolbars, row density, typography, and player controls to mouse use. Check Satoshi font registration on Mac.
- [ ] Audit VoiceOver labels/order, contrast, Reduce Motion, text scaling, light/dark modes, and keyboard-only use.
- [ ] Supply a Mac app icon, menu labels, About panel, acknowledgements, and Mac-specific installation/settings text. Remove references to unavailable mobile-only affordances from the Mac interface.

**Exit condition:** the app works comfortably with keyboard and mouse across supported window sizes.

## Phase 4: extensions and system integration

Estimated effort: 2–5 engineering days; may follow the first core beta.

| Feature | Plan |
|---|---|
| Safari web extension | Reuse JS/HTML/CSS; configure supported Mac/Catalyst extension packaging, signing, messages, URL opening, and Safari enablement instructions. Test installed release behavior. |
| Share extension | Audit the UIKit implementation and responder/UIApplication opening paths. Use supported extension APIs; create a Mac-compatible target where required. Keep ordinary in-app sharing available if deferred. |
| Widgets | Determine the supported macOS WidgetKit target arrangement, port image handling and interactive intents, and test App Group access and timeline updates on the minimum OS. Do not assume embedding the iOS extension produces a Mac widget. |
| Live Activities / Dynamic Island | Treat separately from Mac widgets. Audit actual SDK/platform availability and supported presentation; omit unsupported mobile-specific UI and use Now Playing/player controls as the baseline. `canImport(ActivityKit)` alone is insufficient. |
| Menu bar player / launch at login | Optional after core release. Requires an explicit product decision and appropriate platform integration. |

**Exit condition:** each extension is either tested and signed for Mac or explicitly excluded and documented in release notes.

## Phase 5: distribution and repeatable releases

Estimated effort: 2–4 engineering days, excluding account setup and external processing delays.

- [ ] Confirm Apple Developer Program access and availability of Developer ID signing and notarization credentials. Local development builds and public distribution have different requirements.
- [ ] Decide Mac bundle identifier, version/build numbering, App Group/Keychain access, and any Catalyst identifier derivation. Test upgrades before changing identifiers after release.
- [ ] Choose App Sandbox policy for direct distribution. If enabled, configure required outbound networking, incoming Listen Together connections, camera, App Groups, and user-selected file access. Mac App Store distribution has its own sandbox requirements.
- [ ] Configure hardened runtime for the Developer ID release and sign all nested frameworks/extensions correctly. Add exceptions only when a demonstrated dependency requires them.
- [ ] Create a dedicated Mac build/archive/export script; retain the iOS IPA path. Use a Catalyst destination such as `generic/platform=macOS,variant=Mac Catalyst` and verify the exported executable is arm64 with correct Catalyst metadata.
- [ ] Package the exported `.app` into `Audia-macOS-arm64.dmg` (and optionally ZIP), submit for notarization, inspect results, staple supported deliverables, and verify Gatekeeper acceptance on a clean machine.
- [ ] Add CI for iOS regression builds and Catalyst arm64 builds. Secure signing credentials, validate binary caches, retain symbols/logs, publish checksums, and attach Mac artifacts to GitHub Releases.
- [ ] Add installation, minimum OS, supported architecture, upgrade, troubleshooting, and feature-parity documentation. Keep the IPA/AltStore source specific to iOS.
- [ ] Choose an update policy: manual GitHub downloads for v1; evaluate a signed automatic updater later if compatible with Catalyst and the chosen sandbox/distribution setup.
- [ ] Include GPL source/build instructions and third-party notices matching the distributed binaries. Review the exact codec/library configurations and service authorization requirements for the chosen distribution channel.
- [ ] Treat Mac App Store availability as a separate project decision. Audia's third-party streaming/download functionality requires evaluation against Apple's review rules and relevant authorizations; do not promise acceptance.

**Exit condition:** a clean Mac can install, launch, use, and upgrade the notarized release without a development environment.

## Release verification matrix

Test the oldest supported macOS version and the current supported release. Include an M1-class Mac and a newer Apple silicon machine if available; use at least one clean non-development user account or machine.

| Area | Required checks |
|---|---|
| Installation | Downloaded/quarantined artifact, signature, notarization, first launch, upgrade, uninstall/reinstall behavior |
| Architecture | arm64 app, correct Catalyst platform, all transitive binaries present, no Rosetta requirement |
| Playback | Music/podcasts/video, pause/seek/skip, queue, repeat/shuffle, gapless, offline, expired URLs |
| Audio outputs | Built-in, Bluetooth, wired/USB, device switching, sample-rate changes, media keys, other apps playing audio |
| Lifecycle | Minimize, close/reopen, full screen, sleep/wake, network loss/reconnect, app quit during playback/download |
| Data | DB migrations, restart, downloaded file integrity, storage limits, auth refresh/logout, no accidental data loss on update |
| Desktop UI | Narrow/wide windows, external monitor, keyboard focus, text-input shortcut conflicts, right-click, accessibility |
| Networking | Local-network allow/deny, firewall allow/deny, Listen Together host/join, VPN, offline recovery |
| Integrations | Cold/warm deep links, Safari/share extensions, widgets/intents, camera unavailable/permission denied |
| Regression | iPhone and iPad build/launch, music and podcast playback, downloads, widgets, sharing, existing release script |

Use unit tests for substantive new platform-independent logic, focused integration checks for storage/network/playback, and real-device manual testing for audio, media keys, lifecycle, camera, extensions, and Gatekeeper. Compilation alone is not a release gate.

## Schedule and priorities

The ranges above total approximately **13–25 engineering days** for one developer: roughly **3–5 working weeks**, with contingency for FFmpeg/toolchain issues and extension work. These are planning estimates, not measured implementation results. Account access, signing setup, external processing, and App Store review can add elapsed time.

1. **First runnable build:** finish the dependency spike and core playback.
2. **Core beta:** desktop audio, auth, storage, downloads, window behavior, and essential commands. Deferred integrations must be disabled and disclosed.
3. **Public core release:** complete release matrix, signing/notarization, reproducible packaging, documentation, and iOS regressions.
4. **Feature-parity follow-up:** any deferred Safari/share/widget work, then optional menu bar player and automatic updates.

Recommended working assumptions: Catalyst, Apple silicon only, direct GitHub distribution, one main window, provisional macOS 13 minimum, and core playback before extension parity. The first implementation task is enabling arm64 Catalyst FFmpeg artifacts and proving a full app link.

## Primary references

- [Apple: create a Mac version of an iPad app](https://developer.apple.com/help/account/capabilities/create-a-mac-version-of-an-ipad-app)
- [Apple: turn on Mac Catalyst](https://developer.apple.com/tutorials/mac-catalyst/turning-on-mac-catalyst)
- [Apple: iPhone/iPad availability on Apple silicon Macs](https://developer.apple.com/help/app-store-connect/manage-your-apps-availability/manage-availability-of-iphone-and-ipad-apps-on-macs-with-apple-silicon)
- [Apple: notarizing macOS software](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
- [Apple: distributing Safari web extensions](https://developer.apple.com/documentation/safariservices/distributing-your-safari-web-extension)
- [Apple: App Review Guidelines, including 5.2.3](https://developer.apple.com/app-store/review/guidelines/)
