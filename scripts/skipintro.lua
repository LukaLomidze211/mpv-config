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

mp.observe_property("chapter", "number", function(_, ch)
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
    if mp.get_property_native("user-data/skip-kind") ~= kind then
        mp.set_property_native("user-data/skip-kind", kind)
    end
end)

mp.register_event("end-file", function() mp.set_property_native("user-data/skip-kind", "") end)

mp.add_key_binding(nil, "skip", function()
    if mp.get_property_native("user-data/skip-kind") == "next" then mp.command("playlist-next") return end
    local ch = mp.get_property_number("chapter", -1)
    local count = mp.get_property_number("chapters", 0)
    if ch + 1 < count then
        mp.set_property_number("chapter", ch + 1)
    else
        mp.command("playlist-next")
    end
end)
