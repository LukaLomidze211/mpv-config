-- Skip intro / ending (files without such chapters: see skipdetect.lua, which finds them by
-- comparing the audio of episodes).
-- Skip intro / ending: when the current chapter is an opening or ending
-- (chapter named "Opening", "OP", "Intro", "Ending", "ED", "Outro", "Credits"...),
-- a "Skip intro" / "Skip ending" button appears above the bottom-right of the video
-- (drawn by uosc, elements/SkipButton.lua). Click it or press Enter to jump to the
-- next chapter (or the next episode if it's the last chapter).

local INTRO = { "^op%d*$", "^op%d*[%s%-_:]", "opening", "^opening", "theme song" }
-- "Intro" / "Prologue" chapters are often the cold open (real story before the opening),
-- so they only count as the opening when the file has no real "Opening"/"OP" chapter
local WEAK_INTRO = { "^intro$", "^intro[%s%-_:]", "^introduction" }
-- "Post-credits scene", "After credits", "Stinger"... are story, not ending
local SCENE = { "post", "after", "stinger", "mid.?credit", "epilogue", "bonus" }
local OUTRO = { "^ed%d*$", "^ed%d*[%s%-_:]", "ending", "outro", "credits", "^preview" }

local function matches(title, patterns)
    title = (title or ""):lower():gsub("^%s+", "")
    for _, p in ipairs(patterns) do
        if title:find(p) then return true end
    end
    return false
end

mp.set_property_native("user-data/skip-kind", "")

local function set_kind(kind)
    if mp.get_property_native("user-data/skip-kind") ~= kind then
        mp.set_property_native("user-data/skip-kind", kind)
    end
end
-- the show's name from a file name: "Invincible.2021.S04E06.1080p..." -> "invincible",
-- "[Group] Fullmetal Alchemist - 051 - Title" -> "fullmetal alchemist" ("" = can't tell)
local function show_key(name)
    local n = name:lower():gsub("%.[^%.]+$", "")
    n = n:gsub("^www%.%S+%s*%-%s*", "")          -- "www.Site.org - " in front
    n = n:gsub("^%s*%b[]", ""):gsub("^%s*%b()", "") -- "[Group] " in front
    local cut = n:find("s%d+%s*e%d+") or n:find("%d+x%d%d") or n:find("[%s%._%-]e%d+[%s%._v]")
        or n:find("[%s%._]ep%.?%s*%d") or n:find("episode") or n:find("%s%-%s+%d")
    if cut then n = n:sub(1, cut - 1) end
    n = n:gsub("[%(%[]?%d%d%d%d[%)%]]?", " ")     -- years
    n = n:gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    if not cut then n = n:gsub("%s%d%d?%d?$", "") end -- "Show 05" -> "show"
    return n, cut ~= nil
end
-- a movie's title without the release junk: "Dune.Part.Two.2024.2160p.WEB-DL" -> "dune part two"
local JUNK = {}
for w in ("1080p 720p 2160p 480p 4k uhd bluray blu ray brrip bdrip webrip web dl webdl hdtv remastered extended unrated directors cut x264 x265 h264 h265 hevc avc aac ac3 dts ddp5 10bit yify yts rarbg proper repack imax"):gmatch("%S+") do JUNK[w] = true end
local function movie_title(name)
    local n = name:lower():gsub("%.[^%.]+$", "")
    n = n:gsub("^www%.%S+%s*%-%s*", ""):gsub("^%s*%b[]", "")
    n = n:gsub("[%._]", " "):gsub("[%[%]%(%)]", " ")
    local words = {}
    for w in n:gmatch("%S+") do
        if (w:match("^%d%d%d%d$") and tonumber(w) >= 1900 and tonumber(w) <= 2100) or JUNK[w] then break end
        words[#words + 1] = w:gsub("[^%w']", "")
    end
    return table.concat(words, " ")
end
-- episodes: the same show name. Movies: one title starts with the other, so sequels go together
-- ("Dune" / "Dune Part Two", "Back To The Future" / "... Part II", "Kill Bill Vol 1" / "Vol 2"),
-- other movies in the same folder don't
local function same_show(a, b)
    local ka, ea = show_key(a)
    local kb, eb = show_key(b)
    if ka == "" or kb == "" then return true end
    if ea ~= eb then return false end
    if ea then return ka == kb end
    local ta, tb = movie_title(a), movie_title(b)
    if ta == "" or tb == "" then return false end
    if #ta > #tb then ta, tb = tb, ta end
    if tb == ta or tb:sub(1, #ta + 1) == ta .. " " then return true end
    -- "Kill Bill Vol 1" / "Kill Bill Vol 2", "Toy Story 2" / "Toy Story 3": same title, other number
    local ba, bb = ta:gsub("%s+%w+$", ""), tb:gsub("%s+%w+$", "")
    return ba ~= "" and ba == bb and ta:match("%s(%w+)$"):match("^[%divx]+$") ~= nil and tb:match("%s(%w+)$"):match("^[%divx]+$") ~= nil
end

-- Previous / next of the same show, in watching order - not the folder's name order (which puts
-- "toy.story.2.1999" before "toy.story.1995"): episodes by season + episode, movies by year
-- (else the number in the title: "Vol 2", "Part 3").
local function base(f) return (f:match("([^/\\]+)$") or f) end
local ROMAN = { i = 1, ii = 2, iii = 3, iv = 4, v = 5, vi = 6, vii = 7, viii = 8, ix = 9, x = 10 }
local function order_key(name)
    local n = name:lower():gsub("%b[]", " ")
    local se, ep = n:match("s(%d+)%s*e(%d+)")
    if se then return tonumber(se) * 100000 + tonumber(ep) end
    local a, b = n:match("%f[%d](%d+)x(%d%d)%f[%D]")
    if a and tonumber(a) < 100 then return tonumber(a) * 100000 + tonumber(b) end
    ep = n:match("[%s%._]e[p]?%.?%s*(%d+)") or n:match("episode%s*(%d+)") or n:match("%s%-%s+(%d+)")
    if ep then return tonumber(ep) end
    local year = n:match("%f[%d]((19%d%d))%f[%D]") or n:match("%f[%d]((20%d%d))%f[%D]")
    if year then return tonumber(year) * 100 end
    local t = movie_title(name)
    local num = t:match("%s(%d+)$")
    if num then return tonumber(num) end
    local r = t:match("%s(%a+)$")
    if r and ROMAN[r] then return ROMAN[r] end
    return 0 -- (no number: the first one)
end
local function series()
    local list = mp.get_property_native("playlist") or {}
    local pos = mp.get_property_number("playlist-pos", 0)
    local cur = list[pos + 1]
    if not cur or not cur.filename then return nil end
    local group = {}
    for i, item in ipairs(list) do
        if item.filename and (i == pos + 1 or same_show(base(item.filename), base(cur.filename))) then
            group[#group + 1] = { idx = i - 1, key = order_key(base(item.filename)), name = base(item.filename):lower() }
        end
    end
    table.sort(group, function(x, y)
        if x.key ~= y.key then return x.key < y.key end
        return x.name < y.name
    end)
    for g, e in ipairs(group) do
        if e.idx == pos then return group, g end
    end
end
local function next_index()
    local group, g = series()
    return group and group[g + 1] and group[g + 1].idx or nil
end
local function prev_index()
    local group, g = series()
    return group and group[g - 1] and group[g - 1].idx or nil
end
-- episodes: episodes.lua knows every season in the library (other folders too) -> user-data/ep-nav
-- {prev = path, next = path}. Movies / anything else: the playlist order above.
local function target(which)
    local nav = mp.get_property_native("user-data/ep-nav") or {}
    local list = mp.get_property_native("playlist") or {}
    local p = nav[which]
    if p then
        local np = p:gsub("/", "\\"):lower()
        for i, item in ipairs(list) do
            if item.filename and item.filename:gsub("/", "\\"):lower() == np then return { idx = i - 1, file = p } end
        end
        return { file = p }
    end
    if next(nav) ~= nil or mp.get_property_native("user-data/ep-has-list") then return nil end
    local idx = which == "next" and next_index() or prev_index()
    if idx and list[idx + 1] then return { idx = idx, file = list[idx + 1].filename } end
end
local function go(which)
    local t = target(which)
    if not t then return end
    mp.set_property_native("pause", false) -- previous/next always plays, even if this one was paused
    if t.idx then mp.commandv("playlist-play-index", t.idx) else mp.commandv("loadfile", t.file, "replace") end
end
local function has_next() return target("next") ~= nil end

-- control bar previous/next buttons: only shown when there is a previous/next episode (or sequel)
---------------------------------------------------------------- previews for those buttons
-- Hovering Previous/Next shows a still from that episode/movie with its name (drawn by uosc,
-- elements/Button.lua, from user-data/ep-prev-info / ep-next-info).
local utils = require "mp.utils"
local TW, TH = 384, 216
local MPV = "mpv"
do
    local conf = io.open(mp.command_native({ "expand-path", "~~/script-opts/thumbfast.conf" }), "r")
    if conf then
        for line in conf:lines() do
            local p = line:match("^%s*mpv_path%s*=%s*(.-)%s*$")
            if p and p ~= "" then MPV = p end
        end
        conf:close()
    end
end
local THUMBS = mp.command_native({ "expand-path", "~~/cache/thumbs" })
local function hash(str)
    local h = 5381
    for i = 1, #str do h = (h * 33 + str:byte(i)) % 4294967296 end
    return string.format("%08x", h)
end

-- nice name: "Silo.S02E04.The.Harmonium.1080p..." -> "Silo", "S02 E04 · The Harmonium";
-- "Dune.Part.Two.2024.2160p..." -> "Dune Part Two", "2024"
local function title_case(t)
    if t:find("%u") then return t end -- (has capitals already: keep the original)
    return (t:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end))
end
local function pretty(name)
    local n = name:gsub("%.[^%.]+$", ""):gsub("^www%.%S+%s*%-%s*", ""):gsub("%b[]", " ")
    n = n:gsub("[%._]", " "):gsub("%s+", " ")
    -- (ep_title: a number at the start is the episode's name, not a year - "S03E16.1912.1080p" = "1912")
    local function clean(t, ep_title)
        local words = {}
        for w in t:gmatch("%S+") do
            local lw = w:lower():gsub("[%[%]%(%)]", "")
            local year = lw:match("^%d%d%d%d$") and tonumber(lw) >= 1900 and tonumber(lw) <= 2100
            if year and ep_title and #words == 0 then year = false end
            if year or JUNK[lw] or lw:match("^%d+p$") then break end
            words[#words + 1] = w:gsub("[%[%]%(%)]", "")
        end
        return (table.concat(words, " "):gsub("%s*%-%s*$", ""))
    end
    local a, se, ep, b = n:match("^(.-)%s*[Ss](%d+)%s*[Ee](%d+)(.*)$")
    if not a then a, ep, b = n:match("^(.-)%s+%-%s+[Ee][Pp]?(%d+)(.*)$") end
    if not a then a, ep, b = n:match("^(.-)%s+%-%s+(%d+)(.*)$") end
    if a and ep then
        local show = clean(a)
        local label = se and string.format("S%02d E%02d", tonumber(se), tonumber(ep)) or ("Episode " .. tonumber(ep))
        local title = clean(((b or ""):gsub("^%s*v%d+%s*$", ""):gsub("^%s*v%d+%s+", " "):gsub("^%s*%-?%s*", "")), true)
        return show ~= "" and title_case(show) or label, title ~= "" and (label .. "  ·  " .. title_case(title)) or label
    end
    local year = n:match("[%(%[%s]((19%d%d))[%)%]%s]") or n:match("[%(%[%s]((20%d%d))[%)%]%s]") or n:match("%s((19%d%d))$") or n:match("%s((20%d%d))$")
    return title_case(clean(n)), year or ""
end

-- clean title for the top bar / window: "Rick and Morty · S09 E07 · Mortgully The Last Rickforest",
-- "Dune Part Two (2024)" (local files only; streams keep their own title)
-- (a title given from outside - Streamlink sets the stream's title this way - is left alone)
local outside_title = mp.get_property("force-media-title") or ""
local we_set = false
mp.register_event("start-file", function()
    if we_set then mp.set_property("force-media-title", outside_title) we_set = false end
end)
mp.register_event("file-loaded", function()
    local path = mp.get_property("path") or ""
    if outside_title ~= "" or path == "" or path == "-" or path:match("^%a+://") or path:match("^fd://") then return end
    if not utils.file_info(path) then return end
    local name = path:match("([^/\\]+)$") or path
    local title, sub = pretty(name)
    if title == "" then return end
    local t = sub ~= "" and (sub:match("^%d%d%d%d$") and (title .. " (" .. sub .. ")") or (title .. "  ·  " .. sub)) or title
    mp.set_property("force-media-title", t)
    we_set = true
end)

local preview_job = 0
local function make_thumb(file, key, done)
    local out = utils.join_path(THUMBS, hash(file) .. ".bgra")
    local info = utils.file_info(out)
    if info and info.size == TW * TH * 4 then done(out) return end
    mp.command_native({ name = "subprocess", playback_only = false, args = { "cmd", "/c", "mkdir", (THUMBS:gsub("/", "\\")) } })
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { MPV, "--no-config", "--msg-level=all=no", "--start=12%", "--frames=1", "--no-audio", "--sid=no", "--hwdec=no",
            "--vf=scale=w=" .. TW .. ":h=" .. TH .. ":force_original_aspect_ratio=decrease,pad=w=" .. TW .. ":h=" .. TH .. ":x=-1:y=-1,format=bgra",
            "--o=" .. out, "--of=rawvideo", "--ovc=rawvideo", "--", file } },
        function()
            local i = utils.file_info(out)
            done(i and i.size == TW * TH * 4 and out or nil)
        end)
end

local function publish_neighbours()
    local tp, tn = target("prev"), target("next")
    -- movies: the "Episode List" button lists only this movie's sequels/prequels (none = no button)
    local nav = mp.get_property_native("user-data/ep-nav") or {}
    local grp = {}
    if next(nav) == nil and not mp.get_property_native("user-data/ep-has-list") then
        local group = series()
        local list = mp.get_property_native("playlist") or {}
        local pos = mp.get_property_number("playlist-pos", 0)
        if group and #group > 1 then
            for _, e in ipairs(group) do
                local f = list[e.idx + 1] and list[e.idx + 1].filename
                if f then
                    local title, sub = pretty(f:match("([^/\\]+)$") or f)
                    grp[#grp + 1] = { idx = e.idx, title = title, sub = sub, cur = e.idx == pos }
                end
            end
        end
    end
    mp.set_property_native("user-data/ep-group", grp)
    mp.set_property_native("user-data/ep-has-group", #grp > 1)
    mp.set_property_native("user-data/ep-prev", tp ~= nil)
    mp.set_property_native("user-data/ep-next", tn ~= nil)
    -- at the end of a video: go on only to the next episode/sequel of the same thing; otherwise
    -- stay on the last frame (don't roll on into other movies that happen to be in the folder)
    -- (next one in another folder: we open it ourselves at the end, see eof-reached below)
    mp.set_property("keep-open", (tn and tn.idx) and "yes" or "always")
    preview_job = preview_job + 1
    local job = preview_job
    local list = mp.get_property_native("playlist") or {}
    for _, side in ipairs({ { "prev", tp }, { "next", tn } }) do
        local which, t = side[1], side[2]
        local item = t and { filename = t.file }
        if not item then
            mp.set_property_native("user-data/ep-" .. which .. "-info", {})
        else
            local file = item.filename
            local title, sub = pretty(file:match("([^/\\]+)$") or file)
            local info = { title = title, sub = sub, w = TW, h = TH }
            mp.set_property_native("user-data/ep-" .. which .. "-info", info)
        end
    end
end
mp.observe_property("playlist-pos", "number", publish_neighbours)
mp.observe_property("playlist-count", "number", publish_neighbours)
mp.observe_property("user-data/ep-nav", "native", publish_neighbours)
mp.add_key_binding(nil, "prev-ep", function() go("prev") end)
mp.add_key_binding(nil, "next-ep", function() go("next") end)
local function play_next() go("next") end
-- the episode ended and the next one is in another folder (next season): open it
mp.observe_property("eof-reached", "bool", function(_, eof)
    if not eof then return end
    local t = target("next")
    if t and not t.idx then go("next") end
end)

-- which parts have their own chapters? Those are used; whatever has no chapter (e.g. a file with
-- only a "Credits" chapter: its opening) comes from comparing episodes' audio
-- (skipdetect.lua -> user-data/skip-markers)
local function chapter_parts()
    local op, ed = false, false
    for _, c in ipairs(mp.get_property_native("chapter-list") or {}) do
        if matches(c.title, INTRO) or matches(c.title, WEAK_INTRO) then op = true end
        if matches(c.title, OUTRO) and not matches(c.title, SCENE) then ed = true end
    end
    return op, ed
end
local function has_skip_chapters() local op, ed = chapter_parts() return op or ed end

local chapter_kind, marker_kind, intro_end = "", "", nil
-- post-credits scene (start time, 0 = none): a second button "Post-Credits Scene" next to
-- "Next episode" while the credits run
local chapter_scene, marker_scene, marker_mid = 0, 0, false
mp.set_property_native("user-data/skip-scene", 0)
local function update()
    set_kind(chapter_kind ~= "" and chapter_kind or marker_kind)
    -- custom: the "Post-Credits Scene" button is turned off (it showed up on movies that have none)
    local scene = 0
    if mp.get_property_native("user-data/skip-scene") ~= scene then mp.set_property_native("user-data/skip-scene", scene) end
end

mp.observe_property("time-pos", "number", function(_, t)
    if not t then return end
    local op_ch, ed_ch = chapter_parts()
    local m = mp.get_property_native("user-data/skip-markers") or {}
    local dur = mp.get_property_number("duration")
    local kind, scene, mid = "", 0, false
    if not op_ch and m.intro and t >= m.intro[1] and t < m.intro[2] - 2 then
        kind, intro_end = "intro", m.intro[2]
    elseif not ed_ch and m.credits and dur and t >= dur - m.credits and t < dur - 1 then
        kind = has_next() and "next" or "outro"
        -- scenes after the credits began ({starts, ends} in seconds before the end): offer the
        -- next one; while one is playing, a movie shows no "Skip ending"
        for _, sc in ipairs(m.scenes or {}) do
            local from, to = dur - sc[1], dur - sc[2]
            if t >= from and t < to then
                if kind == "outro" then kind = "" end
            elseif from > t + 1 and scene == 0 then
                scene = from
                -- a later scene still to come = this one is mid-credits
                mid = (sc ~= m.scenes[#m.scenes]) and sc[2] > 20
            end
        end
    end
    if mid ~= marker_mid then marker_mid = mid mp.set_property_native("user-data/skip-scene-mid", mid) end
    if kind ~= marker_kind or scene ~= marker_scene then marker_kind, marker_scene = kind, scene update() end
end)

mp.observe_property("chapter", "number", function(_, ch)
    local kind, scene = "", 0
    if ch and ch >= 0 then
        local list = mp.get_property_native("chapter-list") or {}
        local c = list[ch + 1]
        if c then
            local has_real_op = false
            for _, x in ipairs(list) do if matches(x.title, INTRO) then has_real_op = true break end end
            if matches(c.title, INTRO) or (not has_real_op and matches(c.title, WEAK_INTRO)) then kind = "intro"
            elseif matches(c.title, OUTRO) and not matches(c.title, SCENE) then
                -- ending: "Next episode" when there is one, otherwise "Skip ending"
                kind = has_next() and "next" or "outro"
                -- a chapter after the credits that isn't a preview etc. = post-credits scene
                local after = list[ch + 2]
                if after and (matches(after.title, SCENE) or not matches(after.title, OUTRO)) then scene = after.time end
            end
        end
    end
    -- the chapter names, in case they need checking:  mpv console (`) -> print-text ${chapter-list}
    mp.msg.info("chapter " .. tostring(ch) .. " -> " .. (kind == "" and "normal" or kind))
    chapter_kind, chapter_scene = kind, scene
    update()
end)

mp.register_event("end-file", function()
    chapter_kind, marker_kind, chapter_scene, marker_scene = "", "", 0, 0
    mp.set_property_native("user-data/skip-kind", "")
    mp.set_property_native("user-data/skip-scene", 0)
end)

local function skip()
    local kind = mp.get_property_native("user-data/skip-kind")
    if kind == "next" then play_next() return end
    -- Skip Ending (nothing of this show after it): stop on the last frame, paused - don't roll
    -- on into whatever other file is next in the folder
    if kind == "outro" then
        mp.set_property_native("pause", true)
        mp.commandv("seek", math.max(0, mp.get_property_number("duration", 0) - 0.5), "absolute")
        return
    end
    if chapter_kind == "" and marker_kind ~= "" then -- found by audio matching
        if kind == "intro" and intro_end then mp.commandv("seek", intro_end, "absolute") return end
    end
    local ch = mp.get_property_number("chapter", -1)
    local count = mp.get_property_number("chapters", 0)
    if ch + 1 < count then
        mp.set_property_number("chapter", ch + 1)
    else
        play_next()
    end
end

mp.add_key_binding(nil, "skip", skip)

-- Enter: skip intro / next episode while that button is showing, otherwise next chapter
mp.add_key_binding(nil, "enter", function()
    local kind = mp.get_property_native("user-data/skip-kind") or ""
    if kind ~= "" then skip() return end
    mp.command("no-osd add chapter 1")
    mp.commandv("script-message-to", "golive", "flash-chapter", "next")
end)

-- jump past the credits to the post-credits scene
mp.add_key_binding(nil, "scene", function()
    local t = mp.get_property_native("user-data/skip-scene") or 0
    if t > 0 then mp.commandv("seek", t, "absolute") end
end)
