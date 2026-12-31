-- "Continue watching": remembers the last episode/movie for EACH folder (show).
--   /  (in mpv)                  -> list of recent shows; pick one to continue it
--                                   at the exact spot you stopped
--   "Continue watching" shortcut -> starts mpv and opens that list right away
-- Streams (Twitch/YouTube) are ignored.
local utils = require "mp.utils"
do local m = require "mp.utils" local fj = m.format_json m.format_json = function(v) return (fj(v)) end end -- (one result on every mpv version)
local options = require "mp.options"
local opts = {
    autoplay = false, max_items = 20,
    -- streams on the left half of the Ctrl+Space screen (Twitch names, comma separated)
    streams = "",
    streamlink = "",
    -- third column: browse this folder's shows and movies (empty = your Videos folder)
    library = "",
}
options.read_options(opts, "lastwatched")
-- Streamlink: its usual install places, else whatever "streamlink" is on PATH
local function find_streamlink()
    local u = require "mp.utils"
    for _, p in ipairs({ (os.getenv("LOCALAPPDATA") or "") .. "\\Programs\\Streamlink\\bin\\streamlink.exe",
        (os.getenv("ProgramFiles") or "C:\\Program Files") .. "\\Streamlink\\bin\\streamlink.exe" }) do
        if u.file_info(p) then return p end
    end
    return "streamlink"
end
if opts.streamlink == "" then opts.streamlink = find_streamlink() end
-- the full path of this mpv.exe (Streamlink is told to play streams with it, so it needs no setup)
local MPV_FULL = nil
mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
    args = { "powershell", "-NoProfile", "-Command", "(Get-Process -Id " .. tostring(mp.get_property_native("pid") or 0) .. ").Path" } },
    function(ok, res) local x = ok and res and res.stdout and res.stdout:gsub("%s+$", "") if x and x ~= "" then MPV_FULL = x end end)

if opts.library == "" then opts.library = (os.getenv("USERPROFILE") or "") .. "\\Videos" end

local store = mp.command_native({"expand-path", "~~/recent-shows.json"})

local function load_list()
    local f = io.open(store, "r")
    if not f then return {} end
    local data = utils.parse_json(f:read("*a") or "") f:close()
    return type(data) == "table" and data or {}
end

local function save_list(list)
    local f = io.open(store, "w")
    if f then f:write(utils.format_json(list)) f:close() end
end


-- tags that start the "junk" part of a release name
local junk = { "%d%d%d%d?p", "%d+x%d+", "bluray", "blu%-ray", "brrip", "bdrip", "webrip", "web%-dl",
    "web", "hdtv", "dvdrip", "remux", "x264", "x265", "h264", "h265", "hevc", "avc", "10bit",
    "10%-bit", "aac", "ac3", "dts", "repack", "proper", "multi", "dual%-audio", "complete",
    "ita%-eng", "eng", "yify", "rarbg",
    -- edition words ("Fight Club 10th Anniversary Edition" -> "Fight Club")
    "%d+th%s+anniversary", "anniversary%s+edition", "unrated", "extended", "remastered", "theatrical", "imax",
    "criterion", "uncut", "director'?s%s+cut", "special%s+edition", "collector'?s%s+edition" }

local function clean(name)
    name = name:gsub("%b[]", " "):gsub("%b{}", " ")        -- [Group] [1080p] ...
    name = name:gsub("[%._]", " ")                          -- dots/underscores -> spaces
    local cut = #name + 1
    local lower = name:lower()
    for _, j in ipairs(junk) do
        local a = lower:find("%f[%w]" .. j .. "%f[%W]")
        if a and a > 1 and a < cut then cut = a end
    end
    name = name:sub(1, cut - 1)
    name = name:gsub("%(%s*%)", ""):gsub("%s+", " "):gsub("^[%s%-]+", ""):gsub("[%s%-]+$", "")
    return name
end

local function show_name(folder)
    local trimmed = folder:gsub("[\\/]+$", "")
    local _, name = utils.split_path(trimmed)
    if name == "" then name = folder end
    local c = clean(name)
    return c ~= "" and c or name
end

-- only videos are remembered / listed (not music, pictures, subtitles...)
local VIDEO_EXT = {}
for e in ("mkv mp4 avi mov wmv flv webm m4v mpg mpeg ts m2ts mts vob ogv 3gp rmvb divx f4v"):gmatch("%S+") do VIDEO_EXT[e] = true end
local function is_video(path)
    local ext = (path or ""):match("%.([^%.\\/]+)$")
    return ext ~= nil and VIDEO_EXT[ext:lower()] == true
end

-- short label for the episode: "S02 E03", "Episode 5", or "" for movies
local function episode_label(path)
    local _, name = utils.split_path(path)
    name = name:gsub("%.[^%.]+$", ""):gsub("%b[]", " "):gsub("%b()", " "):gsub("[%._]", " ")
    local s, e = name:match("[Ss](%d+)%s*[Ee](%d+)")
    if s then return ("S%02d E%02d"):format(tonumber(s), tonumber(e)) end
    s, e = name:match("%f[%d](%d+)x(%d+)%f[%D]")
    if s and tonumber(s) < 100 then return ("S%02d E%02d"):format(tonumber(s), tonumber(e)) end
    -- ("E05" / "Ep 5" only as their own word, so "Clayface 2026" isn't "Episode 2026")
    e = name:match("[Ee]pisode%s*(%d+)") or name:match("%f[%w][Ee][Pp]?%s?(%d+)%f[%D]")
        or name:match("%s%-%s(%d+)%f[%D]")
    if e and not (tonumber(e) >= 1900 and tonumber(e) <= 2100) then return "Episode " .. tonumber(e) end
    return ""
end

-- title: show name from the folder for episodes, movie name from the file for movies
local function title_case(t)
    if t:find("%u") then return t end -- (has capitals already: keep the original)
    return (t:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end))
end

-- the show's name from an episode's file name ("Smiling.Friends.S02E07..." -> "Smiling Friends")
local function episode_show(path)
    local _, name = utils.split_path(path)
    local base = name:gsub("%.[^%.]+$", "")
    local show = base:match("^(.-)[%s%._%-]+[Ss]%d+%s*[Ee]%d+") or base:match("^(.-)%s+%-%s+[Ee]?[Pp]?%d+") or base
    local t = clean(show)
    return title_case(t ~= "" and t or base)
end

-- episodes: one entry per show (all its seasons/folders together). movies (no episode number): one entry per file,
-- so loose movies sitting together in one folder don't replace each other
mp.register_event("file-loaded", function()
    local path = mp.get_property("path", "")
    if path == "" or path == "-" or path:match("^%a+://") then return end   -- skip streams
    if not is_video(path) then return end                                   -- skip music, pictures...
    local vt = mp.get_property_native("current-tracks/video")
    if not vt or vt.image or vt.albumart then return end
    if not path:match("^%a:[\\/]") and not path:match("^[\\/]") then
        path = utils.join_path(mp.get_property("working-directory", ""), path)
    end
    local dir = utils.split_path(path)
    local key = episode_label(path) ~= "" and ("show:" .. episode_show(path):lower():gsub("[^%w]", "")) or path
    local list, new = load_list(), {}
    table.insert(new, { key = key, folder = dir, file = path, time = os.time() })
    for _, item in ipairs(list) do      -- newest first
        -- (older entries were keyed by folder: compare by show too, so Season 1 goes when Season 2 starts)
        local ikey = (item.file and episode_label(item.file) ~= "") and ("show:" .. episode_show(item.file):lower():gsub("[^%w]", "")) or (item.key or item.folder)
        if ikey ~= key and #new < opts.max_items
            and utils.file_info(item.file) and is_video(item.file) then table.insert(new, item) end   -- drop deleted files / non-videos
    end
    save_list(new)
end)

-- how far into each movie / episode you got (for the progress bars)
local cw_now, cw_pos, cw_dur = nil, nil, nil
mp.register_event("file-loaded", function()
    local path = mp.get_property("path", "")
    cw_now, cw_pos, cw_dur = nil, nil, nil
    if path == "" or path:match("^%a+://") or not is_video(path) then return end
    if not path:match("^%a:[\\/]") and not path:match("^[\\/]") then
        path = utils.join_path(mp.get_property("working-directory", ""), path)
    end
    cw_now, cw_dur = path, mp.get_property_number("duration")
end)
mp.observe_property("time-pos", "number", function(_, t) if cw_now and t then cw_pos = t end end)
local function save_progress()
    if not cw_now or not cw_pos then return end
    local list = load_list()
    for _, it in ipairs(list) do
        if it.file == cw_now then it.pos, it.dur = math.floor(cw_pos), cw_dur and math.floor(cw_dur) or it.dur end
    end
    save_list(list)
end
mp.register_event("end-file", function() save_progress() cw_now = nil end)
mp.add_periodic_timer(30, save_progress)

---------------------------------------------------------------- links (YouTube etc.)
-- every link you open (not live streams) is kept in ~~/links.json, newest first,
-- shown on the "Links" tab of Continue Watching
local links_store = mp.command_native({"expand-path", "~~/links.json"})
local MAX_LINKS = 200
local function load_links()
    local f = io.open(links_store, "r")
    if not f then return {} end
    local data = utils.parse_json(f:read("*a") or "") f:close()
    return type(data) == "table" and data or {}
end
local function save_links(list)
    local f = io.open(links_store, "w")
    if f then f:write(utils.format_json(list)) f:close() end
end
local THUMB_DIR = mp.command_native({"expand-path", "~~/cache/thumbs"})
local TW, TH = 192, 108
local function yt_id(url)
    return url:match("[?&]v=([%w_%-]+)") or url:match("youtu%.be/([%w_%-]+)") or url:match("/shorts/([%w_%-]+)")
        or url:match("/live/([%w_%-]+)")
end
local function twitch_vod_id(url) return url:match("twitch%.tv/videos/(%d+)") end
local function thumb_path(url)
    local id = yt_id(url)
    if not id and twitch_vod_id(url) then id = "twv_" .. twitch_vod_id(url) end -- Twitch VOD (picture saved when listed)
    return id and utils.join_path(THUMB_DIR, id .. ".bgra") or nil
end
local thumb_busy = {}
local on_thumb_ready = nil -- set by the screen: redraw when a thumbnail arrives
-- download a picture once and turn it into a raw image mpv can draw (in the background)
-- square = a profile picture: drawn in the middle of a black 16:9 box
local AV = 96 -- profile pictures: 96x96
local function fetch_image(key, img_url, square, pw, ph)
    local out = utils.join_path(THUMB_DIR, key .. ".bgra")
    if thumb_busy[key] or utils.file_info(out) then return end
    thumb_busy[key] = true
    if not utils.file_info(THUMB_DIR) then
        mp.command_native({ name = "subprocess", playback_only = false, capture_stderr = true,
            args = { "cmd", "/c", "mkdir", (THUMB_DIR:gsub("/", "\\")) } })
    end
    local jpg = utils.join_path(THUMB_DIR, key .. ".img")
    -- (pictures with see-through edges, like round logos: mpv wants the colour pre-darkened where it's
    -- see-through, otherwise the edge shows a coloured fringe)
    local vf = square and ("scale=" .. AV .. ":" .. AV .. ",format=rgba,premultiply=inplace=1,format=bgra")
        or pw and ("lavfi=[scale=" .. pw .. ":" .. ph .. ":force_original_aspect_ratio=increase,crop=" .. pw .. ":" .. ph .. ",format=bgra]")
        or ("scale=" .. TW .. ":" .. TH .. ",format=bgra")
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true,
        args = { "C:\\Windows\\System32\\curl.exe", "-s", "-L", "-m", "15", "-o", jpg, img_url } },
        function(ok)
            if not ok then thumb_busy[key] = nil return end
            local want = square and AV * AV * 4 or pw and pw * ph * 4 or TW * TH * 4
            local function convert(filter, done)
                mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
                    args = { "mpv", "--no-config", "--msg-level=all=no", jpg, "--frames=1",
                        "--vf=" .. filter, "--of=rawvideo", "--ovc=rawvideo", "--o=" .. out .. ".part" } },
                    function()
                        local f = io.open(out .. ".part", "rb")
                        local size = f and f:seek("end") or 0
                        local corner = f and size > 0 and (f:seek("set", 3) and f:read(1)) or nil
                        if f then f:close() end
                        done(size, corner)
                    end)
            end
            local function finish(size)
                thumb_busy[key] = nil
                os.remove(jpg)
                -- only show it once it's complete (a half-written picture can crash the player)
                if size == want then os.rename(out .. ".part", out) else os.remove(out .. ".part") end
                if on_thumb_ready then on_thumb_ready() end
            end
            convert(vf, function(size, corner)
                -- a round logo (see-through corners, e.g. Hera's): zoom in past its outer rim and cut it as a clean circle
                if square and size == want and corner == "\0" then
                    os.remove(out .. ".part")
                    convert("lavfi=[crop=iw*0.84:ih*0.84,scale=" .. AV .. ":" .. AV .. ",format=rgba," ..
                        "geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)':a='if(lte(hypot(X-W/2+0.5,Y-H/2+0.5),W/2-0.5),alpha(X,Y),0)'," ..
                        "premultiply=inplace=1,format=bgra]", function(size2) finish(size2) end)
                else finish(size) end
            end)
        end)
