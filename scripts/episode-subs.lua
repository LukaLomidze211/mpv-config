-- Finds a separately downloaded subtitle for the episode you're watching, even when
-- its file name is different from the video's. It matches by episode number
-- (S01E05, 1x05, Ep 05, " - 05" ...) and looks in the video's folder and in its
-- subtitle folders ("Subs", "Subtitles", "English"... and the folders inside them).
-- Other folders (e.g. other movies next to the video) are never searched.
local utils = require "mp.utils"

local SUB_EXT = { srt = true, ass = true, ssa = true, vtt = true, sub = true }

local function episode_key(name)
    local n = name:lower()
    -- S01E05 / s1e5
    local s, e = n:match("s(%d%d?)%s*[%._%-]?%s*e(%d%d?%d?)")
    if s then return tonumber(s) .. "x" .. tonumber(e) end
    -- 1x05
    s, e = n:match("[^%d](%d%d?)x(%d%d%d?)[^%d]")
    if s then return tonumber(s) .. "x" .. tonumber(e) end
    -- strip things that look like numbers but aren't episodes
    n = n:gsub("%d%d%d%d?p", " "):gsub("[xh]%.?26[45]", " "):gsub("10%-?bit", " ")
         :gsub("%[[%x]+%]", " "):gsub("[%(%[]%d%d%d%d[%)%]]", " "):gsub("5%.1", " "):gsub("2%.0", " ")
    -- Ep 05 / Episode 5 / E05
    e = n:match("ep?i?s?o?d?e?%s*[%._%-]?%s*(%d%d?%d?)[^%d]")
    if e then return "x" .. tonumber(e) end
    -- " - 05" (anime style)
    e = n:match("%s%-%s(%d%d?%d?)[^%d]")
    if e then return "x" .. tonumber(e) end
    -- "Show 05": a single standalone 1-3 digit number
    local found = {}
    for num in n:gmatch("[^%d%a](%d%d?%d?)[^%d%a]") do table.insert(found, num) end
    if #found == 1 then return "x" .. tonumber(found[1]) end
    return nil
end

-- compare "1x5" with "x5": if one side has no season, compare only the episode
local function same_episode(a, b)
    if a == b then return true end
    local ea, eb = a:match("x(%d+)$"), b:match("x(%d+)$")
    if a:sub(1, 1) == "x" or b:sub(1, 1) == "x" then return ea == eb end
    return false
end

local function is_sub_dir(name)
    local n = name:lower()
    return n:find("sub") or n:find("eng") or n:find("srt")
end

-- in_subdir: whether the file is inside a subtitle folder (then it surely belongs to this video)
local function sub_files(dir, out, depth, in_subdir)
    local files = utils.readdir(dir, "files") or {}
    for _, f in ipairs(files) do
        local ext = f:match("%.([^%.]+)$")
        if ext and SUB_EXT[ext:lower()] then table.insert(out, { path = utils.join_path(dir, f), in_subdir = in_subdir }) end
    end
    if depth > 0 then
        for _, d in ipairs(utils.readdir(dir, "dirs") or {}) do
            -- top level: only subtitle folders; inside one, any folder ("Subs/<episode name>/")
            if in_subdir or is_sub_dir(d) then sub_files(utils.join_path(dir, d), out, depth - 1, true) end
        end
    end
    return out
end

-- first word of the show's name ("Invincible", "Silo"...), to tell its subtitles apart from
-- other files in the same folder
local function first_word(name)
    return (name:lower():gsub("^%b[]", ""):match("%a%a+"))
end

mp.register_event("file-loaded", function()
    local path = mp.get_property("path", "")
    if path == "-" or path:match("^%a+://") then return end      -- streams: nothing to do
    local dir, name = utils.split_path(path)
    local key = episode_key(" " .. name .. " ")
    if not key then return end

    -- subtitles mpv already loaded from outside the video file
    local loaded = {}
    for _, t in ipairs(mp.get_property_native("track-list", {})) do
        if t.type == "sub" and t["external-filename"] then loaded[t["external-filename"]:lower()] = true end
    end

    local added = 0
    local show = first_word(name)
    for _, s in ipairs(sub_files(dir, {}, 2, false)) do
        local sub = s.path
        local _, sname = utils.split_path(sub)
        local skey = episode_key(" " .. sname .. " ")
        -- a subtitle loose in the same folder must also name the same show
        local same_show = s.in_subdir or (show and sname:lower():find(show, 1, true))
        if skey and same_show and same_episode(key, skey) and not loaded[sub:lower()] then
            mp.commandv("sub-add", sub, added == 0 and "select" or "auto")
            added = added + 1
        end
    end
    if added > 0 then mp.osd_message("Subtitles found: " .. added, 2) end
end)
