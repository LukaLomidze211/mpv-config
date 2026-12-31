-- SponsorBlock for YouTube videos in mpv: skips sponsor reads, self-promotion, "like and subscribe"
-- reminders, intro/outro animations and non-music parts of music videos, using the community
-- database at sponsor.ajay.app (only the video id is sent). Each part is skipped once; seek back
-- into it to watch it anyway.  Ctrl+B = SponsorBlock on / off.
local mp = require "mp"
local utils = require "mp.utils"

local CURL = "C:\\Windows\\System32\\curl.exe"
local CATEGORIES = { "sponsor", "selfpromo", "interaction", "intro", "outro", "music_offtopic" }
local NAMES = { sponsor = "Sponsor", selfpromo = "Self-promotion", interaction = "Like & Subscribe",
    intro = "Intro", outro = "Outro", music_offtopic = "Non-music part" }
local PREF = mp.command_native({ "expand-path", "~~/sponsorblock.txt" })

local enabled = true
do local f = io.open(PREF, "r") if f then enabled = f:read("*l") ~= "off" f:close() end end

local segments, done, vid = {}, {}, nil

local function video_id(path)
    if not path then return nil end
    return path:match("youtube%.com/watch%?.-v=([%w_-]+)") or path:match("youtu%.be/([%w_-]+)")
        or path:match("youtube%.com/shorts/([%w_-]+)") or path:match("youtube%.com/live/([%w_-]+)")
        or path:match("music%.youtube%.com/watch%?.-v=([%w_-]+)")
end

-- the parts are shown in colour on the seek bar (uosc Timeline.lua reads user-data/sponsorblock),
-- and are added to the chapters, so the chapter list and the seek bar preview name them too
local orig_chapters = nil -- the video's own chapters, before ours were added
local function set_chapters()
    if orig_chapters == nil then orig_chapters = mp.get_property_native("chapter-list") or {} end
    local list = {}
    for _, c in ipairs(orig_chapters) do list[#list + 1] = { time = c.time, title = c.title } end
    local function title_at(t) -- the video's own chapter at that time
        local title = ""
        for _, c in ipairs(orig_chapters) do if c.time <= t + 0.01 then title = c.title or "" end end
        return title
    end
    if enabled then
        for _, sg in ipairs(segments) do
            list[#list + 1] = { time = sg.a, title = "[SponsorBlock] " .. (NAMES[sg.cat] or sg.cat) }
            local dur = mp.get_property_number("duration") or math.huge
            if sg.b < dur - 1 then list[#list + 1] = { time = sg.b, title = title_at(sg.b) } end
        end
    end
    table.sort(list, function(x, y) return x.time < y.time end)
    mp.set_property_native("chapter-list", list)
end

local function publish()
    local list = {}
    if enabled then for _, s in ipairs(segments) do list[#list + 1] = { a = s.a, b = s.b, cat = s.cat } end end
    mp.set_property_native("user-data/sponsorblock", list)
    if #segments > 0 or orig_chapters then set_chapters() end
end

local function flash(text)
    mp.commandv("script-message-to", "golive", "flash", "fast_forward", text, "1")
end

local function fetch(id)
    local cats = {}
    for _, c in ipairs(CATEGORIES) do cats[#cats + 1] = "%22" .. c .. "%22" end
    local url = "https://sponsor.ajay.app/api/skipSegments?videoID=" .. id .. "&categories=%5B" .. table.concat(cats, ",") .. "%5D"
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { CURL, "-s", "-m", "8", url } }, function(ok, res)
        if vid ~= id then return end
        local data = ok and res and res.stdout and utils.parse_json(res.stdout)
        if type(data) ~= "table" then return end -- 404 = nothing submitted for this video
        segments = {}
        for _, s in ipairs(data) do
            if type(s) == "table" and type(s.segment) == "table" and (s.actionType or "skip") == "skip" then
                local a, b = tonumber(s.segment[1]), tonumber(s.segment[2])
                if a and b and b - a > 1 then segments[#segments + 1] = { a = a, b = b, cat = s.category, id = s.UUID or (a .. "-" .. b) } end
            end
        end
        if #segments > 0 then mp.msg.info(#segments .. " SponsorBlock segment(s)") end
        publish()
    end)
end

mp.register_event("file-loaded", function()
    segments, done, orig_chapters = {}, {}, nil
    mp.set_property_native("user-data/sponsorblock", {})
    vid = video_id(mp.get_property("path"))
    if vid and enabled then fetch(vid) end
end)

mp.observe_property("time-pos", "number", function(_, t)
    if not enabled or not t or #segments == 0 then return end
    for _, s in ipairs(segments) do
        if t >= s.a and t < s.b - 0.3 and not done[s.id] then
            done[s.id] = true
            mp.commandv("seek", tostring(s.b), "absolute+exact")
            flash("Skipped: " .. (NAMES[s.cat] or s.cat))
            return
        end
    end
end)

local function toggle()
    enabled = not enabled
    local f = io.open(PREF, "w") if f then f:write(enabled and "on" or "off") f:close() end
    flash(enabled and "SponsorBlock On" or "SponsorBlock Off")
    publish()
    if enabled and vid and #segments == 0 then fetch(vid) end
end
mp.add_key_binding(nil, "toggle", toggle)
