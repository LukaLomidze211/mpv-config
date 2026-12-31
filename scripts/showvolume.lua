-- Per-show presets: each show (= each folder) remembers its own
--   volume, subtitle delay, audio delay, subtitle size, subtitles on/off,
--   and which subtitle / audio track you picked (by language + name, so it works on every episode).
-- Opening another episode of that show puts all of it back. Streams are ignored.
-- Scope (Settings panel): "This show" (default) = per folder, "All videos" = one shared set for everything.
-- (file name kept as showvolume.lua; saved in ~~/show-volume.json)
local utils = require "mp.utils"
do local m = require "mp.utils" local fj = m.format_json m.format_json = function(v) return (fj(v)) end end -- (one result on every mpv version)
local store = mp.command_native({"expand-path", "~~/show-volume.json"})

local function load()
    local f = io.open(store, "r")
    if not f then return {} end
    local data = utils.parse_json(f:read("*a") or "") f:close()
    return type(data) == "table" and data or {}
end
local function save(data)
    local f = io.open(store, "w")
    if f then f:write(utils.format_json(data)) f:close() end
end

-- an episode has an episode number in its name (S01E05, 1x05, Episode 5, E05, " - 05")
local function is_episode(path)
    local _, name = utils.split_path(path)
    name = name:gsub("%.[^%.]+$", ""):gsub("%b[]", " "):gsub("%b()", " "):gsub("[%._]", " ")
    return name:match("[Ss]%d+%s*[Ee]%d+") or name:match("%f[%d]%d+x%d+%f[%D]") or name:match("[Ee]pisode%s*%d+")
        or name:match("[Ee][Pp]?%s?%d+%f[%D]") or name:match("%s%-%s%d+%f[%D]")
end
-- shows: one preset per folder; movies: one per file (so movies in one folder don't share)
local function folder_of(path)
    if path == "" or path == "-" or path:match("^%a+://") then return nil end
    if not path:match("^%a:[\\/]") and not path:match("^[\\/]") then
        path = utils.join_path(mp.get_property("working-directory", ""), path)
    end
    if is_episode(path) then
        mp.set_property_native("user-data/preset-kind", "show")
        return (utils.split_path(path)):lower()
    end
    mp.set_property_native("user-data/preset-kind", "movie")
    return path:lower()
end

local function current_track(kind)
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == kind and t.selected then return { lang = t.lang or "", title = t.title or "" } end
    end
    return nil
end

-- pick the track that matches the saved language + name (or at least the language)
local function select_track(kind, want)
    if type(want) ~= "table" then return end
    local best, best_score = nil, 0
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == kind then
            local score = 0
            if (t.lang or "") == want.lang then score = score + 2 end
            if (t.title or "") == want.title and want.title ~= "" then score = score + 3 end
            if score > best_score then best, best_score = t, score end
        end
    end
    if best then mp.set_property_number(kind == "sub" and "sid" or "aid", best.id) end
end

local current_key, applying = nil, false
local current_folder = nil

local function scope() local d = load() return d._scope == "all" and "all" or "show" end
local function key_for(folder) if not folder then return nil end return scope() == "all" and "*" or folder end
mp.set_property_native("user-data/preset-scope", scope())

local function apply_saved()
    if not current_key then return end
    local p = load()[current_key]
    if type(p) == "number" then p = { volume = p } end -- older saves: volume only
    if type(p) ~= "table" then return end
    applying = true
    if p.volume then mp.set_property_number("volume", p.volume) end
    if p.sub_delay then mp.set_property_number("sub-delay", p.sub_delay) end
    if p.audio_delay then mp.set_property_number("audio-delay", p.audio_delay) end
    if p.sub_scale then mp.set_property_number("sub-scale", p.sub_scale) end
    if p.sub_visible ~= nil then mp.set_property_bool("sub-visibility", p.sub_visible) end
    select_track("audio", p.audio)
    select_track("sub", p.sub)
    mp.add_timeout(0.6, function() applying = false end)
end

mp.register_event("file-loaded", function()
    current_folder = folder_of(mp.get_property("path", ""))
    current_key = key_for(current_folder)
    apply_saved()
end)

-- save 1.5 s after the last change (so scrolling/holding a key doesn't write 20 times)
local function save_now()
    if not current_key then return end
    local data = load()
    data[current_key] = {
        volume = math.floor(mp.get_property_number("volume", 100) + 0.5),
        sub_delay = mp.get_property_number("sub-delay", 0),
        audio_delay = mp.get_property_number("audio-delay", 0),
        sub_scale = mp.get_property_number("sub-scale", 1),
        sub_visible = mp.get_property_bool("sub-visibility", true),
        sub = current_track("sub"),
        audio = current_track("audio"),
    }
    save(data)
end
local save_timer = mp.add_timeout(1.5, save_now)
save_timer:kill()

-- Settings panel: "This show" / "All videos"
mp.register_script_message("scope", function(which)
    local data = load()
    data._scope = which == "all" and "all" or nil
    save(data)
    mp.set_property_native("user-data/preset-scope", which == "all" and "all" or "show")
    current_key = key_for(current_folder)
    save_now() -- what you have now becomes the saved set for the new scope
end)

local function changed()
    if applying or not current_key then return end
    save_timer:kill() save_timer:resume()
end
for _, prop in ipairs({ "volume", "sub-delay", "audio-delay", "sub-scale", "sub-visibility", "sid", "aid" }) do
    mp.observe_property(prop, "native", changed)
end