end
local function make_thumb(url)
    local id = yt_id(url)
    if id then fetch_image(id, "https://i.ytimg.com/vi/" .. id .. "/mqdefault.jpg") end
end
-- streams: live = a preview of the stream (a new one every 5 minutes), offline = the channel's picture
local function stream_thumb(st)
    -- the channel's profile picture (instead of the TV icon)
    if not st.avatar then return nil end
    local key = "twa96c_" .. st.login
    fetch_image(key, st.avatar, true)
    return utils.join_path(THUMB_DIR, key .. ".bgra")
end
-- old stream previews: removed when the screen closes (ones still on screen can't be, they go next time)
local function clean_stream_previews()
    local now = math.floor(os.time() / 300)
    for _, f in ipairs(utils.readdir(THUMB_DIR, "files") or {}) do
        local b = f:match("^tw_.-_(%d+)%.bgra$")
        if b and tonumber(b) < now then os.remove(utils.join_path(THUMB_DIR, f)) end
    end
end

-- posters (and a backdrop for the big "Resume" card) from Trakt, looked up by title + year once
local trakt_o = { client_id = "", client_secret = "", min_minutes = 5, omdb_key = "" }
options.read_options(trakt_o, "trakt")
local ART_FILE = mp.command_native({ "expand-path", "~~/cache/posters.json" })
local art = {}
do
    local f = io.open(ART_FILE, "r")
    if f then art = utils.parse_json(f:read("*a") or "") or {} f:close() end
end
local art_busy = {}
local PW, PH = 240, 360   -- poster pictures (sharp even on a 1440p screen)
local BW, BH = 400, 225   -- backdrop pictures
local function hkey(t)
    local h1, h2 = 5381, 0
    for i = 1, #t do local b = t:byte(i) h1 = (h1 * 33 + b) % 4294967296 h2 = (h2 * 31 + b) % 1000000007 end
    return string.format("%08x%08x", h1, h2)
end
local function norm(t) return (t or ""):lower():gsub("&", "and"):gsub("[^%w]", "") end
local function urlenc(str)
    return (str:gsub("[^%w%-%._~ ]", function(c) return string.format("%%%02X", c:byte()) end):gsub(" ", "%%20"))
end
-- "Braveheart (1995)" -> "Braveheart", 1995; "Foundation SEASON 01 S01" -> "Foundation"
local function art_query(title)
    local t = title or ""
    local show = t:lower():match("season") or t:match("[Ss]%d%d") ~= nil
    -- season words first ("The Vampire Diaries (2009) Season 2"), then the year wherever it is
    t = t:gsub("%s+[Ss][Ee][Aa][Ss][Oo][Nn]%s*%d+.*$", ""):gsub("%s+[Ss]%d%d.*$", ""):gsub("%s+[Tt]rilogy.*$", "")
    local year = tonumber(t:match("%((%d%d%d%d)%)"))
    t = t:gsub("%s*%(%d%d%d%d%)", ""):gsub("%s+$", "")
    return t, year, show
end
-- returns the poster and backdrop picture files once they're ready (else nil; asks in the background)
local function art_for(title, kind_hint)
    local q, year, showish = art_query(title)
    if q == "" or trakt_o.client_id == "" then return nil end
    local key = norm(q) .. "|" .. (year or "")
    local a = art[key]
    if a == nil and not art_busy[key] then
        art_busy[key] = true
        local types = (kind_hint == "show" or showish) and "show,movie" or "movie,show"
        mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
            args = { "C:\\Windows\\System32\\curl.exe", "-s", "-m", "15",
                "https://api.trakt.tv/search/" .. types .. "?limit=8&extended=images&query=" .. urlenc(q),
                "-H", "Content-Type: application/json", "-H", "trakt-api-version: 2", "-H", "trakt-api-key: " .. trakt_o.client_id } },
            function(_, res)
                local list = res and res.stdout and utils.parse_json(res.stdout)
                local best, bs = nil, -1e9
                for i, r in ipairs(type(list) == "table" and list or {}) do
                    local t = r.movie or r.show
                    if t then
                        local sc = (norm(t.title) == norm(q)) and 100 or (norm(t.title):find(norm(q), 1, true) and 20 or 0)
                        if year and t.year then sc = sc + (t.year == year and 60 or (math.abs(t.year - year) == 1 and 30 or -40)) end
                        if r.type == (kind_hint or (showish and "show" or "movie")) then sc = sc + 10 end
                        sc = sc - i
                        if sc > bs then best, bs = t, sc end
                    end
                end
                local function first(x)
                    local u = type(x) == "table" and x[1] or x
                    if type(u) ~= "string" or u == "" then return nil end
                    return u:match("^https?://") and u or ("https://" .. u:gsub("^//", ""))
                end
                local entry = { p = "", f = "" }
                if best and bs >= 60 and best.images then
                    entry.p = first(best.images.poster) or ""
                    entry.f = first(best.images.fanart) or first(best.images.thumb) or ""
                    entry.y = best.year
                end
                art[key] = entry
                art_busy[key] = nil
                local f = io.open(ART_FILE, "w")
                if f then f:write(utils.format_json(art)) f:close() end
                if on_thumb_ready then on_thumb_ready() end
            end)
        return nil
    end
    if type(a) ~= "table" then return nil end
    local pf, ff
    if a.p ~= "" then
        local k = "pst2_" .. hkey(a.p)
        pf = utils.join_path(THUMB_DIR, k .. ".bgra")
        if not utils.file_info(pf) then fetch_image(k, a.p, false, PW, PH) pf = nil end
    end
    if a.f ~= "" then
        local k = "fan_" .. hkey(a.f)
        ff = utils.join_path(THUMB_DIR, k .. ".bgra")
        if not utils.file_info(ff) then fetch_image(k, a.f, false, BW, BH) ff = nil end
    end
    return pf, ff, a.y
end

local link_now, link_pos = nil, nil
mp.register_event("file-loaded", function()
    link_now, link_pos = nil, nil
    local path = mp.get_property("path", "")
    if not path:match("^https?://") then return end
    local dur = mp.get_property_number("duration")
    if not dur or dur <= 0 then return end -- live: not saved
    local entry = { url = path, title = mp.get_property("media-title") or path, duration = dur,
        uploader = mp.get_property("metadata/by-key/uploader") or mp.get_property("metadata/by-key/artist"),
        time = os.time(), pos = 0 }
    local list, new = load_links(), { entry }
    for _, it in ipairs(list) do
        if it.url ~= path and #new < MAX_LINKS then new[#new + 1] = it
        elseif it.url == path then entry.pos = it.pos or 0 end
    end
    save_links(new)
    link_now = path
    make_thumb(path)
end)
-- a link you finished last time starts from the beginning (decided before it loads, so there's
-- no jump to the end and back)
mp.add_hook("on_load", 50, function()
    local path = mp.get_property("path", "")
    if not path:match("^https?://") then return end
    for _, it in ipairs(load_links()) do
        if it.url == path and it.duration and it.pos and it.pos > it.duration - 30 then
            mp.set_property("file-local-options/start", "0")
        end
    end
end)
mp.observe_property("time-pos", "number", function(_, t) if link_now and t then link_pos = t end end)
mp.register_event("end-file", function()
    if not link_now or not link_pos then return end
    local list = load_links()
    for _, it in ipairs(list) do if it.url == link_now then it.pos = link_pos end end
    save_links(list)
    link_now = nil
end)

local function movie_name(path)
    local _, name = utils.split_path(path)
    name = name:gsub("%.[^%.]+$", "")
    local year = name:match("%f[%d]((19%d%d))%f[%D]") or name:match("%f[%d]((20%d%d))%f[%D]")
    -- everything after the year is release info ("Superbad 2007 Unrated" -> "Superbad")
    local ypos = year and name:find("%f[%d]" .. year .. "%f[%D]")
    local c = clean((ypos and ypos > 2) and name:sub(1, ypos - 1) or name)
    if c == "" then c = name end
    if year then
        c = c:gsub("%s*%(?" .. year .. "%)?%s*$", "")
        c = c .. " (" .. year .. ")"
    end
    return title_case(c)
end

local function open_menu()
    local items = {}
    for _, item in ipairs(load_list()) do
        if utils.file_info(item.file) and is_video(item.file) then
            table.insert(items, {
                title = episode_label(item.file) ~= "" and show_name(item.folder) or movie_name(item.file),
                hint = episode_label(item.file),
                value = { "loadfile", item.file, "replace" },
            })
        end
    end
    if #items == 0 then mp.osd_message("Nothing watched yet", 2) return end
    mp.commandv("script-message-to", "uosc", "open-menu",
        utils.format_json({ type = "continue-watching", title = "Continue watching", items = items }))
end

---------------------------------------------------------------- the Ctrl+Space screen
-- Full window, two halves: Streams (live / offline, game, title, viewers) | Continue watching.
-- Mouse or keys: arrows move, Enter opens, Esc closes.
local F = function(n) return math.floor(n + 0.5) end
local FONT = (function() -- custom: the whole player uses one font: osd-font in mpv.conf
    local f = mp.get_property("options/osd-font") or ""
    if f == "" or f == "sans-serif" then return "Verdana" end
    return f
end)()
local overlay = mp.create_osd_overlay("ass-events")
overlay.z = 3000
local screen = { open = false, col = 2, row = 1, cards = {}, streams = {}, shows = {}, hover = nil }
local ACC = "FFFFFF"
local function bgr(rgb) return rgb:sub(5, 6) .. rgb:sub(3, 4) .. rgb:sub(1, 2) end
mp.observe_property("user-data/accent", "native", function(_, rgb)
    if type(rgb) == "string" and #rgb == 6 then ACC = bgr(rgb) end
    if screen.open then screen.draw() end
end)

local function rrect(x1, y1, x2, y2, r)
    x1, y1, x2, y2 = F(x1), F(y1), F(x2), F(y2)
    r = math.floor(math.min(r, (x2 - x1) / 2, (y2 - y1) / 2))
    local k = F(r * 0.4477)
    return string.format("m %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d",
        x1 + r, y1, x2 - r, y1, x2 - k, y1, x2, y1 + k, x2, y1 + r, x2, y2 - r, x2, y2 - k, x2 - k, y2, x2 - r, y2,
        x1 + r, y2, x1 + k, y2, x1, y2 - k, x1, y2 - r, x1, y1 + r, x1, y1 + k, x1 + k, y1, x1 + r, y1)
end
local function fill(path, col, a) return string.format("{\\an7\\pos(0,0)\\blur0.5\\shad0\\bord0\\1c&H%s&\\1a&H%s&\\p1}%s{\\p0}", col, a, path) end
local function edge(path, col, a, b) return string.format("{\\an7\\pos(0,0)\\blur0.5\\shad0\\bord%.1f\\1a&HFF&\\3c&H%s&\\3a&H%s&\\p1}%s{\\p0}", b, col, a, path) end
local function esc(t) return (tostring(t):gsub("\\", "\\\\"):gsub("{", "\\{"):gsub("}", "\\}"):gsub("\n", " ")) end
-- Georgian letters (U+10A0-10FF) aren't in the player font: such text uses Segoe UI, which has them
local function has_georgian(t) return t:find("\225\130[\160-\191]") or t:find("\225\131[\128-\191]") end
local function text(x, y, an, t, fs, col, a, bold)
    t = tostring(t)
    return string.format("{\\an%d\\pos(%d,%d)\\fn%s\\b%d\\fs%d\\bord0\\shad0\\1c&H%s&\\1a&H%s&}%s", an, F(x), F(y),
        has_georgian(t) and "Sylfaen" or FONT, bold and 1 or 0, F(fs), col, a or "00", esc(t))
end
local function icon(x, y, name, fs, col, a)
    return string.format("{\\an5\\pos(%d,%d)\\fnMaterialIconsRound-Regular\\fs%d\\bord0\\shad0\\1c&H%s&\\1a&H%s&}%s", F(x), F(y), F(fs), col, a or "00", name)
