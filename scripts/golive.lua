local UI_FONT = (function() -- custom: the whole player uses one font: osd-font in mpv.conf
    local f = mp.get_property("options/osd-font") or ""
    if f == "" or f == "sans-serif" then return "Arial" end
    return f
end)()
-- the player colour (Settings > Player), white by default
ACCENT = "FFFFFF"
mp.observe_property("user-data/accent", "native", function(_, rgb)
    if type(rgb) == "string" and #rgb == 6 then ACCENT = rgb:sub(5, 6) .. rgb:sub(3, 4) .. rgb:sub(1, 2) end
end)
-- Centre flash (same look and animation as uosc's pause icon): a big white icon with a dark
-- outline and a label under it. Appears at full strength, then fades out over 0.3 s while
-- growing to twice its size. Used for skipping, subtitles, audio, chapters, episodes...
local flash_ov = mp.create_osd_overlay("ass-events")
flash_ov.res_y = 720
local flash_icon, flash_label, flash_start, flash_hold, flash_anim = "", "", -10, 0, nil
local flash_inner, flash_mirror = nil, false -- number drawn inside the icon / icon flipped left-right
local FLASH_IN, FLASH_FADE = 0.12, 0.3 -- quick fade in, then (hold, then) fade out while growing

local function ass_text(s) return (s or ""):gsub("\\", "\\\\"):gsub("{", "\\{"):gsub("}", "\\}") end

local function draw_flash()
    local t = mp.get_time() - flash_start
    local a, grow
    if t < FLASH_IN then -- fade in, settling from slightly small to normal size
        local p = t / FLASH_IN
        a = 1 - (1 - p) ^ 2
        grow = 0.85 + 0.15 * a
    else
        local tf = t - FLASH_IN - flash_hold
        if tf >= FLASH_FADE then flash_ov:remove() if flash_anim then flash_anim:kill() flash_anim = nil end return end
        a = tf <= 0 and 1 or 0.01 ^ (tf / FLASH_FADE) -- holds at 1, then 1 -> 0.01
        grow = 2 - a -- 1x -> 2x, like the pause icon
    end
    a = math.max(a, 0.02)
    local alpha = function(o) return string.format("%02X", math.floor(255 - 255 * o * a + 0.5)) end
    local _, _, aspect = mp.get_osd_size()
    local width = 720 * ((aspect and aspect > 0) and aspect or 16/9)
    local cx, cy = math.floor(width / 2), 360
    local style = "\\bord2\\shad0\\1c&H" .. ACCENT .. "&\\3c&H000000&\\1a&H" .. alpha(1) .. "&\\3a&H" .. alpha(0.85) .. "&"
    local fs = math.floor(108 * grow + 0.5)
    local iy = math.floor(cy - 12 * grow)
    local out = "{\\an5\\pos(" .. cx .. "," .. iy .. ")" .. style .. (flash_mirror and "\\fry180" or "") ..
        "\\fnMaterialIconsRound-Regular\\fs" .. fs .. "}" .. flash_icon
    if flash_icon == "keyboard_double_arrow_left" or flash_icon == "keyboard_double_arrow_right" then
        -- «/»: a small arrow tucked inside a big one (same look as the bar buttons)
        local left = flash_icon == "keyboard_double_arrow_left"
        local dir = left and -1 or 1
        local g = left and "chevron_left" or "chevron_right"
        local parts = { { cx - dir * 0.2 * fs, 0.6 * fs, 0.018 * fs + 0.0166 * fs }, { cx + dir * 0.1 * fs, fs, 0.018 * fs } }
        local o = {}
        for pass = 1, 2 do
            for _, p in ipairs(parts) do
                o[#o + 1] = string.format("{\\an5\\pos(%.1f,%d)\\shad0\\1c&H%s&\\1a&H%s&\\bord%.1f\\3c&H%s&\\3a&H%s&\\fnMaterialIconsRound-Regular\\fs%d}%s",
                    p[1], iy, ACCENT, alpha(1), p[3] + (pass == 1 and 2 or 0), pass == 1 and "000000" or ACCENT,
                    pass == 1 and alpha(0.85) or alpha(1), math.floor(p[2] + 0.5), g)
            end
        end
        out = table.concat(o, "\n")
    end
    if flash_inner then -- e.g. the "15" inside the circle arrow
        out = out .. "\n{\\an5\\pos(" .. cx .. "," .. math.floor(iy + fs * 0.06) .. ")" .. style ..
            "\\fn" .. UI_FONT .. "\\b1\\fs" .. math.floor(fs * (#flash_inner > 1 and 0.23 or 0.26) + 0.5) .. "}" .. flash_inner
    end
    if flash_label ~= "" then
        out = out .. "\n{\\an8\\pos(" .. cx .. "," .. math.floor(cy + 40 * grow) .. ")" .. style ..
            "\\fn" .. UI_FONT .. "\\b1\\fs" .. math.floor(32 * grow + 0.5) .. "}" .. ass_text(flash_label)
    end
    flash_ov.data = out
    flash_ov:update()
end

-- hold = seconds to stay at full strength before fading (so names can be read)
function flash(icon, label, hold, inner, mirror)
    flash_icon, flash_label, flash_hold, flash_start = icon, label or "", hold or 0, mp.get_time()
    flash_inner, flash_mirror = inner, mirror or false
    if not flash_anim then flash_anim = mp.add_periodic_timer(1 / 60, draw_flash) end
    draw_flash()
end
mp.register_script_message("flash", function(icon, label, hold) flash(icon, label, tonumber(hold)) end)
local skip_total, skip_last = 0, -10

-- Jump to the live edge of a live stream, and show how far behind live you are.
-- The real live point keeps moving 1 s per second, even while paused - but mpv only downloads up to
-- its cache limit, so after a long pause the downloaded part can end far before live.
-- The "-0:42" timer estimates real live from the clock (anchored to the newest downloaded moment).
local is_stream -- defined below

-- end of the downloaded part around where you are (the part you can safely seek in)
local function cache_end()
    local st = mp.get_property_native("demuxer-cache-state")
    if not st then return nil end
    local pos = mp.get_property_number("time-pos")
    local ranges = st["seekable-ranges"] or {}
    if #ranges == 0 then return st["cache-end"] end
    -- start from the part you're in, then follow any parts that touch it (the cache is often
    -- split into pieces that join end to start - stopping at the first piece needed several clicks)
    local e = nil
    for _, r in ipairs(ranges) do
        if pos and pos >= r["start"] - 1 and pos <= r["end"] + 1 then e = math.max(e or r["end"], r["end"]) end
    end
    if not e then return st["cache-end"] end
    local grew = true
    while grew do
        grew = false
        for _, r in ipairs(ranges) do
            if r["start"] <= e + 1 and r["end"] > e then e = r["end"] grew = true end
        end
    end
    return e
end
-- live = the newest downloaded moment. Only when downloading has stopped for a while (long pause,
-- the cache is full) does live keep moving on by the clock. (Before, it always added clock time,
-- and small timing differences built up into a few seconds too much on some streams.)
local last_end, last_change = nil, nil
local function live_now()
    local e = cache_end()
    if not e then return nil end
    local now = mp.get_time()
    if not last_end or math.abs(e - last_end) > 0.01 then last_end, last_change = e, now end
    local stalled = now - last_change
    return e + (stalled > 6 and stalled or 0)
end
local function behind()
    local pos, live = mp.get_property_number("time-pos"), live_now()
    if not pos or not live then return 0 end
    return math.max(0, live - pos)
end

-- Streams come from Streamlink through a pipe, so the stream can't be reopened from here:
-- "live" = the newest part mpv has downloaded. Seeking past it ends the stream, so stay 1 s inside it.
-- one jump to 1 s before the newest downloaded moment, then just play
mp.add_key_binding(nil, "go-live", function()
    if not is_stream() then
        -- the broadcast's VOD (opened with Rewind): Backspace/End go back to live
        if mp.get_property_native("user-data/vod-live") then mp.commandv("script-binding", "livevod/live") end
        return
    end
    mp.set_property_bool("pause", false)
    local pos, e = mp.get_property_number("time-pos"), cache_end()
    if pos and e and e - pos > 1.6 then mp.commandv("seek", tostring(e - 1), "absolute+exact") end
    flash("live_tv", "Live")
    -- jumped forward a lot (after a long pause): forget what was skipped and the rewind history
    -- so the memory is freed right away - by shrinking the rewind space to almost nothing for a
    -- moment, then setting it back (playback isn't interrupted). Rewinding builds up again from here.
    if pos and e and e - pos > 30 then
        local keep = mp.get_property("demuxer-max-back-bytes")
        mp.set_property("demuxer-max-back-bytes", "1MiB")
        mp.add_timeout(3, function() mp.set_property("demuxer-max-back-bytes", keep) end)
    end
end)
mp.register_event("start-file", function() last_end, last_change = nil, nil end)
-- streams: the time on the left counts from when you opened the stream (some streams send a clock
-- that started when the streamer went live, e.g. 7:08:20)
local live_start, anchored_at = nil, nil
mp.register_event("start-file", function() live_start, anchored_at = nil, nil mp.set_property_native("user-data/live-start", 0) end)
mp.observe_property("time-pos", "number", function(_, pos)
    if not pos or not (is_stream and is_stream()) then return end
    local now = mp.get_time()
    -- the first reading can be 0 before the stream's own clock (e.g. 5:27:13 into the broadcast)
    -- kicks in: during the first seconds, re-anchor when the position jumps ahead of real time
    if live_start and not (now - anchored_at < 15 and pos - live_start > now - anchored_at + 10) then return end
    live_start, anchored_at = pos, anchored_at or now
    mp.set_property_native("user-data/live-start", pos)
end)
-- the "-0:42" timer on the control bar reads this
mp.add_periodic_timer(0.5, function()
    if is_stream and is_stream() then mp.set_property_native("user-data/live-behind", behind()) end
end)

-- Seek forward/back without ever leaving the downloaded part (leaving it ends the stream)
mp.set_property_native("user-data/live", false) -- see uosc.conf controls

function is_stream()
    local path = mp.get_property("path", "")
    if path == "-" then return true end -- Streamlink (Twitch live)
    if not path:match("^%a+://") then return false end
    if path:match("twitch%.tv/videos/") then return false end -- Twitch VODs (even one still recording)
    -- a link: live only if it has no fixed length (a YouTube video or a VOD is a normal video)
    local dur = mp.get_property_number("duration")
    return not (dur and dur > 0)
end

local function safe_seek(delta)
    -- normal files (movies): just seek
    if not is_stream() then
        mp.commandv("seek", tostring(delta), "relative+exact")
        return
    end
    local pos = mp.get_property_number("time-pos")
    local st = mp.get_property_native("demuxer-cache-state")
    if not pos then return end
    local lo, hi = nil, nil
    if st and st["seekable-ranges"] then
        for _, r in ipairs(st["seekable-ranges"]) do
            if pos >= r["start"] - 1 and pos <= r["end"] + 1 then lo, hi = r["start"], r["end"] end
        end
    end
    local target = pos + delta
    if lo then
        if target < lo + 1 then target = lo + 1 end
        if target > hi - 3 then target = hi - 3 end
        if target < lo + 1 then return end
    end
    mp.commandv("seek", tostring(target), "absolute+exact")
    if lo and pos + delta < lo + 1 then flash("history", "Start of saved video", 0.5) end
end
local function show_skip(delta)
    local now = mp.get_time()
    -- quick presses the same way add up ("+15 s")
    if now - skip_last < 0.8 and (skip_total < 0) == (delta < 0) then
        skip_total = skip_total + delta
    else
        skip_total = delta
    end
    skip_last = now
    -- the same circle-arrow as the -5 / +5 buttons next to the time, with the seconds inside it
    -- (forward = the same arrow flipped)
    flash("replay", "", 0, tostring(math.abs(skip_total)), skip_total > 0)
end

local function skip(delta) safe_seek(delta) show_skip(delta) end
mp.add_key_binding(nil, "back-30", function() skip(-30) end)
mp.add_key_binding(nil, "forward-30", function() skip(30) end)
mp.add_key_binding(nil, "back-5", function() skip(-5) end)
mp.add_key_binding(nil, "forward-5", function() skip(5) end)

mp.add_key_binding(nil, "show-delay", function()
    if not is_stream() then
        -- the broadcast's VOD (opened with Rewind): Backspace/End go back to live
        if mp.get_property_native("user-data/vod-live") then mp.commandv("script-binding", "livevod/live") end
        return
    end
    local ahead = behind()
    if ahead < 2.5 then
        flash("live_tv", "At live", 0.5)
    else
        flash("schedule", string.format("%.0f s behind live", ahead), 0.8)
    end
end)

-- Mute (M): show the volume circle (it turns grey with a crossed-out speaker when muted)
local vol_ready = false
mp.observe_property("mute", "bool", function(_, muted)
    if not vol_ready or muted == nil then return end
    mp.commandv("script-message-to", "uosc", "flash-elements", "volume")
end)
mp.add_timeout(1, function() vol_ready = true end) -- skip the startup value

-- Time display "03:59 / 24:28" in the top right corner.
-- Shows for a moment whenever you skip (arrows, Ctrl+arrows, timeline...). T = keep it on all the time.
local clock = mp.create_osd_overlay("ass-events")
clock.res_y = 720
local clock_pinned = false
local clock_until = 0

local function fmt(t)
    if not t then return "--:--" end
    t = math.floor(t)
    local h, m, s = math.floor(t / 3600), math.floor(t % 3600 / 60), t % 60
    if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
    return string.format("%02d:%02d", m, s)
end

-- measures the ink of the time text (left and right edge, at 40 px), whatever the font
local clock_meas = mp.create_osd_overlay("ass-events")
clock_meas.res_y, clock_meas.compute_bounds, clock_meas.hidden = 720, true, true
local ink_cache = {}
function clock_ink(text)
    local _, hh = mp.get_osd_size()
    text = text -- (cache per window height too)
    local ck = text .. "@" .. tostring(hh)
    if ink_cache[ck] then return ink_cache[ck][1], ink_cache[ck][2] end
    -- measured in real screen pixels (like the chat panel does), then scaled to the 720-high layout
    local w, h = mp.get_osd_size()
    if not w or not h or h <= 0 then w, h = 1280, 720 end
    local k = h / 720
    clock_meas.res_x, clock_meas.res_y = w, h
    clock_meas.data = "{\\an7\\pos(0,0)\\fn" .. UI_FONT .. "\\fs" .. string.format("%.2f", 40 * k) .. "\\bord0\\shad0}" .. text
    local r = clock_meas:update()
    local x0, x1 = 0, #text * 20
    if r and r.x0 and r.x1 and r.x1 > r.x0 then x0, x1 = r.x0 / k, r.x1 / k end
    local n = 0 for _ in pairs(ink_cache) do n = n + 1 end
    if n > 400 then ink_cache = {} end
    ink_cache[ck] = { x0, x1 }
    return x0, x1
end

-- the volume circle shows in the same spot: whichever was called last is shown, never both
local volume_until = 0
local function draw_clock()
    if mp.get_time() < volume_until then clock:remove() return end
    if not clock_pinned and mp.get_time() > clock_until then clock:remove() return end
    local pos = mp.get_property_number("time-pos")
    if not pos then clock:remove() return end
    local dur = mp.get_property_number("duration")
    local text = fmt(pos)
    -- live streams have no real length, so show only the time
    if dur and dur > 0 and not is_stream() then text = text .. " / " .. fmt(dur) end
    local _, _, aspect = mp.get_osd_size()
    local width = 720 * ((aspect and aspect > 0) and aspect or 16/9)
    -- measure where the letters really are (any font): ring and text line up with that
    local ix0, ix1 = clock_ink(text)
    local ink_l = width - 44 - (ix1 - ix0)
    clock.data = "{\\an7\\pos(" .. string.format("%.1f", ink_l - ix0) .. ",16)\\fn" .. UI_FONT .. "\\fs40\\bord2\\shad0\\1c&HFFFFFF&\\3c&H000000&}" .. text
    -- "how much watched" ring around the time (not for live streams)
    if dur and dur > 0 and not is_stream() then
        local frac = math.max(0, math.min(1, pos / dur))
        local bx1 = ink_l + 2.5
        local bx2 = width - 44 - 2.5
        -- progress ring: a rounded outline (pill) around the time. It starts at the top middle
        -- and fills clockwise as you watch: the watched part is a glowing white line, the rest faint.
        local x1, x2, y1, y2 = bx1 - 22, bx2 + 22, 9, 65
        local r = (y2 - y1) / 2
        local mx, cyr = (x1 + x2) / 2, (y1 + y2) / 2
        local top = (x2 - x1 - 2 * r)
        local arc = math.pi * r
        local P = 2 * top + 2 * arc
        local function at(d) -- point at distance d along the outline, from the top middle, clockwise
            d = d % P
            if d <= top / 2 then return mx + d, y1 end
            d = d - top / 2
            if d <= arc then local a = -math.pi / 2 + d / r return x2 - r + r * math.cos(a), cyr + r * math.sin(a) end
            d = d - arc
            if d <= top then return x2 - r - d, y2 end
            d = d - top
            if d <= arc then local a = math.pi / 2 + d / r return x1 + r + r * math.cos(a), cyr + r * math.sin(a) end
            d = d - arc
            return x1 + r + d, y1
        end
        local AMP, WAVE = 2.4, 11 -- the squiggle on the watched part
        local function stroke(d1, d2, wavy) -- a path out and back along the outline (gives a clean round-ended stroke)
            local pts, d = {}, d1
            while true do
                local x, y = at(d)
                if wavy then -- push the point in/out across the outline in a wave
                    local xa, ya = at(d - 0.5)
                    local xb, yb = at(d + 0.5)
                    local tx, ty = xb - xa, yb - ya
                    local len = math.sqrt(tx * tx + ty * ty)
                    if len > 0 then
                        local off = AMP * math.sin(d / WAVE * 2 * math.pi)
                        x, y = x - ty / len * off, y + tx / len * off
                    end
                end
                pts[#pts + 1] = string.format("%d %d", math.floor(x * 8 + 0.5), math.floor(y * 8 + 0.5))
                if d >= d2 then break end
                d = math.min(d + 0.75, d2)
            end
            local back = {}
            for i = #pts - 1, 1, -1 do back[#back + 1] = pts[i] end
            return "m " .. pts[1] .. " l " .. table.concat(pts, " ", 2) .. (#back > 0 and (" " .. table.concat(back, " ")) or "")
        end
        local th = 3
        local data = clock.data
        -- whole ring, faint
        local full = stroke(0, P)
        data = data .. "\n{\\an7\\pos(0,0)\\bord" .. (th / 2 + 0.9) .. "\\shad0\\1a&HFF&\\3c&H000000&\\3a&H90&\\p4}" .. full .. "{\\p0}" ..
            "\n{\\an7\\pos(0,0)\\bord" .. (th / 2 - 0.3) .. "\\shad0\\1a&HFF&\\3c&HFFFFFF&\\3a&HA8&\\p4}" .. full .. "{\\p0}"
        -- watched part: glow, dark outline, white line
        local done = P * frac
        if done > 0.5 then
            local path = stroke(0, done)
            data = data ..
                "\n{\\an7\\pos(0,0)\\bord" .. (th / 2 + 2.5) .. "\\blur4\\shad0\\1a&HFF&\\3c&H" .. ACCENT .. "&\\3a&H90&\\p4}" .. path .. "{\\p0}" ..
                "\n{\\an7\\pos(0,0)\\bord" .. (th / 2 + 1.1) .. "\\shad0\\1a&HFF&\\3c&H000000&\\3a&H50&\\p4}" .. path .. "{\\p0}" ..
                "\n{\\an7\\pos(0,0)\\bord" .. (th / 2) .. "\\shad0\\1a&HFF&\\3c&H" .. ACCENT .. "&\\p4}" .. path .. "{\\p0}"
        end
        clock.data = data
    end
    clock:update()
end

mp.add_periodic_timer(0.25, draw_clock)
mp.register_event("seek", function()
    clock_until = mp.get_time() + 1.5
    volume_until = 0
    mp.set_property_native("user-data/clock-flash", mp.get_time()) -- tells uosc to hide the volume circle
    draw_clock()
end)
mp.observe_property("user-data/volume-flash", "native", function(_, t)
    if not t then return end
    volume_until = mp.get_time() + 0.85 -- uosc shows it for 0.7 s, then fades
    clock_until = 0
    draw_clock()
    mp.add_timeout(0.9, draw_clock)
end)
mp.add_key_binding(nil, "toggle-clock", function()
    clock_pinned = not clock_pinned
    flash("schedule", clock_pinned and "Always On" or "When Skipping", 0.5)
    draw_clock()
end)

-- B: switch between the audio tracks that exist (never "no audio")
mp.add_key_binding(nil, "next-audio", function()
    local tracks, cur = {}, mp.get_property_number("aid")
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == "audio" then table.insert(tracks, t) end
    end
    if #tracks == 0 then flash("graphic_eq", "No audio tracks", 0.5) return end
    local nxt = tracks[1]
    for i, t in ipairs(tracks) do
        if t.id == cur then nxt = tracks[i % #tracks + 1] break end
    end
    mp.set_property_number("aid", nxt.id)
    local name = table.concat({ nxt.lang or "", nxt.title or "" }, " "):gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then name = "Track " .. nxt.id end
    flash("graphic_eq", ("%s  (%d/%d)"):format(name, nxt.id, #tracks), 0.8)
end)

-- timeline right side: "-time" for streams (= how far behind live), full length for movies
local last_mode = nil
local function update_mode()
    local live = is_stream()
    if live == last_mode then return end
    last_mode = live
    local mode = live and "playtime-remaining" or "total"
    mp.commandv("change-list", "script-opts", "append", "uosc-destination_time=" .. mode)
    -- streams: shade the part of the timeline you can't rewind to (older than the saved ~10 min)
    mp.commandv("change-list", "script-opts", "append", "uosc-timeline_cache=" .. (live and "yes" or "no"))
    -- tells the control bar it's a stream (streams hide menu/playlist/prev/next, show "-0:04" on the right)
    mp.set_property_native("user-data/live", live)
end
mp.register_event("start-file", function() last_mode = nil end)
mp.register_event("file-loaded", update_mode)
-- links (YouTube) can report their length a moment after loading: decide again when it arrives
mp.observe_property("duration", "number", function() if last_mode ~= nil then update_mode() end end)

-- V: switch between the subtitle tracks that exist (never "no subtitles"; C turns them on/off)
mp.add_key_binding(nil, "next-sub", function()
    local tracks, cur = {}, mp.get_property_number("sid")
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == "sub" then table.insert(tracks, t) end
    end
    if #tracks == 0 then flash("subtitles_off", "No subtitles", 0.5) return end
    local nxt = tracks[1]
    for i, t in ipairs(tracks) do
        if t.id == cur then nxt = tracks[i % #tracks + 1] break end
    end
    mp.set_property_number("sid", nxt.id)
    mp.set_property_bool("sub-visibility", true)
    local name = table.concat({ nxt.lang or "", nxt.title or "" }, " "):gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then name = "Track " .. nxt.id end
    flash("subtitles", ("%s  (%d/%d)"):format(name, nxt.id, #tracks), 0.8)
end)

-- while the bar is showing, lift subtitles above it; drop them back when it hides
-- (uses sub-pos: % of screen height, 100 = bottom. works for all subtitle types)
-- SUB_LOW = the normal position. R / Shift+R change it for the show you're watching only
-- (remembered in ~~/sub-pos.json, per show; other shows keep the default). Lifted = 4 higher.
local sp_utils = require "mp.utils"
do local m = require "mp.utils" local fj = m.format_json m.format_json = function(v) return (fj(v)) end end -- (one result on every mpv version)
local SUB_FILE = mp.command_native({ "expand-path", "~~/sub-pos.json" })
local SUB_DEFAULT = mp.get_property_number("sub-pos", 100)
local SUB_LOW = SUB_DEFAULT
local sub_map = {}
do
    local f = io.open(SUB_FILE, "r")
    if f then sub_map = sp_utils.parse_json(f:read("*a") or "") or {} f:close() end
end
-- which show: the name before "S01E02" in the file name; a movie: the file itself
local function show_id()
    local path = mp.get_property("path") or ""
    if path == "" or path == "-" or path:match("^%a+://") then return nil end
    local _, name = sp_utils.split_path(path)
    local show = name:match("^(.-)[%s%._%-]+[Ss]%d+%s*[Ee]%d+") or name:match("^(.-)%s+%-%s+[Ee]?[Pp]?%d+")
    if show and show ~= "" then
        return "show:" .. show:lower():gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    end
    return "file:" .. path:lower()
end
local cur_show
-- (at least up to 98: from below 100 the subtitles may be pinned to the screen edge, so -4 would not show)
local function sub_high() return math.max(0, math.min(SUB_LOW - 3, 98)) end
-- where they sit normally. Picture subtitles (Blu-ray PGS, DVD) are part of the frame: pushed
-- much below 100 they leave the screen, so they never go lower than 104
local IMAGE_SUBS = { hdmv_pgs_subtitle = true, dvd_subtitle = true, dvb_subtitle = true, xsub = true }
local function low_pos()
    local codec = mp.get_property("current-tracks/sub/codec") or ""
    if IMAGE_SUBS[codec] then return math.min(SUB_LOW, 104) end
    -- text subs past 100 slide off the bottom of the screen (a position saved for picture subs of
    -- another season can be higher): never lower than the screen edge
    return math.min(SUB_LOW, 100)
end
local subs_up = false
local function set_subs(v) mp.set_property_number("sub-pos", v) end
mp.observe_property("sub-pos", "number", function(_, v)
    -- (our own lift/drop: ignore)
    if not v or v == SUB_LOW or v == low_pos() or (subs_up and v == sub_high()) then return end
    -- you moved them (R / Shift+R): the new position for this show
    local base = subs_up and v + (SUB_LOW - sub_high()) or v
    if base ~= SUB_LOW then
        SUB_LOW = base
        if cur_show then
            sub_map[cur_show] = SUB_LOW ~= SUB_DEFAULT and SUB_LOW or nil
            local f = io.open(SUB_FILE, "w")
            if f then f:write(sp_utils.format_json(sub_map)) f:close() end
        end
    end
end)
-- each new file: that show's own position, or the default (and again when the subtitle track
-- changes - picture subtitles have their own limit)
mp.observe_property("current-tracks/sub/codec", "string", function()
    if not subs_up then mp.set_property_number("sub-pos", low_pos()) end
end)
mp.register_event("file-loaded", function()
    cur_show = show_id()
    SUB_LOW = (cur_show and tonumber(sub_map[cur_show])) or SUB_DEFAULT
    subs_up = false
    mp.set_property_number("sub-pos", low_pos())
end)
local subs_timer
subs_timer = mp.add_timeout(0.8, function()
    local pos = mp.get_property_native("mouse-pos")
    local _, h = mp.get_osd_size()
    if pos and pos.hover and h and pos.y > h - 60 then subs_timer:resume() return end -- mouse on the bar: keep up
    subs_up = false
    set_subs(low_pos())
end)
subs_timer:kill()
local function raise_subs()
    if not subs_up then subs_up = true set_subs(sub_high()) end
    subs_timer:kill() subs_timer:resume()
end
mp.observe_property("mouse-pos", "native", function(_, pos)
    if pos and not pos.hover and subs_up then subs_timer:kill() subs_up = false set_subs(low_pos()) end
end)

-- moving the mouse anywhere over the video briefly shows the seek bar + buttons
-- (at most 4 times a second: sending it on every tiny mouse move made the player lag)
local last_mouse, last_flash = nil, 0
mp.observe_property("mouse-pos", "native", function(_, pos)
    if not pos or not pos.hover then return end
    local key = pos.x .. "," .. pos.y
    if key == last_mouse then return end
    last_mouse = key
    local now = mp.get_time()
    if now - last_flash < 0.25 then return end
    last_flash = now
    mp.commandv("script-message-to", "uosc", "flash-elements", "timeline,controls")
    raise_subs(pos)
end)

-- flashes for other keys (sent from input.conf)
mp.register_script_message("flash-subs", function()
    local on = mp.get_property_bool("sub-visibility")
    flash(on and "subtitles" or "subtitles_off", on and "Subtitles on" or "Subtitles off")
end)
mp.register_script_message("flash-chapter", function(dir)
    mp.add_timeout(0.05, function()
        local ch = mp.get_property_number("chapter", -1)
        local c = (mp.get_property_native("chapter-list") or {})[ch + 1]
        local title = c and c.title and c.title ~= "" and c.title or ("Chapter " .. (ch + 1))
        flash(dir == "prev" and "keyboard_double_arrow_left" or "keyboard_double_arrow_right", title, 0.5)
    end)
end)
-- Episode flash: whenever another entry of the playlist starts (Numpad 1/2, the bar's
-- previous/next buttons, the episode list, or the next episode starting by itself).
local last_entry = nil
mp.register_script_message("flash-episode", function() end) -- (kept for input.conf)
mp.register_event("start-file", function()
    local pos, count = mp.get_property_number("playlist-pos", -1), mp.get_property_number("playlist-count", 0)
    local path = mp.get_property("path", "")
    if last_entry and count > 1 and pos >= 0 and pos ~= last_entry.pos and last_entry.count == count then
        flash(pos < last_entry.pos and "keyboard_double_arrow_left" or "keyboard_double_arrow_right", ("Episode %d / %d"):format(pos + 1, count), 0.6)
    end
    last_entry = { pos = pos, count = count }
end)
-- the picture always starts centred and unzoomed (Alt+arrows / Alt+plus can move or zoom it)
mp.register_event("file-loaded", function()
    mp.set_property_number("video-pan-x", 0)
    mp.set_property_number("video-pan-y", 0)
    mp.set_property_number("video-zoom", 0)
end)

mp.register_script_message("flash-delay", function(kind)
    local prop = kind == "audio" and "audio-delay" or "sub-delay"
    local v = mp.get_property_number(prop, 0)
    flash(kind == "audio" and "graphic_eq" or "subtitles", (kind == "audio" and "Audio " or "Subtitles ") .. string.format("%+.1f s", v), 0.4)
end)

-- clicking the video pauses / plays - only in the middle third of the screen (like the middle tap
-- zone in a manga reader); clicks on the left and right sides do nothing
mp.add_key_binding(nil, "click", function()
    local pos = mp.get_property_native("mouse-pos")
    local w, h = mp.get_osd_size()
    if not pos or not w or w <= 0 then return end
    if pos.x >= w / 3 and pos.x <= w * 2 / 3 and pos.y >= h * 0.15 and pos.y <= h * 0.85 then
        mp.command("cycle pause")
    end
end)

-- how long the stream has been live (shown in the title at the top): Twitch says when it started
local function fetch_live_since()
    mp.set_property_native("user-data/live-since", 0)
    if mp.get_property("path", "") ~= "-" then return end
    local author = (mp.get_property("media-title") or ""):match("^(.-)%s+·%s")
    local login = author and author:lower():gsub("%s+", "")
    if not login or not login:match("^[%w_]+$") then return end
    local body = '{"query":"{u:user(login:\\"' .. login .. '\\"){stream{createdAt}}}"}'
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { "C:\\Windows\\System32\\curl.exe", "-s", "-m", "8", "-H", "Client-Id: kimne78kx3ncx6brgo4mv6wki5h1ko",
            "-H", "Content-Type: application/json", "--data-binary", body, "https://gql.twitch.tv/gql" } },
        function(ok, res)
            local data = ok and res and res.stdout and require("mp.utils").parse_json(res.stdout)
            local at = type(data) == "table" and data.data and data.data.u and type(data.data.u.stream) == "table" and data.data.u.stream.createdAt
            if type(at) ~= "string" then return end
            local y, mo, d, h, mi, se = at:match("^(%d+)%-(%d+)%-(%d+)T(%d+):(%d+):(%d+)")
            if not y then return end
            -- (Twitch gives UTC; os.time reads the table as local time: correct by the time-zone offset)
            local now = os.time()
            local offset = now - os.time(os.date("!*t", now))
            local since = os.time({ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = tonumber(h),
                min = tonumber(mi), sec = tonumber(se) }) + offset
            mp.set_property_native("user-data/live-since", since)
        end)
end
mp.register_event("file-loaded", fetch_live_since)

-- battery (laptops): checked every minute, shown next to the title at the top (TopBar.lua).
-- PCs without a battery: nothing is shown.
local function check_battery()
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { "powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
            "Get-CimInstance Win32_Battery | Select-Object -First 1 | ForEach-Object { \"$($_.EstimatedChargeRemaining) $($_.BatteryStatus)\" }" } },
        function(ok, res)
            local pct, st = ((ok and res and res.stdout) or ""):match("(%d+)%s+(%d+)")
            if not pct then mp.set_property_native("user-data/battery", {}) return end
            -- BatteryStatus 1 = running on battery; anything else = plugged in / charging
            mp.set_property_native("user-data/battery", { pct = tonumber(pct), charging = tonumber(st) ~= 1 })
        end)
end
check_battery()
mp.add_periodic_timer(60, check_battery)
