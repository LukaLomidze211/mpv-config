-- Episode List (P, the Episode List button, or the "2/22" badge in the top bar)
-- A pop-up in the same style as the settings panel:
--   * season tabs at the top: every season found in your library (any folder: "Show S02",
--     "Show/Season 2", ...), plus seasons Trakt knows about that aren't downloaded yet (dimmed)
--   * the episodes of the chosen season: click / Enter plays it; ones you don't have yet show
--     "Not Downloaded" or when they air ("Airs Jan 5")
-- It also tells the Previous / Next buttons (skipintro.lua) where to go, across seasons and
-- folders: last episode of season 1 -> season 2 episode 1, wherever it is. The library is looked
-- at again every time a video starts and every time the list opens, so a season you download
-- later shows up by itself.
-- Movies (no seasons) keep the plain list.
local mp = require "mp"
local utils = require "mp.utils"
do local m = require "mp.utils" local fj = m.format_json m.format_json = function(v) return (fj(v)) end end -- (one result on every mpv version)
local options = require "mp.options"

local lw = { library = "", streams = "", streamlink = "", autoplay = false, max_items = 20 }
options.read_options(lw, "lastwatched")
if lw.library == "" then lw.library = (os.getenv("USERPROFILE") or "") .. "\\Videos" end
local tk = { client_id = "", client_secret = "", min_minutes = 5, omdb_key = "" }
options.read_options(tk, "trakt")

local VIDEO = {}
for e in ("mkv mp4 avi mov m4v webm wmv flv ts m2ts mpg mpeg"):gmatch("%S+") do VIDEO[e] = true end

---------------------------------------------------------------- names
local function base(f) return (f:match("([^/\\]+)$") or f) end
local function dirname(f) return f:match("^(.*)[/\\][^/\\]*$") or "" end
local function norm(p) return (p or ""):gsub("/", "\\"):lower() end

-- the show's name from a file name (same rules as skipintro.lua)
local function show_key(name)
    local n = name:lower():gsub("%.[^%.]+$", "")
    n = n:gsub("^www%.%S+%s*%-%s*", "")
    n = n:gsub("^%s*%b[]", ""):gsub("^%s*%b()", "")
    local cut = n:find("s%d+%s*e%d+") or n:find("%d+x%d%d") or n:find("[%s%._%-]e%d+[%s%._v]")
        or n:find("[%s%._]ep%.?%s*%d") or n:find("episode") or n:find("%s%-%s+%d")
    if cut then n = n:sub(1, cut - 1) end
    n = n:gsub("[%(%[]?%d%d%d%d[%)%]]?", " ")
    n = n:gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return n, cut ~= nil
