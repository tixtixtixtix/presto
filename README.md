# Presto

Identify songs playing around you or on your Mac from Droppy's notch, Dynamic Island, shelf, and Command Center.

A Droplet for [Droppy](https://getdroppy.app), built with [DroppyKit](https://getdroppy.app/docs/droppykit).

## What it does

- **Notch song recognition pill.** Starts in a compact listening pill (with a live audio-driven waveform and inline input source toggle in Apple ShazamKit mode), then expands to show album artwork, song title, artist name, and quick actions when a track is found.
- **Two recognition backends.** Uses macOS's built-in Apple Shortcuts **Recognize Music** action by default (free, no API key required) and enriches album artwork and Apple Music links via Apple's iTunes Search API. You can also switch to direct **Apple ShazamKit** streaming capture in Settings if your host app has the ShazamKit service enabled.
- **Microphone and system audio input (Apple ShazamKit).** In Apple ShazamKit mode, capture ambient music through your chosen microphone (built-in mic, AirPods, USB mic, or Continuity iPhone) or identify internal macOS audio playback via Core Audio process tap (macOS 14.2+) with `ScreenCaptureKit` fallback. In Apple Shortcuts mode, the Shortcut always listens through macOS's default microphone directly.
- **Shelf widget with history, live activity, and Command Center.** Start scans or browse up to 40 recently identified songs from the shelf widget, track active scans beside the notch in a compact live activity, or trigger Presto from Command Center or a global shortcut.
- **Quick actions.** Open matched tracks in Apple Music, Spotify, or YouTube Music, copy `"Title - Artist"` to the clipboard, or scan again with a single click.

## Setup

By default, Presto runs a macOS Shortcut named **Presto Recognize** via `/usr/bin/shortcuts`:

- **One-click install:** Open Presto's **Setup** page in Droppy Settings and click **Install shortcut**. Presto generates the shortcut and runs `/usr/bin/shortcuts sign --mode anyone`, which sends the shortcut file to Apple for signing so Apple Shortcuts can import it cleanly (falling back to local `people-who-know-me` signing when offline).
- **Manual setup:** Prefer not to use Apple's signing service? Open Apple **Shortcuts**, create a new shortcut named `Presto Recognize`, add the built-in **Recognize Music** action (you can turn off **Show When Run** for silent background recognition), and click the refresh button in Presto's Setup page to verify it is detected.

You can rename the shortcut in Presto's Settings or switch the recognition service to **Apple ShazamKit**.

## How to use it

1. Add **Presto** to Droppy's shelf from the widget picker, click its tile in Command Center, or bind a global shortcut in Droppy's Shortcuts settings.
2. Click **Listen** to start identifying the currently playing song.
3. In **Apple ShazamKit** mode, click the input toggle (`Mic` / `System`) in the notch pill or shelf header to switch between Microphone and System audio.
4. When a song is matched, click **Open** to launch the track link or click the copy button to copy `"Title - Artist"`. Switch to the **History** tab on the shelf widget to revisit recent matches.

## Settings

- **Setup:** Step-by-step checklist for adding the macOS shortcut, checking ShazamKit audio permissions, running a live test scan, and choosing your preferred music service (**Apple Music**, **Spotify**, or **YouTube Music**).
- **Recognition:** Choose between **Apple Shortcuts (free)** and **Apple ShazamKit**, and customize the shortcut name.
- **Input:** Applies to **Apple ShazamKit** only. Choose whether ShazamKit defaults to **Microphone** or **System audio**, and pick a specific connected microphone (or follow macOS's system default). Apple Shortcuts always listens through macOS's default microphone.
- **Shortcuts:** View your currently bound global hotkey and jump to Droppy's Shortcuts page to configure it.

## Privacy

- **Microphone (`microphone`):** Used only while actively listening in **Apple ShazamKit** Microphone mode to generate audio signatures and drive the live waveform. Capture stops immediately when a match is found, canceled, or timed out. In Apple Shortcuts mode, Presto does not open the microphone itself; the Shortcut uses macOS's microphone directly.
- **Screen & System Audio Recording (`screen-capture`):** Used only while listening in **Apple ShazamKit** System audio mode to capture internal macOS audio playback. No screen video is recorded or stored.
- **Network (`network-client`):** In Apple Shortcuts mode, matched song title and artist are sent over HTTPS to Apple's public iTunes Search API (`itunes.apple.com/search`) to retrieve album artwork and Apple Music links. When **Spotify** or **YouTube Music** is selected, Presto opens a search URL directly (`open.spotify.com/search/...` or `music.youtube.com/search?q=...`) without extra API requests. In Apple ShazamKit mode, `ShazamKit` matches audio signatures against Apple's Shazam catalog.
- **Shortcuts CLI:** When **Apple Shortcuts** is the selected provider, Presto runs `/usr/bin/shortcuts list` to check whether the shortcut is installed and `/usr/bin/shortcuts run <name>` when you click Listen. If you click **Install shortcut**, Presto runs `/usr/bin/shortcuts sign --mode anyone`, which sends the generated `.shortcut` file to Apple for signing (falling back to local `people-who-know-me` signing when offline); you can alternatively create the shortcut manually in Apple Shortcuts.
- **Clipboard (`clipboard-write`):** Used only when you click Copy to place `"Title - Artist"` on the pasteboard.
- **Preferences:** Your recognition service, music service, shortcut name, input mode, selected microphone, and recent song history (up to 40 tracks) are stored locally in Presto's DroppyKit preference container.

## License

MIT. See [LICENSE](LICENSE).
