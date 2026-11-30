# Dynamic Island for Mac — The Complete Guide

An app that turns the MacBook notch (the camera cutout at the top of the screen) into a live "island" like the iPhone's: it shows what's playing, notifications, volume and brightness, charging, calls, synced lyrics and much more, with smooth animations and without slowing the Mac down.

- **System:** macOS 14 or later (some features need macOS 26).
- **Hardware:** a MacBook with a notch (on screens without one it works in a simpler form).
- **Language:** the whole interface is in English; code comments are in Arabic.
- **Project location:** `~/Desktop/untitled folder 3`

---

## Contents

1. [Running and stopping](#1-running-and-stopping)
2. [Permissions](#2-permissions)
3. [The island and its states](#3-the-island-and-its-states)
4. [Live activities (beside the notch)](#4-live-activities-beside-the-notch)
5. [The open island](#5-the-open-island)
6. [The Now Playing screen](#6-the-now-playing-screen)
7. [Lyrics and sync](#7-lyrics-and-sync)
8. [Settings](#8-settings)
9. [Privacy: what leaves your Mac](#9-privacy-what-leaves-your-mac)
10. [Architecture](#10-architecture)
11. [Performance](#11-performance)
12. [Limitations and what's untested](#12-limitations-and-whats-untested)
13. [Troubleshooting](#13-troubleshooting)
14. [Developer tools](#14-developer-tools)

---

## 1. Running and stopping

### Build and run
```bash
cd ~/Desktop/"untitled folder 3"
./run.sh
```
`run.sh`:
1. Builds the app (`swift build -c release`).
2. Creates `build/DynamicIsland.app` with the executable and `libNowPlayingHelper.dylib`.
3. Writes `Info.plist` (app name, `LSUIElement` so it stays out of the Dock, and the permission prompts' text).
4. Signs it with a fixed local certificate named **DynamicIsland Local Signing**, so permissions such as Accessibility survive every rebuild.
5. Quits the old copy and launches the new one.

### Launch at login
- From Settings ⚙️ → **Launch at login**, or:
```bash
./login.sh on
```
```bash
./login.sh off
```
This creates a LaunchAgent named `local.dynamicisland.launcher`.

### Quitting
- The ⏻ button in the open island, or:
```bash
pkill -x DynamicIsland
```
On quit the app puts Apple's notification window back where it belongs (even when stopped with SIGTERM).

### Log
Important events are written to `~/Library/Logs/DynamicIsland.log` (UTC times). Message text and recognized lyrics are never written there.

---

## 2. Permissions

The app asks for each one the first time it needs it, and you approve it yourself in System Settings.

| Permission | Why |
|---|---|
| **Accessibility** | Catching the volume/brightness keys (so Apple's HUD disappears), reading and hiding Apple's notification banners, the end-call button, Caps Lock |
| **Full Disk Access** | Reading the notification database (sender and message) |
| **Contacts** | The sender's photo on notifications |
| **Calendars** | Your next event and the reminder before it |
| **System Audio Recording** | Beat analysis and lyric sync (audio is never recorded) |
| **Speech Recognition** | Hearing the sung words for automatic sync (on your Mac) |
| **Camera** | The mirror tab in the open island |
| **Location** | Weather (approximate location). If you decline, your time zone's city is used |
| **Automation** | Fallback for toggling dark mode (usually not needed) |

---

## 3. The island and its states

The island is a black, transparent-edged window above the menu bar, shaped to blend into the notch (concave top corners, rounded bottom corners).

### The three states
| State | Look |
|---|---|
| **Closed** | Exactly the size of the notch — invisible |
| **Activity** | Widens beside the notch (or drops below it) to show something live: a song, charging, a notification… |
| **Open** | A large 620-pt card with everything (music, clock, shelf, buttons) |

### Interaction
- **Hover:** the pointer has to rest on the island itself for a moment (0.14 s). Passing over quickly does nothing, and the menu bar icons next to it aren't affected. The island grows slightly and the hand cursor appears.
- **Click:** opens it. (Notifications, recording and calendar events handle clicks their own way — see below.)
- **Close:** move the pointer away (after a short delay) or click outside.
- **Open on hover** (in Settings, off by default): opens without clicking.

### Trackpad gestures (two fingers over the island)
| Gesture | Action |
|---|---|
| Right / left | Next / previous track (on a notification: dismiss it) |
| Down | Open the island |
| Up | Close it (on a notification: dismiss it) |

### Motion
All animation comes from one system (`Motion.swift`): a springy open, a close with no bounce, content entering with a light blur. Exits are sequenced: **content fades first, then the island shrinks while empty, then new content appears**. If "Reduce motion" is on in the system, everything becomes a simple fade.

---

## 4. Live activities (beside the notch)

If several things happen at once, the priority is: file drop → volume/brightness bar → notification → temporary alert → Caps Lock → recording → timer → music.

### 🎵 Music
- From **any app**: Spotify, Music, YouTube in a browser (Brave, Chrome, Safari)…
- Cover on the left and 6 bars on the right that **move with the real beat** (bass in the middle, highs on the edges) and flash on every hit.
- A glow in the cover's color under the island pulses with the bass.
- Paused: the cover shrinks and dims and the bars calm down. 8 seconds after pausing the activity disappears.
- **New song:** the island widens a little (at notch height) to show the cover, title and artist, a light line in the cover's color sweeps along its edge, and after 3.6 s it shrinks back.
- **Sharp cover:** YouTube gives the system a tiny image (150×83). The app fetches the real 1000×1000 cover from iTunes or Deezer, and if it can't find one it upscales and sharpens the existing image. It also remembers the last cover per song so it doesn't vanish while seeking.

### 🔊 Volume, brightness and keyboard backlight
- The keyboard keys are caught **before the system**, so Apple's HUD never appears; instead a bar shows in the island, split into 16 segments (like the system's steps).
- **Shift + Option** with the key = finer steps (64).
- **Option** alone = opens Sound/Display settings (left to the system).
- The segment that changes pulses, and the bar bounces at 0% or 100%.
- Keyboard backlight works the same way (from its keys or from Control Center).
- When you plug or unplug the charger the Mac changes brightness by itself — the app ignores that so no bar appears for no reason.

### 🔋 Charging and battery
- **Plugged in:** a green bolt in an expanding ring, the battery fills to its level, and a green light line sweeps along the edge.
- **Unplugged:** "On Battery" and the percentage.
- **Alerts:** low battery (at 20%, then 10%) with a red pulse, and "Fully Charged" at 100%.

### 🎧 Headphones
- As soon as headphones connect: name and icon on the left, battery on the right (for AirPods: left, right and case) — at notch height.
- When they disconnect: "Disconnected".
- Apple's own AirPods window appears on the right and can't be hidden (Apple keeps redrawing it) — the app doesn't overlap it.

### 💬 Notifications
- Any notification (WhatsApp and others) appears in the island: app icon, **the sender's photo** (from Contacts, or their initials in a fixed color), name and message.
- A thin line shows when it will disappear (5.5 s) and pauses while you hover.
- If several messages arrive, they queue and show a count (+2).
- **Hiding Apple's banner:** the system notification window is moved off-screen, so the notification only appears in the island.
- **Click:** opens the app on **that exact conversation**.
- **Reply:** a reply field inside the island; Enter sends, Esc cancels.
- **Copying the message** (on hover, in the top row):
  - **⧉** copies the whole message and shows "Copied ✓".
  - **I** opens select mode: the full message in a box; drag over the part you want and copy it (**Copy Selection** or ⌘C), or **Select All** / ⌘A; close with Esc or ✕. Supports Arabic right-to-left.

### 📸 Screenshots
- As soon as you take a screenshot: a thumbnail in the island with **Copy**, **Shelf** and **Delete** (to the Trash).
- Drag the image anywhere, or click it to open it. Hovering stops it from disappearing.
- Note: if "Show Floating Thumbnail" is on in the system, macOS only saves the file after ~5 seconds.

### ⏺ Recording and calls
- **Screen recording:** a pulsing red dot and a timer; on hover a **Stop** button (sends ⌘⌃⎋). Apps like OBS have to be stopped from inside them.
- **Microphone / calls:** detects which app is using the mic (WhatsApp, FaceTime, Zoom, Teams…), and on hover shows a red **End call** button.

### ⏱ Timer and stopwatch
- Runs beside the notch and counts. The last 10 seconds turn red and pulse.
- When it ends: a sound three times and a "Timer Done" alert.

### 📅 Calendar
- 5 minutes before an event and when it starts: an alert in the island. Clicking it **joins the meeting** (Zoom / Meet / Teams…) or opens Calendar.

### ⇪ Caps Lock
- While it's on: a green "Caps Lock" beside the notch.

### 🔒 VPN
- When any VPN (Tailscale, FortiClient, WireGuard…) connects or disconnects, its name and state appear.

### 📂 File drop
- Drag a file over the notch: the island turns into a drop zone with a moving dashed border, and the file goes to the shelf.

---

## 5. The open island

### Top row
- **Tabs:** 🏠 Home | 📋 Clipboard | 📷 Camera.
- The recording/call chip (if active), or a gentle orange "Alerts" hint if the notifications permission is missing.
- Battery, ⚙️ Settings, ⏻ Quit.

### 🏠 Home
- **Music card:** the cover (it flies from beside the notch into the card), title and artist, a draggable progress bar, and previous/play/next buttons. The card is tinted with the cover's color. **Clicking the cover opens the Now Playing screen.**
- **Clock card:** day and time, **weather** (icon and temperature), and the next event (click to open it). The ⏲ button starts a timer (1 / 3 / 5 / 10 / 15 / 25 / 30 / 45 / 60 min) or a stopwatch — while it runs the card becomes a circular countdown with pause / +1 min / cancel.

### 📋 Clipboard
- The last 12 things you copied (text, link, image, file). Click one to put it back on the clipboard.
- **Memory only** — never saved to disk, and it ignores anything password managers (like 1Password) copy.

### 📷 Camera
- A mirror from the Mac's camera. Runs only while the tab is open and turns off as soon as you leave it.

### Shelf
- Appears when it holds files: real thumbnails, drag them anywhere, double-click to open, right-click for Open / Show in Finder / AirDrop / Remove. Plus AirDrop-all and clear-all buttons.

### Bottom row
- Volume and brightness sliders (like Control Center).
- **Quick toggles:**
  - ☕ **Keep Awake:** the Mac won't sleep
  - ◐ **Dark Mode**
  - 🌅 **Night Shift**
  - 🔒 **Lock Screen**

(Focus / Do Not Disturb can't be added — Apple doesn't let other apps change it.)

---

## 6. The Now Playing screen

Opens when you click the song cover in the open island (an expand arrow appears when you hover it).

### Opening and closing
- The cover **flies** from the island to the middle of the screen and grows, the background fills with color behind it, and the lyrics slide in from the right.
- **Esc** or ✕: the cover flies back to its spot beside the notch.
- If you switch to another app while it's full screen, it closes by itself.
- **F:** toggles between full screen and a **floating window** you can move and resize.

### Live background
- Its colors are **taken from the cover itself**: 4 color blobs drift slowly over a blurred, breathing copy of the cover.
- Light film grain, an edge vignette, and floating particles (their shape depends on the theme).

### The whole page moves with the music
The app listens to the song (on your Mac) and splits it into bass, the singer's voice, highs (hi-hats/cymbals), overall energy and tempo. Every part of the page reacts to a different piece:

| Effect | What it follows |
|---|---|
| **Color blobs** | Each blob listens to something different: one to the bass, one to the voice, one to the highs, one to the energy — so the background "dances" instead of moving as one block |
| **Breathing and punch** | The whole background swells with the bass, and on every hit it punches forward and shakes for a moment (like a camera) |
| **Ripples** | On every strong bass hit, a soft ring of light spreads out from the cover across the screen |
| **Light rays** | Slowly rotating rays behind the cover that brighten with the bass |
| **Sparkles** | Tiny flashes at random spots on every hi-hat |
| **Sound horizon** | Two soft waves (like an aurora) along the bottom of the screen, rising and falling with the frequencies |
| **Mood colors** | Calm sections turn darker and softer; energetic sections brighter and more saturated |
| **Drop** | When a song builds up and then "drops", a much bigger effect: strong zoom, a flash in the cover's color, three rings in a row, and a big burst of particles |
| **Glitch** | On a drop, cyan/magenta stripes flicker for a moment (Strong effects only) |
| **Tempo (BPM)** | The song's speed is detected; the background and particles move at its pace, and the BPM shows in the top-left corner |
| **Particle bursts** | On strong hits, particles burst out around the cover |

- **E** sets the strength (Calm / Medium / Strong). Calm stays subtle; the biggest effects only appear on Strong.
- **Reduce Motion:** if it's on in macOS (Accessibility), this screen still shows the effects by default because you asked for them. Turn on **Follow Reduce Motion** in Settings to calm them. The island itself always respects it.

### Themes (M)
| Theme | Look | Particles |
|---|---|---|
| **Aurora** | Soft flowing colors (default) | Light dots |
| **Neon** | Vivid colors, strong glow | Stars |
| **Film** | Grain, strong vignette, warm and desaturated | Dust |
| **Midnight** | Dark and elegant | Small stars |
| **Sunset** | Warm oranges and pinks | Petals |

### Cover
- Shown at full resolution with a glow in its own color underneath, and a small pulse on every beat.
- A soft **reflection** under it, like a glass floor (can be turned off in Settings).
- Tilts in 3D with the mouse, with a moving shine.
- Surrounded by a **ring of audio bars** that follows its shape, and a halo that pulses with the bass.
- Click: play / pause. When paused it shrinks slightly.
- **V — vinyl mode:** turns into a spinning black record (the cover as its label) that stops in place when the song pauses. A **tonearm** lowers onto the record when it plays and lifts when it pauses.

### Song changes
- The old cover fades out while the colors morph smoothly to the new song.
- The title and artist slide in with a soft blur.
- A small **"NOW PLAYING"** card with the cover and name rises at the bottom and disappears after 3 seconds.

### Lyrics: 5 styles (L)
| Style | Look |
|---|---|
| **Flow** | Like Apple Music: lines scroll up, and the current line fills with white word by word as it's sung; the current word grows and glows |
| **Kinetic** | A typographic poster: each row stretches to the full width and words enter with different moves (fly, scale, flip) on their beat |
| **Constellation** | Like the Instagram video: each word is a star, a line connects them, and the current word is large with a ⊕ mark |
| **Minimal** | One huge word in the middle of the screen, with the whole line small beneath it |
| **Beat** | One centered line that jumps and swells with the bass |

In every style: Arabic reads right-to-left (and the fill runs from the right), breathing dots show during instrumental breaks, and all motion freezes when the song pauses.

**The lyrics react to the music too:**
- A glow behind the current line gets stronger with the singer's voice.
- The current line does a small bounce on strong bass hits.
- The other lines sway gently (Flow style), each at its own pace.

**Fonts (G):** Bold (default), Rounded, Serif (elegant) and Condensed (poster-like).

**Depth blur (B):** lines further from the current one blur progressively, like Apple Music. Off by default because it uses a bit more power.

### Controls (hide themselves after 3 seconds)
- **Waveform progress bar:** the part you've heard is drawn from the song's real audio. Drag it to seek.
- Previous / play / next, and a volume slider.
- **Top bar:** lyric style, sync adjust (− / + / ✋), translation 💬, share card ⬆️, theme 🎨, vinyl, effects strength ✨, floating window, close.
- **Top-left corner:** the song's BPM (and the clock in idle mode).

### Shortcuts
| Key | Action |
|---|---|
| Space | Play / pause |
| ← → | 5 seconds back / forward |
| L | Lyric style |
| V | Vinyl / cover |
| F | Full screen / floating window |
| E | Effects strength (calm / medium / strong) |
| M | Theme |
| G | Lyrics font |
| B | Depth blur on / off |
| T | Arabic translation |
| S | Share card for the current line |
| - and = | Smaller / larger lyrics |
| [ and ] | Lyrics 0.1 s earlier / later |
| Return | "This line starts now" (manual sync) |
| R | Reset sync |
| Esc | Close |

**Mouse on the lyrics:**
- Click a line: the song jumps to it.
- ⌥ + click: "this line is being sung right now".
- Right-click: a share card for that line.

### Arabic translation (T)
- Under every line, in every style, translated **on your Mac** with the system's translation engine (it asks to download the language the first time).
- Arabic songs aren't translated.

### Share card (S)
- A 1080×1350 image card: the line in large type, the cover, title and artist, and a background in the cover's colors (with the translation under the line if it's on).
- **Copied to the clipboard** with a 2-second preview — paste it into WhatsApp or a story.

### Idle mode
- If the Mac sits untouched for 2 minutes while music plays, the screen opens by itself and closes as soon as you move.
- A large clock and the date appear in the top-left corner, like a screensaver.
- It won't open if the sound comes from a browser that's the app in front (so it doesn't cover a video you're watching).

---

## 7. Lyrics and sync

### Where lyrics come from
- **LRCLIB** (free, no account) — only the song title and artist are sent.
- **Cleaning YouTube titles:** removes "(Official Video)", "[Lyrics]", "| …" and "ft.", tries both "Artist - Song" and "Song - Artist", and picks the closest name match.
- **Slowed / sped up / nightcore versions:**
  1. First it looks for lyrics timed to that slowed release with the same length as the video (the site has many).
  2. If none, it takes the original's lyrics and stretches their timing to the video's length.
- **Rejects the wrong version:** if the length doesn't match (e.g. a music video with a long intro), it shows no lyrics rather than wrong ones.
- **Word timing within a line:** the site only gives each line's start, so words are spread across the line by length (an estimate).

### Sync layers (most to least precise)
1. **Listening (most precise):** the Mac recognizes the words being sung using the system's transcription engine (**on device**, macOS 26), matches them against the lyrics, works out the exact difference and corrects it automatically — even when the browser reports the wrong position. If the heard points show drift over time, it corrects the speed too. **English only for now.**
2. **Audio analysis:** if listening isn't available, it measures the rise in the singer's voice at the start of each line and combines many lines. It needs ~20 lines, is accurate to ±0.15 s, and only applies a result confirmed 3 times in a row.
3. **Headphone latency:** reads the output device's delay (e.g. AirPods ~170 ms), subtracts it automatically, and re-reads it whenever you switch output.
4. **Browser jumps:** the browser corrects the song position every 15–50 seconds with a small jump — the app notices and keeps the lyrics locked to the audio.
5. **Manual:** `[` and `]`, or Return / ⌥-click ("now"); doing it twice at least half a minute apart corrects the speed. Saved per song; R resets it. If you adjust manually, auto-sync stays out of the way.

The "Sync" spot in the top bar shows the state: `Auto ✓` (already right), `Auto +0.45s` (corrected), or `Sync +0.3s` (manual).

### Lock screen lyrics
- When you lock the screen while music plays, the lyrics appear in the middle of the lock screen — **in the style you chose**, with translation and sync — without covering the clock or the password field.
- They fade away when you unlock, and the view is removed entirely so nothing keeps running.
- Technically: a window in a private SkyLight "space" at level 400 (the lock-screen notification level).

---

## 8. Settings

From ⚙️ in the open island: a glass window with a small animated preview of the island, and an on/off switch for every feature.

| Feature | Default | What it does |
|---|---|---|
| Notifications | ✅ | Notifications in the island |
| Hide Apple banners | ✅ | Hides Apple's banner |
| Now Playing | ✅ | The music activity |
| New song animation | ✅ | The new-song card |
| Move with the beat | ✅ | Bars and glow follow the beat |
| Now Playing screen | ✅ | The full screen from the cover |
| Lyrics on Lock Screen | ✅ | Lock-screen lyrics |
| Auto-sync lyrics | ✅ | Automatic sync |
| Show when idle | ✅ | Idle mode |
| Volume & brightness HUD | ✅ | Replaces Apple's HUD |
| Headphones | ✅ | Headphones and their battery |
| File Shelf | ✅ | Shelf and file drop |
| Calendar reminders | ✅ | Calendar events |
| Battery alerts | ✅ | Low battery and fully charged |
| Screen recording | ✅ | Recording indicator and stop button |
| Microphone | ✅ | Calls and end-call button |
| Screenshots | ✅ | Screenshot previews |
| Clipboard history | ✅ | Clipboard history |
| Quick toggles | ✅ | Quick toggles |
| Caps Lock | ✅ | Caps Lock indicator |
| VPN status | ✅ | VPN alert |
| Keyboard backlight | ✅ | Keyboard backlight bar |
| Weather | ✅ | Weather |
| Trackpad gestures | ✅ | Gestures |
| Open on hover | ❌ | Opens without clicking |
| Launch at login | — | Start with the Mac |

**Now Playing options** (apply to the screen and the lock screen):

| Option | Choices |
|---|---|
| Theme | Aurora / Neon / Film / Midnight / Sunset |
| Lyrics style | Flow / Kinetic / Constellation / Minimal / Beat |
| Effects | Calm / Medium / Strong |
| Lyrics font | Bold / Rounded / Serif / Condensed |
| Lyrics size | S / M / L / XL |
| Arabic translation | On / off |
| Cover reflection | On (default) / off |
| Follow Reduce Motion | Off (default) — on calms the beat effects when Reduce Motion is on in macOS |
| Depth blur | Off (default) / on |

---

## 9. Privacy: what leaves your Mac

### What goes to the internet (no personal information)
| Where | What is sent | Why |
|---|---|---|
| lrclib.net | Song title and artist | Lyrics |
| itunes.apple.com / api.deezer.com | Song title and artist | Sharp cover |
| api.open-meteo.com | Approximate location (two decimals ≈ 1 km) | Weather |

### What stays on your Mac
- **Audio:** analyzed in memory into numbers (frequency strengths) — **never recorded, saved or sent**.
- **Listening for lyrics:** Apple's SpeechAnalyzer engine, which runs on the device only (the language model is installed on the Mac).
- **Translation:** on device.
- **Messages and notifications:** read from the system database and only displayed — never saved or sent.
- **Clipboard:** in memory, and ignores passwords.
- **Camera:** live view only.

---

## 10. Architecture

### Technologies
- **Swift + SwiftUI** for the interface, and **Core Animation** for everything that moves continuously (bars, background, lyrics, record) — the system renders it, so the CPU stays idle.
- **SwiftPM** (`Package.swift`): the `DynamicIsland` executable plus the `NowPlayingHelper` library (Objective-C).
- The window is a transparent `NSPanel` above the menu bar (`.mainMenu + 3`) that never takes focus and only accepts the mouse when needed.

### Key technical tricks
| Problem | Solution |
|---|---|
| Apple blocks ordinary apps from reading "Now Playing" (since macOS 15.4) | A small library loaded inside `/usr/bin/perl` (an Apple binary) reads MediaRemote and sends JSON line by line |
| Apple's volume HUD | A `CGEventTap` catches the keyboard keys before the system and swallows them |
| The Mac's own audio (for the beat) | A Core Audio Process Tap (macOS 14.2+) plus a private aggregate device |
| Notifications | Full Disk Access to `group.com.apple.usernoted/db2/db`, plus watching banner windows via Accessibility (because the database lags ~5 s) |
| Drawing on the lock screen | SkyLight: a private space at level 400 |
| Brightness | Private `DisplayServices` and `CoreBrightness` |
| Dark mode / Night Shift / lock | SkyLight / CBBlueLightClient / login.framework |
| Permissions reset on every build | Signing with a fixed local certificate |

### File map (`Sources/DynamicIsland`)
| File | Contents |
|---|---|
| `main.swift`, `AppDelegate.swift` | Startup, plus snapshot/benchmark modes for development |
| `NotchController.swift` | **The coordinator**: window, mouse, gestures, wiring every monitor to the island |
| `IslandViewModel.swift` | Island state: activities, priorities, sizes, notifications, reply, copy |
| `IslandView.swift` | Island shape, activity routing, the flying cover, glow |
| `ActivityViews.swift` | Activity views: music, charging, volume, headphones, recording, timer, new song, the bars |
| `OpenViews.swift` | The open island: music, clock, sliders, timer |
| `NotificationViews.swift` | Notification, reply, copy and select |
| `ShelfViews.swift`, `Shelf.swift` | The shelf |
| `ExtrasViews.swift`, `Extras.swift` | Screenshots, tabs, clipboard, camera, quick toggles, VPN, keyboard, weather |
| `NowPlayingMonitor.swift` + `NowPlayingHelper.m` | Reading and controlling playback |
| `ArtworkUpgrader.swift` | The sharp cover |
| `AudioPulse.swift` | Audio analysis (FFT): beat, bass, sync features |
| `NowPlayingScreen.swift` | The Now Playing screen and its controls |
| `Groove.swift` | Turns the audio into "feel": bass, voice, highs, mood, drops, BPM — plus themes, fonts and particle shapes |
| `LiveBackground.swift` | Live background and its beat effects (ripples, rays, horizon, sparkles, drop, glitch), cover with reflection, ring, vinyl with tonearm |
| `LyricsCanvas.swift` | The lyrics engine (5 styles, 4 fonts, voice glow, beat bounce, depth blur) in Core Animation |
| `Lyrics.swift` | Fetching lyrics, title cleaning, manual sync, lock screen |
| `LyricAligner.swift` | Automatic sync (audio analysis + heard-word matching) |
| `LyricListener.swift` | Listening to lyrics (on-device SpeechAnalyzer) |
| `NowPlayingExtras.swift` | Translation and share card |
| `NotificationMonitor.swift` | Reading notifications, hiding Apple's banner, opening the chat, replying |
| `SystemControls.swift` | Volume, brightness, output device, headphone latency |
| `MediaKeyTap.swift` | Catching keyboard keys, plus the log |
| `BatteryMonitor.swift`, `AirPodsMonitor.swift` | Battery and headphones |
| `RecordingMonitor.swift`, `CallController.swift` | Recording, microphone, ending calls |
| `CalendarStore.swift`, `TimerStore.swift` | Calendar and timer |
| `Settings.swift` | Features, settings window, launch at login |
| `Motion.swift`, `Theme.swift` | Motion and design system (colors, fonts, cards, buttons) |
| `Snapshot.swift` | Rendering states to images + benchmark mode (development) |

---

## 11. Performance

| State | Approx. CPU |
|---|---|
| Idle | ~0.3% |
| Song playing (beat-reactive bars) | ~2–4% |
| Island open | ~1% |
| Now Playing screen (any style) | ~1% with no audio, ~4–5% with all beat effects on Strong |
| Lock-screen lyrics | ~2–4% |
| Listening for lyrics | ~3% (system service) |
| Call / recording indicator | Near zero (the pulse runs in Core Animation) |

Why it's light: all continuous motion is Core Animation, updates only publish what actually changed (for example brightness and volume — macOS sends many brightness notifications that used to redraw the whole island), and the heavy parts (analysis, camera, listening) only run when needed.

---

## 12. Limitations and what's untested

### Limitations
- **Listening for lyric sync is English only** — Apple's engine doesn't support Arabic.
- **Heavily** slowed versions (slower than 1.25×) may not sync automatically.
- Word timing within a line is an estimate.
- **Apple's AirPods window** can't be hidden.
- **Focus / Do Not Disturb** can't be added.
- Drawing on the lock screen, dark mode and brightness rely on **private** Apple APIs that a system update could break.
- Notifications need **Full Disk Access**.

### Not fully tested on your Mac
- Ending a WhatsApp call (the button presses, but it's unconfirmed that the call ends).
- Replying from the island to a real WhatsApp message.
- Copying/selecting a real message.
- Real translation (tested with a canned translation).
- Idle mode.
- Dark mode / Night Shift / keyboard backlight.
- The cover after seeking, since the fix.
- The beat effects with real music (checked with a synthetic 120-BPM song, where the drop was detected on time).
- The "NOW PLAYING" card when the song changes.

---

## 13. Troubleshooting

| Problem | Fix |
|---|---|
| Apple's HUD still appears | Is Accessibility on for DynamicIsland? The log should show `tap installed` |
| No notifications | Is Full Disk Access on? (An orange "Alerts" hint shows in the island if it's missing) |
| Apple's banner still appears | Is Hide Apple banners on? |
| No lyrics | The song is a mix/remix or the version doesn't match — "No synced lyrics for this version" appears |
| Lyrics out of time with the audio | Wait 10–20 seconds for auto-sync, or ⌥-click the line being sung |
| Bars don't follow the beat | System Audio Recording permission |
| The Now Playing page doesn't react to the music | Effects set to Calm? Or **Follow Reduce Motion** is on while Reduce Motion is on in macOS |
| No weather | Internet, or Weather is turned off |
| Permissions reset after every build | The "DynamicIsland Local Signing" certificate must exist and be trusted |

**The log:**
```bash
tail -50 ~/Library/Logs/DynamicIsland.log
```

---

## 14. Developer tools

- **Render states to images** (no screen capture needed):
```bash
.build/release/DynamicIsland --snapshot /path/to/folder
```
Renders ~35 states: music, notifications, reply, copy, charging, headphones, recording, call, styles, settings…

- **Benchmark mode** (window placed off-screen):
```bash
.build/release/DynamicIsland --bench screen-flow
```
Examples: `open`, `music`, `intro`, `screen-kinetic`, `screen-beat-vinyl`, `screen-flow-tr`, `screen-flow-lock`. Theme and font names can be added (e.g. `screen-flow-neon-serif`), plus `idle`, `blur` and `calm`. With `BENCH_SHOT=/path` it saves screenshots.

- **Synthetic song** (to test the beat effects without music):
```bash
BENCH_GROOVE=1 .build/release/DynamicIsland --bench screen-flow
```
Feeds the screen a fake 120-BPM song: quiet for 12 seconds, then a drop.

- **`tools/ReplyTester`:** a test app that sends a notification with a reply field (like WhatsApp) to test replying from the island.

- **`PROMPT_تحسين_شامل.md`:** the prompt written for the design and motion polish pass.
