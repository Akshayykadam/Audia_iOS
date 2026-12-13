# Mac interface changes

The Mac app now uses Catalyst's **Optimize for Mac** interface (`UIDeviceFamily`
6), with desktop dimensions and typography independent of the iPhone/iPad UI.

- A 184-point sidebar with compact navigation rows and a Settings selection state.
- A 304-point player inspector with a flat edge, subdued artwork background,
  natural-height artwork and controls, and an Up Next preview.
- A full-width compact transport when the window cannot accommodate the inspector.
- Adaptive mood grids shared by Search and the full moods screen; card columns
  respond to the width available after the sidebar and player are laid out.
- Compact artwork-and-title headers for playlists, albums, artists, podcasts,
  and downloads, instead of the mobile full-width hero treatment.
- Adaptive Library shortcut tiles, an empty playlist state, and a consistent canvas.
- Settings constrained to a readable width, with native switches and an icon column.
- Smaller toolbar buttons, song rows, artwork corners, and semantic type sizes.
- Content clipping at the central pane boundary and desktop-safe hero positioning,
  preventing artwork from bleeding into neighboring panes or the title bar.
- Opaque root headers on Mac, replacing long touch-screen scrims that dimmed rows.
- Hover feedback on mood cards and desktop controls, plus tooltips on player actions.

The inspector appears at 1,040 points or wider. Smaller windows use the compact
transport and can open a separate player overlay. The minimum window size is
800 × 560 points; the app no longer imposes an arbitrary maximum window size.

Local visual review covered the standard 1,024-point window and a maximized
1,512-point MacBook window. The mood grid changed from four to five columns in
those observed layouts, with the inspector appearing in the larger window.
Mobile typography, grids, touch controls, and hero layouts retain their existing
platform branches.

Build the updated GitHub packages with `./build_mac.sh`. The resulting DMG, ZIP,
and checksums replace the previous files in `build/mac/`.
