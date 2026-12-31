-- Sync subtitles to the audio (alass, ~~/bin/alass-cli.exe): Alt+Z
-- Takes the subtitles that are on now (a subtitle file, or text subtitles inside an MKV), lines them
-- up with the speech of the video and shows the synced copy as a new track called "Synced".
-- Works on files on the disk, not on streams. Picture subtitles (PGS / DVD) can't be synced.
local mp = require "mp"
local utils = require "mp.utils"

local ALASS = mp.command_native({ "expand-path", "~~/bin/alass-cli.exe" })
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
local TEMP = os.getenv("TEMP") or "."
local busy = false

local function flash(icon, text, quick)
    mp.commandv("script-message-to", "golive", "flash", icon, text, quick and "1" or "")
end

local function hash(s)
    local h = 5381
    for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
    return string.format("%08x", h)
end

-- alass: reference (the video's audio, or better: another subtitle track that is already in sync)
local split_mode = false -- Ctrl+Alt+Z: also fix parts that are shifted differently (cut ads, other edits)
local function run_alass(ref, sub, out, title, lang, how)
    mp.osd_message("Syncing subtitles " .. how .. (split_mode and " (part by part)" or "") .. "... (10-40 seconds)", 60)
    -- normal: one shift for the whole file (+ frame-rate fix) - steady, can't jump around.
    -- part by part: alass may move sections separately; needed when the subtitles were made for a
    -- version with other cuts (TV with ad breaks vs Blu-ray), but can misplace parts.
    local args = { ALASS }
    if not split_mode then args[#args + 1] = "--no-split" end
    args[#args + 1], args[#args + 2], args[#args + 3] = ref, sub, out
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = args }, function(ok, res)
        busy = false
        mp.osd_message("", 0)
        local log = io.open(mp.command_native({ "expand-path", "~~/subsync-debug.txt" }), "w")
        if log then
            log:write("reference: ", ref, "\nsubtitles: ", sub, "\nstatus: ", tostring(res and res.status), "\n\n",
                ((res and res.stdout or "") .. "\n" .. (res and res.stderr or "")):gsub("%d+ / %d+ %[[^%]]*%][^\n]-/s %S+ ", ""), "") log:close()
        end
        if ok and res and res.status == 0 and utils.file_info(out) then
            mp.commandv("sub-add", out, "select", "Synced" .. (title and title ~= "" and (" - " .. title) or ""), lang or "")
            flash("subtitles", "Subtitles Synced")
        else
            local err = res and ((res.stderr or "") .. (res.stdout or "")) or ""
            if err:lower():match("ffmpeg") or err:lower():match("ffprobe") then
                mp.osd_message("Sync failed: ffmpeg was not found (needed to read the audio)", 5)
            else
                mp.osd_message("Sync failed (details in subsync-debug.txt)", 4)
            end
        end
    end)
end

-- a subtitle track to a file we can hand to alass (extracts it from the MKV when it's built in)
local function track_file(video, path, tr, tag, cb)
    if tr.external and tr["external-filename"] then cb(tr["external-filename"]) return end
    if not path:lower():match("%.mk[va]$") or not tr["ff-index"] then cb(nil) return end
    local codec = tr.codec or ""
    local ext = (codec == "ass" or codec == "ssa") and "ass" or "srt"
    local raw = utils.join_path(TEMP, "mpv-synced-" .. tag .. "-" .. hash(path .. "#" .. tr["ff-index"]) .. "." .. ext)
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = extract_args(video, tr["ff-index"], raw) }, function(ok, res)
        cb((ok and res.status == 0) and raw or nil)
    end)
end

local function is_text(t)
    local c = t.codec or ""
    return not (c:match("pgs") or c:match("dvd") or c:match("dvb"))
end

local function sync()
    if busy then mp.osd_message("Already syncing...", 2) return end
    local path = mp.get_property("path") or ""
    if path == "" or path == "-" or path:match("^%a+://") then
        mp.osd_message("Subtitle sync works on video files, not streams", 3) return
    end
    local video = utils.join_path(mp.get_property("working-directory") or "", path)
    local tr = mp.get_property_native("current-tracks/sub")
    if not tr then mp.osd_message("Turn on the subtitles you want to sync first", 3) return end
    if not is_text(tr) then mp.osd_message("These subtitles are pictures, they can't be synced", 3) return end
    local ext = ((tr.codec or "") == "ass" or (tr.codec or "") == "ssa") and "ass" or "srt"
    local key = tr.external and tr["external-filename"] or (path .. "#" .. tostring(tr["ff-index"]))
    local out = utils.join_path(TEMP, "mpv-synced-" .. hash(key .. os.time()) .. "." .. ext)

    -- best reference: subtitles that came WITH the video (built into the file), as they match it exactly.
    -- Same language first. Without one, the speech in the audio is used.
    local ref_tr
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == "sub" and not t.external and t.id ~= tr.id and is_text(t) then
            if not ref_tr or (t.lang == tr.lang and ref_tr.lang ~= tr.lang) then ref_tr = t end
        end
    end
    busy = true
    mp.osd_message("Reading the subtitles...", 15)
    track_file(video, path, tr, "src", function(sub)
        if not sub then busy = false mp.osd_message("Couldn't read the subtitles", 3) return end
        if ref_tr then
            track_file(video, path, ref_tr, "ref", function(ref)
                if ref then run_alass(ref, sub, out, tr.title, tr.lang, "to the built-in subtitles")
                else run_alass(video, sub, out, tr.title, tr.lang, "to the audio") end
            end)
        else
            run_alass(video, sub, out, tr.title, tr.lang, "to the audio")
        end
    end)
end
mp.add_key_binding(nil, "sync", function() split_mode = false sync() end)
mp.add_key_binding(nil, "sync-parts", function() split_mode = true sync() end)
