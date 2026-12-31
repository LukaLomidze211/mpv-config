# mpv config: modern UI, home screen, cast panel, AI subtitles, Twitch tools

My [mpv](https://mpv.io) setup for **Windows 10/11**: a restyled [uosc](https://github.com/tomasklaen/uosc) interface with a settings panel,
a Netflix-style home screen, smart episode handling, subtitle tools and live-stream extras.

![Home screen (Ctrl+H): Continue Watching, Library, streams and links](screenshots/home.jpg)

![The player](screenshots/player.jpg)

![Seek bar with chapter markers and the opening / ending marked](screenshots/player-chapters.jpg)

![Shortcuts sheet (H): every key explained, click one to change it](screenshots/shortcuts.jpg)

| Settings: Sync | Subtitles | Video |
|---|---|---|
| ![Sync tab](screenshots/settings-sync.png) | ![Subtitles tab](screenshots/settings-subtitles.png) | ![Video tab](screenshots/settings-video.png) |

| Player (speed, colour) | Buttons (per video type) | Volume circle |
|---|---|---|
| ![Player tab](screenshots/settings-player.png) | ![Buttons tab](screenshots/settings-buttons.png) | ![Volume circle](screenshots/volume-circle.png) |

Works wherever mpv is installed. Fonts are included. Extras that need a free key or program stay hidden until you set them up (see **[EXTRAS.md](EXTRAS.md)**).

## Install

1. Install **mpv 0.39 or newer**: <https://mpv.io/installation/> (on Windows, e.g. the builds from shinchiro, or `winget install mpv`).
2. Download this repo (**Code → Download ZIP**) and unzip it.
3. Double-click **`install.bat`**. It copies everything into `%APPDATA%\mpv`, backs up your old mpv settings first,
   and tells you which optional extras are ready.

Or in one go: open PowerShell and run

```powershell
irm https://raw.githubusercontent.com/LukaLomidze211/mpv-config/main/install.ps1 | iex
```

Manual install: copy `mpv.conf`, `input.conf`, `scripts`, `script-opts`, `fonts`, `bin` and `assets` into `%APPDATA%\mpv`
(or into a `portable_config` folder next to `mpv.exe`).

Then open any video. **H** = all shortcuts, **D** = settings, **Ctrl+H** = home screen.

## What you get

**Works right away**
- **Player:** clean control bar with a pill seek bar, thumbnail previews, chapter marks, volume slider, big centre icons, player colour of your choice.
- **Settings panel (D):** subtitle style (font, size, colour, glow/neon/shadow, dark box, bold, capitals), subtitle/audio sync, zoom/crop/rotate,
  speed, which buttons show in the bar, separately for movies, shows, YouTube, streams and VODs. Save settings for this show or for all videos.
- **Home screen (Ctrl+H or /):** Continue Watching with progress, your Library (movies, shows, collections), recent streams and links, one search box.
- **Shows:** episode list (P), previous/next episode (Numpad 1/2) with previews, skip intro/credits (detected automatically, even without chapters),
  per-show memory of volume, delays, subtitle size and tracks. Clean titles like "Show · S01 E02 · Episode Name".
- **Subtitles:** finds subtitle files by episode number, sync to the audio (Alt+Z), browse/search the subtitle text (Ctrl+F).
- **Shortcuts sheet (H):** every key explained and searchable; click a key to change it.
- **Clips:** Ctrl+S saves the last 30 seconds; Alt+S marks a start, press again to save up to now. Clips go to your Videos folder.

**Optional extras** ([how to turn them on](EXTRAS.md))
- **AI subtitle translation** (Alt+T) into Georgian or any language, plus dual subtitles (Alt+G): free Gemini key.
- **Subtitle downloads** (Alt+D): free OpenSubtitles key.
- **Cast panel** (Alt+C) with photos, filmographies and IMDb / Rotten Tomatoes ratings, posters on the home screen: free Trakt app ID.
- **YouTube** links with comments and SponsorBlock: yt-dlp.
- **Twitch live** with chat, quality switching, rewind and jump-to-live: Streamlink.

## Keys

| Key | Action |
|---|---|
| `Space` / `F` | Pause / fullscreen |
| `←` `→` / `Ctrl+←` `Ctrl+→` | Back / forward 5 s / 30 s |
| Wheel, `↑` `↓` / `M` | Volume / mute |
| `C` / `V` / `B` | Subtitles on/off / next subtitle track / next audio track |
| `P` / `Numpad 1` `Numpad 2` | Episode list / previous, next episode |
| `Ctrl+H` or `/` | Home screen |
| `D` / `H` | Settings / shortcuts sheet |
| `Z` `X`, `Ctrl+-` `Ctrl+=` | Subtitle delay / audio delay |
| `Alt+Z` / `Ctrl+F` | Sync subtitles / search subtitle text |
| `Alt+T` / `Alt+G` / `Alt+D` / `Alt+C` | Translate / dual subtitles / download subtitles / cast (extras) |
| `Y` / `Backspace` | Stream chat or YouTube comments / jump to live |
| `Ctrl+S` / `Alt+S` | Save the last 30 s / mark start, then save |
| `S` | Screenshot |

## Credits and licences

- [uosc](https://github.com/tomasklaen/uosc) by tomasklaen: LGPL-2.1 (`licenses/uosc-LICENSE.LGPL`). The copy here is modified.
- [thumbfast](https://github.com/po5/thumbfast) by po5: MPL-2.0 (`licenses/thumbfast-LICENSE.MPL`).
- [alass](https://github.com/kaegi/alass) (`bin/alass-cli.exe`, subtitle sync): GPL-3.0 (`licenses/alass-LICENSE.txt`).
- [Chromaprint fpcalc](https://acoustid.org/chromaprint) (`bin/fpcalc.exe`, intro detection): LGPL-2.1 (`licenses/chromaprint-fpcalc-LICENSE.md`).
- [Urbanist](https://github.com/coreyhu/Urbanist) by Corey Hu: SIL Open Font License; the modified "Urbanist Sub" is renamed as the licence requires.
- Material Icons (`uosc_icons.otf`) by Google: Apache 2.0.
- **Reaver** (`fonts/reaver-*.otf`, the player font) © Valve Corporation, from Dota 2. Valve allows it for fan use only; it isn't licensed
  for redistribution. If asked to, I'll remove it. Without it the player falls back to a standard font.
