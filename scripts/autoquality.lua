-- Auto quality for live streams (Twitch through Streamlink) and YouTube links.
-- Neither can switch quality on the fly like the Twitch/YouTube website players do, so this watches for
-- lag instead and steps the quality down when it happens:
--   * the video stops to load (buffering) twice within 90 s, or once for more than 4 s -> one step lower
--   * Twitch: after 20 minutes without any lag it tries one step higher again; if that lags within
--     3 minutes it goes back down and stays there for an hour
--   * Twitch reopens the stream at the new quality (a few seconds' pause), YouTube reloads the video at
--     the same moment
-- Picking a quality yourself in the Quality pop-up (click "1080p60" on the bar) turns Auto off for that
-- stream; picking "Auto" turns it back on. The bar then shows e.g. "Auto · 720p60".
local mp = require "mp"
local utils = require "mp.utils"
local options = require "mp.options"

local o = { auto = "no", level = "", probe = "no", noup_until = 0 } -- Auto is off unless you pick it (default = best up to 1080p)
options.read_options(o, "autoq")
-- Streamlink: its usual install places, else whatever "streamlink" is on PATH
local function find_streamlink()
    local u = require "mp.utils"
    for _, p in ipairs({ (os.getenv("LOCALAPPDATA") or "") .. "\\Programs\\Streamlink\\bin\\streamlink.exe",
        (os.getenv("ProgramFiles") or "C:\\Program Files") .. "\\Streamlink\\bin\\streamlink.exe" }) do
        if u.file_info(p) then return p end
    end
    return "streamlink"
end
local lw = { streamlink = "", library = "", streams = "", autoplay = false, max_items = 20 }
options.read_options(lw, "lastwatched")
if lw.streamlink == "" then lw.streamlink = find_streamlink() end
-- the full path of this mpv.exe (Streamlink is told to play streams with it, so it needs no setup)
local MPV_FULL = nil
mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
    args = { "powershell", "-NoProfile", "-Command", "(Get-Process -Id " .. tostring(mp.get_property_native("pid") or 0) .. ").Path" } },
    function(ok, res) local x = ok and res and res.stdout and res.stdout:gsub("%s+$", "") if x and x ~= "" then MPV_FULL = x end end)


local auto = o.auto == "yes"
local qualities = nil -- Twitch: names, best first ("1080p60", "720p60", ...)
local started_at = mp.get_time()
local stalls = {}
local stall_start = nil
local last_stall = nil
local switching = false
local yt_height = nil -- YouTube: current cap (nil = 1080)

local function login()
    local author = (mp.get_property("media-title") or ""):match("^(.-)%s+·%s")
    local l = author and author:lower():gsub("%s+", "")
    if l and l:match("^[%w_]+$") then return l end
end
local function qkey(name)
    local h, f = name:match("^(%d+)p(%d*)")
    if not h then return -1 end
    return tonumber(h) * 100 + (tonumber(f) or 30)
end
local function current_name()
    local h = mp.get_property_number("video-params/h")
    if not h then return nil end
    local fps = mp.get_property_number("container-fps") or mp.get_property_number("estimated-vf-fps") or 0
    return string.format("%dp%s", h, fps >= 48 and "60" or "")
end
local function publish()
    mp.set_property_native("user-data/autoq", auto)
end

-- reopen the Twitch stream at quality q; is_auto: keep Auto on (with what Auto knows so far)
local function twitch_switch(q, is_auto, extra)
    local l = login()
    if not l or switching then return end
    switching = true
    local pa = "--no-resume-playback --save-position-on-quit=no"
    if mp.get_property_native("fullscreen") then pa = pa .. " --fullscreen" end
    pa = pa .. " --script-opts-append=autoq-auto=" .. (is_auto and "yes" or "no")
    if is_auto then pa = pa .. " --script-opts-append=autoq-level=" .. q end
    for k, v in pairs(extra or {}) do pa = pa .. " --script-opts-append=autoq-" .. k .. "=" .. v end
    mp.command_native_async({ name = "subprocess", playback_only = false, detach = true,
        args = { lw.streamlink, "twitch.tv/" .. l, q, "--player-args=" .. pa, MPV_FULL and ("--player=" .. MPV_FULL) or nil } }, function() end)
    mp.set_property_native("mute", true)
    mp.osd_message((is_auto and "Auto: " or "") .. "switching to " .. (q == "best" and "the best quality" or q) .. "...", 4)
    mp.add_timeout(3, function() mp.command("quit") end)
