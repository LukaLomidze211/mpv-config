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
local function has_next() 
    return mp.get_property_number("playlist-pos", 0) + 1 < mp.get_property_number("playlist-count", 1)
end

-- does this file have opening/ending chapters? then those are used, otherwise the intro/credits
-- found by comparing episodes' audio (skipdetect.lua -> user-data/skip-markers)
local function has_skip_chapters()
    for _, c in ipairs(mp.get_property_native("chapter-list") or {}) do
        if matches(c.title, INTRO) or matches(c.title, WEAK_INTRO) or matches(c.title, OUTRO) then return true end
    end
    return false
end

local marker_kind, intro_end = "", nil
mp.observe_property("time-pos", "number", function(_, t)
    if not t or has_skip_chapters() then return end
    local m = mp.get_property_native("user-data/skip-markers") or {}
    local dur = mp.get_property_number("duration")
    local kind = ""
    if m.intro and t >= m.intro[1] and t < m.intro[2] - 2 then
        kind, intro_end = "intro", m.intro[2]
    elseif m.credits and dur and t >= dur - m.credits and t < dur - 1 then
        kind = has_next() and "next" or "outro"
    end
    marker_kind = kind
    set_kind(kind)
end)

mp.observe_property("chapter", "number", function(_, ch)
    if not has_skip_chapters() then return end
    local kind = ""
    if ch and ch >= 0 then
        local list = mp.get_property_native("chapter-list") or {}
        local c = list[ch + 1]
        if c then
            local has_real_op = false
            for _, x in ipairs(list) do if matches(x.title, INTRO) then has_real_op = true break end end
            if matches(c.title, INTRO) or (not has_real_op and matches(c.title, WEAK_INTRO)) then kind = "intro"
            elseif matches(c.title, OUTRO) then
                -- ending: "Next episode" when there is one, otherwise "Skip ending"
                local pos, n = mp.get_property_number("playlist-pos", 0), mp.get_property_number("playlist-count", 1)
                kind = (pos + 1 < n) and "next" or "outro"
            end
        end
    end
    -- the chapter names, in case they need checking:  mpv console (`) -> print-text ${chapter-list}
    mp.msg.info("chapter " .. tostring(ch) .. " -> " .. (kind == "" and "normal" or kind))
    set_kind(kind)
end)

mp.register_event("end-file", function() mp.set_property_native("user-data/skip-kind", "") end)

local function skip()
    local kind = mp.get_property_native("user-data/skip-kind")
    if kind == "next" then mp.command("playlist-next") return end
    if marker_kind ~= "" and not has_skip_chapters() then -- found by audio matching
        if kind == "intro" and intro_end then mp.commandv("seek", intro_end, "absolute") return end
        if kind == "outro" then mp.commandv("seek", mp.get_property_number("duration", 0) - 0.5, "absolute") return end
    end
    local ch = mp.get_property_number("chapter", -1)
    local count = mp.get_property_number("chapters", 0)
    if ch + 1 < count then
        mp.set_property_number("chapter", ch + 1)
    else
        mp.command("playlist-next")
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
