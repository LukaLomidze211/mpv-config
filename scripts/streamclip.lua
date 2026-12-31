-- Clips. Streams: saves part of what mpv already downloaded (no re-encode, instant, full quality).
-- Files: re-encodes that part in the background (keeps playing, a message pops up when it's done).
-- Ctrl+S = save the last 30 seconds you watched.
-- Alt+S  = press once to mark a start, press again to save from the mark to where you are now.
-- Clips go to your Videos folder. Streams only go back as far as mpv has kept (about 10 minutes).
local MPV = "mpv"
local mp = require "mp"
local utils = require "mp.utils"

local LAST = 30
local DIR = utils.join_path(os.getenv("USERPROFILE") or ".", "Videos")
local mark = nil

local function flash(icon, label, hold)
    mp.commandv("script-message-to", "golive", "flash", icon, label, tostring(hold or 0.8))
end

local function is_stream()
    local p = mp.get_property("path", "")
    return p == "-" or p:match("^%a+://") ~= nil
end

-- the downloaded piece you're in (pieces that touch are joined)
local function range_at(pos)
    local st = mp.get_property_native("demuxer-cache-state") or {}
    local rs = st["seekable-ranges"] or {}
    local s, e
    for _, r in ipairs(rs) do
        if pos >= r["start"] - 1 and pos <= r["end"] + 1 then s, e = r["start"], r["end"] end
    end
    if not s then return nil end
    local grew = true
    while grew do
        grew = false
        for _, r in ipairs(rs) do
            if r["end"] >= s - 1 and r["start"] < s then s = r["start"] grew = true end
            if r["start"] <= e + 1 and r["end"] > e then e = r["end"] grew = true end
        end
    end
    return s, e
end

local function name()
    local t = mp.get_property("media-title") or "Stream"
    local who = is_stream() and (t:match("^(.-)%s+·%s") or t) or t
    who = who:gsub('[<>:"/\\|%?%*%c]', ""):gsub("^%s+", ""):gsub("%s+$", "")
    if who == "" then who = "Stream" end
    if #who > 60 then who = who:sub(1, 60) end
    return who .. " " .. os.date("%Y-%m-%d %H-%M-%S")
end

local function save(s, e)
    if e - s < 1 then flash("error", "Clip Too Short", 0.8) return end
    local base = utils.join_path(DIR, name())
    flash("content_cut", "Saving Clip…", 0.4)
    local function try(ext, fallback)
        local file = base .. "." .. ext
        mp.command_native_async({ "dump-cache", string.format("%.3f", s), string.format("%.3f", e), file },
            function(ok)
                if ok then
                    flash("check_circle", string.format("Clip Saved (%ds)", math.floor(e - s + 0.5)), 1.2)
                    mp.msg.info("clip saved: " .. file)
                elseif fallback then
                    os.remove(file)
                    try(fallback, nil)
                else
                    flash("error", "Couldn't Save Clip", 1)
                end
            end)
    end
    try("mp4", "mkv")
end

local function encode_file(s, e)
    if e - s < 1 then flash("error", "Clip Too Short", 0.8) return end
    local file = utils.join_path(DIR, name() .. ".mp4")
    local args = { MPV, "--no-config", mp.get_property("path"),
        "--start=" .. string.format("%.3f", s), "--end=" .. string.format("%.3f", e),
        "--aid=" .. (mp.get_property("aid") or "auto"), "--vid=" .. (mp.get_property("vid") or "auto"), "--sid=no",
        "--o=" .. file, "--ovc=libx264", "--ovcopts-add=preset=veryfast", "--ovcopts-add=crf=20",
        "--oac=aac", "--oacopts-add=b=192k" }
    flash("content_cut", string.format("Making Clip (%ds)…", math.floor(e - s + 0.5)), 0.6)
    mp.command_native_async({ name = "subprocess", args = args, playback_only = false,
        capture_stdout = true, capture_stderr = true }, function(ok, res)
        if ok and res and res.status == 0 then
            flash("check_circle", "Clip Saved", 1.2)
            mp.msg.info("clip saved: " .. file)
        else
            flash("error", "Couldn't Make Clip", 1)
        end
    end)
end

mp.add_key_binding(nil, "last", function()
    local pos = mp.get_property_number("time-pos")
    if not pos then return end
    if not is_stream() then encode_file(math.max(0, pos - LAST), pos) return end
    local rs, re = range_at(pos)
    if not rs then flash("error", "Nothing Downloaded Here", 0.8) return end
    save(math.max(pos - LAST, rs), math.min(pos, re))
end)

mp.add_key_binding(nil, "mark", function()
    local pos = mp.get_property_number("time-pos")
    if not pos then return end
    if not mark then
        mark = pos
        flash("flag", "Clip Start Marked", 0.8)
        return
    end
    local s, e = math.min(mark, pos), math.max(mark, pos)
    mark = nil
    if not is_stream() then encode_file(s, e) return end
    local rs, re = range_at(e)
    if not rs then flash("error", "Nothing Downloaded Here", 0.8) return end
    if s < rs then s = rs end
    save(s, math.min(e, re))
end)

mp.register_event("start-file", function() mark = nil end)
