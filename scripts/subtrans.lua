-- AI subtitle translation (Alt+T): the subtitles that are on are translated into Georgian by
-- Google Gemini (free key in script-opts/subtrans.conf) and loaded as a new track.
-- Only the text goes to Gemini (timing stays exact), in batches with the lines around them for context.
-- The result is saved next to the video as  <name>.ka.srt  so each movie is translated once.
-- While it works the track already shows the finished part; the rest stays in the original language.
local mp = require "mp"
local utils = require "mp.utils"
do local m = require "mp.utils" local fj = m.format_json m.format_json = function(v) return (fj(v)) end end -- (one result on every mpv version)
local options = require "mp.options"

local o = { gemini_key = "", model = "gemini-3.5-flash,gemini-3.5-flash-lite", language = "Georgian", lang_code = "ka", batch = 200,
    -- the player font has no Georgian letters: this one is used while a Georgian track is on
    font = "Sylfaen",
    -- (set only for the hidden background copy of mpv that finishes a translation after the player closes)
    bg = "" }
options.read_options(o, "subtrans")

local CURL = "C:\\Windows\\System32\\curl.exe"
local MKVEXTRACT = "C:\\Program Files\\MKVToolNix\\mkvextract.exe"
local TEMP = os.getenv("TEMP") or os.getenv("TMP") or "."
local LOG = mp.command_native({ "expand-path", "~~/subtrans-debug.txt" })

local function log(...)
    local f = io.open(LOG, "a")
    if f then f:write(os.date("%H:%M:%S "), table.concat({ ... }, " "), "\n") f:close() end
end
local function note(icon, text, secs)
    mp.commandv("script-message-to", "golive", "flash", icon, text, tostring(secs or 3))
end
local function hash(s)
    local h = 5381
    for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
    return string.format("%08x", h)
end
local function read_file(p)
    local f = io.open(p, "rb")
    if not f then return nil end
    local d = f:read("*a") f:close()
    return d
end
local function write_file(p, d)
    local f = io.open(p, "wb")
    if not f then return false end
    f:write(d) f:close()
    return true
end

-- text that isn't valid UTF-8 is taken as Windows-1252 (old subtitle files)
local function to_utf8(s)
    s = s:gsub("^\239\187\191", "")
    local ok = true
    local i, n = 1, #s
    while i <= n do
        local c = s:byte(i)
        local len = c < 0x80 and 1 or (c >= 0xC2 and c <= 0xDF) and 2 or (c >= 0xE0 and c <= 0xEF) and 3 or (c >= 0xF0 and c <= 0xF4) and 4 or 0
        if len == 0 then ok = false break end
        for j = 1, len - 1 do
            local cc = s:byte(i + j)
            if not cc or cc < 0x80 or cc > 0xBF then ok = false break end
        end
        if not ok then break end
        i = i + len
    end
    if ok then return s end
    return (s:gsub("[\128-\255]", function(ch)
        local b = ch:byte()
        if b < 0xC0 then return string.char(0xC2, b) end
        return string.char(0xC3, b - 64)
    end))
end

---------------------------------------------------------------- reading subtitles
-- -> list of { start = "00:01:02,340", stop = "...", text = "line\nline" }
local function ass_time(t)
    local h, m, sec, frac = t:match("(%d+):(%d+):(%d+)[%.,](%d+)")
    if not h then return nil end
    frac = #frac == 2 and (frac .. "0") or (#frac == 1 and (frac .. "00") or frac:sub(1, 3))
    return string.format("%02d:%02d:%02d,%s", tonumber(h), tonumber(m), tonumber(sec), frac)
