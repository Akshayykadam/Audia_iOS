# Audia for Apple silicon Macs

Audia for Mac is distributed through this project's GitHub Releases. It opens
directly into the app: there is no Apple, Audia, YouTube, or Spotify account setup.
Search, playback, local playlists, likes, history, and downloads work without login.
Account-only content and remote account library sync are unavailable.

## Install

1. Download `Audia-macOS-arm64.dmg` from this repository's Releases page.
2. Open the disk image and drag Audia into Applications.
3. Eject the disk image and open Audia from Applications.

The app supports Apple silicon Macs (M-series), with macOS 13.0 or later as the
build's deployment target. Older supported OS versions still need hardware QA;
see the release's validation notes. Intel Macs are not supported by this package.

This build is **ad-hoc signed, not Apple Developer ID signed or notarized**.
No developer account or signing credentials are needed to build it. macOS may
block the first launch of a downloaded copy. If you trust this project and the
download, follow Apple's per-app instructions in System Settings → Privacy &
Security → Open Anyway. Managed Macs may prohibit this. Do not disable Gatekeeper
globally. See [Apple's instructions](https://support.apple.com/en-us/102445).

## Using the Mac app

- Resize the window to show the sidebar and, at wider sizes, the player pane.
- The Mac uses desktop interface sizing, adaptive browse grids, and a compact
  playback bar in narrower windows. See [Mac interface changes](MACOS_UI.md).
- Settings: Command-comma. Search: Command-F.
- Play/pause: Command-Shift-P. Next/previous: Command-Right/Left.
- Show player: Command-Shift-L.
- Open a music link using File → Open Music Link, or use an `audia://` link.
- The volume slider controls Audia's playback volume. System volume and output
  selection remain available through macOS Control Center.
- To keep listening, minimize the app or leave its window open. Quit stops playback.
- Listen Together uses local-network access; allow it when prompted if using
  nearby rooms. Manual room-code entry is available without a camera.

Mobile Live Activities and Dynamic Island are not part of this Mac build. The
iOS widget extension is excluded from the Catalyst app; macOS desktop widgets
are not included. The bundled Safari/share extensions require separate testing
and may be unavailable under macOS restrictions on ad-hoc signed extensions;
the File menu and custom links are the baseline for opening links.

## Data and updates

Mac data is stored in `~/Library/Application Support/Audia`, including the
SQLite library and `Downloads` folder. Preferences use the app's standard
macOS preferences domain. No account library is uploaded or synced by this build.

For updates, quit Audia and replace the app in Applications with the newer copy.
The app does not install updates automatically. Replacing the app preserves
data; removing the app alone does not delete its library or downloads.

Release assets include `SHA256SUMS.txt` for integrity verification:

```sh
shasum -a 256 -c SHA256SUMS.txt
```

## Build from source

Use a Mac with Xcode and its command-line tools, Python 3, and Homebrew:

```sh
brew install gnu-sed pkg-config autoconf automake libtool
./build_mac.sh
```

The first build compiles the pinned FFmpegKit source for Catalyst and resolves
Swift packages. Subsequent builds reuse validated dependencies. No `xcodebuild
-allowProvisioningUpdates`, Apple sign-in, or certificate is required.

Outputs are in `build/mac/`: `Audia.app`, `Audia-macOS-arm64.dmg`,
`Audia-macOS-arm64.zip`, and `SHA256SUMS.txt`. Use `./build_mac.sh --build-only`
to skip packaging. Set `CONFIGURATION=Debug` for a debug build.

The app and its bundled libraries retain their respective open-source licenses.
Source, dependency pins, and build scripts are available in this repository.
