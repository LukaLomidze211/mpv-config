-- custom: TURNED OFF (audio matching gave "Skip intro" buttons where there was no intro).
-- Skip buttons now come only from chapters named Intro/Opening/Credits in the file itself.
-- To turn it back on, delete the next line.
do return end

-- Finds the opening and the ending credits of episodes that have no chapters, the way Jellyfin
-- and Plex do it: the opening song and the ending song sound the same in every episode, so the
-- parts where the audio of two episodes matches are the intro and the credits.
--
-- How: for the episode you open and its neighbours in the folder, mpv pulls out the first 20 and
-- the last 5 minutes of audio, `fpcalc` (Chromaprint, ~2 MB, in ~~/bin) turns that into an audio
-- fingerprint, and the fingerprints are compared. Everything runs in the background (this script
-- has its own thread) and is saved, so each episode is only analysed once.
--
-- Result -> user-data/skip-markers = { intro = {start, end}, credits = seconds-before-the-end }
-- skipintro.lua shows the "Skip intro" / "Next episode" button from it (only when the file has
-- no opening/ending chapters - chapters are used when they exist).

local utils = require "mp.utils"
do local m = require "mp.utils" local fj = m.format_json m.format_json = function(v) return (fj(v)) end end -- (one result on every mpv version)
local msg = require "mp.msg"

local INTRO_LEN = 1200  -- seconds from the start searched for the opening (some shows have a cold open of 10+ min)
local END_LEN = 300     -- seconds from the end searched for the credits
local MIN_INTRO, MAX_INTRO = 15, 150
local MIN_CREDITS = 20
local MIN_SCENE = 20    -- seconds left after the ending song that count as a post-credits scene
local STEP = 4096 / 11025 / 3  -- seconds per fingerprint value (Chromaprint: 11025 Hz, frames overlap 2/3)
local MAX_BITS = 6      -- two moments count as "the same sound" when at most 6 of 32 bits differ
local GAP = 12          -- short differences (up to ~1.5 s) inside a matching stretch are allowed
local VERSION = 6       -- bump to throw away saved results after changing the method

local VIDEO_EXT = {}
for e in ("mkv mp4 avi webm mov m4v wmv flv ts m2ts mpg mpeg"):gmatch("%S+") do VIDEO_EXT[e] = true end

---------------------------------------------------------------- bit helpers (LuaJIT in mpv)
local bit = rawget(_G, "bit")
if not bit then local ok, b = pcall(require, "bit"); if ok then bit = b end end
if not bit then local ok, b = pcall(require, "bit32"); if ok then bit = b end end
local band, bxor, rshift = bit.band, bit.bxor, bit.rshift
local POP = {}
for i = 0, 65535 do
    local n, x = 0, i
    while x > 0 do n = n + (x % 2) x = math.floor(x / 2) end
    POP[i] = n
end
local function bits_different(a, b)
    local x = bxor(a, b)
    return POP[band(x, 0xFFFF)] + POP[band(rshift(x, 16), 0xFFFF)]
end

