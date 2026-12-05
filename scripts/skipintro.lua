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
    return n
end
local function same_show(a, b)
    local ka, kb = show_key(a), show_key(b)
    return ka == "" or kb == "" or ka == kb
end

-- the next playlist entry of the same show (a folder of mixed files: skips other shows/movies)
local function next_index()
    local list = mp.get_property_native("playlist") or {}
    local pos = mp.get_property_number("playlist-pos", 0)
    local cur = list[pos + 1]
    if not cur or not cur.filename then return nil end
    local function base(f) return (f:match("([^/\\]+)$") or f) end
    for i = pos + 2, #list do
        if list[i].filename and same_show(base(list[i].filename), base(cur.filename)) then return i - 1 end
    end
end
local function has_next() return next_index() ~= nil end
local function play_next()
    local i = next_index()
    if i then mp.commandv("playlist-play-index", i) end
end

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
    local scene = chapter_kind ~= "" and chapter_scene or marker_scene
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
    if chapter_kind == "" and marker_kind ~= "" then -- found by audio matching
        if kind == "intro" and intro_end then mp.commandv("seek", intro_end, "absolute") return end
        if kind == "outro" then mp.commandv("seek", mp.get_property_number("duration", 0) - 0.5, "absolute") return end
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
