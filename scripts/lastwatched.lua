-- "Continue watching": remembers the last episode/movie for EACH folder (show).
--   /  (in mpv)                  -> list of recent shows; pick one to continue it
--                                   at the exact spot you stopped
--   "Continue watching" shortcut -> starts mpv and opens that list right away
-- Streams (Twitch/YouTube) are ignored.
local utils = require "mp.utils"
local options = require "mp.options"
local opts = { autoplay = false, max_items = 5 }
options.read_options(opts, "lastwatched")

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
    "ita%-eng", "eng", "yify", "rarbg" }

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

-- short label for the episode: "S02 E03", "Episode 5", or "" for movies
local function episode_label(path)
    local _, name = utils.split_path(path)
    name = name:gsub("%.[^%.]+$", ""):gsub("%b[]", " "):gsub("%b()", " "):gsub("[%._]", " ")
    local s, e = name:match("[Ss](%d+)%s*[Ee](%d+)")
    if s then return ("S%02d E%02d"):format(tonumber(s), tonumber(e)) end
    s, e = name:match("%f[%d](%d+)x(%d+)%f[%D]")
    if s and tonumber(s) < 100 then return ("S%02d E%02d"):format(tonumber(s), tonumber(e)) end
    e = name:match("[Ee]pisode%s*(%d+)") or name:match("[Ee][Pp]?%s?(%d+)%f[%D]")
        or name:match("%s%-%s(%d+)%f[%D]")
    if e then return "Episode " .. tonumber(e) end
    return ""
end

-- episodes: one entry per folder (show). movies (no episode number): one entry per file,
-- so loose movies sitting together in one folder don't replace each other
mp.register_event("file-loaded", function()
    local path = mp.get_property("path", "")
    if path == "" or path == "-" or path:match("^%a+://") then return end   -- skip streams
    if not path:match("^%a:[\\/]") and not path:match("^[\\/]") then
        path = utils.join_path(mp.get_property("working-directory", ""), path)
    end
    local dir = utils.split_path(path)
    local key = episode_label(path) ~= "" and dir or path
    local list, new = load_list(), {}
    table.insert(new, { key = key, folder = dir, file = path, time = os.time() })
    for _, item in ipairs(list) do      -- newest first
        if (item.key or item.folder) ~= key and #new < opts.max_items
            and utils.file_info(item.file) then table.insert(new, item) end   -- drop deleted files
    end
    save_list(new)
end)

-- title: show name from the folder for episodes, movie name from the file for movies
local function movie_name(path)
    local _, name = utils.split_path(path)
    name = name:gsub("%.[^%.]+$", "")
    local year = name:match("%f[%d]((19%d%d))%f[%D]") or name:match("%f[%d]((20%d%d))%f[%D]")
    local c = clean(name)
    if c == "" then c = name end
    if year then
        c = c:gsub("%s*%(?" .. year .. "%)?%s*$", "")
        c = c .. " (" .. year .. ")"
    end
    return c
end

local function open_menu()
    local items = {}
    for _, item in ipairs(load_list()) do
        if utils.file_info(item.file) then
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

mp.add_key_binding(nil, "open-last", open_menu)

if opts.autoplay then
    mp.add_timeout(0.3, function()
        if mp.get_property("path") == nil then open_menu() end
    end)
    -- opened from the "Continue watching" shortcut: go fullscreen when you pick something
    local done = false
    mp.register_event("file-loaded", function()
        if done then return end
        done = true
        mp.set_property_bool("fullscreen", true)
    end)
end