end
-- a folder's show name: "Rick.and.Morty.S09.1080p...", "Silo (2023) Season 2 [1080p]",
-- "TheVampireDiariesSeason2", "www.Site.org - Invincible.2021.S04E06..." -> show name ("" for "Season 3")
local function folder_key(name)
    local n = name:lower():gsub("^www%.%S+%s*%-%s*", "")
    n = n:gsub("%b[]", " "):gsub("%b()", " "):gsub("[%._]", " ")
    local cut = #n + 1
    for _, pat in ipairs({ "s%d+%s*e%d+", "%f[%w]s%d%d?%f[%W]", "%f[%w]s%d%d?$", "season%s*%d+", "%f[%w]season%f[%W]",
        "%f[%w]complete%f[%W]", "%f[%d]%d+x%d%d", "%f[%d]19%d%d%f[%D]", "%f[%d]20%d%d%f[%D]", "%f[%d]%d%d%d%d?p%f[%W]" }) do
        local p = n:find(pat)
        if p and p < cut then cut = p end
    end
    n = n:sub(1, cut - 1)
    return (n:gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end
-- names compared without spaces, so "TheVampireDiaries" = "The Vampire Diaries"
local function same(a, b) return a:gsub("%s", "") == b:gsub("%s", "") end
local function folder_season(name)
    local l = name:lower()
    return tonumber(l:match("season%s*(%d+)") or l:match("%f[%w]s(%d%d?)%f[%W]") or "")
end
-- season + episode of a file (season nil when the name only has an episode number)
local function se_ep(name)
    local n = name:lower():gsub("%b[]", " ")
    local s, e = n:match("s(%d+)%s*e(%d+)")
    if s then return tonumber(s), tonumber(e) end
    s, e = n:match("%f[%d](%d%d?)x(%d%d%d?)%f[%D]")
    if s then return tonumber(s), tonumber(e) end
    e = n:match("[%s%._]e[p]?%.?%s*(%d+)") or n:match("episode%s*(%d+)") or n:match("%s%-%s+(%d+)")
    if e then return nil, tonumber(e) end
end
-- the show's name as written in the file ("Rick.and.Morty.S01E01" -> "Rick and Morty")
local function show_title(name)
    local n = name:gsub("%.[^%.]+$", ""):gsub("%b[]", " "):gsub("[%._]", " ")
    local a = n:match("^(.-)%s*[Ss]%d+%s*[Ee]%d+") or n:match("^(.-)%s*%d+x%d%d") or n:match("^(.-)%s+%-%s+%d+") or n
    a = a:gsub("[%(%[]?%f[%d]%d%d%d%d%f[%D][%)%]]?", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("[%s%-]+$", "")
    if not a:find("%u") then a = a:gsub("(%a)([%w']*)", function(x, y) return x:upper() .. y end) end
    return a
end
-- episode title from the file: "Show.S01E02.The.Title.1080p" -> "The Title"
local JUNK = {}
for w in ("1080p 720p 2160p 480p 4k uhd bluray blu ray brrip bdrip webrip web dl webdl hdtv remastered extended x264 x265 h264 h265 hevc avc aac ac3 dts ddp5 10bit proper repack amzn nf dsnp hmax atvp"):gmatch("%S+") do JUNK[w] = true end
local function ep_title(name)
    local n = name:gsub("%.[^%.]+$", ""):gsub("%b[]", " "):gsub("[%._]", " ")
    local rest = n:match("[Ss]%d+%s*[Ee]%d+(.*)$") or n:match("%d+x%d%d(.*)$") or n:match("%s%-%s+%d+(.*)$") or ""
    local words = {}
    for w in rest:gmatch("%S+") do
        local lw = w:lower():gsub("[%(%)]", "")
        if JUNK[lw] or lw:match("^%d+p$") or lw:match("^%-") and #words > 0 then break end
        if w ~= "-" then words[#words + 1] = w:gsub("[%(%)]", "") end
    end
    local t = table.concat(words, " ")
    if t ~= "" and not t:find("%u") then t = t:gsub("(%a)([%w']*)", function(x, y) return x:upper() .. y end) end
    return t
end

---------------------------------------------------------------- library scan
local function list_dir(d, kind)
    local ok, r = pcall(utils.readdir, d, kind)
    return ok and r or {}
end
local show = nil -- { key, title, eps = { [s] = { [e] = path } }, cur = {s, e, path} }
local broken = {} -- files that wouldn't open (still downloading...): the other copy is used instead
-- a file that isn't fully downloaded yet: changed in the last few minutes, or it still has empty
-- (all-zero) stretches - download programs reserve the full size first and fill it in piece by piece.
-- 32 small samples across the middle of the file; the answer is remembered until the file changes.
local done_cache = {}
local function in_progress(info, path)
    if not info then return true end
    if info.mtime and os.time() - info.mtime < 300 then return true end
    if not path then return false end
    local ck = path .. "|" .. (info.size or 0) .. "|" .. (info.mtime or 0)
    if done_cache[ck] ~= nil then return done_cache[ck] end
    local f = io.open(path, "rb")
    if not f then return true end
    local size, empty = info.size or f:seek("end"), false
    local zero = string.rep("\0", 4096)
    for i = 1, 32 do
        f:seek("set", math.floor(size * (0.05 + 0.9 * (i - 0.5) / 32)))
        if f:read(4096) == zero then empty = true break end
    end
    f:close()
    done_cache[ck] = empty
    return empty
end

local function scan(cur)
    local name = base(cur)
    local key, is_ep = show_key(name)
    if key == "" or not is_ep then return nil end
    local dirs, seen = {}, {}
    local function add(d)
        if d ~= "" and not seen[norm(d)] then seen[norm(d)] = true dirs[#dirs + 1] = d end
    end
    local here = dirname(cur)
    add(here)
    -- this folder is a season of a bigger folder ("Show/Season 1"): its brothers are seasons too
    local parent = dirname(here)
    local here_fk = folder_key(base(here))
    if parent ~= "" and (here_fk == "" or same(here_fk, key)) then
        for _, d in ipairs(list_dir(parent, "dirs")) do
            local fk = folder_key(d)
            if fk == "" or same(fk, key) then add(utils.join_path(parent, d)) end
        end
    end
    -- the library: "Show S02" next to "Show S01", or "Show/Season 2"
    local roots = { lw.library }
    if parent ~= "" then roots[#roots + 1] = parent end
    for _, root in ipairs(roots) do
        add(root) -- loose episodes right in the library folder too
        for _, d in ipairs(list_dir(root, "dirs")) do
            if same(folder_key(d), key) then
                local full = utils.join_path(root, d)
                add(full)
                for _, sd in ipairs(list_dir(full, "dirs")) do
                    local fk = folder_key(sd)
                    if fk == "" or same(fk, key) then add(utils.join_path(full, sd)) end
                end
            end
        end
    end
    local eps = {}
    local cs, ce = se_ep(name)
    for _, d in ipairs(dirs) do
        local fs = folder_season(base(d))
        for _, f in ipairs(list_dir(d, "files")) do
            local ext = (f:match("%.(%w+)$") or ""):lower()
            if VIDEO[ext] and same(show_key(f), key) then
                local s, e = se_ep(f)
                if e then
                    s = s or fs or 1
                    eps[s] = eps[s] or {}
                    local path = utils.join_path(d, f)
                    -- the same episode twice (another download of the season): the one playing wins,
                    -- otherwise the bigger file (= better quality)
                    -- (a copy that's still downloading or wouldn't open only counts when there's no other)
                    local old = eps[s][e]
                    if broken[norm(path)] and old then
                    elseif not old or norm(path) == norm(cur) or broken[norm(old)] then eps[s][e] = path
                    elseif norm(old) ~= norm(cur) then
                        local a, b = utils.file_info(path), utils.file_info(old)
                        local a_ok, b_ok = not in_progress(a, path), not in_progress(b, old)
                        if a and b and ((a_ok and not b_ok) or (a_ok == b_ok and a.size > b.size)) then eps[s][e] = path end
                    end
                end
            end
        end
    end
    cs = cs or folder_season(base(here)) or 1
    return { key = key, title = show_title(name), eps = eps, cur = { s = cs, e = ce, path = cur } }
end

-- every episode on disk in watching order
local function ordered()
    local out = {}
    if not show then return out end
    for s, list in pairs(show.eps) do
        for e, p in pairs(list) do out[#out + 1] = { s = s, e = e, path = p } end
    end
    table.sort(out, function(a, b) if a.s ~= b.s then return a.s < b.s end return a.e < b.e end)
    return out
end

local function publish_nav()
    local nav = {}
    if show then
        local all = ordered()
        for i, it in ipairs(all) do
            if norm(it.path) == norm(show.cur.path) then
                nav.prev = all[i - 1] and all[i - 1].path or nil
                nav.next = all[i + 1] and all[i + 1].path or nil
            end
        end
    end
    mp.set_property_native("user-data/ep-nav", nav)
    mp.set_property_native("user-data/ep-has-list", show ~= nil)
end

local function rescan()
    local path = mp.get_property("path", "")
    if path == "" or path == "-" or path:match("^%a+://") then show = nil
    else show = scan(path) end
    publish_nav()
end
mp.register_event("start-file", function()
    show = nil
    mp.set_property_native("user-data/ep-nav", {})
    mp.set_property_native("user-data/ep-has-list", false)
end)
mp.register_event("file-loaded", rescan)

-- play a file: from the playlist if it's there, otherwise open it (its folder becomes the playlist)
local function play(path)
    mp.set_property_native("pause", false)
    local list = mp.get_property_native("playlist") or {}
    for i, item in ipairs(list) do
        if item.filename and norm(item.filename) == norm(path) then
            mp.commandv("playlist-play-index", i - 1)
            return
        end
    end
    mp.commandv("loadfile", path, "replace")
end
mp.register_script_message("play-file", play)
mp.register_script_message("play-index", function(i)
    mp.set_property_native("pause", false)
    mp.commandv("playlist-play-index", i)
end)

-- an episode that won't open (e.g. a new copy still downloading): open the other copy of the same
-- episode instead of skipping through the whole folder
local last_try = nil
mp.register_event("end-file", function(e)
    if e.reason ~= "error" then return end
    local path = last_try
    if not path or path == "" then return end
    broken[norm(path)] = true
    local name = base(path)
    local s_, ep = se_ep(name)
    local st = scan(path)
    s_ = s_ or (st and st.cur.s)
    local alt = st and ep and st.eps[s_] and st.eps[s_][ep]
    if alt and norm(alt) ~= norm(path) then
        mp.osd_message("That copy won't open (still downloading?): playing the other one", 3)
        mp.commandv("loadfile", alt, "replace")
    end
end)
mp.register_event("start-file", function() last_try = mp.get_property("path") end)

---------------------------------------------------------------- Trakt: seasons you don't have yet
local CURL = "C:\\Windows\\System32\\curl.exe"
local CACHE = mp.command_native({ "expand-path", "~~/cache/episodes-trakt.json" })
local tcache = {}
do
    local f = io.open(CACHE, "r")
    if f then tcache = utils.parse_json(f:read("*a") or "") or {} f:close() end
end
---------------------------------------------------------------- episode lengths
-- Read from each video file once (a hidden mpv opens it, reads its length, closes it - one at a
-- time, in the background) and remembered in ~~/cache/ep-durations.json, keyed by file + size.
local DUR_FILE = mp.command_native({ "expand-path", "~~/cache/ep-durations.json" })
local durs = {}
do
    local f = io.open(DUR_FILE, "r")
    if f then local d = utils.parse_json(f:read("*a") or "") f:close() if type(d) == "table" then durs = d end end
end
local dur_queue, dur_busy, dur_dirty = {}, false, false
local redraw = function() end -- (set further down)
local function dur_key(path)
    local fi = utils.file_info(path)
    return fi and (norm(path) .. "|" .. fi.size) or nil
end
local function dur_next()
    if dur_busy then return end
    local path = table.remove(dur_queue, 1)
    if not path then
        if dur_dirty then
            dur_dirty = false
            local f = io.open(DUR_FILE, "w")
            if not f then -- (no cache folder yet)
                local dir = DUR_FILE:match("^(.*)[/\\]")
                mp.command_native({ name = "subprocess", playback_only = false,
                    args = package.config:sub(1, 1) == "\\" and { "cmd", "/c", "mkdir", (dir:gsub("/", "\\")) } or { "mkdir", "-p", dir } })
                f = io.open(DUR_FILE, "w")
            end
            if f then f:write((utils.format_json(durs))) f:close() end
        end
        return
    end
    local key = dur_key(path)
    if not key or durs[key] then dur_next() return end
    dur_busy = true
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { "mpv", "--no-config", "--idle=no", "--vo=null", "--ao=null", "--vid=no", "--sid=no", "--frames=1",
            "--length=1", "--term-status-msg=", "--term-playing-msg=DUR=${=duration}", "--", path } },
        function(ok, res)
            dur_busy = false
            local d = ok and res and res.stdout and tonumber(res.stdout:match("DUR=([%d%.]+)"))
            durs[key] = d and d > 0 and math.floor(d + 0.5) or -1 -- (-1: couldn't read it, don't try again)
            dur_dirty = true
            if redraw then redraw() end
            dur_next()
        end)
end
local function ep_length(path)
    local key = dur_key(path)
    if not key then return nil end
    local d = durs[key]
    if d == nil then
        for _, q in ipairs(dur_queue) do if q == path then return nil end end
        dur_queue[#dur_queue + 1] = path
        mp.add_timeout(0, dur_next)
        return nil
    end
    return d > 0 and d or nil
end
local function fmt_len(d)
    local m = math.floor(d / 60 + 0.5)
    if m < 60 then return m .. "m" end
    return string.format("%dh %02dm", math.floor(m / 60), m % 60)
end
-- the one that's playing: mpv already knows
mp.observe_property("duration", "number", function(_, d)
    local p = mp.get_property("path")
    if d and d > 0 and p and not p:match("^%a+://") then
        local key = dur_key(p)
        if key and durs[key] ~= math.floor(d + 0.5) then durs[key] = math.floor(d + 0.5) dur_dirty = true end
    end
end)

local function save_cache()
    local f = io.open(CACHE, "w")
    if f then f:write(utils.format_json(tcache)) f:close() end
end
local function get(path, cb)
    if tk.client_id == "" then cb(nil) return end
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { CURL, "-s", "-m", "15", "https://api.trakt.tv" .. path, "-H", "Content-Type: application/json",
            "-H", "trakt-api-version: 2", "-H", "trakt-api-key: " .. tk.client_id } },
        function(ok, res)
            local data = ok and res and res.stdout and utils.parse_json(res.stdout) or nil
            cb(data)
        end)
end
local function urlenc(s) return (s:gsub("[^%w%-%._~ ]", function(c) return string.format("%%%02X", c:byte()) end):gsub(" ", "%%20")) end

-- seasons: { [n] = { count, aired, first } }, episodes: { [n] = { [e] = { title, first } } }
local function trakt_show(key, title)
    local c = tcache[key]
    if c and c.t and os.time() - c.t < 12 * 3600 then return c end
    if c and c.busy and os.time() - c.busy < 30 then return c end
    tcache[key] = c or {}
    c = tcache[key]
    c.busy = os.time()
    get("/search/show?limit=1&query=" .. urlenc(title), function(r)
        local hit = type(r) == "table" and r[1] and r[1].show
        if not hit then c.busy = nil return end
        c.id = hit.ids and hit.ids.trakt
        get("/shows/" .. c.id .. "/seasons?extended=full,episodes", function(seasons)
            c.busy = nil
            if type(seasons) ~= "table" then return end
            c.seasons, c.episodes = {}, {}
            for _, s in ipairs(seasons) do
                if s.number and s.number > 0 then
                    local eps = {}
                    for _, e in ipairs(s.episodes or {}) do
                        eps[tostring(e.number)] = { title = e.title, first = e.first_aired }
                    end
                    c.seasons[tostring(s.number)] = true
                    c.episodes[tostring(s.number)] = eps
                end
            end
            c.t = os.time()
            save_cache()
            redraw()
        end)
    end)
    return c
end
-- first_aired "2027-01-05T02:00:00.000Z" -> os time
local function when(iso)
    if type(iso) ~= "string" then return nil end
    local y, m, d, H, M = iso:match("^(%d+)%-(%d+)%-(%d+)T(%d+):(%d+)")
    if not y then return nil end
    return os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = tonumber(H), min = tonumber(M) })
end
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

---------------------------------------------------------------- the pop-up
local F = function(n) return math.floor(n + 0.5) end
local FONT = (function() -- custom: the whole player uses one font: osd-font in mpv.conf
    local f = mp.get_property("options/osd-font") or ""
    if f == "" or f == "sans-serif" then return "Verdana" end
    return f
end)()
local function rrect(x1, y1, x2, y2, r)
    x1, y1, x2, y2 = F(x1), F(y1), F(x2), F(y2)
    r = math.floor(math.min(r, (x2 - x1) / 2, (y2 - y1) / 2))
    local k = F(r * 0.4477)
    return string.format("m %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d",
        x1 + r, y1, x2 - r, y1, x2 - k, y1, x2, y1 + k, x2, y1 + r, x2, y2 - r, x2, y2 - k, x2 - k, y2, x2 - r, y2,
        x1 + r, y2, x1 + k, y2, x1, y2 - k, x1, y2 - r, x1, y1 + r, x1, y1 + k, x1 + k, y1, x1 + r, y1)
end
local function shape(path, fill, fill_a, edge, edge_a, bord)
    local out = string.format("{\\an7\\pos(0,0)\\blur0.4\\shad0\\bord0\\1c&H%s&\\1a&H%s&\\p1}%s{\\p0}", fill, fill_a, path)
    if bord and bord > 0 then
        out = out .. "\n" .. string.format("{\\an7\\pos(0,0)\\blur0.4\\shad0\\bord%s\\1a&HFF&\\3c&H%s&\\3a&H%s&\\p1}%s{\\p0}",
            bord, edge or "000000", edge_a, path)
    end
    return out
end
local function text(x, y, an, s, fs, bold, a, color)
    s = s:gsub("\\", "\\\226\129\160"):gsub("{", "\\{")
    local bord = (color == "000000") and 0 or 1.2 -- dark text on a light pill: no outline
    return string.format("{\\an%d\\pos(%d,%d)\\fn" .. FONT .. "%s\\fs%d\\bord%s\\shad0\\1c&H%s&\\3c&H000000&\\3a&H80&\\1a&H%s&}%s",
        an, F(x), F(y), bold and "\\b1" or "", fs, bord, color or "FFFFFF", a or "00", s)
end
local function icon(x, y, name, fs, a, color)
    return string.format("{\\an5\\pos(%d,%d)\\fnMaterialIconsRound-Regular\\fs%d\\bord1.2\\shad0\\1c&H%s&\\3c&H000000&\\3a&H80&\\1a&H%s&}%s",
        F(x), F(y), fs, color or "FFFFFF", a or "00", name)
end
local function fit(s, max)
    local n = 0
    local out = {}
    for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        n = n + 1
        if n > max then return table.concat(out):gsub("%s+$", "") .. "…" end
        out[#out + 1] = ch
    end
    return s
end
local function accent()
    local rgb = mp.get_property_native("user-data/accent") or "FFFFFF"
    return rgb:sub(5, 6) .. rgb:sub(3, 4) .. rgb:sub(1, 2)
end

-- the Episode List icon, same drawing as the button on the bar (uosc/elements/Button.lua)
local function episode_icon(x, y, S, fg, bg, alpha_hex, outline)
    local Q = 8 -- \p4: coordinates in 1/8 pixels
    local function P(n) return math.floor(n * Q + 0.5) end
    local K = 0.5523
    local out = {}
    local function add(...) for _, v in ipairs({ ... }) do out[#out + 1] = v end end
    local function M(px, py) add("m", P(px), P(py)) end
    local function Ln(px, py) add("l", P(px), P(py)) end
    local function B(ax, ay, bx, by, cx, cy) add("b", P(ax), P(ay), P(bx), P(by), P(cx), P(cy)) end
    -- rounded rect contour, clockwise (cw) or counter-clockwise
    local function rrect(x1, y1, x2, y2, r, ccw)
        local k = r * K
        if not ccw then
            M(x1 + r, y1) Ln(x2 - r, y1) B(x2 - r + k, y1, x2, y1 + r - k, x2, y1 + r)
            Ln(x2, y2 - r) B(x2, y2 - r + k, x2 - r + k, y2, x2 - r, y2)
            Ln(x1 + r, y2) B(x1 + r - k, y2, x1, y2 - r + k, x1, y2 - r)
            Ln(x1, y1 + r) B(x1, y1 + r - k, x1 + r - k, y1, x1 + r, y1)
        else
            M(x1 + r, y1) B(x1 + r - k, y1, x1, y1 + r - k, x1, y1 + r)
            Ln(x1, y2 - r) B(x1, y2 - r + k, x1 + r - k, y2, x1 + r, y2)
            Ln(x2 - r, y2) B(x2 - r + k, y2, x2, y2 - r + k, x2, y2 - r)
            Ln(x2, y1 + r) B(x2, y1 + r - k, x2 - r + k, y1, x2 - r, y1)
            Ln(x1 + r, y1)
        end
    end
    -- top edge from xs + corner + right edge down to ye, as a band of thickness t with round ends
    local function band(xs, y1, x2, ye, r, t)
        local h = t / 2
        local ro, ri = r + h, r - h
        M(xs, y1 - h) Ln(x2 - r, y1 - h)
        B(x2 - r + ro * K, y1 - h, x2 + h, y1 + r - ro * K, x2 + h, y1 + r)
        Ln(x2 + h, ye)
        B(x2 + h, ye + h * K * 1.8, x2 - h, ye + h * K * 1.8, x2 - h, ye)
        Ln(x2 - h, y1 + r)
        B(x2 - h, y1 + r - ri * K, x2 - r + ri * K, y1 + h, x2 - r, y1 + h)
        Ln(xs, y1 + h)
        B(xs - h * K * 1.8, y1 + h, xs - h * K * 1.8, y1 - h, xs, y1 - h)
    end
    local t = S * 0.092
    local w, h, r, d = S * 0.6, S * 0.48, S * 0.14, S * 0.12
    local x1 = x - (w + 2 * d) / 2
    local y1 = y - (h + 2 * d) / 2 + 2 * d
    local ev = {}
    local function shape()
        ev[#ev + 1] = string.format("{\\an7\\pos(0,0)\\shad0\\blur0.6\\bord%.2f\\1c&H%s&\\3c&H%s&\\1a&H%s&\\3a&H%s&\\p4}%s",
            outline, fg, bg, alpha_hex, alpha_hex, table.concat(out, " "))
        out = {}
    end
    -- back cards: only their top + right edges show; each starts after the corner of the card in front
    for i = 2, 1, -1 do
        local bx1, by1 = x1 + i * d, y1 - i * d
        band(bx1 + r * 0.9, by1, bx1 + w, by1 + h - d * 0.9, r, t)
        shape()
    end
    -- front card: a ring (outer clockwise, inner the other way = hole)
    local hh = t / 2
    rrect(x1 - hh, y1 - hh, x1 + w + hh, y1 + h + hh, r + hh)
    rrect(x1 + hh, y1 + hh, x1 + w - hh, y1 + h - hh, math.max(1, r - hh), true)
    shape()
    return ev
end

local ui = mp.create_osd_overlay("ass-events")
ui.res_y = 720
local open, season, scroll, hot, geo = false, 1, 0, nil, {}
local ROWS = 9
local saved_dragging = nil

local function osd_width()
    local _, _, aspect = mp.get_osd_size()
    return 720 * ((aspect and aspect > 0) and aspect or 16 / 9)
end
local function mouse()
    local pos = mp.get_property_native("mouse-pos")
    local _, h = mp.get_osd_size()
    if not pos or not h or h == 0 then return nil end
    return pos.x * 720 / h, pos.y * 720 / h
end

-- all seasons (on disk + on Trakt), and the rows of one season
local function season_list(tc)
    local set = {}
    for s in pairs(show.eps) do set[s] = true end
    for s in pairs(tc.seasons or {}) do set[tonumber(s)] = true end
    local out = {}
    for s in pairs(set) do out[#out + 1] = s end
    table.sort(out)
    return out
end
local function season_rows(tc, s)
    local disk = show.eps[s] or {}
    local info = (tc.episodes or {})[tostring(s)] or {}
    local set = {}
    for e in pairs(disk) do set[e] = true end
    for e in pairs(info) do set[tonumber(e)] = true end
    local rows = {}
    for e in pairs(set) do
        local i = info[tostring(e)] or {}
        local path = disk[e]
        local t = (i.title and i.title ~= "") and i.title or (path and ep_title(base(path))) or ""
        rows[#rows + 1] = { e = e, path = path, title = t ~= "" and t or ("Episode " .. e), first = when(i.first) }
    end
    table.sort(rows, function(a, b) return a.e < b.e end)
    return rows
end

---------------------------------------------------------------- one pop-up, several lists
-- mode: "episodes" (seasons + episodes), "subs", "audio", "chapters" - same look as Settings
local mode = "episodes"

local LANG = { eng = "English", en = "English", geo = "Georgian", kat = "Georgian", ka = "Georgian", rus = "Russian", ru = "Russian",
    ita = "Italian", it = "Italian", fre = "French", fra = "French", fr = "French", spa = "Spanish", es = "Spanish",
    ger = "German", deu = "German", de = "German", jpn = "Japanese", ja = "Japanese", kor = "Korean", ko = "Korean",
    chi = "Chinese", zho = "Chinese", zh = "Chinese", por = "Portuguese", pt = "Portuguese", ara = "Arabic", ar = "Arabic",
    tur = "Turkish", tr = "Turkish", ukr = "Ukrainian", uk = "Ukrainian", pol = "Polish", pl = "Polish", dut = "Dutch",
    nld = "Dutch", nl = "Dutch", swe = "Swedish", sv = "Swedish", nor = "Norwegian", nob = "Norwegian", dan = "Danish",
    fin = "Finnish", gre = "Greek", ell = "Greek", heb = "Hebrew", hin = "Hindi", hun = "Hungarian", cze = "Czech",
    ces = "Czech", rum = "Romanian", ron = "Romanian", tha = "Thai", vie = "Vietnamese", ind = "Indonesian", und = "" }
local SUBC = { subrip = "SRT", ass = "ASS", ssa = "SSA", hdmv_pgs_subtitle = "PGS", dvd_subtitle = "VobSub", webvtt = "VTT",
    mov_text = "Text", dvb_subtitle = "DVB" }
local AUDC = { aac = "AAC", ac3 = "AC3", eac3 = "E-AC3", dts = "DTS", truehd = "TrueHD", opus = "Opus", flac = "FLAC",
    mp3 = "MP3", vorbis = "Vorbis", pcm_s16le = "PCM", pcm_s24le = "PCM" }
local function chans(n) n = tonumber(n) return n == 1 and "Mono" or n == 2 and "Stereo" or n == 6 and "5.1" or n == 8 and "7.1" or n and (n .. " ch") or nil end
local function track_name(t)
    local lang = LANG[(t.lang or ""):lower()]
    local title = t.title and t.title ~= "" and t.title or nil
    if title and lang and lang ~= "" and not title:lower():find(lang:lower(), 1, true) then return lang .. " · " .. title end
    return title or (lang ~= "" and lang) or ("Track " .. t.id)
end
local function clock(t)
    t = math.floor(t or 0)
    local h, m, sec = math.floor(t / 3600), math.floor(t / 60) % 60, t % 60
    return h > 0 and string.format("%d:%02d:%02d", h, m, sec) or string.format("%d:%02d", m, sec)
end

---------------------------------------------------------------- stream quality (Streamlink)
-- Streamlink: its usual install places, else whatever "streamlink" is on PATH
local function find_streamlink()
    local u = require "mp.utils"
    for _, p in ipairs({ (os.getenv("LOCALAPPDATA") or "") .. "\\Programs\\Streamlink\\bin\\streamlink.exe",
        (os.getenv("ProgramFiles") or "C:\\Program Files") .. "\\Streamlink\\bin\\streamlink.exe" }) do
        if u.file_info(p) then return p end
    end
    return "streamlink"
end
local lw2 = { streamlink = "", library = "", streams = "", autoplay = false, max_items = 20 }
options.read_options(lw2, "lastwatched")
if lw2.streamlink == "" then lw2.streamlink = find_streamlink() end
local qual = { login = nil, list = nil, busy = false }
local function stream_login()
    local author = (mp.get_property("media-title") or ""):match("^(.-)%s+·%s")
    local login = author and author:lower():gsub("%s+", "")
    if login and login:match("^[%w_]+$") then return login end
end
local function qkey(name) -- sort: higher resolution first, 60 fps before 30, audio last
    local h, f = name:match("^(%d+)p(%d*)")
    if not h then return -1 end
    return tonumber(h) * 100 + (tonumber(f) or 30)
end
local function load_qualities(login)
    if qual.busy or (qual.login == login and qual.list) then return end
    qual.login, qual.list, qual.busy = login, nil, true
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { lw2.streamlink, "--json", "twitch.tv/" .. login } }, function(ok, res)
        qual.busy = false
        local data = ok and res and res.stdout and utils.parse_json(res.stdout)
        local list = {}
        for name in pairs(type(data) == "table" and type(data.streams) == "table" and data.streams or {}) do
            if name ~= "best" and name ~= "worst" and not name:match("_alt") then list[#list + 1] = name end
        end
        table.sort(list, function(a, b) return qkey(a) > qkey(b) end)
        qual.list = list
        redraw()
    end)
end
-- reopen the stream at another quality (autoquality.lua does it; Auto = keep adjusting to lag)
local function switch_quality(login, q, is_auto)
    mp.commandv("script-message-to", "autoquality", "switch", q, is_auto and "yes" or "no")
end

local close
-- what the pop-up shows right now
local function build()
    local v = { rows = {}, most = 0 }
    if mode == "episodes" then
        local tc = trakt_show(show.key, show.title)
        local seasons = season_list(tc)
        v.title, v.icon = show.title, "episodes"
        v.tabs = {}
        for _, s in ipairs(seasons) do
            v.tabs[#v.tabs + 1] = { key = s, on = s == season, dim = show.eps[s] == nil, n = s }
            v.most = math.max(v.most, #season_rows(tc, s))
        end
        local now = os.time()
        for _, r in ipairs(season_rows(tc, season)) do
            local cur = r.path and norm(r.path) == norm(show.cur.path)
            local right
            if cur then right = "Playing"
            elseif r.path then
                local d = ep_length(r.path)
                right = d and fmt_len(d) or nil
            elseif not r.path then
                if r.first and r.first > now then
                    local t = os.date("*t", r.first)
                    right = "Airs " .. MONTHS[t.month] .. " " .. t.day .. (t.year ~= os.date("*t").year and (", " .. t.year) or "")
                else right = "Not Downloaded" end
            end
            v.rows[#v.rows + 1] = { left = string.format("E%02d", r.e), title = r.title, right = right, pill = cur,
                dim = not r.path, active = cur,
                act = r.path and function() close() play(r.path) end or nil }
        end
        v.empty = "Nothing in this season yet"
    elseif mode == "subs" or mode == "audio" then
        local kind = mode == "subs" and "sub" or "audio"
        v.title = mode == "subs" and "Subtitles" or "Audio"
        v.icon = mode == "subs" and "subtitles" or "graphic_eq"
        local tracks = {}
        for _, t in ipairs(mp.get_property_native("track-list") or {}) do
            if t.type == kind then tracks[#tracks + 1] = t end
        end
        if mode == "subs" then
            local off = mp.get_property("sid") == "no"
            v.rows[#v.rows + 1] = { left = "", title = "Off", active = off, right = off and "On Screen" or nil, pill = off,
                act = function() mp.set_property("sid", "no") end, keep = true }
        end
        for _, t in ipairs(tracks) do
            local tags = {}
            if mode == "subs" then
                tags[#tags + 1] = SUBC[t.codec or ""] or (t.codec or ""):upper()
                if t.forced then tags[#tags + 1] = "Forced" end
            else
                tags[#tags + 1] = AUDC[t.codec or ""] or (t.codec or ""):upper()
                tags[#tags + 1] = chans(t["demux-channel-count"])
            end
            if t.external then tags[#tags + 1] = "File" end
            if t.default and not t.selected then tags[#tags + 1] = "Default" end
            local lang = (t.lang or ""):upper():sub(1, 3)
            v.rows[#v.rows + 1] = { left = lang ~= "" and lang ~= "UND" and lang or tostring(t.id), title = track_name(t),
                right = t.selected and (mode == "subs" and "On Screen" or "Playing") or table.concat(tags, " · "),
                pill = t.selected, active = t.selected, keep = true,
                act = function() mp.set_property(mode == "subs" and "sid" or "aid", tostring(t.id)) end }
        end
        if mode == "subs" then
            v.rows[#v.rows + 1] = { left = "+", title = "Load a Subtitle File...", act = function()
                close() mp.commandv("script-message-to", "quickpanel", "add-subs") end }
        end
        v.empty = mode == "subs" and "No subtitles" or "No audio tracks"
        v.most = #v.rows
    elseif mode == "quality" then
        v.title, v.icon = "Quality", "high_quality"
        local login = stream_login()
        if not login then
            v.empty = "Not a Twitch stream"
        else
            load_qualities(login)
            local h = mp.get_property_number("video-params/h")
            local fps = mp.get_property_number("container-fps") or mp.get_property_number("estimated-vf-fps") or 0
            local now = h and string.format("%dp%s", h, fps >= 48 and "60" or "") or ""
            local auto_on = mp.get_property_native("user-data/autoq") == true
            v.rows[#v.rows + 1] = { left = "", title = "Auto", right = auto_on and "On" or "Lower when it lags", pill = auto_on, active = auto_on,
                act = (not auto_on) and function() close() switch_quality(login, "best", true) end or nil }
            for _, q in ipairs(qual.list or {}) do
                local cur = (q == now or (q:gsub("p30$", "p") == now)) and not auto_on
                local label = q == "audio_only" and "Audio Only" or q
                v.rows[#v.rows + 1] = { left = "", title = label, active = cur, right = cur and "Playing" or nil, pill = cur,
                    act = (not cur) and function() close() switch_quality(login, q, false) end or nil }
            end
            v.empty = nil
            if not qual.list then v.rows[#v.rows + 1] = { left = "", title = "Loading qualities...", dim = true } end
        end
        v.most = #v.rows
    elseif mode == "chapters" then
        v.title, v.icon = "Chapters", "format_list_bulleted"
        local cur = mp.get_property_number("chapter", -1)
        for i, c in ipairs(mp.get_property_native("chapter-list") or {}) do
            local title = c.title and c.title ~= "" and not c.title:match("^%s*[Cc]hapter%s*%d*%s*$") and c.title or ("Chapter " .. i)
            v.rows[#v.rows + 1] = { left = clock(c.time), title = title, active = i - 1 == cur,
                right = i - 1 == cur and "Now" or nil, pill = i - 1 == cur,
                act = function() close() mp.commandv("seek", tostring(c.time), "absolute+exact") end }
        end
        v.empty = "No chapters"
        v.most = #v.rows
    end
    return v
end

local view = nil
local dragging_sb, sb_geo = false, nil
local function draw()
    if not open or (mode == "episodes" and not show) then ui:remove() return end
    local ACC = accent()
    view = build()
    local rows = view.rows
    local W = osd_width()
    local visible = math.min(ROWS, math.max(1, view.most))
    local pw = 540
    -- every list (episodes, subtitles, audio): as wide as its longest line needs (300-540)
    do
        local need = 50 + #(view.title or "") * 11 + 60 -- header: icon + title + close
        if view.tabs then need = math.max(need, 40 + #view.tabs * 52) end -- room for the season tabs
        for _, r in ipairs(rows) do
            local lw = (r.left and r.left ~= "") and math.max(48, #r.left * 9.5 + 14) or 0
            local rw = (r.right and r.right ~= "") and (#r.right * 7.6 + 22) or 0
            local tw = #(r.title or "") * 8.2
            need = math.max(need, 26 + lw + tw + 18 + rw + 24 + (#rows > visible and 12 or 0))
        end
        pw = math.floor(math.max(300, math.min(540, need)))
    end
    local tabs_h = view.tabs and 46 or 0
    local top = 70 + tabs_h
    local h = top + visible * 42 + 4
    local px, py = F(W - pw - 24), F(720 - h - 70)
    geo = { panel = { px, py, px + pw, py + h } }
    sb_geo = nil
    local o = {}
    o[#o + 1] = string.format("{\\an7\\pos(0,0)\\blur10\\shad0\\bord0\\1c&H000000&\\1a&HA0&\\p1}%s{\\p0}", rrect(px - 2, py + 3, px + pw + 2, py + h + 8, 15))
    o[#o + 1] = shape(rrect(px, py, px + pw, py + h, 12), "000000", "88", ACC, "40", 1.6)
    -- header
    if view.icon == "episodes" then
        for _, ev in ipairs(episode_icon(px + 31, py + 30, 25, "FFFFFF", "000000", "00", 1.2)) do o[#o + 1] = ev end
    else
        o[#o + 1] = icon(px + 31, py + 30, view.icon, 25)
    end
    o[#o + 1] = text(px + 50, py + 30, 4, fit(view.title, 34), 20, true)
    geo.close = { px + pw - 46, py + 14, px + pw - 14, py + 46 }
    o[#o + 1] = icon(px + pw - 30, py + 30, "close", 22, hot == "close" and "00" or "50")
    -- tabs (seasons): dark track, white pill on the chosen one
    if view.tabs then
        local ty1, ty2 = py + 58, py + 94
        o[#o + 1] = shape(rrect(px + 16, ty1, px + pw - 16, ty2, 12), "000000", "90", ACC, "C0", 1)
        local n = #view.tabs
        local tabw = (pw - 40 - (n - 1) * 4) / math.max(n, 1)
        for i, t in ipairs(view.tabs) do
            local x1 = px + 20 + (i - 1) * (tabw + 4)
            local r = { x1, ty1 + 4, x1 + tabw, ty2 - 4 }
            local id = "t" .. i
            geo[id] = r
            if t.on then o[#o + 1] = shape(rrect(r[1], r[2], r[3], r[4], 10), ACC, "08")
            elseif hot == id then o[#o + 1] = shape(rrect(r[1], r[2], r[3], r[4], 10), "FFFFFF", "D0") end
            local label = tabw >= 90 and ("Season " .. t.n) or tabw >= 46 and ("S" .. t.n) or tostring(t.n)
            o[#o + 1] = text((r[1] + r[3]) / 2, (r[2] + r[4]) / 2, 5, label, 14, t.on, t.on and "00" or (t.dim and "90" or "20"), t.on and "000000" or "FFFFFF")
        end
    end
    -- rows
    scroll = math.max(0, math.min(scroll, #rows - visible))
    local y = py + top - 2
    -- scrollbar on the right when the list is longer than the panel (drag it or click the track)
    local sbw = 0
    if #rows > visible then
        sbw = 12
        local sx, sy1, sy2 = px + pw - 12, y, y + visible * 42 - 6
        local th_ = math.max(30, (sy2 - sy1) * visible / #rows)
        local ty = sy1 + (sy2 - sy1 - th_) * scroll / (#rows - visible)
        local hv = hot == "sb" or dragging_sb
        o[#o + 1] = shape(rrect(sx, sy1, sx + 4, sy2, 2), "FFFFFF", "E8")
        o[#o + 1] = shape(rrect(sx - (hv and 1 or 0), ty, sx + (hv and 5 or 4), ty + th_, 2), "FFFFFF", hv and "30" or "70")
        geo.sb = { sx - 6, sy1, sx + 10, sy2 }
        sb_geo = { y1 = sy1, y2 = sy2, th = th_, n = #rows, vis = visible }
    end
    if #rows == 0 then o[#o + 1] = text(px + pw / 2, y + 20, 5, view.empty or "", 15, false, "60") end
    for i = scroll + 1, math.min(#rows, scroll + visible) do
        local r = rows[i]
        local id = "e" .. i
        local y1, y2 = y, y + 36
        geo[id] = { px + 10, y1, px + pw - 10 - sbw, y2 }
        local dim = r.dim
        local hov = hot == id and not dim and r.act
        o[#o + 1] = shape(rrect(px + 10, y1, px + pw - 10 - sbw, y2, 10), hov and "303030" or "000000", hov and "60" or "A0",
            ACC, r.active and "00" or "B4", r.active and 2 or 1.2)
        local cy = (y1 + y2) / 2
        local lw = 0
        if r.left and r.left ~= "" then
            o[#o + 1] = text(px + 26, cy, 4, r.left, 15, true, dim and "90" or "00")
            lw = math.max(48, #r.left * 9.5 + 14)
        end
        local rw = 0
        if r.right and r.right ~= "" then
            rw = #r.right * 7.6 + 22
            if r.pill then
                o[#o + 1] = shape(rrect(px + pw - 22 - sbw - rw, cy - 11, px + pw - 22 - sbw, cy + 11, 11), ACC, "10")
                o[#o + 1] = text(px + pw - 22 - sbw - rw / 2, cy, 5, r.right, 12, true, "00", "000000")
            else
                o[#o + 1] = text(px + pw - 24 - sbw, cy, 6, r.right, 13, false, "70")
            end
        end
        local tx = px + 26 + lw
        local avail = math.floor((px + pw - 30 - sbw - rw - tx) / 8.2)
        o[#o + 1] = text(tx, cy, 4, fit(r.title, avail), 15, false, dim and "90" or "00")
        y = y + 42
    end
    if #rows > visible then
        if scroll > 0 then o[#o + 1] = icon(px + pw / 2, py + top - 8, "expand_less", 16, "60") end
        if scroll + visible < #rows then o[#o + 1] = icon(px + pw / 2, py + h - 4, "expand_more", 16, "60") end
    end
    ui.data = table.concat(o, "\n")
    ui:update()
end
redraw = function() if open then draw() end end -- (also used by the episode lengths above)

local function inside(r, x, y) return r and x >= r[1] and x <= r[3] and y >= r[2] and y <= r[4] end
local function hit(x, y)
    for id, r in pairs(geo) do
        if id ~= "panel" and inside(r, x, y) then return id end
    end
end

local function choose(i)
    local r = view and view.rows[i]
    if not r or not r.act then return end
    r.act()
    if r.keep and open then draw() end
end
local function pick_tab(i)
    local t = view and view.tabs and view.tabs[i]
    if not t then return end
    season, scroll, hot = t.key, 0, nil
    draw()
end
local function drag_sb(y)
    if not sb_geo then return end
    local frac = (y - sb_geo.y1 - sb_geo.th / 2) / math.max(1, sb_geo.y2 - sb_geo.y1 - sb_geo.th)
    scroll = math.floor(math.max(0, math.min(1, frac)) * (sb_geo.n - sb_geo.vis) + 0.5)
    draw()
end
local function click()
    local x, y = mouse()
    if not x then return end
    if geo.sb and inside(geo.sb, x, y) then dragging_sb = true drag_sb(y) return end
    if not inside(geo.panel, x, y) then close() return end
    local id = hit(x, y)
    if not id then return end
    if id == "close" then close()
    elseif id:match("^t%d+$") then pick_tab(tonumber(id:sub(2)))
    elseif id:match("^e%d+$") then choose(tonumber(id:sub(2))) end
end
local function move(d)
    local rows = view and view.rows or {}
    local i = hot and hot:match("^e(%d+)$") and tonumber(hot:sub(2)) or scroll
    i = math.max(1, math.min(#rows, i + d))
    if i <= scroll then scroll = i - 1 elseif i > scroll + ROWS then scroll = i - ROWS end
    hot = "e" .. i
    draw()
end
local function change_tab(d)
    if not (view and view.tabs) then return end
    for i, t in ipairs(view.tabs) do
        if t.on and view.tabs[i + d] then pick_tab(i + d) return end
    end
end

local function open_popup(m)
    mode = m
    if mode == "episodes" then
        rescan()
        if not show then -- movies: only its sequels/prequels (from skipintro.lua), never the whole folder
            local grp = mp.get_property_native("user-data/ep-group") or {}
            if #grp < 2 then mode = "episodes" return end
            local items = {}
            for _, g in ipairs(grp) do
                items[#items + 1] = { title = g.title, hint = g.sub ~= "" and g.sub or nil, active = g.cur,
                    icon = g.cur and "play_arrow" or nil,
                    value = { "script-message-to", "episodes", "play-index", tostring(g.idx) } }
            end
            mp.commandv("script-message-to", "uosc", "open-menu", utils.format_json({ type = "movie-series", title = "Movies", items = items }))
            mode = "episodes"
            return
        end
        season = show.cur.s
    end
    open, scroll, hot = true, 0, nil
    view = build()
    for i, r in ipairs(view.rows) do
        if r.active then scroll = math.max(0, i - 3) hot = "e" .. i end
    end
    saved_dragging = mp.get_property("window-dragging")
    mp.set_property("window-dragging", "no")
    mp.add_forced_key_binding("MBTN_LEFT", "ep-click", function(e)
        if e.event == "down" then click()
        elseif e.event == "up" and dragging_sb then dragging_sb = false draw() end
    end, { complex = true })
    mp.add_forced_key_binding("MBTN_LEFT_DBL", "ep-dbl", function() end)
    mp.add_forced_key_binding("WHEEL_UP", "ep-wup", function() scroll = scroll - 1 draw() end)
    mp.add_forced_key_binding("WHEEL_DOWN", "ep-wdn", function() scroll = scroll + 1 draw() end)
    mp.add_forced_key_binding("UP", "ep-up", function() move(-1) end, { repeatable = true })
    mp.add_forced_key_binding("DOWN", "ep-down", function() move(1) end, { repeatable = true })
    mp.add_forced_key_binding("LEFT", "ep-left", function() change_tab(-1) end)
    mp.add_forced_key_binding("RIGHT", "ep-right", function() change_tab(1) end)
    local function enter() if hot and hot:match("^e%d+$") then choose(tonumber(hot:sub(2))) end end
    mp.add_forced_key_binding("ENTER", "ep-enter", enter)
    mp.add_forced_key_binding("KP_ENTER", "ep-kpenter", enter)
    mp.add_forced_key_binding("ESC", "ep-esc", function() close() end)
    draw()
end
close = function()
    open, hot, dragging_sb = false, nil, false
    for _, k in ipairs({ "ep-click", "ep-dbl", "ep-wup", "ep-wdn", "ep-up", "ep-down", "ep-left", "ep-right", "ep-enter", "ep-kpenter", "ep-esc" }) do
        mp.remove_key_binding(k)
    end
    ui:remove()
    if saved_dragging then mp.set_property("window-dragging", saved_dragging) saved_dragging = nil end
end
local function toggle(m) return function() if open and mode == m then close() else if open then close() end open_popup(m) end end end
mp.add_key_binding(nil, "open", toggle("episodes"))
mp.add_key_binding(nil, "subs", toggle("subs"))
mp.add_key_binding(nil, "audio", toggle("audio"))
mp.add_key_binding(nil, "chapters", toggle("chapters"))
mp.add_key_binding(nil, "quality", toggle("quality"))

mp.observe_property("mouse-pos", "native", function()
    if not open then return end
    local x, y = mouse()
    if not x then return end
    if dragging_sb then drag_sb(y) return end
    local h = hit(x, y)
    if h ~= hot and (h or not (hot and hot:match("^e"))) then hot = h draw() end
end)
mp.observe_property("osd-dimensions", "native", function() if open then draw() end end)
-- tracks / chapter changed while it's open (another script picked subtitles, the chapter moved on): refresh
for _, p in ipairs({ "track-list", "sid", "aid", "chapter" }) do
    mp.observe_property(p, "native", function() if open and mode ~= "episodes" then draw() end end)
end
mp.register_event("end-file", function() if open then close() end end)