end
-- the Quality pop-up (episodes.lua) asks for a quality: "best" with auto = Auto
mp.register_script_message("switch", function(q, a) twitch_switch(q, a == "yes") end)

local function load_list()
    local l = login()
    if not l then return end
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { lw.streamlink, "--json", "twitch.tv/" .. l } }, function(ok, res)
        local data = ok and res and res.stdout and utils.parse_json(res.stdout)
        local list = {}
        for name in pairs(type(data) == "table" and type(data.streams) == "table" and data.streams or {}) do
            if qkey(name) > 0 and not name:match("_alt") then list[#list + 1] = name end
        end
        table.sort(list, function(a, b) return qkey(a) > qkey(b) end)
        if #list > 0 then qualities = list end
    end)
end

local function index_of(name)
    for i, q in ipairs(qualities or {}) do
        if q == name or q:gsub("p30$", "p") == name then return i end
    end
end

local function step_down()
    local path = mp.get_property("path", "")
    if path == "-" then
        if not qualities then return end
        local i = index_of(o.level ~= "" and o.level or current_name() or "") or 1
        local lower = qualities[i + 1]
        if not lower then return end
        -- a failed try upwards: stay down for an hour
        local extra = o.probe == "yes" and { noup_until = tostring(os.time() + 3600) } or { noup_until = tostring(o.noup_until) }
        twitch_switch(lower, true, extra)
    elseif path:match("^https?://") then
        local steps = { 1080, 720, 480, 360 }
        local cur = yt_height or 1080
        for _, h in ipairs(steps) do
            if h < cur then
                yt_height = h
                local pos = mp.get_property_number("time-pos", 0)
                mp.set_property("ytdl-format", "bestvideo[height<=?" .. h .. "][vcodec!^=av01]+bestaudio/best[height<=?" .. h .. "]")
                mp.osd_message("Auto: lagging - switching to " .. h .. "p", 3)
                mp.commandv("loadfile", path, "replace", "-1", "start=" .. math.max(0, pos - 1))
                return
            end
        end
    end
end

-- buffering watch
mp.observe_property("paused-for-cache", "bool", function(_, on)
    if not auto or switching then return end
    if mp.get_time() - started_at < 15 then return end -- (loading at the start doesn't count)
    local now = mp.get_time()
    if on then
        stall_start = now
        stalls[#stalls + 1] = now
        local recent = 0
        for _, t in ipairs(stalls) do if now - t < 90 then recent = recent + 1 end end
        last_stall = now
        if recent >= 2 then step_down() end
    elseif stall_start then
        if now - stall_start > 4 then step_down() end
        stall_start = nil
    end
end)

-- Twitch: try one step up after 20 calm minutes; a try that lags within 3 minutes goes back down
mp.add_periodic_timer(60, function()
    if not auto or switching or mp.get_property("path", "") ~= "-" or not qualities then return end
    if mp.get_property_native("pause") then return end
    local calm_since = last_stall or started_at
    if mp.get_time() - calm_since < 20 * 60 then return end
    if os.time() < (tonumber(o.noup_until) or 0) then return end
    local i = index_of(o.level ~= "" and o.level or current_name() or "")
    if i and i > 1 then twitch_switch(qualities[i - 1], true, { probe = "yes" }) end
end)
-- a try upwards that's been fine for 3 minutes is no longer a try
mp.add_timeout(180, function() o.probe = "no" end)

mp.register_event("file-loaded", function()
    started_at, stalls, last_stall, stall_start = mp.get_time(), {}, nil, nil
    local path = mp.get_property("path", "")
    if path == "-" then load_list()
    elseif not path:match("^https?://") then
        -- a normal file: back to the usual YouTube quality for next time
        if yt_height then yt_height = nil mp.set_property("ytdl-format", "bestvideo[height<=?1080][vcodec!^=av01]+bestaudio/best[height<=?1080]") end
    end
    publish()
end)
mp.register_event("start-file", function()
    -- a different link: start at the usual quality again
    local path = mp.get_property("path", "")
    if yt_height and path ~= (mp.get_property_native("user-data/autoq-last") or "") then
        yt_height = nil
        mp.set_property("ytdl-format", "bestvideo[height<=?1080][vcodec!^=av01]+bestaudio/best[height<=?1080]")
    end
end)
mp.register_event("file-loaded", function() mp.set_property_native("user-data/autoq-last", mp.get_property("path", "")) end)
publish()