end
local function parse(data)
    data = to_utf8(data):gsub("\r\n", "\n"):gsub("\r", "\n")
    local cues = {}
    if data:match("%[Events%]") then
        -- ASS / SSA: each Dialogue line; styling tags dropped, \N = new line
        local fmt_text = 10
        for line in data:gmatch("[^\n]+") do
            local f = line:match("^Format:%s*(.+)$")
            if f and f:lower():match("start") then
                local i = 0
                for field in f:gmatch("[^,]+") do
                    i = i + 1
                    if field:lower():match("^%s*text%s*$") then fmt_text = i end
                end
            end
            local body = line:match("^Dialogue:%s*(.+)$")
            if body then
                local fields, rest = {}, body
                for _ = 1, fmt_text - 1 do
                    local a, b = rest:match("^([^,]*),(.*)$")
                    if not a then break end
                    fields[#fields + 1] = a rest = b
                end
                local st, en = ass_time(fields[2] or ""), ass_time(fields[3] or "")
                local text = rest:gsub("{[^}]*}", ""):gsub("\\[Nn]", "\n"):gsub("\\h", " ")
                text = text:gsub("^%s+", ""):gsub("%s+$", "")
                -- (drawing commands and empty lines are left out)
                if st and en and text ~= "" and not body:match("\\p[1-9]") then
                    cues[#cues + 1] = { start = st, stop = en, text = text }
                end
            end
        end
        table.sort(cues, function(a, b) return a.start < b.start end)
    else
        -- SRT / VTT: blocks with a "-->" line
        data = data:gsub("^WEBVTT[^\n]*\n", "")
        for block in (data .. "\n\n"):gmatch("(.-)\n%s*\n") do
            local st, en, rest = block:match("([%d:%.,]+)%s*%-%->%s*([%d:%.,]+)[^\n]*\n?(.*)$")
            if st then
                local function norm(t)
                    local parts = {}
                    for p in t:gmatch("%d+[%.,]?%d*") do parts[#parts + 1] = p end
                    if #parts == 2 then t = "00:" .. t end
                    return (t:gsub("%.", ","))
                end
                local text = rest:gsub("^%s+", ""):gsub("%s+$", "")
                if text ~= "" then cues[#cues + 1] = { start = norm(st), stop = norm(en), text = text } end
            end
        end
    end
    return cues
end
local function to_srt(cues, done_upto, out)
    local t = {}
    for i, c in ipairs(cues) do
        t[#t + 1] = tostring(i)
        t[#t + 1] = c.start .. " --> " .. c.stop
        t[#t + 1] = c.tr or c.text
        t[#t + 1] = ""
    end
    return write_file(out, "\239\187\191" .. table.concat(t, "\r\n"))
end

---------------------------------------------------------------- Gemini
local PROMPT = [[You translate movie and TV subtitles into natural, spoken %s (as a native %s speaker would really say it, matching each character's tone: casual stays casual, swearing stays swearing).
You get a JSON array of subtitle lines {"i": number, "t": text}. Lines are in order and belong to one story, so use the neighbouring lines for context.
Rules:
- Translate every line. Return ONLY a JSON array of {"i": same number, "t": translation}, one per input line, same order, nothing else.
- Keep line breaks ("\n") where they help reading; keep each line short like a subtitle.
- Keep names as names (written in %s script), keep numbers. Song lyrics: translate the meaning.
- Text in <i>...</i> or similar tags: keep the tags around the translation.
- Sound descriptions like [door slams] or (laughs): translate them too, keep the brackets.
%s
Lines:
%s]]

-- models to try, best first; one Google has retired (or this key can't use) is skipped from then on
local models = {}
for m in o.model:gmatch("[^,%s]+") do models[#models + 1] = m end
local model_i = 1
local use_thinking_cfg = true
local function gemini(batch, context, cb)
    local items = {}
    for _, c in ipairs(batch) do items[#items + 1] = { i = c.i, t = c.text } end
    local ctx = ""
    if context and #context > 0 then
        ctx = "For context, the lines just before these (already translated, do not return them):\n" .. table.concat(context, "\n") .. "\n"
    end
    local prompt = string.format(PROMPT, o.language, o.language, o.language, ctx, utils.format_json(items))
    local body = utils.format_json({
        contents = { { role = "user", parts = { { text = prompt } } } },
        generationConfig = use_thinking_cfg
            and { temperature = 0.4, responseMimeType = "application/json", thinkingConfig = { thinkingLevel = "minimal" } }
            or { temperature = 0.4, responseMimeType = "application/json" },
    })
    local t0 = mp.get_time()
    local req = utils.join_path(TEMP, "mpv-subtrans-req.json")
    write_file(req, body)
    local url = "https://generativelanguage.googleapis.com/v1beta/models/" .. (models[model_i] or "gemini-3.5-flash-lite") .. ":generateContent"
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { CURL, "-s", "-m", "480", "-X", "POST", url, "-H", "Content-Type: application/json",
            "-H", "x-goog-api-key: " .. o.gemini_key, "--data-binary", "@" .. req, "-w", "\n%{http_code}" } }, function(_, res)
        local out = (res and res.stdout) or ""
        local text, code = out:match("^(.*)\n(%d+)%s*$")
        code = tonumber(code) or 0
        local j = text and utils.parse_json(text)
        log("answer", code, models[model_i] or "", string.format("%.1fs", mp.get_time() - t0), #batch .. " lines")
        if code ~= 200 then
            log("http", code, models[model_i] or "", (text or out):sub(1, 1500))
            local msg = j and j.error and j.error.message or ""
            if code == 400 and use_thinking_cfg and msg:lower():match("think") then
                use_thinking_cfg = false
                gemini(batch, context, cb)
                return
            end
            -- daily free limit of this model used up: the next model has its own limit
            if code == 429 and (msg:match("PerDay") or msg:lower():match("per day") or msg:lower():match("quota")) and model_i < #models then
                model_i = model_i + 1
                log("daily limit, switching to", models[model_i])
                gemini(batch, context, cb)
                return
            end
            -- this model is gone / not for this key: the next one, same lines again
            if (code == 404 or msg:lower():match("no longer available") or msg:lower():match("not found") or msg:lower():match("not supported"))
                and model_i < #models then
                model_i = model_i + 1
                log("switching to", models[model_i])
                gemini(batch, context, cb)
                return
            end
            cb(nil, code, msg)
            return
        end
        local part = j and j.candidates and j.candidates[1] and j.candidates[1].content
            and j.candidates[1].content.parts and j.candidates[1].content.parts[1] and j.candidates[1].content.parts[1].text
        local arr = part and utils.parse_json((part:gsub("^%s*```%w*%s*", ""):gsub("%s*```%s*$", "")))
        if type(arr) ~= "table" then
            log("bad answer", (part or text or ""):sub(1, 300))
            cb(nil, 0, "unexpected answer")
            return
        end
        cb(arr)
    end)
end

---------------------------------------------------------------- dual subtitles (original + Georgian)
local dual_write -- (set further down)
local apply_dual_ref -- (set further down)
local DUAL_FILE = mp.command_native({ "expand-path", "~~/subdual.txt" })
local dual = (read_file(DUAL_FILE) or ""):match("^on") ~= nil
mp.set_property_native("user-data/sub-dual", dual)

---------------------------------------------------------------- unfinished translations (resume later)
local STATE_DIR = mp.command_native({ "expand-path", "~~/cache/subtrans" })
local function state_file(out) return utils.join_path(STATE_DIR, hash(out:lower():gsub("\\", "/")) .. ".json") end
local function load_state(out)
    local d = read_file(state_file(out))
    return d and utils.parse_json(d) or nil
end
local function save_state(out, st)
    if not utils.file_info(STATE_DIR) then
        mp.command_native({ name = "subprocess", playback_only = false, capture_stderr = true,
            args = { "cmd", "/c", "mkdir", (STATE_DIR:gsub("/", "\\")) } })
    end
    write_file(state_file(out), utils.format_json(st))
end
local function same_file(a, b) return a and b and a:lower():gsub("\\", "/") == b:lower():gsub("\\", "/") end

---------------------------------------------------------------- progress pill
prog = mp.create_osd_overlay("ass-events")
last_move = 0
mp.observe_property("mouse-pos", "native", function() last_move = mp.get_time() end)
function draw_progress(t)
    local w, h = mp.get_osd_size()
    if not w or w <= 0 then return end
    prog.res_x, prog.res_y = w, h
    local k = h / 1080
    local fs = math.floor(22 * k)
    local font = mp.get_property("osd-font") ~= "" and mp.get_property("osd-font") or "Arial"
    local pw = math.floor(#t * fs * 0.44 + 36 * k)
    local x2, y1 = w - 24 * k, 70 * k
    local x1, y2 = x2 - pw, y1 + fs * 1.8
    local r = (y2 - y1) / 2
    local kk = r * 0.4477
    local path = string.format("m %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f",
        x1 + r, y1, x2 - r, y1, x2 - kk, y1, x2, y1 + kk, x2, y1 + r, x2, y2 - r, x2, y2 - kk, x2 - kk, y2, x2 - r, y2,
        x1 + r, y2, x1 + kk, y2, x1, y2 - kk, x1, y2 - r, x1, y1 + r, x1, y1 + kk, x1 + kk, y1, x1 + r, y1)
    prog.data = string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H101010&\\1a&H30&\\p1}%s{\\p0}\n{\\an5\\pos(%d,%d)\\fn%s\\fs%d\\b1\\bord0\\shad0\\1c&HFFFFFF&}%s",
        path, math.floor((x1 + x2) / 2), math.floor((y1 + y2) / 2), font, fs, t)
    prog:update()
end

---------------------------------------------------------------- the job
local job = nil

local last_finish = nil -- (the background copy tells Windows how it ended)
local function finish_note(text, icon) last_finish = text note(icon or "translate", text, 4) end

-- a Windows notification (bottom-right corner), for the background copy that has no window
local function toast(title, text)
    local function esc(x) return (x or ""):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub("'", "''") end
    local ps = utils.join_path(TEMP, "mpv-subtrans-toast-" .. hash(title .. text .. os.time()) .. ".ps1")
    write_file(ps, "\239\187\191" .. [[
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] > $null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] > $null
$x = New-Object Windows.Data.Xml.Dom.XmlDocument
$x.LoadXml('<toast><visual><binding template="ToastGeneric"><text>]] .. esc(title) .. [[</text><text>]] .. esc(text):gsub("\n", "</text><text>") .. [[</text></binding></visual></toast>')
$app = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($app).Show([Windows.UI.Notifications.ToastNotification]::new($x))
Start-Sleep -Milliseconds 500
Remove-Item -LiteralPath $PSCommandPath -ErrorAction SilentlyContinue
]])
    mp.command_native({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { "powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-File", ps } })
end

local function run(cues, out, title, src, resume)
    local n = #cues
    for i, c in ipairs(cues) do c.i = i end
    local done_upto = resume or 0
    local track_id = nil
    local my = job
    my.out = out
    local function show()
        to_srt(cues, done_upto, out)
        if o.bg ~= "" then
            if done_upto < n then save_state(out, { src = src, done = done_upto, n = n, out = out }) else os.remove(state_file(out)) end
            return
        end
        if dual and dual_write then dual_write(cues, out) end
        if done_upto < n then save_state(out, { src = src, done = done_upto, n = n, out = out }) else os.remove(state_file(out)) end
        if not track_id then
            -- (mpv may have loaded the file by itself already)
            for _, t in ipairs(mp.get_property_native("track-list") or {}) do
                if t.type == "sub" and t.external and same_file(t["external-filename"], out) then track_id = t.id end
            end
            if track_id and not dual then mp.set_property("sid", tostring(track_id)) end
        end
        if track_id then
            mp.commandv("sub-reload", tostring(track_id))
        else
            if dual then
                local before = {}
                for _, t in ipairs(mp.get_property_native("track-list") or {}) do before[t.id] = true end
                mp.commandv("sub-add", out, "auto", title, o.lang_code)
                for _, t in ipairs(mp.get_property_native("track-list") or {}) do
                    if t.type == "sub" and not before[t.id] then track_id = t.id end
                end
            else
                mp.commandv("sub-add", out, "select", title, o.lang_code)
                local cur = mp.get_property_native("current-tracks/sub")
                track_id = cur and cur.id
            end
        end
    end
    -- progress: a small pill at the top right, only while the mouse is moving (like the player's bar)
    my.t0 = mp.get_time()
    my.timer = mp.add_periodic_timer(0.5, function()
        if job ~= my then my.timer:kill() prog:remove() return end
        -- only while the mouse is up at the top of the window (where the title bar shows), not while watching
        local m = mp.get_property_native("mouse-pos")
        local _, oh = mp.get_osd_size()
        if not m or not m.hover or not oh or m.y > oh * 0.16 or mp.get_time() - last_move > 2.5 then prog:remove() return end
        local e = math.floor(mp.get_time() - my.t0)
        draw_progress(string.format("Translating to %s  %d%%  ·  %d:%02d", o.language, my.pct or 0, math.floor(e / 60), e % 60))
    end)
    -- the lines are cut into parts (a small first one, so Georgian shows up quickly) and up to 3
    -- parts are asked at the same time; "done" = everything translated from the start without a gap
    local parts = {}
    do
        local i = done_upto + 1
        local first = true
        while i <= n do
            local size = (first and done_upto == 0) and 40 or o.batch
            parts[#parts + 1] = { a = i, b = math.min(n, i + size - 1), tries = 0 }
            i = i + size
            first = false
        end
    end
    local next_part, active, failed = 1, 0, false
    local function update_done()
        while done_upto < n and cues[done_upto + 1].tr do done_upto = done_upto + 1 end
        local got = 0
        for _, c in ipairs(cues) do if c.tr then got = got + 1 end end
        my.pct = math.floor(got / n * 100)
    end
    update_done()
    local pump
    local function ask(part)
        active = active + 1
        local batch = {}
        for i = part.a, part.b do batch[#batch + 1] = cues[i] end
        local context = {}
        for i = math.max(1, part.a - 6), part.a - 1 do
            context[#context + 1] = cues[i].text:gsub("\n", " ") .. (cues[i].tr and ("  =>  " .. cues[i].tr:gsub("\n", " ")) or "")
        end
        gemini(batch, context, function(arr, code, msg)
            active = active - 1
            if job ~= my then return end
            if not arr then
                local daily = code == 429 and msg and (msg:match("PerDay") or msg:lower():match("quota"))
                if (code == 429 or code == 500 or code == 503 or code == 0) and not daily and part.tries < 6 then
                    -- busy / free-tier limit: wait and ask for the same part again
                    part.tries = part.tries + 1
                    local wait = code == 429 and 25 or 8
                    -- Google's main model too busy (twice in a row): carry on with the lighter one
                    if (code == 503 or code == 500) and part.tries >= 2 and model_i < #models then
                        model_i = model_i + 1
                        part.tries = 0
                        wait = 1
                        log("busy, switching to", models[model_i])
                        note("translate", "Gemini is busy - switched to " .. models[model_i], 3)
                    end
                    log("retry in", wait, "s (", code, ")")
                    active = active + 1 -- (the slot stays taken while waiting)
                    mp.add_timeout(wait, function() active = active - 1 if job == my then ask(part) end end)
                    return
                end
                if failed then return end
                failed = true
                job = nil
                local why = code == 400 and "the API key isn't accepted" or code == 403 and "the API key isn't allowed (check it in AI Studio)"
                    or code == 429 and "today's free limit is used up - it resets at 12:00, then Alt+T continues"
                    or ((msg and msg ~= "") and (msg:gsub("%s*Please.*$", ""):sub(1, 90)) or ("error " .. tostring(code)))
                finish_note("Translation stopped: " .. why, "error")
                update_done()
                show()
                return
            end
            for _, it in ipairs(arr) do
                local idx = tonumber(it.i)
                if idx and cues[idx] and type(it.t) == "string" and it.t ~= "" then
                    cues[idx].tr = it.t:gsub("\\n", "\n")
                end
            end
            -- lines the answer skipped keep their original text
            for _, c in ipairs(batch) do if not c.tr then c.tr = c.text end end
            update_done()
            show()
            pump()
        end)
    end
    pump = function()
        if job ~= my then return end
        if done_upto >= n then
            job = nil
            show()
            finish_note(o.language .. " subtitles ready (saved next to the video)", "check")
            log("done", n, "lines ->", out)
            return
        end
        while active < 3 and next_part <= #parts do
            local part = parts[next_part]
            next_part = next_part + 1
            -- (spread the starts a little: the free tier allows about 10 requests a minute)
            ask(part)
            if next_part == 2 then break end -- the small first part goes alone
        end
    end
    pump()
end

---------------------------------------------------------------- background: keeps translating after the player closes
-- A hidden copy of mpv (no window, no sound, only this script) carries on from the saved state.
-- It writes a heartbeat file while it works; opening the movie again tells it to stop and the
-- player takes over from where it got to. Stopping with Alt+T = no background translation.
local MPV_EXE = "mpv" -- (the mpv.exe that's running: Windows looks in its own folder first)
local function bg_files(out)
    local h = hash(out:lower():gsub("\\", "/"))
    return utils.join_path(STATE_DIR, h .. ".bg"), utils.join_path(STATE_DIR, h .. ".stop"), h
end
local function bg_alive(out)
    local beat = tonumber(read_file((bg_files(out))) or "")
    return beat and os.time() - beat < 12
end
-- on/off (Settings > Subtitles): saved in ~~/subtrans-bg.txt, on unless turned off
local BG_FILE = mp.command_native({ "expand-path", "~~/subtrans-bg.txt" })
local bg_on = not (read_file(BG_FILE) or ""):match("^off")
mp.set_property_native("user-data/subtrans-bg", bg_on)
mp.register_script_message("background", function(v)
    bg_on = v == "on" or v == "true" or v == "yes"
    write_file(BG_FILE, bg_on and "on" or "off")
    mp.set_property_native("user-data/subtrans-bg", bg_on)
    note("translate", bg_on and "Translations keep going after closing the player" or "Translations stop when the player closes", 2)
end)
local function start_bg(out)
    if not MPV_EXE or o.bg ~= "" or not bg_on then return end
    local st = load_state(out)
    if not (st and st.src and st.done and st.n and st.done < st.n) then return end
    st.out = out
    save_state(out, st)
    local _, _, h = bg_files(out)
    local script = mp.command_native({ "expand-path", "~~/scripts/subtrans.lua" })
    local cfg = mp.command_native({ "expand-path", "~~/" })
    log("background translation from", st.done, "of", st.n, "->", out)
    mp.command_native({ name = "subprocess", playback_only = false, detach = true,
        args = { MPV_EXE, "--config-dir=" .. cfg, "--load-scripts=no", "--script=" .. script,
            "--idle=yes", "--force-window=no", "--vo=null", "--ao=null", "--terminal=no", "--input-ipc-server=",
            "--log-file=", "--save-position-on-quit=no", "--load-auto-profiles=no", "--input-default-bindings=no",
            "--script-opts-append=subtrans-bg=" .. h } })
end

local function has_ka(out) local fi = utils.file_info(out) return fi and fi.size > 0 end
local function out_path(path)
    local dir, name = utils.split_path(path)
    local base = name:gsub("%.[^%.]+$", "")
    local p = utils.join_path(dir, base .. "." .. o.lang_code .. ".srt")
    -- the video's folder can't be written (a network share, a read-only drive): the temp folder
    -- (tested without leaving an empty file behind: an empty .ka.srt looked like a finished translation)
    local fi = utils.file_info(p)
    if fi then
        if fi.size == 0 and not utils.file_info(state_file(p)) then os.remove(p) end
        return p
    end
    local f = io.open(p, "ab")
    if f then f:close() os.remove(p) return p end
    return utils.join_path(TEMP, "mpv-" .. base .. "." .. o.lang_code .. ".srt")
end

local function translate()
    if job then
        job = nil
        note("translate", "Translation stopped", 2)
        return
    end
    if o.gemini_key == "" then note("error", "AI translation isn't set up yet: add a free Gemini key (see EXTRAS.md)", 5) return end
    local path = mp.get_property("path") or ""
    if path == "" then return end
    if path:match("^%a+://") then note("error", "Translation works on video files, not streams", 3) return end
    model_i = 1
    local out = out_path(path)
    local st = load_state(out)
    local resume = st and st.done and st.n and st.done < st.n and utils.file_info(out) and st or nil
    -- (our own saved file is checked against the original below: finished = just show it,
    -- cut off = carry on from there)
    -- which subtitles: the ones on (not a Georgian one), else the first text track (English first)
    local function georgian(t)
        return t and (t.lang == o.lang_code or t.lang == "kat" or t.lang == "geo" or (t.title or ""):match("%(AI%)")
            or (t.external and same_file(t["external-filename"], out)))
    end
    local tr = mp.get_property_native("current-tracks/sub")
    if georgian(tr) then tr = nil end
    if not tr then
        local best
        for _, t in ipairs(mp.get_property_native("track-list") or {}) do
            if t.type == "sub" and not georgian(t) and not (t.codec or ""):match("pgs") and not (t.codec or ""):match("dvd") then
                if not best or (t.lang == "eng" or t.lang == "en") and not (best.lang == "eng" or best.lang == "en") then best = t end
            end
        end
        tr = best
    end
    if not tr and not (resume and resume.src and utils.file_info(resume.src)) then
        note("error", "No subtitles to translate: turn some on (or download with Alt+D)", 4) return
    end
    local codec = tr and tr.codec or ""
    if codec:match("pgs") or codec:match("dvd") or codec:match("dvb") then
        note("error", "These subtitles are pictures, not text: pick a text track", 4) return
    end
    job = {}
    local my = job
    local title = o.language .. " (AI)"
    local function go(src)
        if job ~= my then return end
        local data = src and read_file(src)
        local cues = data and parse(data) or {}
        if #cues == 0 then job = nil note("error", "Couldn't read these subtitles", 3) return end
        -- carry on from where it stopped last time (the finished part is in the saved file).
        -- Without a note of where (older versions), the saved file is compared with the original:
        -- the last line that differs is how far it got.
        local from = 0
        if utils.file_info(out) then
            local done = parse(read_file(out) or "")
            if #done == #cues then
                local upto = resume and resume.n == #cues and resume.done or 0
                if upto == 0 then
                    for i = #cues, 1, -1 do
                        if done[i].text ~= cues[i].text then upto = i break end
                    end
                end
                if not resume and upto >= #cues * 0.97 then
                    -- finished already: show it
                    job = nil
                    if dual then apply_dual_ref(true) note("translate", "Original + " .. o.language, 2) return end
                    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
                        if t.type == "sub" and t.external and same_file(t["external-filename"], out) then
                            mp.set_property(dual and "secondary-sid" or "sid", tostring(t.id))
                            note("translate", o.language .. " subtitles (already translated)", 2)
                            return
                        end
                    end
                    mp.commandv("sub-add", out, dual and "auto" or "select", o.language .. " (AI)", o.lang_code)
                    if dual then local t = mp.get_property_native("track-list") or {} mp.set_property("secondary-sid", tostring(t[#t].id)) end
                    note("translate", o.language .. " subtitles (already translated)", 2)
                    return
                end
                for i = 1, upto do cues[i].tr = done[i].text end
                from = upto
            end
        end
        log(from > 0 and "resume" or "start", #cues, "lines from", src, from > 0 and ("at " .. from) or "")
        note("translate", from > 0 and string.format("Continuing the %s translation (%d%% done)…", o.language, math.floor(from / #cues * 100))
            or string.format("Translating %d lines to %s…", #cues, o.language), 3)
        run(cues, out, title, src, from)
    end
    if resume and resume.src and utils.file_info(resume.src) then go(resume.src) return end
    if tr.external and tr["external-filename"] then go(tr["external-filename"]) return end
    -- embedded: taken out of the file first
    local ext = (codec == "ass" or codec == "ssa") and "ass" or (codec == "webvtt" and "vtt" or "srt")
    local raw = utils.join_path(TEMP, "mpv-subtrans-src-" .. hash(path .. "#" .. tostring(tr["ff-index"])) .. "." .. ext)
    note("translate", "Reading the subtitles…", 2)
    local function try_ffmpeg()
        mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
            args = { "ffmpeg", "-y", "-loglevel", "error", "-i", path, "-map", "0:" .. tostring(tr["ff-index"]), "-c:s", ext == "ass" and "ass" or "srt", raw } },
            function(ok, res)
                if ok and res and res.status == 0 and utils.file_info(raw) then go(raw)
                else job = nil log("extract failed", res and res.stderr or "") note("error", "Couldn't take the subtitles out of this file", 4) end
            end)
    end
    if path:lower():match("%.mk[va]$") and tr["ff-index"] and utils.file_info(MKVEXTRACT) then
        mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
            args = { MKVEXTRACT, path, "tracks", tr["ff-index"] .. ":" .. raw } }, function(ok, res)
            if ok and res and res.status == 0 and utils.file_info(raw) then go(raw) else try_ffmpeg() end
        end)
    else
        try_ffmpeg()
    end
end

-- a Georgian track on: switch the subtitle font to one with Georgian letters (and back after)
local saved_font = nil
local function is_georgian(t)
    return t and (t.lang == o.lang_code or t.lang == "kat" or t.lang == "geo" or (t.title or ""):match(o.language))
end
-- also any track whose text turns out to be Georgian (a downloaded one with no language set, ...)
local seen_georgian = {} -- track id -> true (this file)
local function has_georgian(x) return x and (x:find("\225\130[\160-\191]") or x:find("\225\131[\128-\191]")) end
local function font_check()
    local t = mp.get_property_native("current-tracks/sub")
    local t2 = mp.get_property_native("current-tracks/sub2")
    if is_georgian(t) or is_georgian(t2) or (t and seen_georgian[t.id]) or (t2 and seen_georgian[t2.id]) then
        if not saved_font then
            saved_font = { font = mp.get_property("sub-font"), ov = mp.get_property_native("sub-ass-style-overrides") or {} }
        end
        mp.set_property("sub-font", o.font)
        mp.set_property_native("sub-ass-style-overrides", { "FontName=" .. o.font })
    elseif saved_font then
        mp.set_property("sub-font", saved_font.font or "sans-serif")
        mp.set_property_native("sub-ass-style-overrides", saved_font.ov)
        saved_font = nil
    end
end
mp.observe_property("current-tracks/sub", "native", font_check)
mp.observe_property("current-tracks/sub2", "native", font_check)
mp.observe_property("sub-text", "string", function(_, x)
    if has_georgian(x) then
        local t = mp.get_property_native("current-tracks/sub")
        if t and not seen_georgian[t.id] then seen_georgian[t.id] = true font_check() end
    end
end)
mp.observe_property("secondary-sub-text", "string", function(_, x)
    if has_georgian(x) then
        local t = mp.get_property_native("current-tracks/sub2")
        if t and not seen_georgian[t.id] then seen_georgian[t.id] = true font_check() end
    end
end)
mp.register_event("start-file", function() seen_georgian = {} end)

-- dual on: the original on the bottom line, Georgian as the 2nd line just above it
local function georgian_track_id()
    local path = mp.get_property("path") or ""
    local out = path ~= "" and out_path(path) or nil
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == "sub" and (is_georgian(t) or (out and t.external and (t["external-filename"] or ""):lower():gsub("\\", "/") == out:lower():gsub("\\", "/"))) then
            return t.id
        end
    end
end
-- dual = one combined track: each subtitle shows the Georgian line with the original right under it
-- (one track, so the two are always together, same size and same background box)
local dual_track = nil
local function dual_file(out) return utils.join_path(TEMP, "mpv-dual-" .. hash(out:lower()) .. ".srt") end
local function load_dual(file)
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == "sub" and t.external and same_file(t["external-filename"], file) then
            dual_track = t.id
            mp.commandv("sub-reload", tostring(t.id))
            mp.set_property("sid", tostring(t.id))
            return
        end
    end
    mp.commandv("sub-add", file, "select", "Original + " .. o.language, o.lang_code)
    local cur = mp.get_property_native("current-tracks/sub")
    dual_track = cur and cur.id
end
-- the original + Georgian pairs -> the combined file (Georgian first, the original under it, a bit dimmer)
local function write_pairs(pairs_, file)
    local t = {}
    for i, p in ipairs(pairs_) do
        t[#t + 1] = tostring(i)
        t[#t + 1] = p.start .. " --> " .. p.stop
        if p.ka and p.ka ~= p.orig then
            t[#t + 1] = p.ka
            t[#t + 1] = '<font color="#C8C8C8">' .. p.orig:gsub("\n", " ") .. "</font>"
        else
            t[#t + 1] = p.orig
        end
        t[#t + 1] = ""
    end
    return write_file(file, "\239\187\191" .. table.concat(t, "\r\n"))
end
-- (used while translating: straight from the lines in memory)
dual_write = function(cues, out)
    local ps = {}
    for _, c in ipairs(cues) do ps[#ps + 1] = { start = c.start, stop = c.stop, orig = c.text, ka = c.tr } end
    local file = dual_file(out)
    write_pairs(ps, file)
    load_dual(file)
end
-- the original subtitles as a file (an embedded track is taken out of the video first)
local function source_file(cb)
    local path = mp.get_property("path") or ""
    local out = out_path(path)
    local best
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        local f = t.external and t["external-filename"] or ""
        local mine = t.external and (same_file(f, out) or f:match("mpv%-dual%-"))
        if t.type == "sub" and not mine and not is_georgian(t) and not (t.codec or ""):match("pgs") and not (t.codec or ""):match("dvd") then
            if not best or ((t.lang == "eng" or t.lang == "en") and not (best.lang == "eng" or best.lang == "en")) then best = t end
        end
    end
    if not best then cb(nil) return end
    if best.external then cb(best["external-filename"]) return end
    local codec = best.codec or ""
    local ext = (codec == "ass" or codec == "ssa") and "ass" or (codec == "webvtt" and "vtt" or "srt")
    local raw = utils.join_path(TEMP, "mpv-subtrans-src-" .. hash(path .. "#" .. tostring(best["ff-index"])) .. "." .. ext)
    if utils.file_info(raw) then cb(raw) return end
    local function ff()
        mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
            args = { "ffmpeg", "-y", "-loglevel", "error", "-i", path, "-map", "0:" .. tostring(best["ff-index"]), "-c:s", ext == "ass" and "ass" or "srt", raw } },
            function(ok, res) cb((ok and res and res.status == 0 and utils.file_info(raw)) and raw or nil) end)
    end
    if path:lower():match("%.mk[va]$") and best["ff-index"] and utils.file_info(MKVEXTRACT) then
        mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
            args = { MKVEXTRACT, path, "tracks", best["ff-index"] .. ":" .. raw } }, function(ok, res)
            if ok and res and res.status == 0 and utils.file_info(raw) then cb(raw) else ff() end
        end)
    else ff() end
end
local function apply_dual(quiet)
    mp.set_property("secondary-sid", "no")
    local path = mp.get_property("path") or ""
    if path == "" or path:match("^%a+://") then return end
    local out = out_path(path)
    if not dual then
        -- back to the original on its own
        if dual_track then
            pcall(mp.commandv, "sub-remove", tostring(dual_track))
            dual_track = nil
        end
        for _, t in ipairs(mp.get_property_native("track-list") or {}) do
            if t.type == "sub" and t.external and (t["external-filename"] or ""):match("mpv%-dual%-") then mp.commandv("sub-remove", tostring(t.id)) end
        end
        return
    end
    if job then return end -- (the translation running now keeps it up to date)
    if not has_ka(out) then
        -- no Georgian yet: make it (the combined track shows up as soon as the first part is done)
        if not quiet then mp.commandv("script-binding", "subtrans/translate") end
        return
    end
    source_file(function(src)
        if not src or not dual then return end
        local A = parse(read_file(src) or "")
        local B = parse(read_file(out) or "")
        local by_time = {}
        for _, c in ipairs(B) do by_time[c.start] = c.text end
        local ps = {}
        for i, c in ipairs(A) do
            local ka = (#A == #B) and B[i].text or by_time[c.start]
            ps[#ps + 1] = { start = c.start, stop = c.stop, orig = c.text, ka = ka }
        end
        if #ps == 0 then return end
        local file = dual_file(out)
        write_pairs(ps, file)
        load_dual(file)
    end)
end
apply_dual_ref = apply_dual
local function set_dual(v)
    dual = v
    write_file(DUAL_FILE, v and "on" or "off")
    mp.set_property_native("user-data/sub-dual", v)
    mp.commandv("script-message-to", "golive", "flash", "translate", v and "Dual Subtitles On" or "Dual Subtitles Off", "1")
    apply_dual(false)
end
mp.register_script_message("dual", function(v) set_dual(v == "on" or v == "true" or v == "yes") end)
mp.add_key_binding(nil, "dual", function() set_dual(not dual) end)
mp.register_event("file-loaded", function() if dual then mp.add_timeout(0.5, function() apply_dual(true) end) end end)

mp.add_key_binding(nil, "translate", translate)
mp.register_script_message("translate", translate)
mp.register_event("end-file", function()
    if job then
        local out = job.out
        job = nil
        if out then start_bg(out) end
    end
end)
-- a translation that was cut off (video closed, player closed) carries on by itself next time
mp.register_event("file-loaded", function()
    local path = mp.get_property("path") or ""
    if path == "" or path:match("^%a+://") or o.gemini_key == "" then return end
    local out = out_path(path)
    local function carry_on()
        local st = load_state(out)
        if st and st.done and st.n and st.done < st.n then
            mp.add_timeout(2, function()
                if not job and mp.get_property("path") == path then translate() end
            end)
        elseif has_ka(out) then
            -- (finished in the background meanwhile: make sure the newest file is shown)
            for _, t in ipairs(mp.get_property_native("track-list") or {}) do
                if t.type == "sub" and t.external and same_file(t["external-filename"], out) then mp.commandv("sub-reload", tostring(t.id)) end
            end
        end
    end
    if bg_alive(out) then
        -- the background copy is still on it: ask it to stop, then carry on here
        local _, stopf = bg_files(out)
        write_file(stopf, "stop")
        local waited = 0
        local t
        t = mp.add_periodic_timer(0.5, function()
            waited = waited + 0.5
            if not bg_alive(out) or waited > 20 then t:kill() os.remove(stopf) carry_on() end
        end)
    else
        carry_on()
    end
end)

-- the hidden background copy: carry on with the translation it was started for, then quit
if o.bg ~= "" then
    local st = read_file(utils.join_path(STATE_DIR, o.bg .. ".json"))
    st = st and utils.parse_json(st)
    local out = st and st.out
    if not (out and st.src and utils.file_info(st.src)) then mp.command("quit") return end
    local beatf, stopf = bg_files(out)
    os.remove(stopf)
    local movie = (select(2, utils.split_path(out)) or ""):gsub("%.%a%a%.srt$", ""):gsub("[%._]", " ")
    local function quit() os.remove(beatf) mp.command("quit") end
    write_file(beatf, tostring(os.time()))
    log("background start", out)
    local cues = parse(read_file(st.src) or "")
    if #cues == 0 then quit() return end
    local from = 0
    local done = parse(read_file(out) or "")
    if #done == #cues and st.n == #cues then
        for i = 1, st.done do cues[i].tr = done[i].text end
        from = st.done
    end
    toast("Translating subtitles in the background", movie .. "\n" .. string.format("%d%% done - you'll get a message when it's finished.", math.floor(from / #cues * 100)))
    job = {}
    run(cues, out, o.language .. " (AI)", st.src, from)
    mp.add_periodic_timer(1, function()
        if utils.file_info(stopf) then log("background stop (player took over)") job = nil quit() return end
        if not job then
            log("background end", last_finish or "")
            local ok = last_finish and last_finish:match("ready")
            toast(ok and "Georgian subtitles ready" or "Subtitle translation stopped",
                movie .. "\n" .. (ok and "Finished in the background - just open the movie."
                    or ((last_finish or "Stopped"):gsub("^Translation stopped: ", "") .. ". Opening the movie continues it.")))
            quit()
            return
        end
        write_file(beatf, tostring(os.time()))
    end)
end
