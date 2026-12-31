-- Subtitle Lines: Ctrl+F lists every line of the current subtitle track.
-- Type to search, Enter/click jumps there, Ctrl+Enter (or the copy icon) copies the line.
-- Works with external .srt/.ass/.vtt files and text tracks inside MKV files (via MKVToolNix).
local mp = require "mp"
local utils = require "mp.utils"
do local m = require "mp.utils" local fj = m.format_json m.format_json = function(v) return (fj(v)) end end -- (one result on every mpv version)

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
local cache = {} -- key -> lines

local function read_file(p)
    local f = io.open(p, "rb")
    if not f then return nil end
    local s = f:read("*a"); f:close()
    return (s:gsub("^\239\187\191", ""))
end

local function clean(t)
    t = t:gsub("{[^}]*}", ""):gsub("\\[Nn]", " "):gsub("\\h", " "):gsub("<[^>]*>", "")
    t = t:gsub("&amp;", "&"):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&nbsp;", " ")
    t = t:gsub("[\r\n]+", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return t
end

local function ts(h, m, s, ms) return tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(s) + tonumber(ms) / (#ms == 2 and 100 or 1000) end

local function parse_srt(s)
    local out = {}
    s = s:gsub("\r\n", "\n"):gsub("\r", "\n") .. "\n\n"
    for block in s:gmatch("(.-)\n%s*\n") do
        local h, m, sec, ms, rest = block:match("(%d+):(%d+):(%d+)[,.](%d+)%s*%-%->[^\n]*\n?(.*)")
        if not h then
            -- WebVTT allows mm:ss.mmm
            m, sec, ms, rest = block:match("^[^\n]-(%d+):(%d+)%.(%d+)%s*%-%->[^\n]*\n?(.*)")
            h = m and "0"
        end
        if h then
            local t = clean(rest or "")
            if t ~= "" then out[#out + 1] = { t = ts(h, m, sec, ms), text = t } end
        end
    end
    return out
end

local function parse_ass(s)
    local out, fields, in_events = {}, nil, false
    for line in s:gmatch("[^\r\n]+") do
        if line:match("^%[") then in_events = line:lower():match("^%[events%]") ~= nil
        elseif in_events and line:match("^Format:") then
            fields = {}
            for f in line:sub(8):gmatch("[^,]+") do fields[#fields + 1] = f:gsub("%s", ""):lower() end
        elseif in_events and line:match("^Dialogue:") and fields then
            local rest, vals = line:sub(10), {}
            for i = 1, #fields - 1 do
                local v, r = rest:match("^([^,]*),(.*)$")
                if not v then break end
                vals[fields[i]] = v; rest = r
            end
            vals[fields[#fields]] = rest
            local h, m, sec, ms = (vals.start or ""):match("(%d+):(%d+):(%d+)[.:](%d+)")
            local raw = vals.text or ""
            if h and not raw:match("\\p[1-9]") then
                local t = clean(raw)
                if t ~= "" then out[#out + 1] = { t = ts(h, m, sec, ms), text = t } end
            end
        end
    end
    return out
end

local function finish(lines)
    table.sort(lines, function(a, b) return a.t < b.t end)
    local res, last = {}, nil
    for _, l in ipairs(lines) do
        -- merge karaoke/duplicate layers that share a start time
        if last and math.abs(last.t - l.t) < 0.05 then
            if last.text ~= l.text and not last.text:find(l.text, 1, true) then
                last.text = last.text .. " / " .. l.text
            end
        else
            last = { t = l.t, text = l.text }
            res[#res + 1] = last
        end
    end
    return res
end

local function parse(path, codec)
    local s = read_file(path)
    if not s then return nil end
    if codec == "ass" or codec == "ssa" or s:match("%[Events%]") then return finish(parse_ass(s)) end
    return finish(parse_srt(s))
end

local function fmt(t)
    t = math.floor(t)
    local h, m, s = math.floor(t / 3600), math.floor(t / 60) % 60, t % 60
    if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
    return string.format("%d:%02d", m, s)
end

local function hash(s)
    local h = 5381
    for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
    return string.format("%08x", h)
end

local state = { lines = nil }

local function open_menu(lines)
    local delay = mp.get_property_number("sub-delay", 0)
    local now = (mp.get_property_number("time-pos", 0) or 0) - delay
    local items, cur = {}, 1
    for i, l in ipairs(lines) do
        if l.t <= now + 0.2 then cur = i end
        items[i] = { title = l.text, hint = fmt(l.t + delay), value = i }
    end
    if items[cur] then items[cur].active = true end
    state.lines = lines
    local menu = {
        type = "sub-lines", title = "Subtitle Lines", items = items, selected_index = cur,
        callback = { mp.get_script_name(), "menu-event" },
        item_actions = { { name = "copy", icon = "content_copy", label = "Copy (Ctrl+Enter)" } },
        item_actions_place = "outside",
    }
    mp.commandv("script-message-to", "uosc", "open-menu", utils.format_json(menu))
end

local function load_lines(cb)
    local tr = mp.get_property_native("current-tracks/sub")
    if not tr then mp.osd_message("No subtitles on", 2) return end
    local codec = tr.codec or ""
    if codec:match("pgs") or codec:match("dvd") or codec:match("dvb") then
        mp.osd_message("These subtitles are pictures, not text", 3) return
    end
    if tr.external and tr["external-filename"] then
        local key = tr["external-filename"]
        cache[key] = cache[key] or parse(key, codec)
        if not cache[key] or #cache[key] == 0 then mp.osd_message("No lines found", 2) return end
        return cb(cache[key])
    end
    local path = mp.get_property("path") or ""
    if not path:lower():match("%.mkv$") and not path:lower():match("%.mka$") then
        mp.osd_message("Only works for MKV files and subtitle files", 3) return
    end
    local id = tr["ff-index"]
    if not id then mp.osd_message("Can't find that track", 2) return end
    local ext = (codec == "ass" or codec == "ssa") and "ass" or (codec == "webvtt" and "vtt" or "srt")
    local key = path .. "#" .. id
    if cache[key] then return cb(cache[key]) end
    local out = utils.join_path(TEMP, "mpv-sublines-" .. hash(key) .. "." .. ext)
    if read_file(out) then
        cache[key] = parse(out, codec)
        if cache[key] and #cache[key] > 0 then return cb(cache[key]) end
    end
    mp.osd_message("Reading subtitles…", 30)
    mp.command_native_async({
        name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = extract_args(path, id, out),
    }, function(ok, res)
        mp.osd_message("", 0)
        if not ok or (res.status or 1) ~= 0 then
            mp.osd_message("Couldn't read the subtitles (needs MKVToolNix or ffmpeg - see EXTRAS.md)", 4) return
        end
        cache[key] = parse(out, codec)
        if not cache[key] or #cache[key] == 0 then mp.osd_message("No lines found", 2) return end
        cb(cache[key])
    end)
end

mp.register_script_message("menu-event", function(json)
    local e = utils.parse_json(json)
    if not e or e.type ~= "activate" or not state.lines then return end
    local l = state.lines[tonumber(e.value) or 0]
    if not l then return end
    if e.action == "copy" or e.ctrl then
        mp.set_property("clipboard/text", l.text)
        mp.osd_message("Copied", 1)
        return
    end
    mp.commandv("script-message-to", "uosc", "close-menu", "sub-lines")
    mp.commandv("seek", tostring(l.t + mp.get_property_number("sub-delay", 0)), "absolute+exact")
end)

mp.add_key_binding(nil, "open", function() load_lines(open_menu) end)
