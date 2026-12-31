-- Subtitles in CAPITALS (switch in the quick panel: Subtitles > Capitals).
-- mpv can't change the letters of subtitles itself, so a capitals copy of the text subtitles is
-- made (embedded ones are pulled out of the MKV first) and shown instead; switching off goes back
-- to the original track. Picture subtitles (PGS / DVD) can't be changed.
local mp = require "mp"
local utils = require "mp.utils"

local MKVEXTRACT = "C:\\Program Files\\MKVToolNix\\mkvextract.exe"
-- takes one subtitle track out of a video: MKVToolNix if it's installed (fast), else ffmpeg
local function extract_args(video, idx, out)
    if video:lower():match("%.mk[va]$") and require("mp.utils").file_info(MKVEXTRACT) then
        return { MKVEXTRACT, video, "tracks", tostring(idx) .. ":" .. out }
    end
    local ext = out:match("%.(%w+)$") or "srt"
    return { "ffmpeg", "-y", "-loglevel", "error", "-i", video, "-map", "0:" .. tostring(idx),
        "-c:s", ext == "ass" and "ass" or (ext == "vtt" and "webvtt" or "srt"), out }
end
local TEMP = os.getenv("TEMP") or os.getenv("TMP") or "."
local HELPER = mp.command_native({ "expand-path", "~~/bin/subcaps.ps1" })
local PREF = mp.command_native({ "expand-path", "~~/subcaps.txt" })

local function read_pref()
    local f = io.open(PREF, "r")
    if not f then return false end
    local v = f:read("*l") f:close()
    return v == "on"
end
local enabled = read_pref()
mp.set_property_native("user-data/sub-caps", enabled)

local function hash(s)
    local h = 5381
    for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
    return string.format("%08x", h)
end

local busy = false

local orig_sid = nil -- the track the capitals copy replaced (this file)
-- one of our copies? (by its file name: mpv may write the path a little differently than we did)
local function is_caps(t)
    local f = t and t.external and t["external-filename"]
    return f and f:match("mpv%-subcaps%-[%x]+%.%a+$") ~= nil
end
local function caps_track_of(tr) return is_caps(tr) end

local function convert(src, out, done)
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { "powershell", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden",
            "-File", HELPER, src, out } }, function(ok, res)
        done(ok and res and res.status == 0 and utils.file_info(out) ~= nil)
    end)
end

local function apply()
    if not enabled or busy then return end
    local tr = mp.get_property_native("current-tracks/sub")
    if not tr or caps_track_of(tr) then return end
    local codec = tr.codec or ""
    if codec:match("pgs") or codec:match("dvd") or codec:match("dvb") then
        mp.osd_message("Capitals: these subtitles are pictures, not text", 3) return
    end
    local orig_id = tr.id
    local path = mp.get_property("path") or ""
    local ext = (codec == "ass" or codec == "ssa") and "ass" or (codec == "webvtt" and "vtt" or "srt")
    local key = tr.external and tr["external-filename"] or (path .. "#" .. tostring(tr["ff-index"]))
    local out = utils.join_path(TEMP, "mpv-subcaps-" .. hash(key) .. "." .. ext)
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do -- made already: just show it
        if t.type == "sub" and is_caps(t) and t["external-filename"]:gsub("\\", "/"):lower() == out:gsub("\\", "/"):lower() then
            orig_sid = orig_id mp.set_property("sid", tostring(t.id)) return
        end
    end
    local function add()
        busy = false
        if not enabled then return end
        orig_sid = orig_id
        mp.commandv("sub-add", out, "select", "Capitals", tr.lang or "")
    end
    busy = true
    if tr.external and tr["external-filename"] then
        convert(tr["external-filename"], out, function(ok) if ok then add() else busy = false mp.osd_message("Capitals: couldn't read the subtitles", 3) end end)
        return
    end
    if not path:lower():match("%.mk[va]$") or not tr["ff-index"] then
        busy = false
        mp.osd_message("Capitals: only works for MKV files and subtitle files", 3) return
    end
    local raw = utils.join_path(TEMP, "mpv-subcaps-src-" .. hash(key) .. "." .. ext)
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = extract_args(path, tr["ff-index"], raw) }, function(ok, res)
        if not ok or (res.status or 1) ~= 0 then busy = false mp.osd_message("Capitals: couldn't read the subtitles", 3) return end
        convert(raw, out, function(ok2) if ok2 then add() else busy = false mp.osd_message("Capitals: couldn't read the subtitles", 3) end end)
    end)
end

local function remove_caps()
    local back = orig_sid
    local cur = mp.get_property_native("current-tracks/sub")
    local was_on = is_caps(cur)
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == "sub" and is_caps(t) then mp.commandv("sub-remove", tostring(t.id)) end
    end
    if was_on and back then mp.set_property("sid", tostring(back)) end
    orig_sid = nil
end

local function set(v)
    enabled = v
    mp.set_property_native("user-data/sub-caps", v)
    local f = io.open(PREF, "w") if f then f:write(v and "on" or "off") f:close() end
    if v then apply() else remove_caps() end
end
mp.register_script_message("set", function(v) set(v == "on" or v == "true" or v == "yes") end)
mp.add_key_binding(nil, "toggle", function()
    set(not enabled)
    mp.commandv("script-message-to", "golive", "flash", "text_fields", enabled and "Capitals On" or "Capitals Off", "1")
end)

-- another subtitle track picked (or a new file): make its capitals copy too
mp.observe_property("sid", "native", function() mp.add_timeout(0.1, apply) end)
mp.register_event("start-file", function() orig_sid = nil busy = false end)
