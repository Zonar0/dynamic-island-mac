# Dynamic Island for Mac
---This app is style in is Beta version, it will be updated with time---

A native macOS app that brings an iPhone-style **Dynamic Island** to any Mac, including Macs without a notch and external displays (TVs, monitors, an iPad in Sidecar). It sits at the top of the screen and turns into a music player, a timer, a notification center and a system dashboard.

Written in Swift and SwiftUI, with no third-party dependencies. It builds with the Xcode Command Line Tools alone, so you don't need Xcode.

<p align="center">
  <img src="docs/screenshots/player.png" width="640" alt="Music player">
</p>

> The interface follows your Mac's language: **English, French, Spanish, German and Italian** (English for any other language).

> [!IMPORTANT]
> **Permissions and privacy.** To work, Dynamic Island asks macOS for several permissions (Accessibility, Automation, audio recording, Bluetooth, Calendars, Desktop and Downloads folders). They let it read what is shown on screen and drive system menus. They are all optional, and each feature works only with the ones you grant.
>
> **Your data stays on your Mac.** Settings, statistics and tokens are saved locally in `~/Library/Application Support/DynamicIsland/` and `~/Library/Logs/DynamicIsland/`. **There is no server**: no backend, no account, no analytics, no telemetry, and nothing is ever sent to the developer. The only network requests go straight from your Mac to public services, and only for the features you use: [LRCLIB](https://lrclib.net) for lyrics, the Spotify Web API if you connect your account, and YouTube thumbnails.

---

## Features

### Media
- **Spotify, YouTube and every other app**: Apple Music, Podcasts, VLC, Deezer / SoundCloud / Twitch in the browser… anything that shows up in macOS "Now Playing".
- Artwork, progress bar with seeking, play/pause, previous/next, **shuffle (including Spotify Smart Shuffle) and repeat-one**.
- **Liked Songs heart**: filled when the current track is already in your Spotify library; one click to add or remove it.
- **Synced lyrics**: Apple Music style, word-by-word, timed to what you actually hear (output latency is compensated, e.g. for a TV over HDMI). Lyrics come from [LRCLIB](https://lrclib.net).
- Spotify **queue**, **animated Canvas** artwork, Spotify volume, audio output picker, AirPlay.
- **Equalizer synced to the real audio** (FFT of the system output, only while something plays) and a **glowing halo** in the artwork's colors that pulses with the beat.
- **Listening statistics**: time listened per day, top artists and tracks (stored locally).

<p align="center">
  <img src="docs/screenshots/lyrics.png" width="520" alt="Synced lyrics">
</p>

### Timer
- Pomodoro (focus / short break / long break), countdown with presets, stopwatch, task name.
- Optional automatic Focus mode via Shortcuts, plus focus statistics with streaks.

<p align="center">
  <img src="docs/screenshots/timer.png" width="520" alt="Timer">
</p>

### Notifications and live activities
- **App notifications mirrored in the island** (Messages, WhatsApp, Mail…). The system banner in the top-right corner can be hidden so they *only* appear in the island.
- **Reply to Messages** straight from the island, click to open the sending app, **accept / decline calls** (FaceTime, iPhone via Continuity).
- Optional **read-aloud** of notifications, with music/video automatically ducked while the voice speaks.
- Live activities side by side, like on iPhone: microphone / camera in use, downloads, screen recording, Focus mode, Caps Lock.
- **Screenshot preview**: drag the thumbnail into any app, or copy / open / send it to the shelf / reveal it in Finder.
- Battery (plugged / unplugged / low / reached 80 %), AirPods and Bluetooth devices, Wi-Fi / VPN, AirDrop, calendar reminders.
- **Volume and brightness HUD** inside the island instead of the system overlay. It also works on external displays: brightness over DDC/CI, and a software volume for TVs over HDMI.

<p align="center">
  <img src="docs/screenshots/call.png" width="420" alt="Incoming call">
  <img src="docs/screenshots/screenshot-preview.png" width="420" alt="Screenshot preview">
</p>
<p align="center">
  <img src="docs/screenshots/volume-hud.png" width="420" alt="Volume HUD">
  <img src="docs/screenshots/charging.png" width="420" alt="Charging">
</p>

### AirPods
- Switch **Noise Cancellation / Adaptive / Transparency / Off** from the island, shown only when the AirPods are the current audio output.

### System
- A "System" tab with CPU, memory, CPU temperature, battery (time left, health, cycle count), network speed, VPN, Low Power Mode toggle, Focus, and accessory batteries.

<p align="center">
  <img src="docs/screenshots/system.png" width="520" alt="System tab">
</p>

### Customization
- **Notch** or **bubble** style with a smooth morph between them; position left / center / right.
- Themes (black, artwork color, graphite, midnight, custom), accent color, idle animations, haptics, UI sounds.
- **Fits the notch automatically** on MacBooks that have one (MacBook Pro 14"/16", MacBook Air M2 and later): the island wraps around the camera housing and never draws anything under it.
- **Works on every connected display**, with one island per screen. Size is automatic (based on each screen) or manual (width and height), with **size presets remembered per display** and right-click to switch. On small screens the island shrinks so it never covers menu-bar items.
- A settings window in the macOS System Settings style, with search.
- **Localized** in English, French, Spanish, German and Italian, following the Mac's language.

### Crash and debug log
- If the app stopped unexpectedly, an alert in the island explains why at the next launch (crash, frozen interface, or forced quit), with a button to open the details.
- **Settings › Log** lists the macOS crash reports in plain language (what happened, where in the code, whether a newer build already fixes it, and the log lines just before the crash), the interface hangs caught by a watchdog with the main-thread call stack, and the debug log with a level filter and search.
- "Copy everything for diagnosis" gathers the version, recent crashes, hangs and the end of the log into one block of text to paste into a bug report.
- The log lives in `~/Library/Logs/DynamicIsland/DynamicIsland.log` (2 MB, rotated). "Detailed log" adds technical messages for troubleshooting.

<p align="center">
  <img src="docs/screenshots/theme-artwork.png" width="520" alt="Artwork theme">
</p>

---

## Performance

Dynamic Island is built to stay out of the way. Measured over 10 minutes on a MacBook Air M1 (one sample every 2 seconds, Spotify playing then paused):

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/performance-dark.svg">
    <img src="docs/performance.svg" width="820" alt="CPU around 0.3 % (median) and 47 MB of memory while running in the background">
  </picture>
</p>

The app only talks to Spotify and the browser while they're actually playing, and animations run on Core Animation, so CPU usage stays the same whether music is playing or not. The chart is generated by `scripts/perf-chart.py` from `top` samples.

## Requirements

- macOS 14.2 or later (developed on macOS 27, Apple Silicon)
- Xcode **Command Line Tools** (`xcode-select --install`). Full Xcode isn't needed.
- Optional: the Spotify desktop app, [Spicetify](https://spicetify.app) (for Smart Shuffle, repeat-one and Canvas), and a Spotify Web API app (for the Liked Songs heart and the queue)

## Download

1. Download **`DynamicIsland-x.y.z.zip`** from the [latest release](https://github.com/Zonar0/dynamic-island-mac/releases/latest).
2. Unzip it and move **DynamicIsland.app** to your **Applications** folder.
3. Open it. The app isn't notarized by Apple (it's a free, independent project), so macOS blocks it the first time: open **System Settings › Privacy & Security**, scroll down and click **Open Anyway**. On older macOS versions you can also right-click the app and choose **Open**.
   If macOS still refuses to open it, run this once in Terminal, then open the app again:
   ```bash
   xattr -dr com.apple.quarantine /Applications/DynamicIsland.app
   ```
4. Grant the permissions you want when macOS asks (see [Permissions](#permissions)).

Requires an **Apple Silicon** Mac (M1 or later) with **macOS 14.2** or later. On a MacBook with a notch, the island fits around the notch automatically (notch style), or sits just below it (bubble style).

## Build and install

```bash
git clone https://github.com/Zonar0/dynamic-island-mac.git
cd dynamic-island-mac

# One time: create a local code-signing certificate so macOS permissions survive rebuilds
./scripts/setup-signing.sh

# Build and install to /Applications
./build.sh --install
```

`./build.sh` alone builds `build/DynamicIsland.app`. The installed app watches that folder and updates itself when you build a new version.

## Permissions

macOS will ask for some of these the first time a feature needs them. Everything is optional, and features degrade gracefully.

| Permission | Used for |
|---|---|
| Accessibility | Media keys, AirPods modes and Low Power Mode (by driving the Control Center menus), mirroring notifications, menu-bar layout, Safari setup |
| Automation (Apple Events) | Spotify, Safari / Chrome (YouTube), Messages (replies), Shortcuts |
| Screen & System Audio Recording (audio only) | Equalizer synced to the audio, ducking, software volume for HDMI TVs |
| Bluetooth | AirPods / accessory connection banners |
| Calendars | Event reminders |
| Desktop / Downloads folders | Screenshot previews, downloads and AirDrop |

For YouTube progress and controls, the browser must allow **JavaScript from Apple Events**. The app can turn this on for Safari (Settings › Media › "Activer pour Safari").

### Spotify Liked Songs and queue (optional)
1. Create an app at <https://developer.spotify.com/dashboard>.
2. Add the redirect URI `http://127.0.0.1:8765/callback` and enable the Web API.
3. Paste the Client ID in Settings › Media and click "Connect". Login uses OAuth PKCE, and the token is stored in `~/Library/Application Support/DynamicIsland/` (file mode `0600`).

### Spicetify extension (optional)
Spotify doesn't expose Smart Shuffle, repeat-one, Canvas or playlists to other apps. The small extension in [`spicetify/`](spicetify/dynamicIsland.js) runs inside Spotify and talks to the app over a local WebSocket (`127.0.0.1:8976`, localhost only). Install it from Settings › Media.

---

## How it works

| Area | Approach |
|---|---|
| Island window | A borderless, non-activating `NSPanel` above the menu bar on every display, with SwiftUI content. All shapes animate through a single `Shape` (`IslandShape`), so notch, bubble and expanded states morph smoothly. Mouse tracking is event-driven, with no polling timer. |
| Now Playing | Since macOS 15.4, only Apple-signed binaries can read `MediaRemote`. A tiny Objective-C bridge ([`helpers/NowPlayingBridge.m`](helpers/NowPlayingBridge.m)) is loaded into `/usr/bin/perl`, which streams JSON lines to the app and accepts commands on stdin. Spotify is also driven by AppleScript, and YouTube by AppleScript and JavaScript in the browser tab. |
| Audio | Core Audio **process taps** (macOS 14.2+) with private aggregate devices. They provide the FFT equalizer, ducking (other apps get quieter while the island's own speech is untouched) and a software volume for HDMI outputs that have no volume control. |
| AirPods modes and Low Power Mode | IOBluetooth no longer works for this on recent macOS, so the app drives the system's own Sound and Battery menus through Accessibility, in about 0.2 s. |
| Notifications | An `AXObserver` on Notification Center reads each banner as it appears, then optionally closes it with its own "Close" action. |
| Displays | Each display gets its own island (`IslandHub`). Content is laid out at a base scale and zoomed per screen. Brightness uses DDC/CI (`IOAVService`) with a gamma-dimming fallback. |
| Battery life | Adaptive polling: the app talks to Spotify and the browser only when they're actually playing. Core Animation drives the equalizer, halo and idle animations, so the app doesn't wake up for every frame. Idle CPU usage is about 0.1–0.5 %. |

### Localization

UI strings are written in French in the code and used as keys: `L("Batterie à {0} %", level)` looks up `Resources/Localization/<lang>.lproj/Localizable.strings` and fills in the `{0}`, `{1}`… placeholders. SwiftUI literals (`Text("…")`, `Toggle("…")`) are looked up automatically. To add a language, copy `en.lproj`, translate the right-hand side of each line, and add the language code to `CFBundleLocalizations` in `build.sh`.

### Project layout

```
Sources/DynamicIsland/
  App/        App delegate, status item, debug/snapshot modes
  Island/     Island window, view model, SwiftUI views, alerts, halo
  Media/      Spotify, YouTube, Now Playing bridge, lyrics, Spicetify link, stats
  System/     Battery, Bluetooth, AirPods, audio, displays, notifications, monitors
  Timer/      Pomodoro / countdown / stopwatch, Focus automation
  Settings/   Settings model, settings window and search index
Resources/Localization/  Translations (<lang>.lproj/Localizable.strings, InfoPlist.strings)
helpers/      MediaRemote bridge (Objective-C) loaded by perl
spicetify/    Spotify extension
scripts/      Local code-signing setup
docs/         Screenshots
```

`DynamicIsland --snapshot <folder> --clean` renders every island state to PNG files. That's how the screenshots above were made. `--crash-test trap|exception|hang` triggers a test crash or a 9-second hang after 5 seconds, to check the crash log.

## Privacy

Everything stays on your Mac, and there is no server behind the app: no account, no analytics, no telemetry. The only network requests go directly to Spotify's Web API (if you connect it), to LRCLIB (lyrics lookups) and to load artwork. Notifications are read on screen and never stored. The debug log (Settings › Log) is a local file that is only shared if you copy it yourself.

## Notes and limitations

- The app relies on several **private or undocumented macOS interfaces** (MediaRemote via perl, DisplayServices, HID temperature sensors, Accessibility automation of system menus). It isn't meant for the Mac App Store, and a macOS update can break individual features.
- The iPhone / Apple Watch battery isn't available to third-party apps on macOS.
- This is an independent project, not affiliated with Apple or Spotify.

## License

[MIT](LICENSE)