---------------------------------------------------------------- matching
-- Finds the longest stretch where fingerprints a and b sound the same.
-- Returns a_from, a_to, b_from, b_to (indexes, 1-based) or nil.
local function best_match(a, b, min_items, max_items)
    -- 1) which time shifts line the two up? vote with exactly equal values (fast)
    local where = {}
    for j, v in ipairs(b) do
        local list = where[v]
        if not list then list = {} where[v] = list end
        list[#list + 1] = j
    end
    local votes = {}
    for i, v in ipairs(a) do
        local list = where[v]
        if list then for _, j in ipairs(list) do local s = i - j votes[s] = (votes[s] or 0) + 1 end end
    end
    local shifts = {}
    for s, n in pairs(votes) do if n >= 3 then shifts[#shifts + 1] = { s, n } end end
    table.sort(shifts, function(x, y) return x[2] > y[2] end)
    -- 2) for the best few shifts, find the longest run of similar values
    local best = nil
    for k = 1, math.min(10, #shifts) do
        local s = shifts[k][1]
        local i1, i2 = math.max(1, 1 + s), math.min(#a, #b + s)
        local run_start, last_ok, misses = nil, nil, 0
        local function close()
            if run_start and last_ok then
                local len = last_ok - run_start + 1
                if len >= min_items and (not max_items or len <= max_items) and (not best or len > best[5]) then
                    best = { run_start, last_ok, run_start - s, last_ok - s, len }
                end
            end
            run_start, last_ok, misses = nil, nil, 0
        end
        for i = i1, i2 do
            if bits_different(a[i], b[i - s]) <= MAX_BITS then
                if not run_start then run_start = i end
                last_ok, misses = i, 0
            elseif run_start then
                misses = misses + 1
                if misses > GAP then close() end
            end
        end
        close()
    end
    if not best then return nil end
    return best[1], best[2], best[3], best[4]
end

-- intro / credits of episode A (and of its neighbour B) from their fingerprints
-- fp = { start = {...}, start_len = seconds, ["end"] = {...}, end_len = seconds }
local function compare(A, B)
    local ra, rb = {}, {}
    if A.start and B.start then
        -- an episode shorter than the searched part: only use its first half (else the ending
        -- song, which also repeats, could be taken for the opening)
        local function head(fp)
            if #fp * STEP >= INTRO_LEN - 5 then return fp end
            local out = {}
            for i = 1, math.floor(#fp / 2) do out[i] = fp[i] end
            return out
        end
        local a1, a2, b1, b2 = best_match(head(A.start), head(B.start), math.floor(MIN_INTRO / STEP), math.floor(MAX_INTRO / STEP))
        if a1 then
            local la = (a2 - a1 + 1) * STEP
            if la <= MAX_INTRO then
                ra.intro = { (a1 - 1) * STEP, a2 * STEP }
                rb.intro = { (b1 - 1) * STEP, b2 * STEP }
            end
        end
    end
    if A["end"] and B["end"] then
        local a1, a2, b1, b2 = best_match(A["end"], B["end"], math.floor(MIN_CREDITS / STEP))
        if a1 then
            -- stored as "seconds before the end" (the fingerprint covers the last end_len seconds)
            ra.credits = A.end_len - (a1 - 1) * STEP
            rb.credits = B.end_len - (b1 - 1) * STEP
            -- where the matching ending stops (seconds before the end): anything long after it
            -- is a post-credits scene
            ra.cend = math.max(0, A.end_len - a2 * STEP)
            rb.cend = math.max(0, B.end_len - b2 * STEP)
        end
    end
    return ra, rb
end

---------------------------------------------------------------- storage
local DIR = mp.command_native({ "expand-path", "~~/cache/skipdetect" })
local STORE = utils.join_path(DIR, "markers.json")
local FPCALC = mp.command_native({ "expand-path", "~~/bin/fpcalc.exe" })
if not utils.file_info(FPCALC) then FPCALC = "fpcalc" end

local function ensure_dir()
    if utils.file_info(DIR) then return end
    if package.config:sub(1, 1) == "\\" then
        -- (cmd's mkdir needs backslashes)
        mp.command_native({ name = "subprocess", playback_only = false, args = { "cmd", "/c", "mkdir", (DIR:gsub("/", "\\")) } })
    else
        mp.command_native({ name = "subprocess", playback_only = false, args = { "mkdir", "-p", DIR } })
    end
end

local function read_json(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local data = utils.parse_json(f:read("*a") or "")
    f:close()
    return data
end
local function write_json(path, data)
    ensure_dir()
    local f = io.open(path, "w")
    if f then f:write(utils.format_json(data)) f:close() end
end

local markers = read_json(STORE) or {}
if markers._version ~= VERSION then markers = { _version = VERSION } end

local function file_key(path)
    local info = utils.file_info(path)
    local h = 5381
    local s = path .. "|" .. (info and info.size or 0)
    for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
    return string.format("%08x", h)
end

---------------------------------------------------------------- fingerprinting (background)
-- the mpv.exe to use for pulling out audio (same as thumbfast's setting, else "mpv")
local MPV = "mpv"
do
    local conf = io.open(mp.command_native({ "expand-path", "~~/script-opts/thumbfast.conf" }), "r")
    if conf then
        for line in conf:lines() do
            local p = line:match("^%s*mpv_path%s*=%s*(.-)%s*$")
            if p and p ~= "" then MPV = p end
        end
        conf:close()
    end
end

local function fingerprint(path, region, done)
    local cache = utils.join_path(DIR, file_key(path) .. "-" .. region .. (region == "start" and INTRO_LEN or END_LEN) .. ".json")
    local saved = read_json(cache)
    if saved and saved.fp then done(saved.fp, saved.len) return end
    ensure_dir()
    local wav = utils.join_path(DIR, "tmp-" .. file_key(path) .. "-" .. region .. ".wav")
    local args = { MPV, "--no-config", "--msg-level=all=error", "--no-video", "--sid=no", "--audio-display=no",
        "--ao=pcm", "--ao-pcm-file=" .. wav, "--ao-pcm-waveheader=yes",
        "--audio-samplerate=11025", "--audio-channels=mono", "--audio-format=s16" }
    if region == "start" then args[#args + 1] = "--length=" .. INTRO_LEN
    else args[#args + 1] = "--start=-" .. END_LEN end
    args[#args + 1] = "--"
    args[#args + 1] = path
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true, args = args },
        function(_, res)
            if not utils.file_info(wav) then
                msg.warn("couldn't read audio of " .. path .. " " .. tostring(res and res.stderr))
                done(nil) return
            end
            mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
                args = { FPCALC, "-raw", "-json", "-length", "0", wav } }, function(_, r2)
                os.remove(wav)
                local data = r2 and r2.stdout and utils.parse_json(r2.stdout)
                if not (data and data.fingerprint and #data.fingerprint > 0) then
                    msg.warn("fpcalc failed: " .. tostring(r2 and (r2.error_string ~= "" and r2.error_string or r2.stderr)))
                    done(nil) return
                end
                local len = data.duration or (#data.fingerprint * STEP)
                write_json(cache, { fp = data.fingerprint, len = len })
                done(data.fingerprint, len)
            end)
        end)
end

local function both_regions(path, done)
    fingerprint(path, "start", function(s)
        fingerprint(path, "end", function(e, elen)
            done({ start = s, ["end"] = e, end_len = elen })
        end)
    end)
end

---------------------------------------------------------------- per episode
local function natural_less(a, b)
    local function pad(s) return s:lower():gsub("%d+", function(d) return string.format("%012d", tonumber(d)) end) end
    return pad(a) < pad(b)
end

-- only files named like episodes are compared (a folder of movies would otherwise match e.g. the
-- same studio logo): "S01E02", "1x02", "E05", "Ep 5", "Episode 5", "- 05", "[05]", "#05", "Show 05"
local function looks_like_episode(name)
    local n = " " .. name:lower():gsub("%.[^%.]+$", "") .. " "
    for _, p in ipairs({ "s%d+%s*e%d+", "%d+x%d%d", "[%s%._]e%d+[%s%._v]", "[%s_]%d%d%d?%s$", "[^%a]ep%.?%s*%d+", "episode%s*%d+",
        "%s%-%s+%d+[%s%.v]", "%[%d+%]", "#%d+", "season" }) do
        if n:find(p) then return true end
    end
    return false
end

-- the show's name from a file name: "Invincible.2021.S04E06.1080p..." -> "invincible",
-- "[Group] Fullmetal Alchemist - 051 - Title" -> "fullmetal alchemist" ("" = can't tell)
local function show_key(name)
    local n = name:lower():gsub("%.[^%.]+$", "")
    n = n:gsub("^www%.%S+%s*%-%s*", "")          -- "www.Site.org - " in front
    n = n:gsub("^%s*%b[]", ""):gsub("^%s*%b()", "") -- "[Group] " in front
    local cut = n:find("s%d+%s*e%d+") or n:find("%d+x%d%d") or n:find("[%s%._%-]e%d+[%s%._v]")
        or n:find("[%s%._]ep%.?%s*%d") or n:find("episode") or n:find("%s%-%s+%d")
    if cut then n = n:sub(1, cut - 1) end
    n = n:gsub("[%(%[]?%d%d%d%d[%)%]]?", " ")     -- years
    n = n:gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    if not cut then n = n:gsub("%s%d%d?%d?$", "") end -- "Show 05" -> "show"
    return n
end
local function same_show(a, b)
    local ka, kb = show_key(a), show_key(b)
    return ka == "" or kb == "" or ka == kb
end

local function neighbours(path)
    local dir, name = utils.split_path(path)
    if not looks_like_episode(name) then return {} end
    local list = {}
    for _, f in ipairs(utils.readdir(dir, "files") or {}) do
        local ext = (f:match("%.([^%.]+)$") or ""):lower()
        if VIDEO_EXT[ext] and (f == name or (looks_like_episode(f) and same_show(f, name))) then list[#list + 1] = f end
    end
    table.sort(list, natural_less)
    local idx
    for i, f in ipairs(list) do if f == name then idx = i break end end
    if not idx then return {} end
    local out = {}
    for _, i in ipairs({ idx + 1, idx - 1, idx + 2, idx - 2 }) do
        if list[i] and #out < 2 then out[#out + 1] = utils.join_path(dir, list[i]) end
    end
    return out
end

local function publish(path)
    local m = markers[path]
    -- (a result found while comparing a neighbouring episode counts too)
    if m and (m.intro or m.credits or m.done) then
        -- post-credits scene: every comparison must agree that the ending stops well before the end
        -- scenes = { {starts, ends}, ... } in seconds before the end
        local scenes = m.scenes
        if not scenes and m.credits and m.cend and m.cend >= MIN_SCENE and m.cend < m.credits - 10 then scenes = { { m.cend, 0 } } end
        mp.set_property_native("user-data/skip-markers", { intro = m.intro, credits = m.credits, scenes = scenes })
        msg.info(string.format("markers: intro %s, credits %s s before the end",
            m.intro and string.format("%.1f-%.1f", m.intro[1], m.intro[2]) or "none", m.credits and string.format("%.1f", m.credits) or "none"))
    else
        mp.set_property_native("user-data/skip-markers", {})
    end
end

-- several comparisons can each give an intro: prefer one that two comparisons agree on (the
-- opening is in every episode; a recap only matches the episode it recaps), else the longest
local function pick_intro(list)
    local best, best_score = nil, -1
    for i, a in pairs(list) do
        local agree = 0
        for j, b in pairs(list) do
            if i ~= j and math.min(a[2], b[2]) - math.max(a[1], b[1]) > 10 then agree = agree + 1 end
        end
        -- a short match found with only one other episode is usually a repeated music cue or
        -- sound, not an opening: it needs a second episode to agree, or to be 30 s+ long
        local ok = agree > 0 or (a[2] - a[1]) >= 30
        local score = agree * 1000 + (a[2] - a[1])
        if ok and score > best_score then best, best_score = a, score end
    end
    return best
end

-- keep the better (longer) result when an episode was compared more than once
local function merge(path, r, other)
    local m = markers[path] or {}
    if r.intro then
        m.intro_c = m.intro_c or {}
        m.intro_c[select(2, utils.split_path(other))] = r.intro -- (one per compared episode)
        m.intro = pick_intro(m.intro_c)
    end
    if r.credits and (not m.credits or r.credits > m.credits) then m.credits = r.credits end
    if r.cend then m.cend = math.min(m.cend or math.huge, r.cend) end
    markers[path] = m
end

---------------------------------------------------------------- credits from the picture
-- When the ending music differs every episode (so the audio can't be matched), look at the picture
-- instead: end credits are a long dark stretch (white text on black) that runs to the end.
-- mpv makes a tiny greyscale copy (16x9 pixels, keyframes only = fast) of the last 6 minutes.
local DARK_LEN = 360
local DARK_V = 5   -- version of the picture check (older results are redone)
local FW, FH = 64, 36
local FRAME = FW * FH
local function dark_credits(path, done)
    ensure_dir()
    local raw = utils.join_path(DIR, "tmp-frames.raw")
    os.remove(raw)
    local args = { MPV, "--no-config", "--msg-level=all=error", "--start=-" .. DARK_LEN, "--no-audio", "--sid=no",
        "--vd-lavc-skipframe=nonkey", "--hwdec=no", "--vf=fps=1,scale=" .. FW .. ":" .. FH .. ",format=gray",
        "--o=" .. raw, "--of=rawvideo", "--ovc=rawvideo", "--", path }
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true, args = args },
        function(_, res)
            local f = io.open(raw, "rb")
            local data = f and f:read("*a") or ""
            if f then f:close() end
            os.remove(raw)
            local n = math.floor(#data / FRAME)
            if n < 30 then
                msg.warn("couldn't read the picture of " .. path .. " " .. tostring(res and res.stderr))
                done(nil) return
            end
            -- End credits = (almost) pure black with a little white text. A dark scene is different:
            -- its "black" is grey-ish (grain, faint light), so few pixels are truly black.
            local credit, log = {}, {}
            for i = 1, n do
                local black, sum = 0, 0
                for b = (i - 1) * FRAME + 1, i * FRAME do
                    local v = data:byte(b)
                    sum = sum + v
                    if v <= 24 then black = black + 1 end -- video black is 16
                end
                local frac = black / FRAME
                credit[i] = frac >= 0.65
                log[#log + 1] = string.format("%4d  black %3d%%  mean %3d  %s", n - i + 1, math.floor(frac * 100), math.floor(sum / FRAME), credit[i] and "CREDITS" or "")
            end
            -- for checking: seconds-before-the-end and how dark each second was
            local lf = io.open(utils.join_path(DIR, "last-picture-check.txt"), "w")
            if lf then lf:write(path .. "\n" .. table.concat(log, "\n")) lf:close() end
            -- count back from the end while it stays credits (a short logo/shot in between is fine).
            -- The very end may be a logo / end card (up to 25 s) before the credits themselves.
            local i, misses, start = n, 0, nil
            while i >= 1 and n - i < 25 and not credit[i] do i = i - 1 end
            while i >= 1 do
                if credit[i] then start, misses = i, 0
                else
                    misses = misses + 1
                    if misses > 6 then break end
                end
                i = i - 1
            end
            -- start only once it's credits for 5 seconds in a row (not on a single black frame)
            if start then
                while start <= n - 4 and not (credit[start] and credit[start + 1] and credit[start + 2] and credit[start + 3] and credit[start + 4]) do
                    start = start + 1
                end
            end
            local secs = start and (n - start + 1) or 0
            if start and secs >= 30 and secs < DARK_LEN - 5 then
                done(secs) -- seconds before the end
            else
                done(nil)
            end
        end)
end

-- The first look only decodes keyframes (fast, but they can be ~10 s apart), so the start it finds
-- can be late. Second look: every frame, 4 per second, from 25 s before that point - the first
-- moment it turns into credits (for 2 s) is the real start.
local function refine_credits(path, secs, done)
    local raw = utils.join_path(DIR, "tmp-frames2.raw")
    os.remove(raw)
    local from = secs + 25
    local args = { MPV, "--no-config", "--msg-level=all=error", "--start=-" .. from, "--length=30", "--no-audio", "--sid=no",
        "--hwdec=no", "--vf=fps=4,scale=" .. FW .. ":" .. FH .. ",format=gray",
        "--o=" .. raw, "--of=rawvideo", "--ovc=rawvideo", "--", path }
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true, args = args },
        function()
            local f = io.open(raw, "rb")
            local data = f and f:read("*a") or ""
            if f then f:close() end
            os.remove(raw)
            local n = math.floor(#data / FRAME)
            if n < 20 then done(secs) return end
            local credit = {}
            for i = 1, n do
                local black = 0
                for b = (i - 1) * FRAME + 1, i * FRAME do if data:byte(b) <= 24 then black = black + 1 end end
                credit[i] = black / FRAME >= 0.65
            end
            for i = 1, n - 7 do
                local c = 0
                for k = i, i + 7 do if credit[k] then c = c + 1 end end
                if credit[i] and c >= 7 then
                    local fine = from - (i - 1) / 4
                    -- only move it earlier, and not by more than the window
                    done(math.max(secs, math.min(from, fine)))
                    return
                end
            end
            done(secs)
        end)
end

---------------------------------------------------------------- movies: credits + mid/post-credits scenes
-- A movie has no other episodes to compare with, so only the picture is used: the last 15 minutes
-- (keyframes, tiny greyscale = light work), credits = long stretches of white text on black, and
-- normal picture for 15+ s after the credits began = a mid- or post-credits scene.
local MOVIE_LEN = 900
local MOVIE_V = 2
local function movie_scan(path, done)
    ensure_dir()
    local raw = utils.join_path(DIR, "tmp-movie.raw")
    os.remove(raw)
    local args = { MPV, "--no-config", "--msg-level=all=error", "--start=-" .. MOVIE_LEN, "--no-audio", "--sid=no",
        "--vd-lavc-skipframe=nonkey", "--hwdec=no", "--vf=fps=1,scale=" .. FW .. ":" .. FH .. ",format=gray",
        "--o=" .. raw, "--of=rawvideo", "--ovc=rawvideo", "--", path }
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true, args = args },
        function()
            local f = io.open(raw, "rb")
            local data = f and f:read("*a") or ""
            if f then f:close() end
            os.remove(raw)
            local n = math.floor(#data / FRAME)
            if n < 120 then done(nil) return end
            -- a credits frame = text on a plain background: black, or any single colour (some
            -- movies have bright/coloured credit cards) - most of the picture is one shade. A real
            -- scene has a spread of shades.
            local credit = {}
            for i = 1, n do
                local black, bins = 0, {}
                for b = (i - 1) * FRAME + 1, i * FRAME do
                    local v = data:byte(b)
                    if v <= 24 then black = black + 1 end
                    local k = math.floor(v / 16)
                    bins[k] = (bins[k] or 0) + 1
                end
                local top = 0
                for _, c in pairs(bins) do if c > top then top = c end end
                credit[i] = black / FRAME >= 0.65 or top / FRAME >= 0.6
            end
            -- short non-credit moments inside the credits (a logo, a fade) still count as credits
            local i = 1
            while i <= n do
                if not credit[i] then
                    local j = i
                    while j + 1 <= n and not credit[j + 1] do j = j + 1 end
                    if i > 1 and j < n and j - i + 1 <= 6 then for k = i, j do credit[k] = true end end
                    i = j + 1
                else i = i + 1 end
            end
            -- runs of credits / picture
            local runs, i0 = {}, 1
            for k = 2, n + 1 do
                if k > n or credit[k] ~= credit[i0] then
                    runs[#runs + 1] = { c = credit[i0], from = i0, to = k - 1 }
                    i0 = k
                end
            end
            -- the credits begin with the first long (45 s+) credits run
            local first
            for r, run in ipairs(runs) do
                if run.c and run.to - run.from + 1 >= 45 then first = r break end
            end
            if not first then done(nil) return end
            local credits = n - runs[first].from + 1 -- seconds before the end
            local scenes = {}
            for r = first + 1, #runs do
                local run = runs[r]
                local len = run.to - run.from + 1
                local at_end = run.to == n
                -- (at the very end, short = a studio logo / end card, not a scene)
                if not run.c and len >= (at_end and 20 or 15) then
                    scenes[#scenes + 1] = { n - run.from + 1, n - run.to }
                end
            end
            done(credits, scenes)
        end)
end

local busy, current_path = false, nil
local analyse, continue_current -- (defined below)

local refine_credits_fn -- (set below)
local function check_movie(path)
    local m = markers[path] or {}
    if m.movie_v == MOVIE_V then return false end
    local dur = mp.get_property_number("duration", 0)
    if dur < 45 * 60 then return false end -- (a clip, not a movie)
    busy = true
    msg.info("movie: looking for the credits and any mid/post-credits scenes...")
    movie_scan(path, function(credits, scenes)
        local function finish(secs)
            m = markers[path] or {}
            m.movie_v, m.done, m.dark_checked, m.dark_v = MOVIE_V, true, true, DARK_V
            m.credits = secs
            m.scenes = (scenes and #scenes > 0) and scenes or nil
            markers[path] = m
            write_json(STORE, markers)
            msg.info(string.format("movie: credits %s, %d scene(s) after them", secs and (math.floor(secs) .. " s before the end") or "none", scenes and #scenes or 0))
            busy = false
            if current_path == path then publish(path) end
        end
        if credits then refine_credits_fn(path, credits, finish) else finish(nil) end
    end)
    return true
end
refine_credits_fn = refine_credits
-- fallback for the credits, after the audio comparison found none
local function check_picture(path)
    local m = markers[path] or {}
    if m.dark_checked and m.dark_v ~= DARK_V then -- result of an older picture check: redo it
        m.credits, m.dark_checked = nil, nil
    end
    if m.credits or m.dark_checked then return false end
    busy = true
    msg.info("no matching ending music - looking for dark end credits in the picture...")
    dark_credits(path, function(coarse)
      local function finish(secs)
        m.dark_checked, m.dark_v = true, DARK_V
        if secs then m.credits = secs msg.info(string.format("dark credits: last %d s", secs)) end
        markers[path] = m
        write_json(STORE, markers)
        busy = false
        if current_path == path then publish(path) end
        continue_current()
      end
      if coarse then refine_credits(path, coarse, finish) else finish(nil) end
    end)
    return true
end

-- the next episode after `path` that hasn't been analysed yet (analysed in the background so
-- its buttons are ready the moment it starts)
local function next_unanalysed(path)
    local nb = neighbours(path)
    local nxt = nb[1]
    if nxt and natural_less(path, nxt) and not (markers[nxt] and markers[nxt].done) then return nxt end
end

-- after a job: if the episode now playing still needs work (e.g. you switched episodes while
-- another one was being analysed), do it now
continue_current = function()
    local path = current_path
    if busy or not path then return end
    local m = markers[path]
    if not (m and m.done) then
        if #neighbours(path) > 0 then analyse(path) return end
        if check_movie(path) then return end
        return
    end
    if check_picture(path) then return end
    local nxt = next_unanalysed(path)
    if nxt then msg.info("preparing the next episode...") analyse(nxt) end
end

-- runs fn(path, region, cb) for every path at the same time; done(results) when all finished
local function all_parallel(paths, region, done)
    local left, out = #paths, {}
    for k, p in ipairs(paths) do
        fingerprint(p, region, function(fp, len)
            out[k] = { fp = fp, len = len }
            left = left - 1
            if left == 0 then done(out) end
        end)
    end
end

analyse = function(path)
    if busy then return end
    local others = neighbours(path)
    if #others == 0 then return end
    busy = true
    local paths = { path }
    for _, o in ipairs(others) do paths[#paths + 1] = o end
    msg.info("looking for the intro and credits (compares with " .. #others .. " other episodes)...")
    local m0 = markers[path] or {}
    m0.intro_c = nil -- (recomputed below)
    markers[path] = m0
    -- 1) openings: all episodes' audio at once, then compare; the button can show right away
    all_parallel(paths, "start", function(S)
        if S[1].fp then
            for k = 2, #paths do
                if S[k].fp then
                    local ra, rb = compare({ start = S[1].fp }, { start = S[k].fp })
                    merge(path, ra, paths[k])
                    merge(paths[k], rb, path)
                end
            end
            if current_path == path then publish(path) end
        end
        -- 2) end credits
        all_parallel(paths, "end", function(E)
            if not S[1].fp and not E[1].fp then -- couldn't read the audio / no fpcalc: try again next time
                busy = false
                if current_path ~= path then continue_current() end
                return
            end
            if E[1].fp then
                for k = 2, #paths do
                    if E[k].fp then
                        local ra, rb = compare({ ["end"] = E[1].fp, end_len = E[1].len }, { ["end"] = E[k].fp, end_len = E[k].len })
                        merge(path, ra, paths[k])
                        merge(paths[k], rb, path)
                    end
                end
            end
            local m = markers[path] or {}
            m.done = true
            markers[path] = m
            write_json(STORE, markers)
            busy = false
            if current_path == path then publish(path) end
            if current_path == path then
                if not check_picture(path) then continue_current() end
            else continue_current() end
        end)
    end)
end

mp.register_event("end-file", function() current_path = nil mp.set_property_native("user-data/skip-markers", {}) end)
mp.register_event("file-loaded", function()
    mp.set_property_native("user-data/skip-markers", {})
    local path = mp.get_property("path", "")
    if path == "" or path == "-" or path:match("^%a+://") then return end
    if not path:match("^%a:[\\/]") and not path:match("^[\\/]") then
        path = utils.join_path(mp.get_property("working-directory", ""), path)
    end
    current_path = path
    -- a movie checked by an older version of the check: forget that result and check it again
    local m = markers[path]
    if m and m.movie_v and m.movie_v ~= MOVIE_V then
        markers[path] = nil
        write_json(STORE, markers)
    end
    publish(path) -- whatever is known already
    -- wait a moment so starting the video isn't slowed down (if something is still being
    -- analysed, this episode is done right after it)
    mp.add_timeout(3, function() if current_path == path then continue_current() end end)
end)

-- for testing outside mpv
return { best_match = best_match, compare = compare, STEP = STEP }
