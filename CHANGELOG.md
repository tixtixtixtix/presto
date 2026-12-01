# Changelog

## [1.0.2] - 2026-12-01

- Restored one-click automatic installation for the `Presto Recognize` macOS Shortcut from Setup and the notch pill, generating and signing a ready-to-import `.shortcut` file that extracts track metadata cleanly while keeping the manual setup fallback.

## [1.0.1] - 2026-11-30

- Improved the paired shelf widget layout beside Now Playing on the Home view with a balanced status row, consistent leading badge and artwork presentation across states, and a full-width primary action pill.

## [1.0.0] - 2026-11-29

- Added song recognition powered by macOS Apple Shortcuts (Recognize Music) with automatic iTunes Search metadata and artwork lookup, plus optional direct Apple ShazamKit streaming capture.
- Added selectable Microphone (`AVAudioEngine` with Core Audio device picker) and System audio (Core Audio process tap on macOS 14.2+ with `ScreenCaptureKit` fallback) input modes with an in-notch switcher.
- Added a compact listening pill and expanded match card in the notch with a live audio-driven waveform, one-click `"Title - Artist"` copy, and track opening in Apple Music, Spotify, or YouTube Music (configurable in Setup).
- Added a Droppy shelf widget with Recognize and History tabs, compact live activity, Command Center tile, global shortcut support, and a native Droppy Settings pane.
