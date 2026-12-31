# Optional extras

Everything in the player works without any of this. These extras need a free key or a free program.
**Until you set one up, its buttons and switches are simply hidden**, so nothing looks broken.

After changing anything here, close mpv and open it again.

All settings files are in your mpv folder: press `Win+R`, type `%APPDATA%\mpv\script-opts`, press Enter.
Open a `.conf` file with Notepad, paste the key after the `=` (no spaces, no quotes), save.

| Extra | What it needs | Where it goes |
|---|---|---|
| [AI subtitle translation](#ai-subtitle-translation) | free Google Gemini key | `subtrans.conf` → `gemini_key=` |
| [Subtitle downloads](#subtitle-downloads) | free OpenSubtitles key | `opensubs.conf` → `api_key=` |
| [Cast, posters, ratings, Trakt history](#cast-panel-posters-ratings-trakt) | free Trakt app ID | `trakt.conf` → `client_id=` |
| [YouTube and other links](#youtube-and-other-links) | yt-dlp | next to `mpv.exe` |
| [Twitch live streams](#twitch-live-streams) | Streamlink | install it |
| [Built-in subtitles for sync / translate](#built-in-subtitles) | ffmpeg or MKVToolNix | install it |
| [Your movie folder on the home screen](#your-movie-folder) | nothing | `lastwatched.conf` → `library=` |
| [Ctrl+Space from anywhere](#ctrlspace-from-anywhere) | AutoHotkey v2 | `extras\ctrl-space-home.ahk` |

---

## AI subtitle translation

**You get:** `Alt+T` translates the current subtitles into another language (Georgian by default), saved next to the video as `movie.ka.srt`.
`Alt+G` shows both at once (translation with the original right under it). Translation keeps going in the background if you close the player,
and resumes where it stopped if it's interrupted.

**Turn it on:**
1. Go to <https://aistudio.google.com/apikey> and sign in with a Google account.
2. Click **Create API key** and copy it.
3. Paste it into `subtrans.conf`: `gemini_key=your-key-here`

**Another language?** In the same file change `language=` (e.g. `Spanish`) and `lang_code=` (e.g. `es`).
For languages that aren't Georgian, set `font=Segoe UI`.

The free plan allows a few movies a day. If Google is busy it switches to a lighter model automatically.

## Subtitle downloads

**You get:** `Alt+D` (or Settings → Subtitles → **Download**) searches OpenSubtitles for the video you're watching and loads the subtitles in one click.

**Turn it on:**
1. Make a free account at <https://www.opensubtitles.com>.
2. Open your profile → **API consumers** → **New consumer**, give it any name, and copy the **API key**.
3. Paste it into `opensubs.conf`: `api_key=your-key-here`
4. Optional: `languages=en,ka` to search more languages.

## Cast panel, posters, ratings (Trakt)

**You get:**
- `Alt+C` (or the people button) shows the cast with photos; click an actor to see everything they've been in, with IMDb and Rotten Tomatoes scores on hover.
- Posters on the home screen (`Ctrl+H`).
- Optional: what you watch is added to your Trakt history (`Ctrl+T` to sign in).

**Turn it on:**
1. Make a free account at <https://trakt.tv>.
2. Go to **Settings → Your API Apps → New Application**.
3. Name: anything (e.g. `mpv`). Redirect URI: `urn:ietf:wg:oauth:2.0:oob`. Save.
4. Copy the **Client ID** and paste it into `trakt.conf`: `client_id=your-client-id`
5. Optional: press `Ctrl+T` in mpv to sign in, so your watch history is saved to Trakt.
6. Optional: a free key from <https://www.omdbapi.com/apikey.aspx> in `omdb_key=` fills in ratings the free sources miss.

## YouTube and other links

**You get:** paste a link with `Ctrl+V` (or drag it onto the player) to play YouTube, Twitch VODs and most video sites. YouTube comments with `Y`, SponsorBlock skipping with `Ctrl+B`.

**Turn it on:** download `yt-dlp.exe` from <https://github.com/yt-dlp/yt-dlp/releases/latest> and put it in the same folder as `mpv.exe`.

## Twitch live streams

**You get:** live Twitch streams with chat (`Y`), quality switching, rewind, a "behind live" timer and jump back to live (`Backspace`).
Channels you open are listed on the home screen.

**Turn it on:** install Streamlink from <https://streamlink.github.io/install.html> (the Windows installer). Nothing else to set up.

Optional: always list some channels on the home screen. In `lastwatched.conf`: `streams=channel1,channel2`

## Built-in subtitles

Subtitle sync (`Alt+Z`), translation, the subtitle text browser (`Ctrl+F`) and the "capital letters" switch read the subtitles inside the video file.
For that they need **one** of these:
- **MKVToolNix** (fastest for MKV files): <https://mkvtoolnix.download/downloads.html#windows>
- **ffmpeg**: `winget install ffmpeg` in a terminal, or <https://www.gyan.dev/ffmpeg/builds/>

Separate `.srt` subtitle files work without either.

## Your movie folder

The home screen (`Ctrl+H` or `/`) has a **Library** row that shows your movies and shows.
By default it looks in your **Videos** folder. To use another folder, in `lastwatched.conf`: `library=D:\Movies`

## Ctrl+Space from anywhere

Open the home screen with `Ctrl+Space` even when mpv isn't open.
1. Install AutoHotkey **v2** from <https://www.autohotkey.com>.
2. Double-click `extras\ctrl-space-home.ahk` (in this download).
3. To start it with Windows: `Win+R` → `shell:startup` → put a shortcut to the file there.

If mpv.exe isn't on your PATH, open the `.ahk` file in Notepad and set `MPV :=` to the full path of `mpv.exe`.
