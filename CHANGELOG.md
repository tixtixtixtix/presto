# Changelog

## [1.0.5] - 2026-12-28

- Dropped the custom Audio access permission row from Setup (Droppy shows Microphone and Screen Recording under What it can do on DroppyKit 1.30.0+) and updated Setup progress to 2 steps.
- Removed `.bordered` and `.borderedProminent` button style overrides in Command Center so controls inherit Droppy's native style.
- Added a 1-tap `Use Shortcuts` recovery action with clearer copy when ShazamKit is unavailable, and cleared stale errors when switching recognition providers.

## [1.0.4] - 2026-12-02

- Raised `minAppVersion` to `17.0.0` for DroppyKit `1.30.0` compatibility and dropped `@_weakLinked` from `DroppyKit` imports so `minAPI` checks are strictly enforced.
- Removed the internal YouTube Music search API lookup in favor of direct `music.youtube.com` search URLs.
- Moved `AVAudioEngine` and Core Audio process tap startup and teardown onto dedicated serial queues off the main actor so the notch never stalls.
- Stopped opening the microphone or system audio tap in Apple Shortcuts mode, added an animated synthetic listening waveform across the notch pill, shelf widget, live activity, and Command Center, kept a non-interactive `Mic` indicator pill in the notch, and clarified that input selection applies to Apple ShazamKit only.
- Scoped `/usr/bin/shortcuts list` checks to Apple Shortcuts mode only, documented Apple's shortcut signing step in `README.md`, and replaced em dashes in UI text.

## [1.0.3] - 2026-12-01

- Adopted Droppy's native 28pt Liquid Glass tab bar (`DropletGlassTabBar`, DroppyKit 1.30.0) on the shelf widget with hover tooltips and a soft blur-fade page transition between Recognize and History.
- Matched the listening, no-match, and error notch pill width to the 440pt main shelf widget, enlarged matched album artwork to 88pt with corner radii concentric to Droppy's notch or Dynamic Island shell, and doubled live waveform height with boosted audio meter sensitivity.
- Improved responsiveness and efficiency by isolating 30 Hz waveform updates from unrelated views, preallocating and caching `AudioLevelMeter` DSP buffers, caching `ScreenCaptureKit` audio formats, using O(1) Core Audio device lookup, and switching History scrolling to `LazyVStack` with native destructive Clear History confirmation.
- Modularized recognition backends, concurrent metadata enrichment, state stores, shelf compositions, and Settings subpages.

## [1.0.2] - 2026-12-01

- Restored one-click automatic installation for the `Presto Recognize` macOS Shortcut from Setup and the notch pill, generating and signing a ready-to-import `.shortcut` file that extracts track metadata cleanly while keeping the manual setup fallback.

## [1.0.1] - 2026-11-30

- Improved the paired shelf widget layout beside Now Playing on the Home view with a balanced status row, consistent leading badge and artwork presentation across states, and a full-width primary action pill.

## [1.0.0] - 2026-11-29

- Added song recognition powered by macOS Apple Shortcuts (Recognize Music) with automatic iTunes Search metadata and artwork lookup, plus optional direct Apple ShazamKit streaming capture.
- Added selectable Microphone (`AVAudioEngine` with Core Audio device picker) and System audio (Core Audio process tap on macOS 14.2+ with `ScreenCaptureKit` fallback) input modes with an in-notch switcher.
- Added a compact listening pill and expanded match card in the notch with a live audio-driven waveform, one-click `"Title - Artist"` copy, and track opening in Apple Music, Spotify, or YouTube Music (configurable in Setup).
- Added a Droppy shelf widget with Recognize and History tabs, compact live activity, Command Center tile, global shortcut support, and a native Droppy Settings pane.
