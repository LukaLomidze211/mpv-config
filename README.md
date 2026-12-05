# mpv config — clean UI, live-stream tools, settings panel

My personal [mpv](https://mpv.io) setup for Windows: a restyled [uosc](https://github.com/tomasklaen/uosc) interface, a settings panel, a shortcuts sheet with key remapping, and extras for watching shows and Twitch / YouTube / Kick live streams.

![The player](screenshots/player.jpg)

![Seek bar with chapter markers and the opening / ending marked](screenshots/player-chapters.jpg)

![Shortcuts sheet (H): every key explained, click one to change it](screenshots/shortcuts.jpg)

| Settings panel | Subtitles | Video |
|---|---|---|
| ![Sync tab](screenshots/settings-sync.png) | ![Subtitles tab](screenshots/settings-subtitles.png) | ![Video tab](screenshots/settings-video.png) |

| Player tab (colour picker) | With the "Sky" colour | Volume circle (normal / muted) |
|---|---|---|
| ![Player tab](screenshots/settings-player.png) | ![Sky colour](screenshots/settings-colour-sky.png) | ![Volume circle](screenshots/volume-circle.png) |

## Features

**Control bar**
- Seek bar in the middle of the button row, pill style with a glow, chapter markers that light up as you pass them, thumbnail previews on hover ([thumbfast](https://github.com/po5/thumbfast))
- Time played on the left (hover it for -5 s / +5 s buttons), length on the right (hover it to see time remaining)
- Previous / next episode buttons
- Volume button that slides out a slider on hover
- Buttons for subtitles, audio tracks, chapters, episode list, settings and fullscreen. Right-click opens the full menu

**Settings panel** (gear button or `D`)
- **Sync**: subtitle and audio delay with sliders, typed values, adjustable step size
- **Subtitles**: show/hide, your own font (including on anime `.ass` subs), dark box behind subtitles with opacity, bold, outline thickness, size, add a subtitle file or a font from a built-in file browser
- **Video**: zoom, brightness, aspect ratio, crop, rotate
- **Player**: speed, and a **player colour** that recolours the seek bar, volume, time ring, centre icons, buttons and the panel itself
- Choose whether settings are saved **for this show / movie** or **for all videos**

**Shows and movies**
- **Continue watching** (`/`): your last 5 shows or movies; pick one to continue exactly where you stopped
- Per-show memory of volume, subtitle/audio delay, subtitle size and chosen tracks
- **Skip intro** / **Next episode** button (Netflix style). Uses the file's chapters when it has them; otherwise it finds the opening and the credits itself by comparing the audio of the episodes in the folder (the opening/ending songs repeat), or, for credits with different music each episode, by spotting the black end-credits screen. Runs once per episode in the background and is saved
- Episode list shows only the videos in the folder; separate subtitle files are found by episode number
- Big centre icons (like the pause icon) for skipping, track changes, chapters, episodes, delays and screenshots

**Live streams** (Twitch, YouTube, Kick through [Streamlink](https://streamlink.github.io))
- Clickable **-0:42** timer that shows how far behind live you are; click it (or `Backspace`) to jump back to live
- Rewinding never runs past what's saved, so mpv doesn't close by accident
- The time on the left counts from when you opened the stream

**Shortcuts sheet** (`H` / `F1`)
- Every key and button explained, searchable (`Ctrl+F`)
- Click a key to change it; it's saved to `input.conf`, and conflicts are swapped automatically

## Keys

| Key | Action |
|---|---|
| `Space` / `F` | Pause / fullscreen |
| `←` `→` / `Ctrl+←` `Ctrl+→` | Back / forward 5 s / 30 s |
| Wheel, `↑` `↓` / `M` | Volume / mute |
| `C` / `V` / `B` | Subtitles on/off / next subtitle track / next audio track |
| `Enter` | Skip intro / Next episode when that button shows, otherwise next chapter |
| `Page Up` / `Page Down` | Next / previous chapter |
| `Numpad 1` / `Numpad 2` | Previous / next episode |
| `P` / `/` | Episode list / continue watching |
| `D` / `H` | Settings panel / shortcuts sheet |
| `Backspace` / `L` | Jump to live / seconds behind live (streams) |
| `T` | Keep the top-right time always visible |
| `Z` `X`, `Ctrl+-` `Ctrl+=` | Subtitle delay / audio delay |
| `S` | Screenshot |

## Install (Windows)

1. Install [mpv](https://mpv.io/installation/) if you don't have it.
2. Download **`mpv-config.zip`** from the [latest release](https://github.com/LukaLomidze211/mpv-config/releases/latest), unzip it, and double-click **`install.bat`**.

That's it. The installer copies everything into `%APPDATA%\mpv`, backs up your old mpv settings first (to `mpv-backup-<date>`), and finds your `mpv.exe` so seek-bar thumbnails work.

Or in PowerShell, one line:
```powershell
irm https://github.com/LukaLomidze211/mpv-config/releases/latest/download/install.ps1 | iex
```

Optional extras:
- **YouTube links**: put [yt-dlp](https://github.com/yt-dlp/yt-dlp) next to `mpv.exe` and drag links onto the player.
- **Live streams**: install [Streamlink](https://streamlink.github.io) and set `player=C:\path\to\mpv.exe` in its config. Then run `streamlink <url> best`.

The `fonts` folder includes **Urbanist Sub**, a modified [Urbanist](https://github.com/coreyhu/Urbanist) (rounded "t", heavier weight) made for subtitles. Pick it in Settings → Subtitles → Font.

## What's in here

| Path | What it is |
|---|---|
| `mpv.conf`, `input.conf` | Player settings and key bindings |
| `scripts/uosc/` | uosc 5.13.0, **modified** (layout, seek bar, volume, buttons, skip button, colours) |
| `scripts/quickpanel.lua` | Settings panel, shortcuts sheet / key editor, subtitle & font browser |
| `scripts/golive.lua` | Live-stream tools, centre flash icons, top-right time ring, safe seeking |
| `scripts/lastwatched.lua` | Continue watching |
| `scripts/showvolume.lua` | Per-show / per-movie memory |
| `scripts/skipintro.lua` | Skip intro / next episode button |
| `scripts/skipdetect.lua` | Finds intros and credits without chapters (audio matching + black-screen check) |
| `bin/fpcalc.exe` | Chromaprint's audio fingerprinter, used by skipdetect |
| `scripts/episode-subs.lua` | Finds subtitle files by episode number |
| `scripts/thumbfast.lua` | Thumbnail previews (unmodified) |
| `install.bat`, `install.ps1` | One-click installer |

## Credits and licences

- [uosc](https://github.com/tomasklaen/uosc) by tomasklaen — LGPL-2.1 (`licenses/uosc-LICENSE.LGPL`). The copy here is modified.
- [thumbfast](https://github.com/po5/thumbfast) by po5 — MPL-2.0 (`licenses/thumbfast-LICENSE.MPL`).
- [Urbanist](https://github.com/coreyhu/Urbanist) by Corey Hu — SIL Open Font License; the modified version is renamed "Urbanist Sub" as the licence requires (`licenses/UrbanistSub-OFL.txt`).
- Material Icons (in `uosc_icons.otf`) by Google — Apache 2.0.
- `fpcalc` from [Chromaprint](https://github.com/acoustid/chromaprint) 1.5.1 by Lukáš Lalinský / AcoustID — MIT, includes parts of FFmpeg under LGPL (`licenses/chromaprint-fpcalc-LICENSE.md`). Unmodified official Windows build.