end
-- text widths measured by mpv itself (exact for the font in use), remembered
local meas = mp.create_osd_overlay("ass-events")
meas.compute_bounds, meas.hidden = true, true
local wcache, wn = {}, 0
local function text_w(t, fs, bold)
    t = tostring(t or "")
    if t == "" then return 0 end
    local key = t .. "@" .. F(fs) .. (bold and "b" or "")
    if wcache[key] then return wcache[key] end
    local w, h = mp.get_osd_size()
    if not w or w <= 0 then w, h = 1920, 1080 end
    meas.res_x, meas.res_y = w, h
    local gf = (t:find("\225\130[\160-\191]") or t:find("\225\131[\128-\191]")) and "Sylfaen" or FONT
    meas.data = string.format("{\\an7\\pos(0,0)\\fn%s\\b%d\\fs%d\\bord0\\shad0}%s", gf, bold and 1 or 0, F(fs), esc(t))
    local r = meas:update()
    local res = (r and r.x0 and r.x1 and r.x1 > r.x0) and (r.x1 - r.x0) or (#t * fs * 0.56)
    wn = wn + 1
    if wn > 3000 then wcache, wn = {}, 0 end
    wcache[key] = res
    return res
end
-- cut a text to fit a width (only when it really doesn't fit; titles are bold, so measured bold)
local function fit(t, width, fs)
    t = tostring(t or "")
    if text_w(t, fs, true) <= width then return t end
    local chars = {}
    for ch in t:gmatch("[%z\1-\127\194-\244][\128-\191]*") do chars[#chars + 1] = ch end
    local lo, hi = 0, #chars - 1
    while lo < hi do
        local mid = math.floor((lo + hi + 1) / 2)
        local cand = table.concat(chars, "", 1, mid):gsub("%s+$", ""):gsub("%s*·$", "") .. "…"
        if text_w(cand, fs, true) <= width then lo = mid else hi = mid - 1 end
    end
    return (table.concat(chars, "", 1, lo):gsub("%s+$", ""):gsub("%s*·$", "")) .. "…"
end
-- make a text smaller (down to 78%) before ever cutting it; returns the text and its size
local function shrink(t, width, fs)
    t = tostring(t or "")
    local f = fs
    while f > fs * 0.78 and text_w(t, f, true) > width do f = f - math.max(1, fs * 0.04) end
    if text_w(t, f, true) <= width then return t, f end
    return fit(t, width, f), f
end
-- split a title over two lines at a space (for the big card), the second cut only if it must be
local function two_lines(t, width, fs)
    if text_w(t, fs, true) <= width then return { t } end
    local words = {}
    for wd in t:gmatch("%S+") do words[#words + 1] = wd end
    local first = ""
    local i = 1
    while i <= #words do
        local try = first == "" and words[i] or (first .. " " .. words[i])
        if text_w(try, fs, true) > width and first ~= "" then break end
        first = try
        i = i + 1
    end
    local rest = table.concat(words, " ", i)
    if rest == "" then return { fit(first, width, fs) } end
    return { first, fit(rest, width, fs) }
end
local function viewers(n)
    if not n then return "" end
    if n >= 1000 then return string.format("%.1fK", n / 1000):gsub("%.0K", "K") end
    return tostring(n)
end

-- live status of every channel, one request to Twitch
local function check_streams()
    local names = {}
    for n in opts.streams:gmatch("[^,%s]+") do names[#names + 1] = n:lower() end
    screen.streams = {}
    local q = {}
    for i, n in ipairs(names) do
        screen.streams[i] = { login = n, name = n, state = "checking" }
        q[#q + 1] = string.format('u%d:user(login:\\"%s\\"){displayName profileImageURL(width:150) stream{title viewersCount game{name}}}', i, n)
    end
    if #names == 0 then return end
    local body = '{"query":"{' .. table.concat(q, " ") .. '}"}'
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { "curl.exe", "-s", "-m", "6", "-H", "Client-Id: kimne78kx3ncx6brgo4mv6wki5h1ko", "-H", "Content-Type: application/json",
            "--data-binary", body, "https://gql.twitch.tv/gql" } },
        function(_, r)
            local data = r and r.stdout and utils.parse_json(r.stdout)
            data = data and data.data
            for i, st in ipairs(screen.streams) do
                local u = data and data["u" .. i]
                if not data then st.state = "unknown"
                elseif not u then st.state = "missing"
                else
                    st.name = u.displayName or st.login
                    st.avatar = u.profileImageURL
                    if u.stream then
                        st.state, st.title, st.viewers = "live", u.stream.title, u.stream.viewersCount
                        st.game = u.stream.game and u.stream.game.name
                    else st.state = "offline" end
                end
            end
            for _, st in ipairs(screen.streams) do st.avatar_file = stream_thumb(st) end
            if screen.open then screen.draw() end
            -- second, separate request: past broadcasts (shown when you right-click a channel; if it fails, live status is unaffected)
            local vq, who = {}, {}
            for _, st in ipairs(screen.streams) do
                if st.state == "offline" or st.state == "live" then
                    who[#who + 1] = st
                    vq[#vq + 1] = string.format('v%d:user(login:\\"%s\\"){videos(first:3,type:ARCHIVE,sort:TIME){edges{node{id title lengthSeconds createdAt previewThumbnailURL(width:320,height:180) game{name}}}}}', #who, st.login)
                end
            end
            if #vq == 0 then return end
            mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
                args = { "curl.exe", "-s", "-m", "8", "-H", "Client-Id: kimne78kx3ncx6brgo4mv6wki5h1ko", "-H", "Content-Type: application/json",
                    "--data-binary", '{"query":"{' .. table.concat(vq, " ") .. '}"}', "https://gql.twitch.tv/gql" } },
                function(_, r2)
                    local d2 = r2 and r2.stdout and utils.parse_json(r2.stdout)
                    d2 = type(d2) == "table" and d2.data
                    if type(d2) ~= "table" then return end
                    for i, st in ipairs(who) do
                        local u = d2["v" .. i]
                        st.vods = {}
                        local edges = type(u) == "table" and type(u.videos) == "table" and u.videos.edges or {}
                        for _, e in ipairs(type(edges) == "table" and edges or {}) do
                            local v = type(e) == "table" and e.node
                            if type(v) == "table" and v.id then
                                local key = "twv_" .. v.id
                                if type(v.previewThumbnailURL) == "string" and not v.previewThumbnailURL:match("404_processing") then
                                    fetch_image(key, v.previewThumbnailURL)
                                end
                                st.vods[#st.vods + 1] = { id = v.id, title = v.title, len = tonumber(v.lengthSeconds),
                                    created = v.createdAt, game = type(v.game) == "table" and v.game.name or nil,
                                    thumb = utils.join_path(THUMB_DIR, key .. ".bgra") }
                            end
                        end
                    end
                    if screen.open then screen.draw() end
                end)
        end)
end

local function collect_shows()
    screen.shows = {}
    local seen = {}
    for _, item in ipairs(load_list()) do
        local ep = item.file and episode_label(item.file) or ""
        local sk = ep ~= "" and episode_show(item.file):lower():gsub("[^%w]", "") or nil
        if sk and seen[sk] then -- same show from another season/folder: only the newest one
        elseif utils.file_info(item.file) and is_video(item.file) then
            if sk then seen[sk] = true end
            table.insert(screen.shows, { title = ep ~= "" and episode_show(item.file) or movie_name(item.file),
                sub = ep ~= "" and ep or "Movie", movie = ep == "", file = item.file, pos = item.pos, dur = item.dur })
        end
    end
end

local function fmt_len(t)
    t = math.floor(t or 0)
    local h, m, sec = math.floor(t / 3600), math.floor(t / 60) % 60, t % 60
    return h > 0 and string.format("%d:%02d:%02d", h, m, sec) or string.format("%d:%02d", m, sec)
end
-- "2026-12-19T18:01:02Z" -> "2 days ago"
function iso_ago(iso)
    local y, mo, d, h, mi, se = (iso or ""):match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
    if not y then return nil end
    local now = os.time()
    local utc_off = os.difftime(now, os.time(os.date("!*t", now)))
    local t = os.time({ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = tonumber(h), min = tonumber(mi), sec = tonumber(se) }) + utc_off
    local diff = math.max(0, now - t)
    if diff < 3600 then return math.max(1, math.floor(diff / 60)) .. " min ago" end
    if diff < 86400 then local n = math.floor(diff / 3600) return n .. (n == 1 and " hour ago" or " hours ago") end
    local n = math.floor(diff / 86400)
    if n < 30 then return n == 1 and "Yesterday" or (n .. " days ago") end
    return os.date("%b %d", t)
end
local function collect_links()
    screen.links = {}
    for _, it in ipairs(load_links()) do
        -- Twitch VODs are listed under their channel (right-click it), not here; they stay saved
        -- only so the "NN% watched" there keeps working
        if twitch_vod_id(it.url) then goto continue end
        local site = it.url:match("^https?://([^/]+)") or ""
        site = site:gsub("^www%.", ""):gsub("^m%.", "")
        if site:match("youtu") then site = "YouTube" elseif site:match("twitch") then site = "Twitch" end
        local parts = { it.uploader or site }
        if it.duration then
            local pct = it.pos and it.duration > 0 and math.floor(it.pos / it.duration * 100) or 0
            parts[#parts + 1] = fmt_len(it.duration) .. (pct >= 95 and "  ·  Watched" or pct >= 2 and ("  ·  " .. pct .. "% watched") or "")
        end
        local tp = thumb_path(it.url)
        if tp and not utils.file_info(tp) then make_thumb(it.url) end
        screen.links[#screen.links + 1] = { link = true, yt = site == "YouTube", url = it.url, title = it.title or it.url,
            sub = table.concat(parts, "  ·  "), thumb = tp }
        ::continue::
    end
end

-- add a link to the list without playing it; title/length/channel are looked up in the background
local function add_link(url)
    local list, new, found = load_links(), {}, nil
    for _, it in ipairs(list) do
        if it.url == url then found = it else new[#new + 1] = it end
    end
    local entry = found or { url = url, title = url, time = os.time(), pos = 0 }
    entry.time = os.time()
    table.insert(new, 1, entry)
    save_links(new)
    make_thumb(url)
    if found and found.duration then return end
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { "yt-dlp", "--no-warnings", "--skip-download", "--no-playlist",
            "--print", "%(title)s", "--print", "%(duration)s", "--print", "%(uploader)s", url } },
        function(ok, res)
            local out = ok and res and res.stdout or ""
            local t, d, u = out:match("^([^\r\n]*)\r?\n([^\r\n]*)\r?\n([^\r\n]*)")
            if not t or t == "" then return end
            local l2 = load_links()
            for _, it in ipairs(l2) do
                if it.url == url then
                    it.title = t
                    it.duration = tonumber(d)
                    if u and u ~= "" and u ~= "NA" then it.uploader = u end
                end
            end
            save_links(l2)
            if screen.open then collect_links() screen.draw() end
        end)
end
local function remove_link(url)
    local list, new = load_links(), {}
    for _, l in ipairs(list) do if l.url ~= url then new[#new + 1] = l end end
    save_links(new)
end

---------------------------------------------------------------- library (third column)
local SKIP_DIRS = { ["$recycle.bin"] = true, ["system volume information"] = true, screens = true,
    subs = true, subtitles = true, sample = true, samples = true, extras = true, featurettes = true }
local function has_video(dir, depth)
    for _, f in ipairs(utils.readdir(dir, "files") or {}) do if is_video(f) then return true end end
    if depth > 0 then
        for _, d in ipairs(utils.readdir(dir, "dirs") or {}) do
            if not SKIP_DIRS[d:lower()] and has_video(utils.join_path(dir, d), depth - 1) then return true end
        end
    end
    return false
end
local function natural(a, b)
    local function pad(t) return t:lower():gsub("%d+", function(n) return ("%012d"):format(tonumber(n)) end) end
    return pad(a) < pad(b)
end
local function file_entry(path)
    local _, name = utils.split_path(path)
    local ep = episode_label(path)
    if ep ~= "" then
        return { kind = "file", path = path, title = episode_show(path), sub = ep, movie = false }
    end
    return { kind = "file", path = path, title = movie_name(path), sub = "Movie", movie = true }
end
local function load_library()
    local dir = screen.lib_dir or opts.library
    local list = {}
    if screen.lib_dir and screen.lib_dir ~= opts.library then
        list[1] = { kind = "up", title = "Back", sub = "" }
    end
    local dirs = utils.readdir(dir, "dirs") or {}
    table.sort(dirs, natural)
    for _, d in ipairs(dirs) do
        local full = utils.join_path(dir, d)
        if not SKIP_DIRS[d:lower()] and has_video(full, 2) then
            list[#list + 1] = { kind = "dir", path = full, title = show_name(full), sub = "Folder" }
        end
    end
    local files = utils.readdir(dir, "files") or {}
    table.sort(files, natural)
    for _, f in ipairs(files) do
        if is_video(f) then list[#list + 1] = file_entry(utils.join_path(dir, f)) end
    end
    screen.lib = list
end

---------------------------------------------------------------- search (whole library)
-- type anywhere on the screen (or click the search box): the third column shows every video
-- in the library (folders included) whose name has all the typed words
local search_index
local function build_index()
    search_index = {}
    local function walk(dir, depth, parent)
        for _, f in ipairs(utils.readdir(dir, "files") or {}) do
            if is_video(f) then
                local e = file_entry(utils.join_path(dir, f))
                e.hay = (f .. " " .. (parent or "") .. " " .. e.title):lower():gsub("[%._%-]", " ")
                if parent then e.sub = (e.sub ~= "" and e.sub .. "  ·  " or "") .. parent end
                search_index[#search_index + 1] = e
            end
        end
        if depth > 0 then
            for _, d in ipairs(utils.readdir(dir, "dirs") or {}) do
                if not SKIP_DIRS[d:lower()] then
                    local full = utils.join_path(dir, d)
                    local nm = clean(d)
                    nm = nm ~= "" and nm or d
                    if has_video(full, 2) then
                        search_index[#search_index + 1] = { kind = "dir", path = full, title = title_case(nm),
                            sub = parent and ("Folder  ·  " .. parent) or "Folder", hay = (d .. " " .. nm):lower():gsub("[%._%-]", " ") }
                    end
                    walk(full, depth - 1, nm)
                end
            end
        end
    end
    walk(opts.library, 3, nil)
end
-- Twitch: the search also looks up channels as you type (live ones first). Your own channels
-- that match come first; then Twitch's suggestions.
local twitch_timer, twitch_seq = nil, 0
local function gql(body, cb)
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { "curl.exe", "-s", "-m", "6", "-H", "Client-Id: kimne78kx3ncx6brgo4mv6wki5h1ko", "-H", "Content-Type: application/json",
            "--data-binary", body, "https://gql.twitch.tv/gql" } },
        function(_, r) cb(r and r.stdout and utils.parse_json(r.stdout)) end)
end
local function twitch_search(q)
    twitch_seq = twitch_seq + 1
    local seq = twitch_seq
    local mine = {}
    local ql = q:lower()
    for _, st in ipairs(screen.streams or {}) do
        if st.login:find(ql, 1, true) or (st.name or ""):lower():find(ql, 1, true) then mine[#mine + 1] = st end
    end
    screen.twitch = mine
    screen.twitch_busy = true
    if twitch_timer then twitch_timer:kill() end
    local term = q:gsub('[\\"]', ""):gsub("^%s+", ""):gsub("%s+$", "")
    if term == "" then screen.twitch_busy = false return end
    -- (wait until typing pauses for a moment)
    twitch_timer = mp.add_timeout(0.35, function()
        local fields = 'login displayName profileImageURL(width:150) stream{title viewersCount game{name}}'
        local login = term:lower():gsub("[^%w_]", "")
        -- two separate requests: an exact channel-name match, and Twitch's channel search
        local q_user = '{"query":"{u:user(login:\\"' .. (login ~= "" and login or "x") .. '\\"){' .. fields .. '}}"}'
        local q_search = '{"query":"{s:searchFor(userQuery:\\"' .. term .. '\\",platform:\\"web\\",target:{index:CHANNEL,limit:8}){channels{edges{item{...on User{' ..
            fields .. '}}}}}}"}'
        local users, seen = {}, {}
        for _, st in ipairs(mine) do seen[st.login] = true end
        local function add(u)
            if type(u) ~= "table" or type(u.login) ~= "string" or seen[u.login:lower()] then return end
            seen[u.login:lower()] = true
            local e = { login = u.login:lower(), name = u.displayName or u.login, state = "offline", found = true,
                avatar = type(u.profileImageURL) == "string" and u.profileImageURL or nil }
            if type(u.stream) == "table" then
                e.state, e.title, e.viewers = "live", u.stream.title, u.stream.viewersCount
                e.game = type(u.stream.game) == "table" and u.stream.game.name or nil
            end
            e.avatar_file = stream_thumb(e)

            users[#users + 1] = e
        end
        local function show(done)
            if seq ~= twitch_seq or not screen.open then return end
            -- live channels before offline ones (keeping the order otherwise)
            local live, off = {}, {}
            for _, e in ipairs(users) do if e.state == "live" then live[#live + 1] = e else off[#off + 1] = e end end
            local out = {}
            for _, e in ipairs(mine) do out[#out + 1] = e end
            for _, e in ipairs(live) do out[#out + 1] = e end
            for _, e in ipairs(off) do out[#out + 1] = e end
            screen.twitch, screen.twitch_busy = out, not done
            screen.draw()
        end
        gql(q_user, function(res)
            if seq ~= twitch_seq then return end
            add(res and res.data and res.data.u)
            show(false)
            gql(q_search, function(res2)
                if seq ~= twitch_seq then return end
                local s2 = res2 and res2.data and res2.data.s
                for _, ed in ipairs(s2 and s2.channels and s2.channels.edges or {}) do add(ed.item) end
                show(true)
            end)
        end)
    end)
end

local function run_search()
    if not search_index then build_index() end
    local words = {}
    for wd in screen.query:lower():gmatch("%S+") do words[#words + 1] = wd end
    local hits = {}
    for _, e in ipairs(search_index) do
        local ok = #words > 0
        for _, wd in ipairs(words) do if not e.hay:find(wd, 1, true) then ok = false break end end
        if ok then hits[#hits + 1] = e end
    end
    -- matching folders first; videos inside a matching folder are left out (open the folder instead)
    local out, dirs = {}, {}
    for _, e in ipairs(hits) do
        if e.kind == "dir" then
            local inside = false
            for _, d in ipairs(dirs) do if e.path:sub(1, #d + 1):lower() == (d .. "/"):lower() or e.path:sub(1, #d + 1):lower() == (d .. "\\"):lower() then inside = true break end end
            if not inside then out[#out + 1] = e dirs[#dirs + 1] = e.path end
        end
    end
    for _, e in ipairs(hits) do
        if e.kind ~= "dir" then
            local inside = false
            for _, d in ipairs(dirs) do if e.path:sub(1, #d):lower() == d:lower() then inside = true break end end
            if not inside then out[#out + 1] = e end
        end
    end
    screen.results = out
    screen.off[3] = 0
    if screen.col == 3 or #out > 0 then screen.col, screen.row = 3, 1 end
end

local function column(c)
    if c == 3 and screen.query and screen.query ~= "" then return screen.results or {} end
    if c == 1 and screen.tq and screen.tq ~= "" then return screen.twitch or {} end
    if c == 1 then
        local out = {}
        -- how far into each VOD you got (from the saved links)
        local progress = {}
        for _, l in ipairs(load_links()) do
            if l.duration and l.duration > 0 then progress[l.url] = math.floor((l.pos or 0) / l.duration * 100) end
        end
        for _, it in ipairs(screen.streams or {}) do
            out[#out + 1] = it
            if it.show_vods then -- opened with a right-click on the channel
                if not it.vods then
                    out[#out + 1] = { kind = "hint", title = "Loading past broadcasts…" }
                elseif #it.vods == 0 then
                    out[#out + 1] = { kind = "hint", title = "No past broadcasts" }
                end
                for _, v in ipairs(it.vods or {}) do
                    local url = "https://www.twitch.tv/videos/" .. v.id
                    local parts = { "VOD" }
                    if v.len then parts[#parts + 1] = fmt_len(v.len) end
                    local ago = iso_ago(v.created)
                    if ago then parts[#parts + 1] = ago end
                    if v.game then parts[#parts + 1] = v.game end
                    local pct = progress[url]
                    if pct and pct >= 95 then parts[#parts + 1] = "Watched"
                    elseif pct and pct >= 2 then parts[#parts + 1] = pct .. "% watched" end
                    out[#out + 1] = { vod = true, url = url, title = v.title or "Past broadcast", sub = table.concat(parts, "  ·  "),
                        thumb = v.thumb, indent = true }
                end
            end
        end
        out[#out + 1] = { kind = "head", title = "Links", icon = "link" }
        if #(screen.links or {}) == 0 then
            out[#out + 1] = { kind = "hint", title = "Copy a link, then press Ctrl+V here" }
        end
        for _, it in ipairs(screen.links or {}) do out[#out + 1] = it end
        return out
    end
    return c == 2 and screen.shows or screen.lib or {}
end
screen.off = { 0, 0, 0 }
screen.search_box = nil
local layout = {}

-- what a library folder holds: a series (episodes / season folders), one movie, or a collection
-- of several movies. Looked at once per folder, then remembered.
local dir_types = {}
function classify_dir(path)
    local c = dir_types[path]
    if c then return c[1], c[2] end
    local videos, eps, seasons, movie_dirs = 0, 0, {}, 0
    local snums = {}
    local function walk(dir, depth)
        for _, f in ipairs(utils.readdir(dir, "files") or {}) do
            local lf = f:lower()
            if is_video(f) and not lf:match("sample") and not lf:match("trailer") then
                videos = videos + 1
                local ep = episode_label(f)
                if ep ~= "" then
                    eps = eps + 1
                    local sn = ep:match("^S(%d+)")
                    if sn then snums[tonumber(sn)] = true end
                end
            end
        end
        if depth > 0 then
            for _, d in ipairs(utils.readdir(dir, "dirs") or {}) do
                local ld = d:lower()
                if not SKIP_DIRS[ld] then
                    local sn = ld:match("^season%s*(%d+)") or ld:match("^s(%d+)$") or ld:match("[%s%.]s(%d%d)$")
                    if sn then seasons[#seasons + 1] = d snums[tonumber(sn)] = true end
                    local before = videos
                    walk(utils.join_path(dir, d), depth - 1)
                    if videos > before and not sn then movie_dirs = movie_dirs + 1 end
                end
            end
        end
    end
    walk(path, 2)
    local nseasons = 0
    for _ in pairs(snums) do nseasons = nseasons + 1 end
    local t, detail
    if eps >= 2 or #seasons >= 1 then
        t = "series"
        local parts = {}
        if nseasons > 1 then parts[#parts + 1] = nseasons .. " seasons" elseif nseasons == 1 then parts[#parts + 1] = "Season " .. (next(snums)) end
        if eps > 0 then parts[#parts + 1] = eps .. " eps" end
        detail = table.concat(parts, " · ")
    elseif videos == 1 then
        t = "movie"
    elseif videos > 1 then
        t = "collection"
        detail = videos .. " movies"
    else
        t, detail = "folder", nil
    end
    -- (a single movie keeps its year from the folder name)
    if t == "movie" then
        local _, name = utils.split_path((path:gsub("[\\/]+$", "")))
        detail = name:match("%((%d%d%d%d)%)") or name:match("%f[%d]((19%d%d))%f[%D]") or name:match("%f[%d]((20%d%d))%f[%D]")
    end
    dir_types[path] = { t, detail }
    return t, detail
end

-- ---------------------------------------------------------------- layout
-- [ search                              ] [ Streams rail ]
-- [ big Resume card                     ] [ live / offline]
-- Continue Watching: a row of posters     [ Links        ]
-- Library: a grid of posters (scrolls)    [              ]
local OV_IDS = {}
for i = 1, 63 do if i ~= 42 then OV_IDS[#OV_IDS + 1] = i end end -- (42 belongs to the seek-bar previews)
local function first_rail_row()
    local l = column(1)
    for i, it in ipairs(l) do if it.kind ~= "head" and it.kind ~= "hint" then return i end end
    return 1
end

function screen.draw()
    local w, h = mp.get_osd_size()
    if not w or w <= 0 then return end
    overlay.res_x, overlay.res_y = w, h
    local k = math.min(w / 1920, h / 1080)
    local o = {}
    local function add(s) o[#o + 1] = s end
    add(fill(rrect(0, 0, w, h, 0), "080809", "00"))
    screen.cards, screen.thumbs, screen.xbtns, screen.libbtns, screen.sbars, screen.addbtn = {}, {}, {}, {}, {}, nil
    local mx = 56 * k
    local railw = 470 * k
    local rx1, rx2 = w - mx - railw, w - mx
    local mainx1, mainx2 = mx + 30 * k, rx1 - 110 * k -- (room for the < > buttons on both sides)
    local mw = mainx2 - mainx1
    local searching = screen.query ~= nil and screen.query ~= ""
    layout = { mx = mx, rx1 = rx1, mainx2 = mainx2 }

    -- glow around the selected thing, in the player colour
    local function glow(path)
        add(string.format("{\\an7\\pos(0,0)\\blur%.1f\\shad0\\bord%.1f\\1a&HFF&\\3c&H%s&\\3a&H70&\\p1}%s{\\p0}", 9 * k, 5 * k, ACC, path))
    end

    ---------------- search box
    local by1, bh = 20 * k, 56 * k
    do
        local q = screen.query
        local active = q ~= nil
        local bp = rrect(mainx1, by1, mainx2, by1 + bh, bh / 2)
        add(fill(bp, active and "1C1A1E" or "121114", "00"))
        add(edge(bp, active and ACC or "FFFFFF", active and "00" or "C8", active and 2 * k or 1 * k))
        add(icon(mainx1 + 30 * k, by1 + bh / 2, "search", 28 * k, active and ACC or "FFFFFF", active and "00" or "60"))
        if screen.all and q and q ~= "" then
            local tw_ = math.min(text_w(q, 23 * k), mw - 100 * k)
            add(fill(rrect(mainx1 + 54 * k, by1 + bh / 2 - 15 * k, mainx1 + 60 * k + tw_, by1 + bh / 2 + 15 * k, 4 * k), ACC, "70"))
        end
        local shown = (q and q ~= "") and q or "Search your movies, shows and Twitch"
        add(text(mainx1 + 58 * k, by1 + bh / 2, 4, fit(shown, mw - 100 * k, 25 * k) .. ((active and screen.blink ~= false) and "|" or ""),
            25 * k, "FFFFFF", (q and q ~= "") and "00" or "78"))
        screen.boxes = { lib = { x1 = mainx1, y1 = by1, x2 = mainx2, y2 = by1 + bh } }
    end

    ---------------- poster tile (Continue Watching row and the library grid)
    local PWs, PHs = 164 * k, 246 * k
    -- what each poster is, at a glance: MOVIE (gold), SERIES (teal, "2 seasons"), EPISODE (teal, "S01 E03"),
    -- COLLECTION (white, a stack of cards, "3 movies")
    local TYPE = {
        movie = { "MOVIE", "3FB8F5" }, series = { "SERIES", "E1D04D" }, episode = { "EPISODE", "E1D04D" },
        collection = { "COLLECTION", "F0E6FF" }, folder = { "FOLDER", "B0B0B0" },
    }
    local function tile(c, r, it, x, y)
        local sel = screen.col == c and screen.row == r
        local ty_, detail = nil, nil
        if c == 2 then
            ty_ = it.movie and "movie" or "episode"
        elseif it.kind == "dir" then
            ty_, detail = classify_dir(it.path)
        elseif it.kind == "file" then
            ty_ = it.movie and "movie" or "episode"
        end
        local hint = (ty_ == "movie") and "movie" or ((ty_ == "series" or ty_ == "episode") and "show" or nil)
        local poster
        if it.kind ~= "up" then poster = art_for(it.title, hint) end
        local frame = rrect(x, y, x + PWs, y + PHs, 8 * k)
        local tcol = ty_ and TYPE[ty_][2] or "FFFFFF"
        if ty_ == "collection" or ty_ == "folder" then
            -- a stack of cards behind it
            for i = 2, 1, -1 do
                local o_ = i * 7 * k
                local sp = rrect(x + o_, y - o_, x + PWs + o_, y + PHs - o_, 8 * k)
                add(fill(sp, i == 2 and "2A2830" or "34313B", "00"))
                add(edge(sp, "FFFFFF", "C0", 1 * k))
            end
        end
        if sel then glow(frame) end
        if poster then
            screen.thumbs[#screen.thumbs + 1] = { file = poster, x = F(x), y = F(y), w = F(PWs), h = F(PHs), sw = PW, sh = PH }
        else
            add(fill(frame, "1E1C21", "00"))
            add(icon(x + PWs / 2, y + PHs / 2, it.kind == "up" and "arrow_back"
                or (ty_ == "collection" or ty_ == "folder") and "folder_copy" or ty_ == "series" and "live_tv"
                or ty_ == "episode" and "tv" or "movie", 46 * k, ty_ and tcol or ACC, "30"))
        end
        -- the frame in the type's colour (the player colour when selected)
        add(edge(frame, sel and ACC or tcol, sel and "00" or (ty_ and "50" or "D8"), sel and 3 * k or 2 * k))
        local ty = y + PHs + 10 * k
        if c == 2 and it.pos and it.dur and it.dur > 0 then
            local frac = math.max(0, math.min(1, it.pos / it.dur))
            if frac > 0.01 and frac < 0.97 then
                add(fill(rrect(x, y + PHs + 6 * k, x + PWs, y + PHs + 10 * k, 2 * k), "FFFFFF", "C8"))
                add(fill(rrect(x, y + PHs + 6 * k, x + math.max(4 * k, PWs * frac), y + PHs + 10 * k, 2 * k), ACC, "00"))
            end
            ty = y + PHs + 16 * k
        end
        local tname = (it.title or ""):gsub("%s*%(%d%d%d%d%)%s*$", "")
        if ty_ == "series" then
            tname = tname:gsub("%s+[Ss][Ee][Aa][Ss][Oo][Nn]%s*%d+.*$", ""):gsub("%s+[Ss]%d%d?$", ""):gsub("%s+[Ss]%d%d?%s.*$", "")
        end
        local year = (it.title or ""):match("%((%d%d%d%d)%)%s*$")
        local t1, f1 = shrink(tname, PWs + 18 * k, 24 * k)
        add(text(x + PWs / 2, ty, 8, t1, f1, "FFFFFF", sel and "00" or "18", true))
        -- second line: coloured type tag, then year / seasons / episode / count
        local rest
        if it.kind == "up" then rest = "Back"
        elseif ty_ == "episode" then rest = (it.sub and it.sub ~= "" and it.sub ~= "Movie") and it.sub or nil
        elseif ty_ == "series" or ty_ == "collection" or ty_ == "folder" then rest = detail
        else rest = year or detail end
        local sy = ty + 29 * k
        if ty_ then
            local tag = TYPE[ty_][1]
            local f2 = 16 * k
            local restf = 18 * k
            local tw_ = text_w(tag, f2, true)
            local rw = rest and text_w(" · " .. rest, restf) or 0
            local room = PWs + 18 * k
            if tw_ + rw > room and rest then
                local r2, rf = shrink(" · " .. rest, room - tw_, restf)
                rest, restf, rw = r2, rf, text_w(r2, rf)
            elseif rest then rest = " · " .. rest end
            local sx = x + PWs / 2 - (tw_ + (rest and rw or 0)) / 2
            add(text(sx, sy, 7, tag, f2, tcol, "00", true))
            if rest then add(text(sx + tw_, sy + 1 * k, 7, rest, restf, "FFFFFF", "70")) end
        elseif rest then
            local s2, f2 = shrink(rest, PWs + 18 * k, 19 * k)
            add(text(x + PWs / 2, sy, 8, s2, f2, "FFFFFF", "70"))
        end
        screen.cards[#screen.cards + 1] = { c = c, r = r, x1 = x, y1 = y, x2 = x + PWs, y2 = ty + 50 * k }
    end
    local g = 26 * k
    local ncols = math.max(1, math.floor((mw + g) / (PWs + g)))
    -- spread the posters so the row fills the width exactly
    local step = (mw - PWs) / math.max(1, ncols - 1)
    if ncols == 1 then step = 0 end
    layout.lib_cols = ncols

    local y = by1 + bh + 22 * k
    local shows = screen.shows or {}
    layout.cw_arrows = nil
    if not searching then
        ---------------- big Resume card
        local hh = 176 * k
        local it = shows[1]
        if it then
            local x1, y1, x2, y2 = mainx1, y, mainx2, y + hh
            local sel = screen.col == 2 and screen.row == 1
            local path = rrect(x1, y1, x2, y2, 18 * k)
            if sel then glow(path) end
            add(fill(path, sel and "1E1C20" or "121114", "00"))
            add(edge(path, sel and ACC or "FFFFFF", sel and "00" or "E4", sel and 2.2 * k or 1 * k))
            local poster, backdrop, pyear = art_for(it.title, it.movie and "movie" or "show")
            local ih = F(hh - 24 * k)
            local iw = F(ih * 16 / 9)
            local ix, iy = F(x1 + 12 * k), F(y1 + 12 * k)
            if backdrop then
                screen.thumbs[#screen.thumbs + 1] = { file = backdrop, x = ix, y = iy, w = iw, h = ih, sw = BW, sh = BH }
            elseif poster then
                local pw_ = F(ih * 2 / 3)
                screen.thumbs[#screen.thumbs + 1] = { file = poster, x = F(ix + (iw - pw_) / 2), y = iy, w = pw_, h = ih, sw = PW, sh = PH }
            else
                add(fill(rrect(ix, iy, ix + iw, iy + ih, 10 * k), "1E1C21", "00"))
                add(icon(ix + iw / 2, iy + ih / 2, it.movie and "movie" or "tv", 64 * k, ACC, "30"))
            end
            -- the Resume button sits at the right end, the text between
            local frac, left_txt
            if it.pos and it.dur and it.dur > 0 then
                frac = math.max(0, math.min(1, it.pos / it.dur))
                local left = math.max(0, it.dur - it.pos)
                local hh_, mm = math.floor(left / 3600), math.floor(left / 60) % 60
                left_txt = hh_ > 0 and (hh_ .. "h " .. mm .. "m left") or (math.max(1, mm) .. "m left")
            end
            local resume = frac and frac > 0.01 and frac < 0.97
            local pw_, ph_ = 176 * k, 58 * k
            local px2 = x2 - 30 * k
            local px1, py_ = px2 - pw_, (y1 + y2) / 2 - ph_ / 2
            add(fill(rrect(px1, py_, px2, py_ + ph_, ph_ / 2), sel and ACC or "FFFFFF", "00"))
            add(icon(px1 + 36 * k, py_ + ph_ / 2, "play_arrow", 38 * k, "101010", "00"))
            add(text(px1 + 64 * k, py_ + ph_ / 2, 4, resume and "Resume" or "Play", 27 * k, "101010", "00", true))
            local tx = ix + iw + 32 * k
            local avail = px1 - tx - 30 * k
            add(text(tx, y1 + 32 * k, 4, "CONTINUE WATCHING", 17 * k, ACC, "00", true))
            local tname = (it.title or ""):gsub("%s*%(%d%d%d%d%)%s*$", "")
            local year = (it.title or ""):match("%((%d%d%d%d)%)%s*$") or (pyear and it.movie and tostring(pyear))
            local t1, f1 = shrink(tname, avail, 44 * k)
            add(text(tx, y1 + 74 * k, 4, t1, f1, "FFFFFF", "00", true))
            local tag = it.movie and "MOVIE" or "TV"
            add(text(tx, y1 + 116 * k, 4, tag, 21 * k, it.movie and "3FB8F5" or "E1D04D", "00", true))
            local parts = {}
            if year then parts[#parts + 1] = year end
            if not it.movie and it.sub and it.sub ~= "" then parts[#parts + 1] = it.sub end
            if resume and left_txt then parts[#parts + 1] = left_txt end
            add(text(tx + text_w(tag, 21 * k, true) + 14 * k, y1 + 116 * k, 4, fit(table.concat(parts, "  ·  "), avail - 80 * k, 22 * k), 22 * k, "FFFFFF", "48"))
            if resume then
                local bx2 = tx + math.min(avail, 560 * k)
                add(fill(rrect(tx, y1 + 144 * k, bx2, y1 + 151 * k, 3.5 * k), "FFFFFF", "D0"))
                add(fill(rrect(tx, y1 + 144 * k, tx + math.max(7 * k, (bx2 - tx) * frac), y1 + 151 * k, 3.5 * k), ACC, "00"))
            end
            screen.cards[#screen.cards + 1] = { c = 2, r = 1, x1 = x1, y1 = y1, x2 = x2, y2 = y2 }
            y = y2 + 30 * k
        end

        ---------------- Continue Watching row
        if #shows > 1 then
            add(icon(mainx1 + 18 * k, y + 14 * k, "history", 34 * k, ACC))
            add(text(mainx1 + 46 * k, y + 14 * k, 4, "Continue Watching", 29 * k, "FFFFFF", "00", true))
            local ry = y + 58 * k
            local n = #shows - 1
            local fitn = ncols
            if screen.col == 2 and screen.row >= 2 then
                local idx = screen.row - 2
                if idx < screen.off[2] then screen.off[2] = idx end
                if idx >= screen.off[2] + fitn then screen.off[2] = idx - fitn + 1 end
            end
            screen.off[2] = math.max(0, math.min(screen.off[2], n - fitn))
            for i = 1, math.min(fitn, n - screen.off[2]) do
                local r = i + 1 + screen.off[2]
                tile(2, r, shows[r], mainx1 + (i - 1) * step, ry)
            end
            layout.cw_arrows = {}
            if screen.off[2] > 0 then layout.cw_arrows[#layout.cw_arrows + 1] = { "chevron_left", mainx1 - 44 * k, ry + PHs / 2, -fitn } end
            if screen.off[2] + fitn < n then layout.cw_arrows[#layout.cw_arrows + 1] = { "chevron_right", mainx2 + 44 * k, ry + PHs / 2, fitn } end
            layout.cw_y1, layout.cw_y2 = ry, ry + PHs + 70 * k
            y = ry + PHs + 78 * k
        end
    end

    ---------------- Library grid (or search results)
    do
        local list = column(3)
        local title = "Library"
        if screen.lib_dir and screen.lib_dir ~= opts.library then title = show_name(screen.lib_dir) end
        if searching then title = "Results" end
        add(icon(mainx1 + 18 * k, y + 14 * k, searching and "search" or (title == "Library" and "video_library" or "folder_open"), 34 * k, ACC))
        add(text(mainx1 + 46 * k, y + 14 * k, 4, fit(title, mw * 0.5, 29 * k), 29 * k, "FFFFFF", "00", true))
        -- the selected file / folder: Show in Folder / Rename / Delete (in the section's title line)
        local sel_it = screen.col == 3 and list[screen.row] or nil
        if screen.rn then
            local t = "Rename:  " .. screen.rn.text .. ((screen.blink and "|") or " ")
            add(text(mainx1 + 42 * k + text_w(title, 26 * k, true) + 30 * k, y + 14 * k, 4, fit(t, mw * 0.55, 21 * k) .. "     Enter: Save · Esc: Cancel", 21 * k, ACC, "00"))
        elseif #list > 0 then
            add(text(mainx2, y + 14 * k, 6, "Right-click a poster: Show in Folder · Rename · Delete", 18 * k, "FFFFFF", "90"))
        end
        local gy = y + 58 * k
        local rowh = PHs + 74 * k
        local nrows = math.max(1, math.floor((h - 12 * k - gy) / rowh))
        layout.rows = nrows
        layout.lib_y1 = gy
        -- one row: pages sideways with < >; more room (searching): a grid that pages up / down
        local single = nrows == 1
        layout.lib_single = single
        if #list == 0 then
            add(text(mainx1 + 4 * k, gy + 30 * k, 4, searching and "Nothing found" or "No videos here", 22 * k, "FFFFFF", "70"))
        end
        screen.more = {}
        local function arrow(name, cx, cy, d, sec)
            local hov = screen.hover_more == (sec .. d)
            local r_ = 24 * k
            add(fill(rrect(cx - r_, cy - r_, cx + r_, cy + r_, r_), hov and ACC or "FFFFFF", hov and "00" or "E0"))
            add(icon(cx, cy, name, 34 * k, hov and "101010" or "FFFFFF", hov and "00" or "30"))
            screen.more[#screen.more + 1] = { x1 = cx - r_ - 4 * k, y1 = cy - r_ - 4 * k, x2 = cx + r_ + 4 * k, y2 = cy + r_ + 4 * k, d = d, sec = sec }
        end
        if single then
            local n = #list
            if screen.col == 3 then
                if screen.row - 1 < screen.off[3] then screen.off[3] = screen.row - 1 end
                if screen.row - 1 >= screen.off[3] + ncols then screen.off[3] = screen.row - ncols end
            end
            screen.off[3] = math.max(0, math.min(screen.off[3], n - ncols))
            for cc = 0, ncols - 1 do
                local r = screen.off[3] + cc + 1
                if list[r] then tile(3, r, list[r], mainx1 + cc * step, gy) end
            end
            local cy = gy + PHs / 2
            if screen.off[3] > 0 then arrow("chevron_left", mainx1 - 44 * k, cy, -ncols, "lib") end
            if screen.off[3] + ncols < n then arrow("chevron_right", mainx2 + 44 * k, cy, ncols, "lib") end
        else
            local total_rows = math.ceil(#list / ncols)
            if screen.col == 3 then
                local rr = math.floor((screen.row - 1) / ncols)
                if rr < screen.off[3] then screen.off[3] = rr end
                if rr >= screen.off[3] + nrows then screen.off[3] = rr - nrows + 1 end
            end
            screen.off[3] = math.max(0, math.min(screen.off[3], total_rows - nrows))
            for rr = 0, nrows - 1 do
                for cc = 0, ncols - 1 do
                    local r = (screen.off[3] + rr) * ncols + cc + 1
                    local it = list[r]
                    if it then tile(3, r, it, mainx1 + cc * step, gy + rr * rowh) end
                end
            end
            if screen.off[3] > 0 then arrow("expand_less", mainx1 + mw / 2, gy - 18 * k, -1, "lib") end
            if screen.off[3] + nrows < total_rows then arrow("expand_more", mainx1 + mw / 2, h - 28 * k, 1, "lib") end
        end
        -- Continue Watching's own < > (its row was drawn above)
        if layout.cw_arrows then
            for _, a_ in ipairs(layout.cw_arrows) do arrow(a_[1], a_[2], a_[3], a_[4], "cw") end
        end
    end

    ---------------- right rail: streams (or Twitch results) and links
    do
        add(fill(rrect(rx1 - 22 * k, 0, rx1 - 21 * k, h, 0), "FFFFFF", "E8")) -- a thin divider
        local tq = screen.tq and screen.tq ~= ""
        add(icon(rx1 + 18 * k, by1 + bh / 2, "live_tv", 34 * k, ACC))
        add(text(rx1 + 46 * k, by1 + bh / 2, 4, tq and "Twitch" or "Streams", 29 * k, "FFFFFF", "00", true))
        local list = column(1)
        local top = by1 + bh + 22 * k
        local bottom = h - 86 * k
        local function hgt(it)
            if it.kind == "head" then return 74 * k end
            if it.kind == "hint" then return 44 * k end
            if it.link or it.vod then return 92 * k end
            return 80 * k
        end
        -- keep the selected row in view
        if screen.col == 1 then
            if screen.row <= screen.off[1] then screen.off[1] = screen.row - 1 end
            while true do
                local yy = top
                for i = screen.off[1] + 1, screen.row do yy = yy + hgt(list[i] or {}) end
                if yy <= bottom or screen.off[1] >= screen.row - 1 then break end
                screen.off[1] = screen.off[1] + 1
            end
        end
        screen.off[1] = math.max(0, math.min(screen.off[1], math.max(0, #list - 1)))
        layout.rail_n = 0
        if #list == 0 then add(text(rx1 + 4 * k, top + 20 * k, 4, tq and (screen.twitch_busy and "Searching Twitch…" or "No channels found") or "No channels set", 20 * k, "FFFFFF", "70")) end
        local yy = top
        for r = screen.off[1] + 1, #list do
            local it = list[r]
            local hh = hgt(it)
            if yy + hh > bottom then break end
            local x1, x2, y1, y2 = rx1, rx2, yy, yy + hh - 8 * k
            local cy = (y1 + y2) / 2
            local sel = screen.col == 1 and screen.row == r
            if it.kind == "head" then
                add(icon(x1 + 18 * k, cy + 6 * k, it.icon or "link", 32 * k, ACC))
                add(text(x1 + 46 * k, cy + 6 * k, 4, it.title, 27 * k, "FFFFFF", "00", true))
                local bw, bh2 = 170 * k, 42 * k
                local hov = screen.hover_add
                local p = rrect(x2 - bw, cy + 6 * k - bh2 / 2, x2, cy + 6 * k + bh2 / 2, bh2 / 2)
                add(fill(p, hov and "FFFFFF" or "121114", "00"))
                add(edge(p, "FFFFFF", hov and "00" or "A0", 1 * k))
                add(icon(x2 - bw + 26 * k, cy + 6 * k, "add", 26 * k, hov and "000000" or "FFFFFF", "00"))
                add(text(x2 - bw + 46 * k, cy + 6 * k, 4, "Paste Link", 21 * k, hov and "000000" or "FFFFFF", "00", true))
                screen.addbtn = { x1 = x2 - bw, y1 = cy + 6 * k - bh2 / 2, x2 = x2, y2 = cy + 6 * k + bh2 / 2 }
            elseif it.kind == "hint" then
                add(text(x1 + 6 * k, cy, 4, it.title, 20 * k, "FFFFFF", "70"))
            else
                local xi = it.vod and (x1 + 22 * k) or x1
                local path = rrect(xi, y1, x2, y2, 12 * k)
                if sel then glow(path) end
                add(fill(path, sel and "1E1C20" or "121114", sel and "00" or "30"))
                if sel then add(edge(path, ACC, "00", 2 * k)) end
                screen.cards[#screen.cards + 1] = { c = 1, r = r, x1 = xi, y1 = y1, x2 = x2, y2 = y2 }
                local live = it.state == "live"
                local stream = not it.link and not it.vod
                local tx = xi + 14 * k
                if stream then
                    local sz = F(y2 - y1 - 16 * k)
                    if it.avatar_file and utils.file_info(it.avatar_file) then
                        screen.thumbs[#screen.thumbs + 1] = { file = it.avatar_file, x = F(xi + 10 * k), y = F(y1 + 8 * k), w = sz, h = sz, sw = AV, sh = AV }
                    else
                        add(icon(xi + 10 * k + sz / 2, cy, "live_tv", 28 * k, ACC, live and "00" or "80"))
                    end
                    tx = xi + 10 * k + sz + 14 * k
                elseif it.thumb and utils.file_info(it.thumb) then
                    local th = F(y2 - y1 - 14 * k)
                    local tw = F(th * 16 / 9)
                    screen.thumbs[#screen.thumbs + 1] = { file = it.thumb, x = F(xi + 7 * k), y = F(y1 + 7 * k), w = tw, h = th }
                    tx = xi + 7 * k + tw + 12 * k
                else
                    add(icon(xi + 30 * k, cy, it.yt and "smart_display" or "link", 30 * k, ACC))
                    tx = xi + 58 * k
                end
                local right = 10 * k
                if stream then
                    local badge = live and ("● LIVE " .. viewers(it.viewers)) or (it.state == "checking" and "…" or it.state == "missing" and "Not found" or it.state == "unknown" and "Offline?" or "Offline")
                    if live then
                        local bw = text_w(badge, 18 * k, true) + 24 * k
                        add(fill(rrect(x2 - 12 * k - bw, cy - 16 * k, x2 - 12 * k, cy + 16 * k, 16 * k), "2828E6", "00"))
                        add(text(x2 - 12 * k - bw / 2, cy, 5, badge, 18 * k, "FFFFFF", "00", true))
                        right = bw + 22 * k
                    else
                        add(text(x2 - 16 * k, cy, 6, badge, 18 * k, "FFFFFF", "90"))
                        right = text_w(badge, 18 * k) + 30 * k
                    end
                elseif it.link and sel then
                    local bx, r_ = x2 - 26 * k, 15 * k
                    local hov = screen.hover_x == it.url
                    add(fill(rrect(bx - r_, cy - r_, bx + r_, cy + r_, r_), hov and "3C3CE6" or "FFFFFF", hov and "00" or "D0"))
                    add(icon(bx, cy, "close", 20 * k, "FFFFFF", "00"))
                    screen.xbtns[#screen.xbtns + 1] = { x1 = bx - r_, y1 = cy - r_, x2 = bx + r_, y2 = cy + r_, url = it.url }
                    right = 2 * r_ + 18 * k
                end
                local avail = x2 - tx - right
                local name = stream and it.name or it.title
                local sub = stream and (live and table.concat({ it.game or "", it.title or "" }, (it.game and it.title) and " · " or "") or "") or (it.sub or "")
                local dim = stream and not live
                if sub ~= "" then
                    local n1, nf = shrink(name, avail, 24 * k)
                    add(text(tx, cy - 13 * k, 4, n1, nf, "FFFFFF", dim and "80" or "00", true))
                    add(text(tx, cy + 15 * k, 4, fit(sub, avail, 19 * k), 19 * k, "FFFFFF", "60"))
                else
                    local n1, nf = shrink(name, avail, 24 * k)
                    add(text(tx, cy, 4, n1, nf, "FFFFFF", dim and "80" or "00", true))
                end
            end
            yy = yy + hh
            layout.rail_n = layout.rail_n + 1
        end
        -- more above / below: small up / down buttons (the mouse wheel scrolls it too)
        local last_shown = screen.off[1] + layout.rail_n
        local function rbtn(name, cy, d)
            local hov = screen.hover_more == ("rail" .. d)
            local r_ = 20 * k
            local cx = (rx1 + rx2) / 2
            add(fill(rrect(cx - 34 * k, cy - r_, cx + 34 * k, cy + r_, r_), hov and ACC or "FFFFFF", hov and "00" or "E0"))
            add(icon(cx, cy, name, 30 * k, hov and "101010" or "FFFFFF", hov and "00" or "30"))
            screen.more = screen.more or {}
            screen.more[#screen.more + 1] = { x1 = cx - 38 * k, y1 = cy - r_ - 4 * k, x2 = cx + 38 * k, y2 = cy + r_ + 4 * k, d = d, sec = "rail" }
        end
        if screen.off[1] > 0 then rbtn("expand_less", top - 12 * k, -1) end
        if last_shown < #list then rbtn("expand_more", h - 58 * k, 1) end
        add(text((rx1 + rx2) / 2, h - 22 * k, 5, "Enter: Open · F2: Rename · Del: Remove · Esc: Close", 17 * k, "FFFFFF", "80"))
    end

    ---------------- right-click menu on a library poster
    screen.ctx_rows = {}
    if screen.ctx then
        local cx = screen.ctx
        local mwid, rh = 330 * k, 54 * k
        local items = {
            { "dir", "folder_open", "Show in Folder" },
            { "ren", "edit", "Rename" },
            { "del", "delete", screen.confirm == cx.it.path and "Click again to delete" or "Move to Recycle Bin" },
        }
        local mx1 = math.min(cx.x, w - mwid - 10 * k)
        local my1 = math.min(cx.y, h - rh * #items - 26 * k)
        local mx2, my2 = mx1 + mwid, my1 + rh * #items + 16 * k
        cx.box = { x1 = mx1, y1 = my1, x2 = mx2, y2 = my2 }
        local p = rrect(mx1, my1, mx2, my2, 14 * k)
        add(string.format("{\\an7\\pos(0,0)\\blur%.1f\\shad0\\bord0\\1c&H000000&\\1a&H60&\\p1}%s{\\p0}", 12 * k, rrect(mx1 + 4 * k, my1 + 8 * k, mx2 + 4 * k, my2 + 10 * k, 14 * k)))
        add(fill(p, "1C1A1E", "00"))
        add(edge(p, "FFFFFF", "C8", 1 * k))
        for i, row in ipairs(items) do
            local ry1 = my1 + 8 * k + (i - 1) * rh
            local hov = cx.hover == row[1]
            local red = row[1] == "del" and (hov or screen.confirm == cx.it.path)
            if hov then add(fill(rrect(mx1 + 8 * k, ry1, mx2 - 8 * k, ry1 + rh, 10 * k), red and "3C3CE6" or "FFFFFF", red and "30" or "E0")) end
            add(icon(mx1 + 36 * k, ry1 + rh / 2, row[2], 28 * k, red and "5A5AFF" or ACC, "00"))
            add(text(mx1 + 64 * k, ry1 + rh / 2, 4, row[3], 22 * k, red and "8080FF" or "FFFFFF", "00", true))
            screen.ctx_rows[#screen.ctx_rows + 1] = { x1 = mx1, y1 = ry1, x2 = mx2, y2 = ry1 + rh, id = row[1] }
        end
        -- (pictures always sit on top, so the ones under the menu are left out while it's open)
        local keep = {}
        for _, t in ipairs(screen.thumbs) do
            if t.x > mx2 or t.x + t.w < mx1 or t.y > my2 or t.y + t.h < my1 then keep[#keep + 1] = t end
        end
        screen.thumbs = keep
    end

    overlay.data = table.concat(o, "\n")
    overlay:update()
    -- pictures (posters, backdrops, avatars, link thumbnails); leftovers from the last draw removed
    -- (a picture is only re-sent when it changed: re-sending all of them on every redraw made them flicker)
    screen.ov_sig = screen.ov_sig or {}
    local shown = {}
    for i, t in ipairs(screen.thumbs) do
        local id = OV_IDS[i]
        if not id then break end
        local sw, sh = t.sw or TW, t.sh or TH
        local args = { "overlay-add", id, t.x, t.y, t.file, 0, "bgra", sw, sh, sw * 4, t.w, t.h }
        local sig = table.concat(args, "|", 3)
        if screen.ov_sig[id] ~= sig then
            mp.command_native(args)
            screen.ov_sig[id] = sig
        end
        shown[id] = true
    end
    for _, id in ipairs(screen.ov_used or {}) do
        if not shown[id] then mp.command_native({ "overlay-remove", id }) screen.ov_sig[id] = nil end
    end
    screen.ov_used = {}
    for id in pairs(shown) do screen.ov_used[#screen.ov_used + 1] = id end
end

local close_screen
local function play(file)
    if mp.get_property("path") == nil then
        mp.commandv("loadfile", file, "replace")
    else
        -- something is already playing: keep it (paused) and open this in a new window
        mp.set_property_native("pause", true)
        mp.commandv("run", "mpv", "--fullscreen", file)
    end
end
local function lib_go(dir)
    screen.lib_dir = dir
    load_library()
    screen.col, screen.row, screen.off[3] = 3, 1, 0
    screen.draw()
end
local function lib_back()
    if not screen.lib_dir or screen.lib_dir == opts.library then return end
    local parent = utils.split_path((screen.lib_dir:gsub("[\\/]+$", "")))
    parent = parent:gsub("[\\/]+$", "")
    if #parent < #opts.library then parent = opts.library end
    lib_go(parent)
end
local function pick(c, r)
    local it = column(c)[r]
    if not it or it.kind == "head" or it.kind == "hint" then return end
    if it.link or it.vod then close_screen() play(it.url) return end
    if c == 3 then
        if it.kind == "up" then lib_back() return end
        if it.kind == "dir" then screen.query, screen.all = nil, false lib_go(it.path) return end
        close_screen()
        play(it.path)
        return
    end
    close_screen()
    if c == 2 then play(it.file) return end
    -- streams play in their own window through Streamlink (your config: best quality, low latency)
    local sl = { "run", opts.streamlink, "twitch.tv/" .. it.login, "best", "--player-args=--no-resume-playback --save-position-on-quit=no" }
    if MPV_FULL then table.insert(sl, "--player=" .. MPV_FULL) end
    mp.commandv(table.unpack and table.unpack(sl) or unpack(sl))
    mp.osd_message("Opening " .. it.name .. "…", 3)
    if mp.get_property("path") == nil then
        mp.add_timeout(3, function() if mp.get_property("path") == nil then mp.command("quit") end end)
    else
        mp.set_property_native("pause", true)
    end
end

-- arrows follow the layout: Resume card on top, the Continue Watching row, the library grid,
-- and the Streams rail on the right
local function move(dc, dr)
    screen.confirm = nil
    if dc ~= 0 and screen.all then screen.all = false end
    local searching = screen.query and screen.query ~= ""
    local shows = searching and {} or (screen.shows or {})
    local lib = column(3)
    local cols = layout.lib_cols or 1
    local c, r = screen.col, screen.row
    local function to_rail()
        local l = column(1)
        for i, it in ipairs(l) do if it.kind ~= "head" and it.kind ~= "hint" then c, r = 1, i return end end
    end
    local function lib_top(pos)
        if #lib == 0 then return false end
        c = 3
        if layout.lib_single then r = math.min(#lib, (screen.off[3] or 0) + (pos or 0) + 1)
        else r = math.min(#lib, (screen.off[3] or 0) * cols + (pos or 0) + 1) end
        return true
    end
    if c == 2 and searching then c, r = 3, 1 end
    if c == 1 then
        if dc < 0 then
            if #shows > 0 then c, r = 2, 1 elseif not lib_top(0) then end
        elseif dr ~= 0 then
            local list = column(1)
            local n = #list
            local step = dr < 0 and -1 or 1
            local nr = r + dr
            nr = math.max(1, math.min(n, nr))
            while list[nr] and (list[nr].kind == "head" or list[nr].kind == "hint") do
                local t = nr + step
                if t < 1 or t > n then break end
                nr = t
            end
            if list[nr] and list[nr].kind ~= "head" and list[nr].kind ~= "hint" then r = nr end
        end
    elseif c == 2 then
        if r == 1 then
            if dr > 0 then
                if #shows >= 2 then r = 2 + (screen.off[2] or 0) else lib_top(0) end
            elseif dc > 0 then to_rail() end
        else
            if dc ~= 0 then
                local nr = r + dc
                if nr > #shows then to_rail() elseif nr >= 2 then r = nr end
            elseif dr < 0 then r = 1
            elseif dr > 0 then lib_top(math.min(cols - 1, r - 2 - (screen.off[2] or 0))) end
        end
    elseif c == 3 and layout.lib_single then
        -- one sideways row
        local n = #lib
        if dc > 0 then if r >= n then to_rail() else r = r + 1 end
        elseif dc < 0 then if r > 1 then r = r - 1 end
        elseif dr < 0 then
            local pos = r - 1 - (screen.off[3] or 0)
            if #shows >= 2 then c, r = 2, math.min(#shows, (screen.off[2] or 0) + 2 + pos)
            elseif #shows == 1 then c, r = 2, 1 end
        end
    elseif c == 3 then
        local n = #lib
        if dc > 0 then
            if r % cols == 0 or r >= n then to_rail() else r = r + 1 end
        elseif dc < 0 then
            if (r - 1) % cols ~= 0 then r = r - 1 end
        elseif dr < 0 then
            local steps = math.max(1, math.floor(math.abs(dr)))
            if r - cols * steps >= 1 then r = r - cols * steps
            elseif r - cols >= 1 then r = (r - 1) % cols + 1
            elseif #shows >= 2 then c, r = 2, math.min(#shows, (screen.off[2] or 0) + 2 + (r - 1) % cols)
            elseif #shows == 1 then c, r = 2, 1 end
        elseif dr > 0 then
            local steps = math.max(1, math.floor(dr))
            if r + cols * steps <= n then r = r + cols * steps
            elseif math.ceil(r / cols) < math.ceil(n / cols) then r = n end
        end
    end
    screen.col, screen.row = c, math.max(1, r)
    screen.focus = "lib"
    screen.draw()
end

local function card_at()
    local pos = mp.get_property_native("mouse-pos")
    if not pos then return end
    for _, cd in ipairs(screen.cards) do
        if pos.x >= cd.x1 and pos.x <= cd.x2 and pos.y >= cd.y1 and pos.y <= cd.y2 then return cd end
    end
end
local wheel_last = 0
local function wheel(d)
    local now = mp.get_time()
    if now - wheel_last < 0.07 then return end -- (a touchpad swipe sends many steps at once)
    wheel_last = now
    local pos = mp.get_property_native("mouse-pos")
    if not pos or not layout.rx1 then return end
    if pos.x >= layout.rx1 - 20 then
        screen.off[1] = screen.off[1] + d
    elseif layout.cw_y1 and pos.y >= layout.cw_y1 and pos.y <= layout.cw_y2 then
        screen.off[2] = screen.off[2] + d
    else
        screen.off[3] = screen.off[3] + d
    end
    -- scroll without the selection pulling the view back; the hover follows on the next mouse move
    local keep, keep_row = screen.col, screen.row
    screen.col = 0
    screen.draw()
    -- the selection moves to what's now under the mouse (or the first visible one there), so the
    -- next redraw doesn't jump back to an item that scrolled away
    local cd = card_at()
    if not cd then
        local sec = pos.x >= layout.rx1 - 20 and 1 or ((layout.cw_y1 and pos.y >= layout.cw_y1 and pos.y <= layout.cw_y2) and 2 or 3)
        for _, c in ipairs(screen.cards) do if c.c == sec and not (sec == 2 and c.r == 1) then cd = c break end end
    end
    if cd then screen.col, screen.row = cd.c, cd.r else screen.col, screen.row = keep, keep_row end
    screen.draw()
    screen.scrolled_at = now
end

-- two search boxes: Twitch (above Streams) and Library (above the library column). Typing goes
-- to the one in focus: the column you're in (Streams -> Twitch), or the box you clicked.
local function tw() return false end -- (one search box now: it searches the library and Twitch together)
local function getq()
    if screen.rn then return screen.rn.text end -- (renaming: typing goes into the new name)
    if tw() then return screen.tq end return screen.query
end
local function setq(v)
    if screen.rn then screen.rn.text = v or "" return end
    if tw() then screen.tq = v else screen.query = v end
end
local function changed()
    if screen.rn then return end
    local q = screen.query
    if q and #q >= 2 then
        if screen.tq ~= q then screen.tq = q twitch_search(q) end
    else
        screen.tq, screen.twitch, screen.twitch_busy = nil, nil, false
    end
    if screen.query and screen.query ~= "" then run_search() end
end

---------------------------------------------------------------- library: rename / delete / show in folder
local function lib_refresh()
    search_index = nil
    load_library()
    if screen.query and screen.query ~= "" then run_search() end
    screen.row = math.max(1, math.min(screen.row, #column(3)))
    screen.draw()
end
local function start_rename(it)
    local dir, name = utils.split_path(it.path)
    local ext = it.kind == "file" and (name:match("(%.[^%.]+)$") or "") or ""
    screen.rn = { path = it.path, dir = dir, ext = ext, text = ext ~= "" and name:sub(1, -#ext - 1) or name }
    screen.confirm = nil
    screen.draw()
end
local function commit_rename()
    local rn = screen.rn
    local new = (rn.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if new == "" then screen.rn = nil screen.draw() return end
    if new:find('[\\/:%*%?"<>|]') then mp.osd_message('A name can\'t have  \\ / : * ? " < > |', 3) return end
    local target = utils.join_path(rn.dir, new .. rn.ext)
    if target == rn.path then screen.rn = nil screen.draw() return end
    if utils.file_info(target) then mp.osd_message("Something already has that name", 3) return end
    local ok = os.rename(rn.path, target)
    if not ok then mp.osd_message("Couldn't rename it (is it playing or open somewhere?)", 3) return end
    screen.rn = nil
    lib_refresh()
end
local function delete_item(it)
    if screen.confirm ~= it.path then
        -- first press: ask (the bin turns red); second press within 5 s: delete
        screen.confirm = it.path
        if screen.confirm_timer then screen.confirm_timer:kill() end
        screen.confirm_timer = mp.add_timeout(5, function() screen.confirm = nil if screen.open then screen.draw() end end)
        screen.draw()
        return
    end
    screen.confirm = nil
    local p = it.path:gsub("'", "''")
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { "powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
            "Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::" ..
            (it.kind == "dir" and "DeleteDirectory" or "DeleteFile") .. "('" .. p .. "','OnlyErrorDialogs','SendToRecycleBin')" } },
        function(ok, res)
            if ok and res and res.status == 0 then mp.osd_message("Moved to the Recycle Bin", 2)
            else mp.osd_message("Couldn't delete it (is it playing or open somewhere?)", 3) end
            if screen.open then lib_refresh() end
        end)
end
local function show_in_folder(it)
    -- (Explorer needs  /select,"path"  with the quotes only around the path; passed straight from
    -- mpv the whole thing gets quoted and Explorer falls back to Documents, so PowerShell starts it)
    local path = it.path:gsub("/", "\\"):gsub("[\\]+$", "")
    local ps = "Start-Process explorer.exe -ArgumentList ('/select,' + [char]34 + '" .. path:gsub("'", "''") .. "' + [char]34)"
    mp.command_native_async({ name = "subprocess", playback_only = false, detach = true,
        args = { "powershell.exe", "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command", ps } }, function() end)
    -- (Explorer opens behind a fullscreen player: step aside)
    mp.set_property_native("fullscreen", false)
    mp.set_property_native("window-minimized", true)
end
local function lib_selected()
    local it = screen.col == 3 and column(3)[screen.row]
    if it and it.path and (it.kind == "file" or it.kind == "dir") then return it end
end

local KEYS = {
    F2 = function() local it = lib_selected() if it then start_rename(it) end end,
    DEL = function()
        if screen.rn then return end
        local li = lib_selected()
        if li then delete_item(li) return end
        local it = column(screen.col)[screen.row]
        if not it or not it.link then return end
        remove_link(it.url)
        collect_links()
        screen.row = math.max(1, math.min(screen.row, #column(screen.col)))
        screen.draw()
    end,
    LEFT = function() move(-1, 0) end, RIGHT = function() move(1, 0) end,
    UP = function() move(0, -1) end, DOWN = function() move(0, 1) end,
    PGUP = function() move(0, -(layout.rows or 5)) end, PGDWN = function() move(0, layout.rows or 5) end,
    ENTER = function() if screen.rn then commit_rename() return end pick(screen.col, screen.row) end,
    KP_ENTER = function() if screen.rn then commit_rename() return end pick(screen.col, screen.row) end,
    -- Ctrl+A selects the search text (typing / Backspace then replaces / clears it),
    -- Ctrl+V pastes, Ctrl+Backspace deletes a word
    ["Ctrl+a"] = function()
        local q = getq()
        if q and q ~= "" then screen.all = true screen.draw() end
    end,
    ["Ctrl+v"] = function()
        local clip = mp.get_property("clipboard/text") or ""
        clip = clip:gsub("[\r\n\t]+", " ")
        if clip == "" then return end
        -- a pasted link (YouTube, Twitch VOD, ...) is added to Links and selected (Enter plays it)
        local url = clip:match("^%s*(https?://%S+)%s*$")
        if url and not getq() then
            add_link(url)
            collect_links()
            screen.col = 1
            local list = column(1)
            for i, it in ipairs(list) do if it.url == url then screen.row = i end end
            screen.draw()
            return
        end
        if screen.all then setq("") screen.all = false end
        setq((getq() or "") .. clip)
        changed()
        screen.draw()
    end,
    ["Ctrl+BS"] = function()
        local q = getq()
        if not q then return end
        if screen.all then setq("") screen.all = false
        else setq((q:gsub("%S*%s*$", ""))) end
        changed()
        screen.draw()
    end,
    BS = function()
        local q = getq()
        if screen.rn and q == "" then return end
        if q and screen.all then
            setq("") screen.all = false
            changed()
            screen.draw()
            return
        end
        if q then
            if q == "" then setq(nil) changed() screen.draw() return end
            setq((q:gsub("[%z\1-\127\194-\244][\128-\191]*$", "")))
            changed()
            screen.draw()
            return
        end
        lib_back()
    end,
    ESC = function()
        if screen.ctx then screen.ctx = nil screen.confirm = nil screen.draw() return end
        if screen.rn then screen.rn = nil screen.draw() return end
        if screen.confirm then screen.confirm = nil screen.draw() return end
        if getq() then setq(nil) screen.all = false changed() screen.draw() return end
        close_screen()
        if opts.autoplay and mp.get_property("path") == nil then mp.command("quit") end
    end,
    MBTN_LEFT = function()
        local pos = mp.get_property_native("mouse-pos")
        local function inside(b) return pos and b and pos.x >= b.x1 and pos.x <= b.x2 and pos.y >= b.y1 and pos.y <= b.y2 end
        -- the right-click menu: pick an action, or click anywhere else to close it
        if screen.ctx then
            local it = screen.ctx.it
            for _, b in ipairs(screen.ctx_rows or {}) do
                if inside(b) then
                    if b.id == "del" then
                        delete_item(it)
                        if screen.confirm == it.path then screen.draw() return end
                    elseif b.id == "ren" then start_rename(it)
                    else show_in_folder(it) end
                    screen.ctx = nil
                    screen.draw()
                    return
                end
            end
            screen.ctx = nil
            screen.confirm = nil
            screen.draw()
            return
        end
        for _, b in ipairs(screen.more or {}) do
            if inside(b) then
                -- page the row, then select the first poster of the new view (so nothing pulls it back)
                local sec = b.sec == "cw" and 2 or (b.sec == "rail" and 1 or 3)
                screen.off[sec] = screen.off[sec] + b.d
                screen.col = 0
                screen.draw()
                local pick_ = nil
                for _, c in ipairs(screen.cards) do if c.c == sec and not (sec == 2 and c.r == 1) then pick_ = c break end end
                if pick_ then screen.col, screen.row = sec, pick_.r end
                if screen.col == 0 then screen.col = sec end
                screen.scrolled_at = mp.get_time()
                screen.draw()
                return
            end
        end
        -- scrollbars: start dragging (the thumb follows the mouse until the button is let go)
        for c, b in pairs(screen.sbars or {}) do
            if inside(b) then screen.drag_sb = c screen.drag_to(pos.y) return end
        end
        for _, b in ipairs(screen.libbtns or {}) do
            if inside(b) then
                if b.id == "del" then delete_item(b.it)
                elseif b.id == "ren" then start_rename(b.it)
                else show_in_folder(b.it) end
                return
            end
        end
        if screen.rn then commit_rename() if screen.rn then return end end
        if screen.confirm then screen.confirm = nil end
        for _, b in ipairs(screen.xbtns or {}) do
            if inside(b) then
                remove_link(b.url)
                collect_links()
                screen.row = math.max(1, math.min(screen.row, #column(screen.col)))
                screen.draw()
                return
            end
        end
        if inside(screen.addbtn) then
            local clip = (mp.get_property("clipboard/text") or ""):match("^%s*(https?://%S+)%s*$")
            if not clip then mp.osd_message("Copy a link first", 2) return end
            add_link(clip)
            collect_links()
            screen.col = 1
            for i, it in ipairs(column(1)) do if it.url == clip then screen.row = i end end
            screen.draw()
            return
        end
        for which, b in pairs(screen.boxes or {}) do
            if pos and pos.x >= b.x1 and pos.x <= b.x2 and pos.y >= b.y1 and pos.y <= b.y2 then
                screen.focus = which
                screen.all = false
                setq(getq() or "")
                if which == "tw" then screen.col, screen.row = 1, 1 end
                screen.draw()
                return
            end
        end
        local cd = card_at()
        if cd then pick(cd.c, cd.r) end
    end,
    MBTN_LEFT_DBL = function() end,
    -- right-click a channel: show / hide its past broadcasts (VODs) under it
    MBTN_RIGHT = function()
        local cd = card_at()
        -- a library poster: a small menu (Show in Folder / Rename / Delete) where you clicked
        if cd and cd.c == 3 then
            local it = column(3)[cd.r]
            if it and it.path and (it.kind == "file" or it.kind == "dir") then
                local pos = mp.get_property_native("mouse-pos")
                screen.col, screen.row = 3, cd.r
                screen.confirm = nil
                screen.ctx = { x = pos.x, y = pos.y, it = it }
                screen.draw()
            end
            return
        end
        if not cd or cd.c ~= 1 then return end
        local it = column(1)[cd.r]
        if not it or it.link or it.vod or not it.login or (screen.tq and screen.tq ~= "") then return end
        it.show_vods = not it.show_vods
        screen.col, screen.row = 1, cd.r
        screen.draw()
    end,
    MBTN_BACK = function() lib_back() end,
    WHEEL_UP = function() wheel(-1) end, WHEEL_DOWN = function() wheel(1) end,
}

-- any typed character goes into the search
local function on_text(t)
    if t.event ~= "down" and t.event ~= "repeat" and t.event ~= "press" then return end
    local ch = t.key_text
    if not ch or ch == "" then return end
    if ch == " " and not getq() then return end
    if screen.all then setq("") screen.all = false end -- (Ctrl+A selected it: typing replaces)
    setq((getq() or "") .. ch)
    screen.blink = true
    if screen.blink_timer then screen.blink_timer:kill() screen.blink_timer:resume() end
    changed()
    screen.draw()
end

screen.drag_to = function(y)
    local c = screen.drag_sb
    local b = c and screen.sbars and screen.sbars[c]
    if not b or not y then return end
    local frac = (y - b.y1 - b.th / 2) / math.max(1, b.y2 - b.y1 - b.th)
    frac = math.max(0, math.min(1, frac))
    local off = math.floor(frac * (b.n - b.rows) + 0.5)
    screen.off[c] = off
    if screen.col == c then screen.row = math.max(off + 1, math.min(screen.row, off + b.rows)) end
    screen.draw()
end
local function on_mouse()
    if not screen.open then return end
    local pos = mp.get_property_native("mouse-pos")
    local function inside(b) return pos and b and pos.x >= b.x1 and pos.x <= b.x2 and pos.y >= b.y1 and pos.y <= b.y2 end
    if screen.drag_sb then if pos then screen.drag_to(pos.y) end return end
    if screen.ctx then
        local hv = nil
        for _, b in ipairs(screen.ctx_rows or {}) do if inside(b) then hv = b.id end end
        if hv ~= screen.ctx.hover then screen.ctx.hover = hv screen.draw() end
        return
    end
    local hm = nil
    for _, b in ipairs(screen.more or {}) do if inside(b) then hm = b.sec .. b.d end end
    if hm ~= screen.hover_more then screen.hover_more = hm screen.draw() end
    local hsb, hlb = nil, nil
    for c, b in pairs(screen.sbars or {}) do if inside(b) then hsb = c end end
    for _, b in ipairs(screen.libbtns or {}) do if inside(b) then hlb = b.id end end
    if hsb ~= screen.hover_sb or hlb ~= screen.hover_lb then
        screen.hover_sb, screen.hover_lb = hsb, hlb
        screen.draw()
    end
    if hsb then return end
    local hx = nil
    for _, b in ipairs(screen.xbtns or {}) do if inside(b) then hx = b.url end end
    local ha = inside(screen.addbtn) or false
    local redraw = hx ~= screen.hover_x or ha ~= screen.hover_add
    screen.hover_x, screen.hover_add = hx, ha
    local cd = card_at()
    if cd and (cd.c ~= screen.col or cd.r ~= screen.row) and mp.get_time() - (screen.scrolled_at or 0) > 0.25 then
        screen.col, screen.row = cd.c, cd.r
        screen.confirm = nil -- (moving off the item cancels "click the bin again")
        redraw = true
    end
    if redraw then screen.draw() end
end

local function open_screen()
    if screen.open then return end
    dir_types = {}
    -- (uosc's "drop files here" logo and its bar would show on top of the screen)
    mp.commandv("script-message-to", "uosc", "disable-elements", mp.get_script_name(), "idle_indicator,timeline,controls,volume,top_bar,pause_indicator")
    collect_shows()
    check_streams()
    if not screen.lib_dir then screen.lib_dir = opts.library end
    load_library()
    collect_links()
    on_thumb_ready = function() if screen.open then screen.draw() end end
    screen.open = true
    screen.col, screen.row = (#screen.shows > 0) and 2 or 1, 1
    -- always full size
    mp.set_property_native("window-minimized", false)
    mp.set_property_native("fullscreen", true)
    for key, fn in pairs(KEYS) do
        if key == "MBTN_LEFT" then
            -- (needs the button's release too: that's when a scrollbar drag ends)
            mp.add_forced_key_binding(key, "lw-screen-" .. key, function(e)
                if e.event == "down" then fn()
                elseif e.event == "up" and screen.drag_sb then screen.drag_sb = nil screen.draw() end
            end, { complex = true })
        else
            mp.add_forced_key_binding(key, "lw-screen-" .. key, fn, { repeatable = true })
        end
    end
    mp.add_forced_key_binding("ANY_UNICODE", "lw-screen-text", on_text, { complex = true, repeatable = true })
    -- blinking text cursor in the search box
    screen.blink = true
    if screen.blink_timer then screen.blink_timer:kill() end
    screen.blink_timer = mp.add_periodic_timer(0.53, function()
        if screen.open and getq() then
            screen.blink = not screen.blink
            screen.draw()
        end
    end)
    search_index = nil -- (re-read the library each time the screen opens)
    screen.query, screen.tq, screen.twitch, screen.focus = nil, nil, nil, "lib"
    mp.observe_property("mouse-pos", "native", on_mouse)
    screen.draw()
end

close_screen = function()
    screen.rn, screen.confirm, screen.drag_sb, screen.ctx = nil, nil, nil, nil
    if not screen.open then return end
    mp.commandv("script-message-to", "uosc", "disable-elements", mp.get_script_name(), "")
    screen.open = false
    for key in pairs(KEYS) do mp.remove_key_binding("lw-screen-" .. key) end
    mp.remove_key_binding("lw-screen-text")
    if screen.blink_timer then screen.blink_timer:kill() screen.blink_timer = nil end
    mp.unobserve_property(on_mouse)
    overlay:remove()
    for _, id in ipairs(screen.ov_used or {}) do mp.command_native({ "overlay-remove", id }) end
    screen.ov_used, screen.ov_sig = {}, {}
    clean_stream_previews()
end

mp.observe_property("osd-dimensions", "native", function() if screen.open then screen.draw() end end)
-- (a second press right after opening - key repeat, a double send - doesn't close it again)
local opened_at = 0
mp.add_key_binding(nil, "open-last", function()
    if screen.open then
        if mp.get_time() - opened_at > 0.8 then close_screen() end
    else
        opened_at = mp.get_time()
        open_screen()
    end
end)
mp.add_key_binding(nil, "list", open_menu) -- the old small list

if opts.autoplay then
    mp.add_timeout(0.3, function()
        if mp.get_property("path") == nil then open_screen() end
    end)
    -- opened from the "Continue watching" shortcut: go fullscreen when you pick something
    local done = false
    mp.register_event("file-loaded", function()
        if done then return end
        done = true
        mp.set_property_bool("fullscreen", true)
    end)
end
