-- 1) Settings panel (the gear button on the right, or D). Tabs:
--      Sync      subtitle delay, audio delay (+ step size)
--      Subtitles size, on/off
--      Video     zoom, aspect ratio, crop, rotate
--      Playback  speed
--    Sliders: drag, scroll on them, or use − / + (hold to repeat). Click a number to type a
--    value (Enter = apply, Esc = cancel). Esc, D or a click outside closes the panel.
-- 2) Help sheet (H / F1, or "Shortcuts" in the panel): every key and button explained; click a key to change it.
-- 3) Audio menu (audio button): just the audio tracks / languages.
local utils = require "mp.utils"
do local m = require "mp.utils" local fj = m.format_json m.format_json = function(v) return (fj(v)) end end -- (one result on every mpv version)

-- Which extras are set up on this PC (they need a free key in script-opts/*.conf - see EXTRAS.md).
-- Features that aren't set up are simply not shown.
local function conf_value(file, key)
    local f = io.open(mp.command_native({ "expand-path", "~~/script-opts/" .. file .. ".conf" }), "r")
    if not f then return "" end
    local v = ""
    for line in f:lines() do
        local k, x = line:match("^%s*([%w_%-]+)%s*=%s*(.-)%s*$")
        if k == key then v = x end
    end
    f:close()
    return v
end
local READY = {
    translate = conf_value("subtrans", "gemini_key") ~= "",  -- AI subtitle translation (Google Gemini)
    download = conf_value("opensubs", "api_key") ~= "",      -- subtitle downloads (OpenSubtitles)
    cast = conf_value("trakt", "client_id") ~= "",           -- cast panel, posters, ratings (Trakt)
}
local TR_LANG = conf_value("subtrans", "language") ~= "" and conf_value("subtrans", "language") or "Georgian"

local function osd_width()
    local _, _, aspect = mp.get_osd_size()
    return 720 * ((aspect and aspect > 0) and aspect or 16 / 9)
end
local function F(n) return math.floor(n + 0.5) end
local function len(s) return #(s:gsub("[\128-\191]", "")) end -- letters, not bytes
local function rect(x1, y1, x2, y2) return string.format("m %d %d l %d %d l %d %d l %d %d", F(x1), F(y1), F(x2), F(y1), F(x2), F(y2), F(x1), F(y2)) end
local function rrect(x1, y1, x2, y2, r)
    x1, y1, x2, y2 = F(x1), F(y1), F(x2), F(y2)
    r = math.floor(math.min(r, (x2 - x1) / 2, (y2 - y1) / 2))
    local k = F(r * 0.4477)
    return string.format("m %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d",
        x1 + r, y1, x2 - r, y1, x2 - k, y1, x2, y1 + k, x2, y1 + r, x2, y2 - r, x2, y2 - k, x2 - k, y2, x2 - r, y2,
        x1 + r, y2, x1 + k, y2, x1, y2 - k, x1, y2 - r, x1, y1 + r, x1, y1 + k, x1 + k, y1, x1 + r, y1)
end
-- panel font
local FONT = (function() -- custom: the whole player uses one font: osd-font in mpv.conf
    local f = mp.get_property("options/osd-font") or ""
    if f == "" or f == "sans-serif" then return "Verdana" end
    return f
end)()
local function shape(path, fill, fill_a, edge, edge_a, bord)
    -- fill and outline are two separate layers: a border on a see-through fill overlaps it along
    -- the inside of the edge, which showed up as a faint inner ring / speckles on the buttons
    local out = string.format("{\\an7\\pos(0,0)\\blur0.4\\shad0\\bord0\\1c&H%s&\\1a&H%s&\\p1}%s{\\p0}", fill, fill_a, path)
    if bord and bord > 0 and edge_a ~= "FF" then
        out = out .. "\n" .. string.format("{\\an7\\pos(0,0)\\blur0.4\\shad0\\bord%s\\1a&HFF&\\3c&H%s&\\3a&H%s&\\p1}%s{\\p0}",
            bord, edge or "000000", edge_a, path)
    end
    return out
end
-- Title Case for labels: every word starts with a capital, except small joining words
-- (to, the, of, on, or...) unless they come first. One-letter words ("1 s") and numbers stay as they are.
local SMALL = {}
for w in ("a an the and but or nor for so yet to of in on at by as with from into via vs per off"):gmatch("%S+") do SMALL[w] = true end
local function title(str)
    if type(str) ~= "string" then return str end
    local first = true
    return (str:gsub("(%S+)", function(word)
        local lead, core = word:match("^([%(%[\"']*)(.*)$")
        local bare = core:lower():gsub("[^%a]", "")
        local out = word
        if #bare > 1 and core:match("^%l") and (first or not SMALL[bare]) then
            out = lead .. core:sub(1, 1):upper() .. core:sub(2)
        end
        first = false
        return out
    end))
end
local function text(x, y, an, s, fs, bold, a, color)
    s = title(s)
    return string.format("{\\an%d\\pos(%d,%d)\\fn" .. FONT .. "%s\\fs%d\\bord1.2\\shad0\\1c&H%s&\\3c&H000000&\\3a&H80&\\1a&H%s&}%s",
        an, F(x), F(y), bold and "\\b1" or "", fs, color or "FFFFFF", a or "00", s)
end
local function icon(x, y, name, fs, a)
    return string.format("{\\an5\\pos(%d,%d)\\fnMaterialIconsRound-Regular\\fs%d\\bord1.2\\shad0\\1c&HFFFFFF&\\3c&H000000&\\3a&H80&\\1a&H%s&}%s",
        F(x), F(y), fs, a or "00", name)
end
local function inside(r, x, y) return r and x >= r[1] and x <= r[3] and y >= r[2] and y <= r[4] end
local function mouse()
    local pos = mp.get_property_native("mouse-pos")
    local _, h = mp.get_osd_size()
    if not pos or not h or h == 0 then return nil end
    return pos.x * 720 / h, pos.y * 720 / h
end

---------------------------------------------------------------- what the panel can change
local sync_step = 0.1
local SYNC_STEPS = { 0.05, 0.1, 0.5, 1 }

local function crop_to(ratio)
    if not ratio then mp.set_property("video-crop", "") return end
    local p = mp.get_property_native("video-params")
    if not p or not p.w or not p.h then return end
    local w, h = p.w, p.h
    if w / h > ratio then
        local nw = math.floor(h * ratio / 2) * 2
        mp.set_property("video-crop", string.format("%dx%d+%d+0", nw, h, math.floor((w - nw) / 2)))
    else
        local nh = math.floor(w / ratio / 2) * 2
        mp.set_property("video-crop", string.format("%dx%d+0+%d", w, nh, math.floor((h - nh) / 2)))
    end
end
local crop_now = nil

local function delay_fmt(v) return (string.format("%+.2f", v):gsub("0$", "")) .. " s" end
local function aspect_is(r) return math.abs((mp.get_property_number("video-aspect-override", -1) or -1) - r) < 0.01 end
local function speed_is(s) return math.abs(mp.get_property_number("speed", 1) - s) < 0.001 end
local function rot_is(d) return mp.get_property_number("video-rotate", 0) == d end
-- subtitle font (kept in ~~/quickpanel.json, used for every video)
local PREFS = mp.command_native({ "expand-path", "~~/quickpanel.json" })
local prefs = {}
do
    local f = io.open(PREFS, "r")
    if f then prefs = utils.parse_json(f:read("*a") or "") or {} f:close() end
end
local function save_prefs()
    local f = io.open(PREFS, "w")
    if f then f:write(utils.format_json(prefs)) f:close() end
end
-- player colour (accent): seek bar, volume ring, time ring, highlights here. Light shades only,
-- so dark text on them stays readable.
local ACCENTS = { { "White", "FFFFFF" }, { "Sky", "7CC4FF" }, { "Mint", "6EE7B7" }, { "Lime", "B5E36B" },
    { "Amber", "FFC857" }, { "Coral", "FF8A80" }, { "Pink", "FF8FD1" }, { "Lavender", "B9A6FF" } }
local function bgr(rgb) return rgb:sub(5, 6) .. rgb:sub(3, 4) .. rgb:sub(1, 2) end
local ACC = bgr(prefs.accent or "FFFFFF")
local function apply_accent(rgb)
    ACC = bgr(rgb)
    mp.set_property_native("user-data/accent", rgb)
    mp.commandv("change-list", "script-opts", "append", "uosc-color=foreground=" .. rgb)
end
apply_accent(prefs.accent or "FFFFFF")
-- subtitle colour + look (Classic / Glow / Neon / Shadow), remembered
local OUTLINE_COLOR = mp.get_property("sub-outline-color") and "sub-outline-color" or "sub-border-color"
function apply_sub_look()
    local c = prefs.sub_color or "FFFFFF"
    local look = prefs.sub_look or "classic"
    local text, edge, blur, shadow, shadow_col = c, "000000", 0, 0, "#80000000"
    if look == "glow" then text, edge, blur = "FFFFFF", c, 5 -- white letters, soft coloured glow
    elseif look == "neon" then text, edge, blur, shadow = c, c, 7, 1.5 -- coloured letters + same-colour glow
    elseif look == "shadow" then blur, shadow, shadow_col = 1, 3, "#B0000000" end -- soft drop shadow
    mp.set_property("sub-color", "#" .. text)
    mp.set_property(OUTLINE_COLOR, "#" .. edge)
    mp.set_property_number("sub-blur", blur)
    mp.set_property_number("sub-shadow-offset", shadow)
    mp.set_property("sub-shadow-color", shadow_col)
end
if prefs.sub_color or prefs.sub_look then apply_sub_look() end
local function set_accent(rgb)
    prefs.accent = rgb save_prefs()
    apply_accent(rgb)
end
-- Plain subs (.srt) use sub-font. Anime-style (.ass) subs bring their own fonts, so for those
-- "All subs" swaps just the font name in every style - their layout, colours and signs stay.
-- New font files are only seen when the subtitle track is re-opened, so apply_font does that.
function font_all() return prefs.font_all ~= false end -- on unless you picked "Plain subs"
function apply_font(reopen)
    mp.set_property("sub-ass-override", "yes")
    mp.set_property("sub-font", prefs.sub_font or "sans-serif")
    if font_all() and prefs.sub_font then
        mp.set_property_native("sub-ass-style-overrides", { "FontName=" .. prefs.sub_font })
    else
        mp.set_property_native("sub-ass-style-overrides", {})
    end
    if reopen then -- re-open the subtitle track so it picks up new fonts / overrides
        local sid = mp.get_property("sid", "no")
        if sid ~= "no" then mp.set_property("sid", "no") mp.set_property("sid", sid) end
    end
end
apply_font(false)
function font_short()
    local f = prefs.sub_font or "Default"
    return #f > 16 and (f:sub(1, 15) .. "…") or f
end
function set_override(all)
    prefs.font_all = all save_prefs()
    apply_font(true)
end
-- dark see-through box behind (plain) subtitles
local function box_color()
    local op = math.max(0, math.min(100, prefs.sub_box_op or 60))
    mp.set_property("sub-back-color", string.format("#%02X000000", F(op * 2.55)))
end
mp.set_property_native("user-data/sub-box-opacity", prefs.sub_box_op or 60)
mp.observe_property("user-data/sub-box-opacity", "number", function(_, v)
    if not v then return end
    if v ~= (prefs.sub_box_op or 60) then prefs.sub_box_op = v save_prefs() end
    box_color()
end)
function set_box(on, quiet)
    if not quiet then prefs.sub_box = on or nil save_prefs() end
    box_color()
    if not pcall(mp.set_property, "sub-border-style", on and "background-box" or "outline-and-shadow") then
        mp.set_property("sub-border-style", on and "opaque-box" or "outline-and-shadow")
    end
end
if prefs.sub_box then set_box(true, true) end
if prefs.sub_bold ~= nil then mp.set_property_bool("sub-bold", prefs.sub_bold) end
-- thickness of the dark outline around letters (newer mpv calls it sub-outline-size); remembered
OUTLINE_PROP = mp.get_property("sub-outline-size") and "sub-outline-size" or "sub-border-size"
OUTLINE_DEFAULT = mp.get_property_number(OUTLINE_PROP, 3)
if prefs.sub_outline then mp.set_property_number(OUTLINE_PROP, prefs.sub_outline) end
mp.observe_property(OUTLINE_PROP, "number", function(_, v)
    if v and prefs.sub_outline ~= v and (prefs.sub_outline or v ~= OUTLINE_DEFAULT) then prefs.sub_outline = v save_prefs() end
end)
local function scope_is(w) return (mp.get_property_native("user-data/preset-scope") or "show") == w end
-- where sync / subtitle size / volume / tracks are remembered (handled by showvolume.lua)
local SCOPE_ROW = { kind = "choice", label = "Save for", icon = "save", options = {
    { function() return (mp.get_property_native("user-data/preset-kind") == "movie") and "This movie" or "This show" end,
      function() mp.commandv("script-message-to", "showvolume", "scope", "show") mp.set_property_native("user-data/preset-scope", "show") end, function() return scope_is("show") end,
      function() return (mp.get_property_native("user-data/preset-kind") == "movie") and "movie" or "tv" end },
    { "All videos", function() mp.commandv("script-message-to", "showvolume", "scope", "all") mp.set_property_native("user-data/preset-scope", "all") end, function() return scope_is("all") end, "video_library" },
} }

-- which bottom-bar buttons show (Settings > Buttons); uosc.conf hides a button while user-data/hide-<key> is true
local BUTTONS = {
    { "prevnext", "Previous / Next", "skip_next" }, { "volume", "Volume", "volume_up" }, { "startover", "Start Over", "replay" },
    { "chapters", "Chapters", "format_list_bulleted" }, { "episodes", "Episode List", "video_library" }, { "subs", "Subtitles", "subtitles" },
    { "audio", "Audio", "graphic_eq" }, { "cast", "Cast", "groups" }, { "chat", "Twitch Chat", "chat" },
    { "comments", "YouTube Comments", "comment" }, { "rewind", "Rewind / Back to Live", "history" }, { "fullscreen", "Fullscreen", "crop_free" },
}
-- Each kind of video has its own set: which buttons apply to it, and which are on by default.
-- Your changes are saved per kind (prefs.btn[kind][key] = true/false).
local BTN_KINDS = {
    { "movie", "Movie", { "prevnext", "volume", "episodes", "subs", "audio", "cast", "fullscreen" },
      { volume = true, subs = true, audio = true, cast = true, fullscreen = true } },
    { "show", "Show", { "prevnext", "volume", "episodes", "subs", "audio", "cast", "fullscreen" },
      { prevnext = true, volume = true, episodes = true, subs = true, audio = true, cast = true, fullscreen = true } },
    { "youtube", "YouTube", { "prevnext", "volume", "startover", "chapters", "subs", "comments", "fullscreen" },
      { volume = true, chapters = true, comments = true, fullscreen = true } },
    { "stream", "Stream", { "volume", "chat", "rewind", "fullscreen" },
      { volume = true, chat = true, rewind = true, fullscreen = true } },
    { "vod", "VOD", { "volume", "startover", "chat", "rewind", "fullscreen" },
      { volume = true, chat = true, fullscreen = true } },
}
if not READY.cast then
    for _, kd in ipairs(BTN_KINDS) do
        for i = #kd[3], 1, -1 do if kd[3][i] == "cast" then table.remove(kd[3], i) end end
    end
end
local BTN_INFO, KIND_OF = {}, {}
for _, b in ipairs(BUTTONS) do BTN_INFO[b[1]] = b end
for _, kd in ipairs(BTN_KINDS) do KIND_OF[kd[1]] = kd end
prefs.btn = type(prefs.btn) == "table" and prefs.btn or {}
local function btn_on(kind, key)
    local kd = KIND_OF[kind]
    local mine = prefs.btn[kind]
    if mine and mine[key] ~= nil then return mine[key] end
    return kd[4][key] == true
end
-- what's playing now
local function current_kind()
    if mp.get_property_native("user-data/live") then return "stream" end
    if mp.get_property_native("user-data/twitch-vod") or mp.get_property_native("user-data/live-vod") or mp.get_property_native("user-data/vod-live") then return "vod" end
    local path = mp.get_property("path") or ""
    if path:match("twitch%.tv/videos/") then return "vod" end
    if path:match("twitch%.tv/") then return "stream" end
    if path:match("^%a+://") then return "youtube" end
    return mp.get_property_native("user-data/preset-kind") == "show" and "show" or "movie"
end
local now_kind = "movie"
local function apply_buttons()
    now_kind = current_kind()
    local kd = KIND_OF[now_kind]
    local applies = {}
    for _, key in ipairs(kd[3]) do applies[key] = true end
    for _, b in ipairs(BUTTONS) do
        mp.set_property_native("user-data/hide-" .. b[1], not (applies[b[1]] and btn_on(now_kind, b[1])))
    end
end
apply_buttons()
for _, pr in ipairs({ "path", "user-data/live", "user-data/twitch-vod", "user-data/live-vod", "user-data/vod-live", "user-data/preset-kind" }) do
    mp.observe_property(pr, "native", function() apply_buttons() end)
end
local edit_kind = nil -- the kind shown in Settings > Buttons (the one playing, until you pick another)
local BTN_TAB = nil
local function button_rows()
    local kind = edit_kind or now_kind
    local rows = {}
    -- which kind you're setting up
    local opts = {}
    for _, kd in ipairs(BTN_KINDS) do
        opts[#opts + 1] = { kd[2] .. (kd[1] == now_kind and " •" or ""),
            function() edit_kind = kd[1] if BTN_TAB then BTN_TAB.rows = button_rows() end end,
            function() return kd[1] == (edit_kind or now_kind) end }
    end
    rows[1] = { kind = "choice", label = "Buttons for", icon = "category", options = opts }
    local cur
    for i, key in ipairs(KIND_OF[kind][3]) do
        local b = BTN_INFO[key]
        if (i - 1) % 4 == 0 then cur = { kind = "toggles", items = {} } rows[#rows + 1] = cur end
        cur.items[#cur.items + 1] = { label = b[2], icon = b[3],
            get = function() return btn_on(kind, key) end,
            set = function(v)
                prefs.btn[kind] = prefs.btn[kind] or {}
                prefs.btn[kind][key] = v save_prefs()
                apply_buttons()
            end }
    end
    return rows
end

-- rows: slider = {prop, label, min, max, step(fn), fmt, zero}, choice = {label, options}
local TABS = {
    { name = "Sync", icon = "sync", rows = {
        { kind = "choice", label = "Step", icon = "straighten", options = {
            { "0.05 s", function() sync_step = 0.05 end, function() return sync_step == 0.05 end },
            { "0.1 s", function() sync_step = 0.1 end, function() return sync_step == 0.1 end },
            { "0.5 s", function() sync_step = 0.5 end, function() return sync_step == 0.5 end },
            { "1 s", function() sync_step = 1 end, function() return sync_step == 1 end },
        } },
        { kind = "slider", prop = "sub-delay", label = "Subtitle delay", icon = "subtitles", min = -5, max = 5, zero = 0, step = function() return sync_step end, fmt = delay_fmt, typed = true },
        { kind = "slider", prop = "audio-delay", label = "Audio delay", icon = "graphic_eq", min = -5, max = 5, zero = 0, step = function() return sync_step end, fmt = delay_fmt, typed = true, slow = true },
        SCOPE_ROW,
    } },
    { name = "Subtitles", icon = "subtitles", rows = {
        { kind = "toggles", items = {
            { label = "Show subtitles", icon = "visibility",
              get = function() return mp.get_property_bool("sub-visibility") end,
              set = function(v) mp.set_property_bool("sub-visibility", v) end },
            { label = "User Font Style to All Subs", icon = "style",
              get = function() return font_all() end, set = function(v) set_override(v) end },
            { label = "Dark box behind subtitles", icon = "branding_watermark",
              get = function() return prefs.sub_box == true end, set = function(v) set_box(v) if open then draw() end end },
            { label = "Bold subtitles", icon = "format_bold",
              get = function() return mp.get_property_bool("sub-bold") end,
              set = function(v) prefs.sub_bold = v save_prefs() mp.set_property_bool("sub-bold", v) if open then draw() end end },
        } },
        -- (2nd row: 7 switches don't fit in one)
        { kind = "toggles", items = {
            { label = "Capital letters", icon = "text_fields",
              get = function() return mp.get_property_native("user-data/sub-caps") == true end,
              set = function(v)
                  mp.set_property_native("user-data/sub-caps", v) -- (shows right away; subcaps.lua does the rest)
                  mp.commandv("script-message-to", "subcaps", "set", v and "on" or "off")
                  if open then draw() end
              end },
            -- each subtitle with its Georgian translation right above it (Alt+G)
            { label = "Dual subtitles: Original + " .. TR_LANG, icon = "translate", needs = "translate",
              get = function() return mp.get_property_native("user-data/sub-dual") == true end,
              set = function(v) mp.commandv("script-message-to", "subtrans", "dual", v and "on" or "off") end },
            -- a translation that's still going carries on after the player is closed
            { label = "Keep Translating After Closing", icon = "autorenew", needs = "translate",
              get = function() return mp.get_property_native("user-data/subtrans-bg") ~= false end,
              set = function(v)
                  mp.set_property_native("user-data/subtrans-bg", v)
                  mp.commandv("script-message-to", "subtrans", "background", v and "on" or "off")
                  if open then draw() end
              end },
        } },
        -- subtitle text colour: the same swatches as the player colour (plain subtitles; styled
        -- anime subtitles keep their own colours)
        { kind = "colors", label = "Subtitle colour", icon = "format_color_text",
          get = function() return prefs.sub_color or "FFFFFF" end,
          set = function(rgb) prefs.sub_color = rgb save_prefs() apply_sub_look() end,
          -- the look (Classic / Glow / Neon / Shadow) is the button at the end of the row: click = next look
          looks = { { "classic", "Classic" }, { "glow", "Glow" }, { "neon", "Neon" }, { "shadow", "Shadow" } },
          look_get = function() return prefs.sub_look or "classic" end,
          look_set = function(v) prefs.sub_look = v save_prefs() apply_sub_look() end },
        -- only shows while the dark-box switch above is on
        { kind = "slider", prop = "user-data/sub-box-opacity", label = "Dark box opacity", icon = "opacity", min = 0, max = 100, zero = 60,
          step = function() return 5 end, fmt = function(v) return F(v) .. "%" end, typed = true, int = true,
          show = function() return prefs.sub_box == true end },
        { kind = "slider", prop = "sub-scale", label = "Size", icon = "format_size", min = 0.5, max = 2, zero = 1, step = function() return 0.05 end, fmt = function(v) return F(v * 100) .. "%" end, typed = true, scale = 100 },
        -- the dark edge around the letters (separate from Bold)
        { kind = "slider", prop = OUTLINE_PROP, label = "Letter outline", icon = "line_weight", min = 0, max = 8, zero = OUTLINE_DEFAULT,
          step = function() return 0.5 end, fmt = function(v) return string.format("%.1f", v) end, typed = true },
        { kind = "choice", action = true, label = "Subtitle file", icon = "attach_file", options = {
            { "Add", function() mp.command("script-message-to quickpanel add-subs") end, function() return false end, "note_add" },
            { "Choose", function() mp.command("script-message-to quickpanel subs-menu") end, function() return false end, "format_list_bulleted" },
            { "Download", function() if open then close() end mp.command("script-binding opensubs/search") end, function() return false end, "download", needs = "download" },
            { "Translate", function() if open then close() end mp.command("script-binding subtrans/translate") end, function() return false end, "translate", needs = "translate" },
        } },
        { kind = "choice", action = true, label = "Font", icon = "font_download", options = {
            { function() return font_short() end, function() mp.command("script-message-to quickpanel font-menu") end, function() return false end, "text_fields" },
            { "Add font", function() mp.command("script-message-to quickpanel add-font") end, function() return false end, "add" },
        } },
        SCOPE_ROW,
    } },
    { name = "Video", icon = "movie", rows = {
        { kind = "slider", prop = "video-zoom", label = "Zoom", icon = "zoom_in", min = -1, max = 1, zero = 0, step = function() return 0.05 end,
          fmt = function(v) return F(2 ^ v * 100) .. "%" end },
        { kind = "slider", prop = "brightness", label = "Brightness", icon = "brightness_6", min = -50, max = 50, zero = 0, step = function() return 5 end,
          fmt = function(v) return string.format("%+d", F(v)) end, typed = true, int = true },
        { kind = "choice", label = "Aspect", icon = "aspect_ratio", options = {
            { "Auto", function() mp.set_property("video-aspect-override", "no") end, function() return (mp.get_property_number("video-aspect-override", -1) or -1) <= 0 end },
            { "16:9", function() mp.set_property("video-aspect-override", "16:9") end, function() return aspect_is(16 / 9) end },
            { "4:3", function() mp.set_property("video-aspect-override", "4:3") end, function() return aspect_is(4 / 3) end },
            { "21:9", function() mp.set_property("video-aspect-override", "64:27") end, function() return aspect_is(64 / 27) end },
        } },
        { kind = "choice", label = "Crop", icon = "crop", options = {
            { "Off", function() crop_now = nil crop_to(nil) end, function() return crop_now == nil end },
            { "16:9", function() crop_now = "16:9" crop_to(16 / 9) end, function() return crop_now == "16:9" end },
            { "21:9", function() crop_now = "21:9" crop_to(64 / 27) end, function() return crop_now == "21:9" end },
            { "4:3", function() crop_now = "4:3" crop_to(4 / 3) end, function() return crop_now == "4:3" end },
        } },
        { kind = "choice", label = "Rotate", icon = "rotate_right", options = {
            { "0°", function() mp.set_property_number("video-rotate", 0) end, function() return rot_is(0) end },
            { "90°", function() mp.set_property_number("video-rotate", 90) end, function() return rot_is(90) end },
            { "180°", function() mp.set_property_number("video-rotate", 180) end, function() return rot_is(180) end },
            { "270°", function() mp.set_property_number("video-rotate", 270) end, function() return rot_is(270) end },
        } },
    } },
    { name = "Player", icon = "tune", rows = {
        { kind = "slider", prop = "speed", label = "Speed", icon = "speed", min = 0.25, max = 2, zero = 1, step = function() return 0.05 end,
          fmt = function(v) return string.format("%.2f×", v) end, typed = true },
        { kind = "choice", label = "Quick", icon = "bolt", options = {
            { "0.75×", function() mp.set_property_number("speed", 0.75) end, function() return speed_is(0.75) end },
            { "1×", function() mp.set_property_number("speed", 1) end, function() return speed_is(1) end },
            { "1.25×", function() mp.set_property_number("speed", 1.25) end, function() return speed_is(1.25) end },
            { "1.5×", function() mp.set_property_number("speed", 1.5) end, function() return speed_is(1.5) end },
            { "2×", function() mp.set_property_number("speed", 2) end, function() return speed_is(2) end },
        } },
        { kind = "colors", label = "Player colour", icon = "palette" },
        -- how "Add subtitles" / "Add font" let you pick the file
        { kind = "choice", label = "File picker", icon = "folder_open", options = {
            { "mpv", function() prefs.picker = "mpv" save_prefs() if open then draw() end end, function() return prefs.picker ~= "windows" end },
            { "Windows", function() prefs.picker = "windows" save_prefs() if open then draw() end end, function() return prefs.picker == "windows" end },
        } },
    } },
    -- switch bottom-bar buttons on / off (hover a switch to see which button it is)
    { name = "Buttons", icon = "smart_button", rows = button_rows() },
}
BTN_TAB = TABS[#TABS]
-- (extras that aren't set up: their switches and buttons are left out)
for _, tb in ipairs(TABS) do
    for _, row in ipairs(tb.rows) do
        for _, key in ipairs({ "items", "options" }) do
            if type(row[key]) == "table" then
                for i = #row[key], 1, -1 do
                    local need = row[key][i].needs
                    if need and not READY[need] then table.remove(row[key], i) end
                end
            end
        end
    end
end
local function reset_tab(t)
    if t.name == "Sync" then mp.set_property_number("sub-delay", 0) mp.set_property_number("audio-delay", 0)
    elseif t.name == "Subtitles" then mp.set_property_number("sub-scale", 1) mp.set_property_bool("sub-visibility", true)
    elseif t.name == "Video" then
        mp.set_property_number("video-zoom", 0) mp.set_property_number("video-pan-x", 0) mp.set_property_number("video-pan-y", 0)
        mp.set_property_number("brightness", 0)
        mp.set_property("video-aspect-override", "no") mp.set_property_number("video-rotate", 0) crop_now = nil crop_to(nil)
    elseif t.name == "Player" then mp.set_property_number("speed", 1)
    elseif t.name == "Buttons" then
        prefs.btn[edit_kind or now_kind] = nil save_prefs() -- (back to the defaults for this kind)
        apply_buttons()
        t.rows = button_rows()
    end
end

---------------------------------------------------------------- panel state + drawing
local panel = mp.create_osd_overlay("ass-events")
panel.res_y = 720
local open, tab = false, 1
local geo, act = {}, {}        -- id -> hit rect / id -> what clicking does
local hot, pressed = nil, nil
local dragging = nil           -- slider row being dragged
local preview = {}             -- prop -> value shown while dragging (audio delay is applied slower)
local editing, edit_text = nil, ""
local repeat_timer, repeat_delay = nil, nil
local last_apply = 0

local function value(row) return preview[row.prop] or mp.get_property_number(row.prop, row.zero) end
local draw
local function set(row, v, live)
    local span = row.max - row.min -- typing can go a bit past the slider ends
    v = math.max(row.min - span, math.min(row.max + span, v))
    if row.prop == "speed" or row.prop == "sub-scale" then v = math.max(0.1, v) end
    v = row.int and F(v) or math.floor(v * 100 + 0.5) / 100
    if live and row.slow then
        preview[row.prop] = v
        if mp.get_time() - last_apply > 0.16 then last_apply = mp.get_time() mp.set_property_number(row.prop, v) end
    else
        preview[row.prop] = nil
        mp.set_property_number(row.prop, v)
    end
    draw()
end
local function bump(row, dir) set(row, value(row) + dir * row.step()) end

-- text width (Verdana-like metrics, in 720-high units) - used to size buttons and segments
local WB = { 0.348,0.456,0.521,0.838,0.696,1.002,0.872,0.306,0.457,0.457,0.523,0.838,0.38,0.415,0.38,0.365,0.696,0.696,0.696,0.696,0.696,0.696,0.696,0.696,0.696,0.696,0.4,0.4,0.838,0.838,0.838,0.58,1.0,0.774,0.762,0.734,0.83,0.683,0.683,0.821,0.837,0.372,0.372,0.775,0.637,0.995,0.837,0.85,0.733,0.85,0.77,0.72,0.682,0.812,0.774,1.103,0.771,0.724,0.725,0.457,0.365,0.457,0.838,0.5,0.5,0.675,0.716,0.593,0.716,0.678,0.435,0.716,0.712,0.343,0.343,0.665,0.343,1.042,0.712,0.687,0.716,0.716,0.493,0.595,0.478,0.712,0.652,0.924,0.645,0.652,0.582,0.712,0.365,0.712,0.838 }
local function tw(s, fs)
    local w = 0
    for i = 1, #s do -- (mpv's Lua has no utf8 library: count bytes, a multi-byte letter counts once)
        local c = s:byte(i)
        if c >= 32 and c < 127 then w = w + WB[c - 31] elseif c >= 192 then w = w + 0.75 end
    end
    return w * fs * 0.84
end

local close, finish_edit -- (defined further down)

---------------------------------------------------------------- animation
-- every animated value glides towards its target; while anything is still moving the panel
-- redraws ~60 times a second, otherwise it only redraws when something changes
local anim, busy, anim_timer = {}, false, nil
local function A(key, target, speed, eps)
    local now = mp.get_time()
    local a = anim[key]
    if not a then anim[key] = { v = target, t = now } return target end
    local dt = math.min(0.1, now - a.t)
    a.t = now
    a.v = a.v + (target - a.v) * (1 - math.exp(-dt * (speed or 16)))
    if math.abs(a.v - target) < (eps or 0.01) then a.v = target else busy = true end
    return a.v
end
local function mixA(a_off, a_on, f) -- blend two hex alphas
    local x, y = tonumber(a_off, 16), tonumber(a_on, 16)
    return string.format("%02X", F(x + (y - x) * math.max(0, math.min(1, f))))
end
local function mixC(c1, c2, f) -- blend two BGR hex colours
    local out = ""
    for i = 1, 5, 2 do
        local x, y = tonumber(c1:sub(i, i + 1), 16), tonumber(c2:sub(i, i + 1), 16)
        out = out .. string.format("%02X", F(x + (y - x) * f))
    end
    return out
end
-- fade everything in a drawing (k = 0 invisible .. 1 normal)
local function fade(o, k)
    if k >= 0.999 then return o end
    local base = string.format("%02X", F(255 * (1 - k)))
    for i, line in ipairs(o) do
        line = line:gsub("\\([13])a&H(%x%x)&", function(n, a)
            return "\\" .. n .. "a&H" .. string.format("%02X", F(255 - (255 - tonumber(a, 16)) * k)) .. "&"
        end)
        o[i] = line:gsub("([^\n]+)", "{\\1a&H" .. base .. "&\\3a&H" .. base .. "&}%1")
    end
    return o
end

---------------------------------------------------------------- pieces
local RAD = 7
local function glyph(x, y, name, fs, color, a)
    return string.format("{\\an5\\pos(%d,%d)\\fnMaterialIconsRound-Regular\\fs%d\\bord0\\shad0\\1c&H%s&\\1a&H%s&}%s", F(x), F(y), fs, color, a or "00", name)
end
-- icon + label centred together as one line (libass measures it, so it's exactly centred).
-- Drawn twice with the same layout: once showing only the icon (moved down a little so it lines
-- up with the text), once showing only the text.
local ICON_DY = 4
local function icon_label(cx, cy, ic, label, col, a, fs)
    label = title(label)
    fs = fs or 15
    if not ic then
        return string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\bord0\\shad0\\1c&H%s&\\1a&H%s&}%s", F(cx), F(cy - 1), FONT, fs, col, a, label)
    end
    local fmt = "{\\an5\\pos(%d,%d)\\bord0\\shad0\\1c&H%s&\\fnMaterialIconsRound-Regular\\fs18\\1a&H%s&}%s{\\fn" .. FONT .. "\\b1\\fs" .. fs .. "\\1a&H%s&}\\h\\h%s"
    return string.format(fmt, F(cx), F(cy + ICON_DY - 2), col, a, ic, "FF", label) .. "\n" ..
        string.format(fmt, F(cx), F(cy - 2), col, "FF", ic, a, label)
end
local function label_w(label, ic, fs) return tw(label, fs or 15) + (ic and 25 or 0) end
-- plain button (for actions like "Add subtitles")
local function button(o, id, r, label, ic)
    geo[id] = r
    local f = A("hv" .. id, hot == id and 1 or 0, 22)
    local pr = pressed == id
    o[#o + 1] = shape(rrect(r[1], r[2], r[3], r[4], RAD), "FFFFFF", pr and "40" or mixA("EC", "C0", f), "FFFFFF", mixA("B0", "60", f), 1)
    o[#o + 1] = icon_label((r[1] + r[3]) / 2, (r[2] + r[4]) / 2, ic, label, pr and "000000" or "FFFFFF", "00")
end
-- icon-only round button (header, − / +): just the icon, a soft circle shows on hover
local function ghost(o, id, cx, cy, ic, size, tip)
    local rr = size / 2 + 7
    geo[id] = { cx - rr, cy - rr, cx + rr, cy + rr }
    local f = A("hv" .. id, hot == id and 1 or 0, 22)
    local pr = pressed == id
    if f > 0.01 or pr then
        o[#o + 1] = shape(rrect(cx - rr, cy - rr, cx + rr, cy + rr, rr), "FFFFFF", pr and "A0" or mixA("FF", "D8", f))
    end
    o[#o + 1] = glyph(cx, cy, ic, size, "FFFFFF", mixA("30", "00", f))
    return f, tip
end
-- row title as just an icon; its name shows in a tooltip on hover
local tips = {}
local function row_icon(o, id, x, y, row)
    geo[id] = { x - 4, y - 15, x + 28, y + 15 }
    local f = A("hv" .. id, hot == id and 1 or 0, 22)
    o[#o + 1] = glyph(x + 12, y, row.icon, 24, "FFFFFF", mixA("38", "00", f))
    if f > 0.01 then tips[#tips + 1] = { x + 12, y + 19, row.label, f } end
end
-- row title: small icon + name
local function row_label(o, x, y, row)
    if row.icon then o[#o + 1] = glyph(x + 9, y, row.icon, 18, "FFFFFF", "40") x = x + 26 end -- (unused now)
    o[#o + 1] = text(x, y, 4, row.label, 14, false, "30", "E8E8E8")
end
-- one bar with the options joined; a white pill slides to the chosen one
-- spread items over a width: equal parts when they fit, otherwise share the extra space
local function spread(natural, room)
    local n, sum, mx = #natural, 0, 0
    for _, w in ipairs(natural) do sum = sum + w mx = math.max(mx, w) end
    local out = {}
    for i, w in ipairs(natural) do
        -- (too wide all together: everything shrinks to fit instead of running out of the panel)
        out[i] = (mx * n <= room) and room / n or (sum > room and w * room / sum) or w + math.max(0, room - sum) / n
    end
    return out
end
local function segmented(o, id, x, y, opts, room)
    local h = 30
    local nat = {}
    for i, op in ipairs(opts) do nat[i] = label_w(op.label, op.icon) + 26 end
    local widths = spread(nat, room - 6)
    local total = 0
    for _, w in ipairs(widths) do total = total + w end
    o[#o + 1] = shape(rrect(x, y, x + total + 6, y + h, RAD + 2), "000000", "90", ACC, "C0", 1)
    local cx, sel = x + 3, nil
    local pos = {}
    for i, op in ipairs(opts) do
        pos[i] = { cx, y + 3, cx + widths[i], y + h - 3 }
        if op.on then sel = i end
        cx = cx + widths[i]
    end
    if sel then
        local px1 = A(id .. "px", pos[sel][1], 18, 0.3)
        local px2 = A(id .. "pw", pos[sel][3], 18, 0.3)
        o[#o + 1] = shape(rrect(px1, y + 3, px2, y + h - 3, RAD), ACC, "08")
    end
    for i, op in ipairs(opts) do
        local sid = id .. "o" .. i
        geo[sid] = pos[i]
        local f = A("hv" .. sid, (hot == sid and i ~= sel) and 1 or 0, 22)
        if f > 0.01 then o[#o + 1] = shape(rrect(pos[i][1], pos[i][2], pos[i][3], pos[i][4], RAD), "FFFFFF", mixA("FF", "D0", f)) end
        local on = i == sel
        o[#o + 1] = icon_label((pos[i][1] + pos[i][3]) / 2, (pos[i][2] + pos[i][4]) / 2, op.icon, op.label, on and "000000" or "FFFFFF", on and "00" or "18")
        act[sid] = op.click
    end
end
-- on/off switch
local function toggle(o, id, x, cy, on)
    local w, h = 46, 26
    local r = { x, cy - h / 2, x + w, cy + h / 2 }
    geo[id] = r
    local f = A(id .. "k", on and 1 or 0, 18)
    local hv = A("hv" .. id, hot == id and 1 or 0, 22)
    o[#o + 1] = shape(rrect(r[1], r[2], r[3], r[4], h / 2), "000000", "80", "FFFFFF", mixA("A8", "70", hv), 1)
    if f > 0.01 then o[#o + 1] = shape(rrect(r[1], r[2], r[3], r[4], h / 2), ACC, mixA("FF", "00", f)) end
    local kx, kr = r[1] + h / 2 + (w - h) * f, h / 2 - 4
    o[#o + 1] = shape(rrect(kx - kr, cy - kr, kx + kr, cy + kr, kr), mixC("D0D0D0", "1E1E1E", f), "00")
end

draw = function()
    if not open then panel:remove() return end
    busy = false
    geo, act = {}, {}
    local W = osd_width()
    local t = TABS[tab]
    -- height from the rows in this tab
    local h = 120
    for _, row in ipairs(t.rows) do
        if not row.show or row.show() then h = h + 48 end
    end
    local pw = 500
    local k = A("open", 1, 14)
    local px, py = F(W - pw - 24), F(720 - h - 70 + (1 - k) * 16) -- bottom right, above the control bar; slides up when opening
    geo.panel = { px, py, px + pw, py + h }
    local o = {}
    -- same look as the title card: see-through dark box with an outline in the player colour
    local R = 12
    o[#o + 1] = string.format("{\\an7\\pos(0,0)\\blur10\\shad0\\bord0\\1c&H000000&\\1a&HA0&\\p1}%s{\\p0}", rrect(px - 2, py + 3, px + pw + 2, py + h + 8, R + 3))
    local edge = rrect(px, py, px + pw, py + h, R)
    o[#o + 1] = shape(edge, "000000", "88", ACC, "40", 1.6)
    -- header: title, then Shortcuts / Reset / Close as icons (name shows on hover)
    o[#o + 1] = glyph(px + 30, py + 30, "settings", 24, "FFFFFF")
    o[#o + 1] = text(px + 50, py + 30, 4, "Settings", 20, true)
    tips = {}
    local function head(id, cx, ic, tip, fn)
        local f = ghost(o, id, cx, py + 30, ic, 22)
        act[id] = fn
        if f > 0.01 then tips[#tips + 1] = { cx, py + 54, tip, f } end
    end
    head("close", px + pw - 30, "close", "Close (Esc)", function() close() end)
    head("reset", px + pw - 70, "restart_alt", "Reset this tab", function() reset_tab(t) end)
    head("help", px + pw - 110, "keyboard", "Shortcuts (H)", function() mp.command("script-binding quickpanel/help") end)
    -- tabs: one even row in a dark track, the white pill glides to the chosen tab
    local ty1, ty2 = py + 58, py + 94
    o[#o + 1] = shape(rrect(px + 16, ty1, px + pw - 16, ty2, RAD + 2), "000000", "90", ACC, "C0", 1)
    local n = #TABS
    local tabw = (pw - 32 - 8 - (n - 1) * 4) / n
    local pill = A("tabx", px + 20 + (tab - 1) * (tabw + 4), 18, 0.3)
    o[#o + 1] = shape(rrect(pill, ty1 + 4, pill + tabw, ty2 - 4, RAD), ACC, "08")
    for i, tb in ipairs(TABS) do
        local x1 = px + 20 + (i - 1) * (tabw + 4)
        local r = { x1, ty1 + 4, x1 + tabw, ty2 - 4 }
        local id = "tab" .. i
        geo[id] = r
        local on = i == tab
        local f = A("hv" .. id, (hot == id and not on) and 1 or 0, 22)
        if f > 0.01 then o[#o + 1] = shape(rrect(r[1], r[2], r[3], r[4], RAD), "FFFFFF", mixA("FF", "D0", f)) end
        -- text turns dark once the pill is mostly under it
        local under = math.abs(pill - x1) < tabw * 0.5
        o[#o + 1] = icon_label((r[1] + r[3]) / 2, (r[2] + r[4]) / 2, tb.icon, tb.name, under and "000000" or "FFFFFF", (under or on) and "00" or "20", 14)
        act[id] = function() tab = i editing = nil end
    end
    -- rows, each in its own card
    local y = py + 116
    local function card(y1, y2)
        o[#o + 1] = shape(rrect(px + 10, y1, px + pw - 10, y2, 10), "000000", "A0", ACC, "B4", 1.2)
    end
    local cx0 = px + 150 -- where the options start
    local bubble = nil
    for ri, row in ipairs(t.rows) do
      if not row.show or row.show() then
        local id = "r" .. ri
        card(y - 8, y + 36)
        if row.kind == "toggle" then
            row_label(o, px + 18, y + 14, row)
            local on = row.get() and true or false
            toggle(o, id .. "t", px + pw - 26 - 46, y + 14, on)
            act[id .. "t"] = function() row.set(not on) end
            y = y + 48
        elseif row.kind == "toggles" then
            -- switches side by side, each with its icon (name on hover)
            -- (4 columns at least, so a short row lines up with the one above it)
            local n = math.max(#row.items, 4)
            local seg = (pw - 40) / n
            for ti, it in ipairs(row.items) do
                local x1 = px + 20 + (ti - 1) * seg
                if ti > 1 then o[#o + 1] = shape(rect(x1 - 1, y - 2, x1, y + 30), "FFFFFF", "D8") end
                -- icon with its switch right next to it, the pair centred in its part of the row
                local pairw = math.min(82, seg - 6)
                local sx = x1 + (seg - pairw) / 2
                row_icon(o, id .. "i" .. ti, sx, y + 14, it)
                local on = it.get() and true or false
                toggle(o, id .. "t" .. ti, sx + pairw - 46, y + 14, on)
                act[id .. "t" .. ti] = function() it.set(not on) end
            end
            y = y + 48
        elseif row.kind == "colors" then
            row_icon(o, id .. "i", px + 20, y + 14, row)
            local x0, room = px + 56, pw - 56 - 20
            if row.looks then -- look button at the right end
                local cur_look = row.look_get()
                local label, nxt = "Classic", row.looks[1][1]
                for li, l in ipairs(row.looks) do
                    if l[1] == cur_look then label = l[2] nxt = row.looks[li % #row.looks + 1][1] end
                end
                local bw = label_w(label, "auto_awesome") + 30
                local bid = id .. "look"
                button(o, bid, { px + pw - 20 - bw, y - 1, px + pw - 20, y + 29 }, label, "auto_awesome")
                act[bid] = function() row.look_set(nxt) if open then draw() end end
                room = room - bw - 10
            end
            local pal = row.palette or ACCENTS
            local n = #pal
            local cur = row.get and row.get() or prefs.accent or "FFFFFF"
            for ci, c in ipairs(pal) do
                local cx = x0 + room * (ci - 0.5) / n
                local cid = id .. "c" .. ci
                geo[cid] = { cx - 15, y, cx + 15, y + 28 }
                local f = A("hv" .. cid, hot == cid and 1 or 0, 22)
                local on = c[2] == cur
                local rr = 10 + 1.5 * f
                if on then o[#o + 1] = shape(rrect(cx - 15, y - 1, cx + 15, y + 29, 15), "FFFFFF", "FF", "FFFFFF", "00", 1.5) end
                o[#o + 1] = shape(rrect(cx - rr, y + 14 - rr, cx + rr, y + 14 + rr, rr), bgr(c[2]), "00", "000000", "70", 1)
                if on then o[#o + 1] = glyph(cx, y + 14, "check", 16, "000000") end
                if f > 0.01 then tips[#tips + 1] = { cx, y + 33, c[1], f } end
                act[cid] = function() if row.set then row.set(c[2]) else set_accent(c[2]) end if open then draw() end end
            end
            y = y + 48
        elseif row.kind == "choice" and row.action then
            row_icon(o, id .. "i", px + 20, y + 14, row)
            local x0, room = px + 56, pw - 56 - 20
            local nat, items = {}, {}
            for oi, opt in ipairs(row.options) do
                local label = type(opt[1]) == "function" and opt[1]() or opt[1]
                local ic = type(opt[4]) == "function" and opt[4]() or opt[4]
                items[oi] = { label, ic }
                nat[oi] = label_w(label, ic) + 26
            end
            local gap = 6
            local ws = spread(nat, room - gap * (#items - 1))
            local cx = x0
            for oi, opt in ipairs(row.options) do
                local r = { cx, y - 1, cx + ws[oi], y + 29 }
                button(o, id .. "o" .. oi, r, items[oi][1], items[oi][2])
                act[id .. "o" .. oi] = opt[2]
                cx = r[3] + gap
            end
            y = y + 48
        elseif row.kind == "choice" then
            row_icon(o, id .. "i", px + 20, y + 14, row)
            local opts = {}
            for oi, opt in ipairs(row.options) do
                opts[oi] = { label = type(opt[1]) == "function" and opt[1]() or opt[1], icon = type(opt[4]) == "function" and opt[4]() or opt[4],
                    on = opt[3](), click = opt[2] }
            end
            segmented(o, id .. "g" .. tab, px + 56, y - 1, opts, pw - 56 - 20)
            -- the segment ids carry the tab number (so the pill doesn't glide between tabs); map clicks
            for oi in ipairs(opts) do
                local sid = id .. "g" .. tab .. "o" .. oi
                geo[id .. "o" .. oi], act[id .. "o" .. oi] = geo[sid], act[sid]
                geo[sid], act[sid] = nil, nil
            end
            y = y + 48
        elseif row.kind == "slider" then
            -- one line: icon (name on hover), −, slider, +, value box
            local v = value(row)
            local cy = y + 14
            row_icon(o, id .. "i", px + 20, cy, row)
            local vb = { px + pw - 106, cy - 14, px + pw - 20, cy + 14 }
            if row.typed then geo[id .. "v"] = vb act[id .. "v"] = function() editing, edit_text = ri, "" end end
            local ed = editing == ri
            local vh = A("hv" .. id .. "v", hot == id .. "v" and 1 or 0, 22)
            o[#o + 1] = shape(rrect(vb[1], vb[2], vb[3], vb[4], 6), ed and "FFFFFF" or "000000", ed and "20" or mixA("90", "60", vh), "FFFFFF", ed and "20" or mixA("C0", "60", vh), 1)
            if row.typed and not ed then o[#o + 1] = glyph(vb[1] + 12, cy, "edit", 12, "FFFFFF", mixA("A0", "30", vh)) end
            o[#o + 1] = string.format("{\\an6\\pos(%d,%d)\\fn%s\\b1\\fs14\\bord0\\shad0\\1c&H%s&}%s", F(vb[3] - 9), F(cy), FONT,
                ed and "000000" or "FFFFFF", ed and (edit_text .. "|") or row.fmt(v))
            ghost(o, id .. "m", px + 70, cy, "remove", 20)
            ghost(o, id .. "p", px + pw - 132, cy, "add", 20)
            act[id .. "m"] = function() bump(row, -1) return row, -1 end
            act[id .. "p"] = function() bump(row, 1) return row, 1 end
            local sx1, sx2 = px + 96, px + pw - 158
            geo[id .. "sl"] = { sx1 - 8, cy - 14, sx2 + 8, cy + 14 }
            local fx = function(val) return sx1 + (sx2 - sx1) * (math.max(row.min, math.min(row.max, val)) - row.min) / (row.max - row.min) end
            local zx = fx(row.zero)
            local kx = dragging == ri and fx(v) or A("kx" .. tab .. ri, fx(v), 20, 0.3)
            if dragging == ri then anim["kx" .. tab .. ri] = { v = kx, t = mp.get_time() } end
            local sh = A("hv" .. id .. "sl", (hot == id .. "sl" or dragging == ri) and 1 or 0, 22)
            -- track, tick at the normal value, glowing fill from there to the knob
            o[#o + 1] = shape(rrect(sx1, cy - 4, sx2, cy + 4, 4), "000000", "70", "FFFFFF", "C8", 1)
            o[#o + 1] = shape(rrect(zx - 1, cy - 9, zx + 1, cy + 9, 1), "FFFFFF", "60")
            if math.abs(kx - zx) >= 1 then
                local a1, a2 = math.min(zx, kx), math.max(zx, kx)
                o[#o + 1] = string.format("{\\an7\\pos(0,0)\\blur5\\shad0\\bord0\\1c&H%s&\\1a&HA8&\\p1}%s{\\p0}", ACC, rrect(a1, cy - 6, a2, cy + 6, 6))
                o[#o + 1] = shape(rrect(a1, cy - 4, a2, cy + 4, 4), ACC, "00")
            end
            -- handle: a slim upright line (thicker/taller on hover or drag)
            local kw, kh = 2 + sh, 10 + 2 * sh
            o[#o + 1] = shape(rrect(kx - kw, cy - kh, kx + kw, cy + kh, kw), ACC, "00", "000000", "60", 1)
            if dragging == ri then bubble = { kx, cy - 14, row.fmt(v) } end
            y = y + 48
        end
      end
    end
    -- value bubble above the knob while dragging
    if bubble then
        local bx, by, s = bubble[1], bubble[2], bubble[3]
        local bw = tw(s, 14) + 18
        o[#o + 1] = shape(rrect(bx - bw / 2, by - 30, bx + bw / 2, by - 6, 7), "FFFFFF", "00", "000000", "70", 1)
        o[#o + 1] = shape(string.format("m %d %d l %d %d l %d %d", F(bx - 6), F(by - 7), F(bx + 6), F(by - 7), F(bx), F(by - 1)), "FFFFFF", "00")
        o[#o + 1] = string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs14\\bord0\\shad0\\1c&H000000&}%s", F(bx), F(by - 18), FONT, s)
    end
    -- tooltips for the header icons
    for _, tp in ipairs(tips) do
        tp[3] = title(tp[3])
        local w = tw(tp[3], 13) + 18
        local x1 = math.max(px + 6, math.min(tp[1] - w / 2, px + pw - 6 - w))
        local x2 = x1 + w
        local a = mixA("FF", "10", tp[4])
        o[#o + 1] = shape(rrect(x1, tp[2], x2, tp[2] + 24, 6), "101010", a, "FFFFFF", mixA("FF", "A0", tp[4]), 1)
        o[#o + 1] = string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs13\\bord0\\shad0\\1c&HFFFFFF&\\1a&H%s&}%s", F((x1 + x2) / 2), F(tp[2] + 12), FONT, mixA("FF", "00", tp[4]), tp[3])
    end
    panel.data = table.concat(fade(o, k), "\n")
    panel:update()
    if busy and not anim_timer then
        anim_timer = mp.add_timeout(1 / 60, function() anim_timer = nil if open then draw() end end)
    end
end

local function slider_row(id) return id and tonumber(id:match("^r(%d+)sl$")) end
local function slide_to(ri, x)
    local row = TABS[tab].rows[ri]
    local r = geo["r" .. ri .. "sl"]
    if not r then return end
    local sx1, sx2 = r[1] + 8, r[3] - 8
    local f = math.max(0, math.min(1, (x - sx1) / (sx2 - sx1)))
    set(row, row.min + f * (row.max - row.min), true)
end
local function stop_repeat()
    if repeat_delay then repeat_delay:kill() repeat_delay = nil end
    if repeat_timer then repeat_timer:kill() repeat_timer = nil end
end
local function hit(x, y)
    for id, r in pairs(geo) do if id ~= "panel" and inside(r, x, y) then return id end end
    return nil
end

local function click(e)
    local x, y = mouse()
    if not x then return end
    if e.event == "up" then
        if dragging then
            local row = TABS[tab].rows[dragging]
            set(row, math.floor(value(row) / row.step() + 0.5) * row.step()) -- snap to the step on release
        end
        dragging, pressed = nil, nil
        stop_repeat() draw() return
    end
    if e.event ~= "down" then return end
    if not inside(geo.panel, x, y) then close() return end
    local id = hit(x, y)
    if editing and id ~= "r" .. editing .. "v" then finish_edit(true) end
    if not id then return end
    pressed = id
    local ri = slider_row(id)
    if ri then
        dragging = ri slide_to(ri, x)
    elseif act[id] then
        local row, dir = act[id]()
        if type(row) == "table" then -- − / +: hold to repeat
            repeat_delay = mp.add_timeout(0.4, function()
                repeat_timer = mp.add_periodic_timer(0.07, function() bump(row, dir) end)
            end)
        end
    end
    if open then draw() end
end
local function wheel(dir)
    local x, y = mouse()
    if not x then return end
    for ri, row in ipairs(TABS[tab].rows) do
        local r = geo["r" .. ri .. "sl"]
        if r and inside({ r[1] - 40, r[2] - 6, r[3] + 40, r[4] + 6 }, x, y) then bump(row, dir) return end
    end
end

-- typing an exact value
local TYPE_KEYS = { "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", ".", ",", "-", "KP0", "KP1", "KP2", "KP3", "KP4", "KP5", "KP6", "KP7", "KP8", "KP9", "KP_DEC", "KP_SUBTRACT", "BS", "ENTER", "KP_ENTER" }
local function type_key(k)
    if not editing then return end
    if k == "BS" then edit_text = edit_text:sub(1, -2)
    elseif k == "ENTER" or k == "KP_ENTER" then finish_edit(true) return
    else
        local ch = k:gsub("^KP_DEC$", "."):gsub("^KP_SUBTRACT$", "-"):gsub("^KP", ""):gsub(",", ".")
        if #edit_text < 7 then edit_text = edit_text .. ch end
    end
    draw()
end
finish_edit = function(apply)
    if editing and apply then
        local row = TABS[tab].rows[editing]
        local v = tonumber(edit_text)
        if v and row then set(row, row.scale and v / row.scale or v) end
    end
    editing, edit_text = nil, ""
    draw()
end

mp.observe_property("mouse-pos", "native", function()
    if not open then return end
    local x, y = mouse()
    if not x then return end
    if dragging then slide_to(dragging, x) return end
    local h = hit(x, y)
    if h ~= hot then hot = h draw() end
end)
for _, p in ipairs({ "sub-delay", "audio-delay", "sub-scale", "sub-visibility", "video-zoom", "brightness", "user-data/sub-box-opacity", "sub-bold", OUTLINE_PROP, "video-aspect-override", "video-rotate", "speed", "user-data/preset-scope" }) do
    mp.observe_property(p, "native", function() if open then draw() end end)
end

local saved_dragging = nil
local function open_panel()
    -- Buttons tab: start on the kind that's playing
    edit_kind = nil apply_buttons() BTN_TAB.rows = button_rows()
    open = true
    anim = { open = { v = 0, t = mp.get_time() } } -- fade + slide in
    -- mpv moves the whole window when you drag on the video; that fought the sliders
    saved_dragging = mp.get_property("window-dragging")
    mp.set_property("window-dragging", "no")
    mp.add_forced_key_binding("MBTN_LEFT", "qp-click", click, { complex = true })
    mp.add_forced_key_binding("MBTN_LEFT_DBL", "qp-dbl", function() end)
    mp.add_forced_key_binding("WHEEL_UP", "qp-wup", function() wheel(1) end)
    mp.add_forced_key_binding("WHEEL_DOWN", "qp-wdn", function() wheel(-1) end)
    mp.add_forced_key_binding("ESC", "qp-esc", function() if editing then finish_edit(false) else close() end end)
    for _, k in ipairs(TYPE_KEYS) do mp.add_forced_key_binding(k, "qp-type-" .. k, function() type_key(k) end) end
    draw()
end
close = function()
    open, dragging, editing, hot, pressed = false, nil, nil, nil, nil
    stop_repeat()
    for _, n in ipairs({ "qp-click", "qp-dbl", "qp-wup", "qp-wdn", "qp-esc" }) do mp.remove_key_binding(n) end
    for _, k in ipairs(TYPE_KEYS) do mp.remove_key_binding("qp-type-" .. k) end
    panel:remove()
    if saved_dragging then mp.set_property("window-dragging", saved_dragging) saved_dragging = nil end
end
mp.add_key_binding(nil, "settings", function() if open then close() else open_panel() end end)
mp.register_script_message("close-panel", function() if open then close() end end) -- (opensubs.lua: list opens on its own)

---------------------------------------------------------------- subtitles: add file, font
-- file browser in the player's own menu style (folders + only the files that fit)
local SUB_EXT = {} for e in ("srt ass ssa vtt sub sup idx smi txt lrc mks"):gmatch("%S+") do SUB_EXT[e] = true end
local FONT_EXT = { ttf = true, otf = true, ttc = true }
local browse_open = false
local browse_dir, browse_kind = "", "fonts"
local browse_sort = prefs and prefs.browse_sort or "date"
local function browse(kind, dir)
    local exts = kind == "subs" and SUB_EXT or FONT_EXT
    local items = {}
    local function msg(...) return { "script-message-to", "quickpanel", ... } end
    browse_dir, browse_kind = dir, kind
    if dir == "" then -- start page: the usual places, the video's own folder, then the drives
        local home = os.getenv("USERPROFILE") or "C:\\Users"
        local places = {}
        local path = mp.get_property("path", "")
        if path ~= "" and path ~= "-" and not path:match("^%a+://") then
            places[#places + 1] = { "This Video's Folder", (utils.split_path(path)), "movie" }
        end
        places[#places + 1] = { "Downloads", utils.join_path(home, "Downloads"), "download" }
        places[#places + 1] = { "Desktop", utils.join_path(home, "Desktop"), "desktop_windows" }
        places[#places + 1] = { "Documents", utils.join_path(home, "Documents"), "description" }
        if kind ~= "subs" then
            places[#places + 1] = { "mpv Fonts Folder", mp.command_native({ "expand-path", "~~/fonts" }), "font_download" }
        end
        for _, pl in ipairs(places) do
            if utils.readdir(pl[2]) then
                items[#items + 1] = { title = pl[1], hint = pl[2], icon = pl[3], bold = true, value = msg("browse-to", kind, pl[2]) }
            end
        end
        for c in ("CDEFGHIJKLMNOPQRSTUVWXYZ"):gmatch(".") do
            if utils.readdir(c .. ":\\") then
                items[#items + 1] = { title = c .. ":", hint = "Drive", icon = "hard_drive", bold = true, value = msg("browse-to", kind, c .. ":\\") }
            end
        end
    else
        local parent = dir:match("^(.*[\\/])[^\\/]+[\\/]?$") or ""
        if dir:match("^%a:[\\/]?$") then parent = "" end
        items[#items + 1] = { title = "Places", hint = "Downloads, Desktop, drives…", icon = "home", value = msg("browse-to", kind, "") }
        items[#items + 1] = { title = "Up One Folder", hint = "Backspace", icon = "arrow_upward", value = msg("browse-to", kind, parent) }
        local sorts = { date = "Date (Newest First)", oldest = "Date (Oldest First)", name = "Name (A-Z)", zname = "Name (Z-A)" }
        local order = { "date", "oldest", "name", "zname" }
        local sort_items = {}
        for _, k in ipairs(order) do
            sort_items[#sort_items + 1] = { title = sorts[k], active = browse_sort == k, icon = browse_sort == k and "check" or nil,
                value = msg("browse-sort", k) }
        end
        items[#items + 1] = { title = "Sort", hint = sorts[browse_sort], icon = "sort", items = sort_items }
        local dirs, files = {}, {}
        for _, d in ipairs(utils.readdir(dir, "dirs") or {}) do
            if not d:match("^%$") and not d:match("^%.") then
                local info = utils.file_info(utils.join_path(dir, d))
                dirs[#dirs + 1] = { name = d, t = info and info.mtime or 0 }
            end
        end
        for _, f in ipairs(utils.readdir(dir, "files") or {}) do
            local ext = (f:match("%.([^%.]+)$") or ""):lower()
            if exts[ext] then
                local info = utils.file_info(utils.join_path(dir, f))
                files[#files + 1] = { name = f, ext = ext, t = info and info.mtime or 0 }
            end
        end
        local function cmp(x, y)
            if browse_sort == "date" then if x.t ~= y.t then return x.t > y.t end
            elseif browse_sort == "oldest" then if x.t ~= y.t then return x.t < y.t end
            elseif browse_sort == "zname" then return x.name:lower() > y.name:lower() end
            return x.name:lower() < y.name:lower()
        end
        table.sort(dirs, cmp)
        table.sort(files, cmp)
        local function day(t) return t > 0 and os.date("%d %b %Y", t) or nil end
        for _, d in ipairs(dirs) do
            items[#items + 1] = { title = d.name, hint = day(d.t), icon = "folder", bold = true, value = msg("browse-to", kind, utils.join_path(dir, d.name)) }
        end
        local found = #files
        for _, f in ipairs(files) do
            items[#items + 1] = { title = f.name, hint = (day(f.t) and (day(f.t) .. "  ·  ") or "") .. f.ext, value = msg("pick", kind, utils.join_path(dir, f.name)) }
        end
        if found == 0 and #dirs == 0 then items[#items + 1] = { title = kind == "subs" and "No subtitle files here" or "No font files here", muted = true, selectable = false } end
    end
    -- callback mode: Backspace / mouse back = up one folder (instead of falling through to other menus)
    -- a new id per folder: the search, scroll and selection start fresh in every folder
    local data = utils.format_json({ type = "qp-browse", id = "qp-browse " .. dir .. " " .. browse_sort, title = kind == "subs" and "Add Subtitles" or "Add a Font",
        footnote = dir ~= "" and dir or "Places", keep_open = true, items = items, callback = { "quickpanel", "browse-event" } })
    if browse_open then mp.commandv("script-message-to", "uosc", "update-menu", data)
    else
        browse_open = true
        mp.commandv("script-message-to", "uosc", "open-menu", data)
    end
end
mp.register_script_message("browse-event", function(json)
    local e = utils.parse_json(json or "") or {}
    if e.type == "activate" and type(e.value) == "table" then
        local up = table.unpack or unpack
        mp.commandv(up(e.value))
    elseif e.type == "back" then
        if browse_dir == "" then
            mp.commandv("script-message-to", "uosc", "close-menu", "qp-browse")
        else
            local parent = browse_dir:match("^(.*[\\/])[^\\/]+[\\/]?$") or ""
            if browse_dir:match("^%a:[\\/]?$") then parent = "" end
            browse(browse_kind, parent)
        end
    end
end)
local function close_browse()
    browse_open = false
    mp.commandv("script-message-to", "uosc", "close-menu", "qp-browse")
end
mp.register_script_message("browse-to", function(kind, dir) browse(kind, dir) end)
mp.register_script_message("browse-sort", function(k)
    browse_sort = k
    if prefs then prefs.browse_sort = k save_prefs() end
    browse(browse_kind, browse_dir)
end) -- (not "browse": that name is the Episodes & Chapters key below)
-- uosc closed it (Esc / click outside): next time open a fresh one
mp.observe_property("user-data/uosc/menu/type", "native", function(_, t) if t ~= "qp-browse" then browse_open = false end end)

local function use_font_file(path)
    local dir = mp.command_native({ "expand-path", "~~/fonts" })
    local ps = "New-Item -ItemType Directory -Force -Path '" .. dir .. "' | Out-Null; Copy-Item -LiteralPath '" .. path:gsub("'", "''") .. "' -Destination '" .. dir .. "' -Force;" ..
        "Add-Type -AssemblyName System.Drawing; $c = New-Object System.Drawing.Text.PrivateFontCollection; $c.AddFontFile('" .. path:gsub("'", "''") .. "'); $c.Families[0].Name"
    mp.command_native_async({ name = "subprocess", capture_stdout = true, playback_only = false,
        args = { "powershell", "-NoProfile", "-Command", ps } }, function(ok, res)
        local family = ok and res and res.stdout and res.stdout:gsub("[\r\n]+$", "") or ""
        if family == "" then mp.commandv("script-message-to", "golive", "flash", "error", "Couldn't read that font", "1.2") return end
        prefs.sub_font = family save_prefs()
        apply_font(true)
        mp.commandv("script-message-to", "golive", "flash", "font_download", family, "1.2")
    end)
end
mp.register_script_message("pick", function(kind, path)
    close_browse()
    if kind == "subs" then
        mp.commandv("sub-add", path, "select")
        mp.set_property_bool("sub-visibility", true)
        local _, name = utils.split_path(path)
        mp.commandv("script-message-to", "golive", "flash", "subtitles", name, "1")
    else
        use_font_file(path)
    end
end)
-- the normal Windows "Open" window (File picker: Windows), on top of mpv
local function windows_pick(kind, dir, done)
    local filter = kind == "subs" and "Subtitles (*.srt;*.ass;*.ssa;*.vtt;*.sub;*.sup)|*.srt;*.ass;*.ssa;*.vtt;*.sub;*.sup|All files (*.*)|*.*"
        or "Fonts (*.ttf;*.otf;*.ttc)|*.ttf;*.otf;*.ttc|All files (*.*)|*.*"
    local ps = "Add-Type -AssemblyName System.Windows.Forms; "
        .. "$o = New-Object System.Windows.Forms.Form -Property @{TopMost=$true; ShowInTaskbar=$false}; "
        .. "$d = New-Object System.Windows.Forms.OpenFileDialog; $d.Title = '" .. (kind == "subs" and "Add Subtitles" or "Add a Font") .. "'; "
        .. "$d.Filter = '" .. filter .. "'; $d.InitialDirectory = '" .. dir:gsub("'", "''") .. "'; "
        .. "if ($d.ShowDialog($o) -eq 'OK') { [Console]::OutputEncoding = [Text.Encoding]::UTF8; $d.FileName }"
    mp.command_native_async({ name = "subprocess", capture_stdout = true, playback_only = false,
        args = { "powershell", "-NoProfile", "-STA", "-WindowStyle", "Hidden", "-Command", ps } }, function(ok, res)
        local path = ok and res and res.stdout and res.stdout:gsub("^%s+", ""):gsub("%s+$", "") or ""
        if path ~= "" then done(path) end
    end)
end

mp.register_script_message("add-subs", function()
    if open then close() end
    browse_open = false
    local path = mp.get_property("path", "")
    local dir = (not path:match("^%a+://") and path ~= "" and path ~= "-") and utils.split_path(path) or (os.getenv("USERPROFILE") or "C:\\")
    if prefs.picker == "windows" then
        windows_pick("subs", dir, function(p) mp.commandv("script-message-to", "quickpanel", "pick", "subs", p) end)
        return
    end
    browse("subs", dir)
end)
mp.register_script_message("subs-menu", function()
    if open then close() end
    mp.command("script-binding episodes/subs")
end)
mp.register_script_message("add-font", function()
    if open then close() end
    browse_open = false
    if prefs.picker == "windows" then
        windows_pick("fonts", utils.join_path(os.getenv("USERPROFILE") or "C:\\", "Downloads"), use_font_file)
        return
    end
    browse("fonts", "")
end)
-- list of the fonts installed in Windows (read once)
local font_list = nil
local STYLE = {}
for w in ("Regular Bold Italic Oblique Light Semilight SemiLight Semibold SemiBold Demibold DemiBold Black Heavy Medium Thin Extralight ExtraLight Ultralight UltraLight Extrabold ExtraBold Ultrabold UltraBold Condensed Narrow Book"):gmatch("%S+") do STYLE[w] = true end
local function family_of(name)
    name = name:gsub("%s*%b()%s*$", "")
    local words = {}
    for w in name:gmatch("%S+") do words[#words + 1] = w end
    while #words > 1 and STYLE[words[#words]] do words[#words] = nil end
    return table.concat(words, " ")
end
local function load_fonts(done)
    if font_list then done(font_list) return end
    local seen, list = {}, {}
    local pending = 2
    for _, hive in ipairs({ "HKLM", "HKCU" }) do
        mp.command_native_async({ name = "subprocess", capture_stdout = true, playback_only = false,
            args = { "reg", "query", hive .. "\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Fonts" } }, function(ok, res)
            for line in ((ok and res and res.stdout) or ""):gmatch("[^\r\n]+") do
                local name = line:match("^%s+(.-)%s+REG_SZ")
                if name then
                    for part in name:gsub("%s*%b()%s*$", ""):gmatch("[^&]+") do
                        local fam = family_of(part:gsub("^%s+", ""):gsub("%s+$", ""))
                        if fam ~= "" and not seen[fam] and not fam:match("^@") then seen[fam] = true list[#list + 1] = fam end
                    end
                end
            end
            pending = pending - 1
            if pending == 0 then
                table.sort(list, function(a, b) return a:lower() < b:lower() end)
                font_list = list done(list)
            end
        end)
    end
end
local reopen_after_font = false
mp.register_script_message("font-menu", function()
    reopen_after_font = open
    if open then close() end
    load_fonts(function(list)
        local cur = prefs.sub_font or ""
        local items = { { title = "Default", hint = "mpv's normal font", value = { "script-message-to", "quickpanel", "set-font", "" }, active = cur == "" or cur == "sans-serif" } }
        for _, fam in ipairs(list) do
            items[#items + 1] = { title = fam, value = { "script-message-to", "quickpanel", "set-font", fam }, active = fam == cur }
        end
        mp.commandv("script-message-to", "uosc", "open-menu", utils.format_json({
            type = "sub-fonts", title = "Subtitle font (type to search)", search_style = "palette", items = items }))
    end)
end)
mp.register_script_message("set-font", function(fam)
    if fam == "" then fam = nil end
    prefs.sub_font = fam save_prefs()
    apply_font(true)
    mp.commandv("script-message-to", "uosc", "close-menu", "sub-fonts")
    if reopen_after_font then reopen_after_font = false tab = 2 open_panel() end
end)
mp.add_key_binding(nil, "sync", function() if open then close() else tab = 1 open_panel() end end) -- old name
mp.register_event("end-file", function() if open then close() end crop_now = nil end)

---------------------------------------------------------------- help sheet + key editor
-- H / F1 opens it. Two pages: KEYS and BUTTONS (click the page names, or Tab).
-- On KEYS, click any key to change it: "press the new key" appears, press it (Esc = cancel).
-- The change works right away and is saved in input.conf. If the new key was already used,
-- the two are swapped. "Reset keys" puts back the keys from before your first change.
local help = mp.create_osd_overlay("ass-events")
help.res_y = 720
local help_open, help_page = false, "keys"
local help_geo, help_hot = {}, nil
local capture = nil   -- entry waiting for its new key
local search_text, searching = "", false -- key search (filters the list by name or key)
local search_all = false -- Ctrl+A: whole search text selected (typing replaces it, Backspace clears it)
local help_msg = ""

local CONF = mp.command_native({ "expand-path", "~~/input.conf" })
local CONF_ORIG = mp.command_native({ "expand-path", "~~/input.conf.original" })

-- every key you can change: the key as written in input.conf, and what it does
local ENTRIES = {
    { "Playing", {
        { "SPACE", "Pause / play" }, { "LEFT", "Back 5 s" }, { "RIGHT", "Forward 5 s" },
        { "CTRL+LEFT", "Back 30 s" }, { "CTRL+RIGHT", "Forward 30 s" }, { "UP", "Volume up" }, { "DOWN", "Volume down" },
        { "m", "Mute" }, { "f", "Fullscreen" }, { "s", "Screenshot" },
    } },
    { "Subtitles & audio", {
        { "c", "Subtitles on / off" }, { "v", "Next subtitle track" }, { "b", "Next audio track" },
        { "z", "Subtitles earlier" }, { "Z", "Subtitles later" }, { "ctrl+-", "Audio earlier" }, { "ctrl++", "Audio later" },
        { "r", "Subtitles up" }, { "R", "Subtitles down" }, { "alt+z", "Sync subtitles to the audio" }, { "ctrl+alt+z", "Sync subtitles part by part" }, { "alt+d", "Download subtitles" }, { "alt+t", "Translate subtitles to " .. TR_LANG .. " (AI)" }, { "alt+g", "Dual subtitles: original + " .. TR_LANG }, { "d", "Settings panel" },
    } },
    { "Episodes & chapters", {
        { "ENTER", "Next chapter (skip intro)" }, { "PGDWN", "Previous chapter" },
        { "KP1", "Previous episode" }, { "KP2", "Next episode" }, { "p", "Episode list" }, { "/", "Continue watching" },
    } },
    { "Other", {
        { "t", "Keep the time (top right) on" }, { "h", "This help" },
        { "BS", "Jump to live (streams)" }, { "l", "Seconds behind live (streams)" },
    } },
    { "Clips & extras", {
        { "0", "Back to the start" }, { "ctrl+s", "Clip the last 30 s" }, { "alt+s", "Clip: mark start / save" },
        { "ctrl+f", "Search subtitle lines" }, { "y", "Twitch chat on / off" }, { "ctrl+t", "Trakt: what's logged" }, { "alt+c", "Cast & crew" },
        { "ctrl+b", "SponsorBlock on / off (YouTube)" }, { "ctrl+v", "Play the copied link" }, { "ctrl+c", "Copy what's playing" },
    } },
}
local NAMES = { SPACE = "Space", LEFT = "Left", RIGHT = "Right", UP = "Up", DOWN = "Down", ENTER = "Enter", BS = "Backspace",
    PGUP = "Page Up", PGDWN = "Page Down", HOME = "Home", END = "End", INS = "Insert", DEL = "Delete", TAB = "Tab",
    KP_ENTER = "Numpad Enter", KP_DEC = "Numpad .", KP_ADD = "Numpad +", KP_SUBTRACT = "Numpad −", KP_MULTIPLY = "Numpad ×", KP_DIVIDE = "Numpad ÷" }
local function key_label(k)
    local mods, base = {}, k
    while true do
        local m, rest = base:match("^(%a+)%+(.+)$")
        if not m or #rest == 0 then break end
        mods[#mods + 1] = m:sub(1, 1):upper() .. m:sub(2):lower()
        base = rest
    end
    local b = NAMES[base:upper()] or NAMES[base]
    if not b then
        if base:match("^KP%d$") then b = "Numpad " .. base:sub(3)
        elseif base:match("^%u$") then mods[#mods + 1] = "Shift" b = base
        elseif base:match("^%l$") then b = base:upper()
        else b = base end
    end
    mods[#mods + 1] = b
    return table.concat(mods, " + ")
end

-- input.conf read / write (keeps the file's line endings)
local function read_conf()
    local f = io.open(CONF, "rb")
    if not f then return nil end
    local s = f:read("*a") f:close()
    return s
end
local function write_conf(s)
    local f = io.open(CONF, "wb")
    if not f then return false end
    f:write(s) f:close()
    return true
end
local function split_lines(s)
    local nl = s:find("\r\n", 1, true) and "\r\n" or "\n"
    local lines = {}
    for line in (s .. nl):gmatch("(.-)" .. nl) do lines[#lines + 1] = line end
    if lines[#lines] == "" then table.remove(lines) end
    return lines, nl
end
local function line_key(line) return line:match("^(%S+)%s") end
local function line_cmd(line) return line:match("^%S+%s+(.-)%s*$") end

local function rebind(entry, new)
    local old = entry[1]
    if new == old then help_msg = "" return end
    local s = read_conf()
    if not s then help_msg = "Couldn't read input.conf" return end
    -- keep a copy of the keys from before the first change (for "Reset keys")
    if not io.open(CONF_ORIG, "rb") then local f = io.open(CONF_ORIG, "wb") if f then f:write(s) f:close() end end
    local lines, nl = split_lines(s)
    local old_cmd, swapped = nil, nil
    for i, line in ipairs(lines) do
        if line:sub(1, 1) ~= "#" then
            local k = line_key(line)
            if k == old then
                old_cmd = line_cmd(line)
                lines[i] = new .. line:sub(#old + 1)
            elseif k == new then -- the new key was already used: give it the old key (swap)
                swapped = line_cmd(line)
                lines[i] = old .. line:sub(#new + 1)
            end
        end
    end
    if not old_cmd then help_msg = "That key isn't in input.conf" return end
    if not write_conf(table.concat(lines, nl) .. nl) then help_msg = "Couldn't save input.conf" return end
    -- make it work right away
    mp.commandv("keybind", new, old_cmd)
    mp.commandv("keybind", old, swapped or "ignore")
    entry[1] = new
    local other = nil
    if swapped then
        for _, g in ipairs(ENTRIES) do for _, e in ipairs(g[2]) do
            if e ~= entry and e[1] == new then e[1] = old other = e[2] end
        end end
    end
    help_msg = "Saved: " .. entry[2] .. " = " .. key_label(new) ..
        (swapped and ("   (swapped: " .. (other or "the other action") .. " is now " .. key_label(old) .. ")") or "")
end

local function reset_keys()
    local f = io.open(CONF_ORIG, "rb")
    if not f then help_msg = "Nothing to reset - no keys changed yet" return end
    local orig = f:read("*a") f:close()
    local now = read_conf() or ""
    -- unbind keys that only exist in the changed file, rebind everything from the original
    local orig_lines = split_lines(orig)
    local have = {}
    for _, line in ipairs(orig_lines) do local k = line_key(line) if k and line:sub(1, 1) ~= "#" then have[k] = line_cmd(line) end end
    for _, line in ipairs((split_lines(now))) do
        local k = line_key(line)
        if k and line:sub(1, 1) ~= "#" and not have[k] then mp.commandv("keybind", k, "ignore") end
    end
    for k, cmd in pairs(have) do mp.commandv("keybind", k, cmd) end
    write_conf(orig)
    os.remove(CONF_ORIG)
    -- refresh the list from the file
    for _, g in ipairs(ENTRIES) do for _, e in ipairs(g[2]) do e[1] = e.default or e[1] end end
    help_msg = "Keys reset"
end
-- remember each entry's starting key (for reset), and pick up keys already changed in input.conf
do
    local s = read_conf()
    local orig = io.open(CONF_ORIG, "rb")
    local o = orig and orig:read("*a") if orig then orig:close() end
    for _, g in ipairs(ENTRIES) do for _, e in ipairs(g[2]) do e.default = e[1] end end
    if s and o then
        -- match lines by their command: where the command now has a different key, use it
        local now_by_cmd, orig_key_cmd = {}, {}
        for _, line in ipairs((split_lines(s))) do local k, c = line_key(line), line_cmd(line) if k and c and line:sub(1, 1) ~= "#" then now_by_cmd[c] = now_by_cmd[c] or k end end
        for _, line in ipairs((split_lines(o))) do local k, c = line_key(line), line_cmd(line) if k and c and line:sub(1, 1) ~= "#" then orig_key_cmd[k] = c end end
        for _, g in ipairs(ENTRIES) do for _, e in ipairs(g[2]) do
            local c = orig_key_cmd[e[1]]
            if c and now_by_cmd[c] then e[1] = now_by_cmd[c] end
        end end
    end
end

local BUTTONS = {
    { "play_arrow", "Play / pause" }, { "subtitles", "Subtitle tracks" }, { "graphic_eq", "Audio language" },
    { "volume_up", "Hover: volume slider · click: mute" }, { "schedule", "Time played · hover the length: time left" },
    { "linear_scale", "Seek bar · hover: preview · ◆ chapters" }, { "bookmark", "Chapters list (when the video has chapters)" }, { "video_library", "Episode list (only when the folder has more videos)" },
    { "settings", "Settings: sync, size, zoom, crop, speed" }, { "keyboard_double_arrow_right", "Previous / next episode" }, { "crop_free", "Fullscreen" },
    { "skip_previous", "Back to the start" },
    { "chat", "Twitch chat on / off (streams)" },
    { "mouse", "Right-click the video: main menu (open file, load subtitles, audio output, chapters)" },
}

local function draw_help()
    local W = osd_width()
    local o = {}
    help_geo = {}
    o[#o + 1] = shape(rect(0, 0, W, 720), "000000", "48")
    local cw = math.min(1260, W - 60)
    local x0 = F((W - cw) / 2)
    local T = 52 -- leave room for the title bar at the top (it shows when the mouse is up there)
    o[#o + 1] = text(x0, T + 26, 7, "Shortcuts", 30, true)
    -- page tabs
    local tx = x0 + 190
    for _, pg in ipairs({ { "keys", "KEYS" }, { "buttons", "BUTTONS" } }) do
        local r = { tx, T + 30, tx + len(pg[2]) * 10 + 30, T + 58 }
        help_geo["page_" .. pg[1]] = r
        local on, hv = help_page == pg[1], help_hot == "page_" .. pg[1]
        o[#o + 1] = shape(rrect(r[1], r[2], r[3], r[4], 14), "FFFFFF", on and "20" or (hv and "B0" or "E6"), "FFFFFF", on and "20" or "A0", 1)
        o[#o + 1] = string.format("{\\an5\\pos(%d,%d)\\fn" .. FONT .. "\\b1\\fs16\\bord0\\shad0\\1c&H%s&}%s", F((r[1] + r[3]) / 2), F((r[2] + r[4]) / 2), on and "000000" or "FFFFFF", pg[2])
        tx = r[3] + 10
    end
    o[#o + 1] = text(x0 + cw, T + 38, 9, "H, Esc or click outside to close", 15, false, "60")
    if help_page == "keys" then
        -- search box
        local sb = { tx + 14, T + 30, tx + 314, T + 58 }
        help_geo.search = sb
        local hv = help_hot == "search"
        o[#o + 1] = shape(rrect(sb[1], sb[2], sb[3], sb[4], 14), "FFFFFF", searching and "C8" or (hv and "C8" or "E6"), "FFFFFF", searching and "30" or (hv and "60" or "A0"), 1)
        o[#o + 1] = icon(sb[1] + 18, (sb[2] + sb[4]) / 2, "search", 20, searching and "00" or "40")
        local shown = search_text ~= "" and search_text or (searching and "" or "Search keys…  (Ctrl+F)")
        if search_all and search_text ~= "" then -- selected (Ctrl+A)
            local sw = len(search_text) * 15 * 0.58 + 6
            o[#o + 1] = shape(rrect(sb[1] + 31, sb[2] + 5, sb[1] + 31 + sw, sb[4] - 5, 3), "FFB040", "40")
        end
        o[#o + 1] = text(sb[1] + 34, (sb[2] + sb[4]) / 2, 4, shown .. ((searching and not search_all) and "|" or ""), 15, search_text ~= "", search_text ~= "" and "00" or "60")
        if search_text ~= "" then
            local cx = { sb[3] - 26, sb[2] + 4, sb[3] - 6, sb[4] - 4 }
            help_geo.search_clear = cx
            o[#o + 1] = icon((cx[1] + cx[3]) / 2, (cx[2] + cx[4]) / 2, "close", 16, help_hot == "search_clear" and "00" or "50")
        end
        -- reset button + hint / message line
        local rr = { x0 + cw - 120, T + 58, x0 + cw, T + 84 }
        help_geo.reset = rr
        local hv = help_hot == "reset"
        o[#o + 1] = shape(rrect(rr[1], rr[2], rr[3], rr[4], 13), "FFFFFF", hv and "B0" or "E6", "FFFFFF", hv and "60" or "A0", 1)
        o[#o + 1] = string.format("{\\an5\\pos(%d,%d)\\fn" .. FONT .. "\\b1\\fs14\\bord0\\shad0\\1c&HFFFFFF&}Reset keys", F((rr[1] + rr[3]) / 2), F((rr[2] + rr[4]) / 2))
        local msg = capture and ("Press the new key for \"" .. capture[2] .. "\"   ·   Esc = cancel") or
            (help_msg ~= "" and help_msg or "Click a key to change it")
        o[#o + 1] = text(x0, T + 72, 4, msg, 16, capture ~= nil, capture and "00" or "30", capture and "7FD8FF" or "FFFFFF")
        -- three columns, so everything fits on one screen
        local layout = { { 1, 4 }, { 2, 3 }, { 5 } }
        for ci, groups in ipairs(layout) do
            local x = x0 + (ci - 1) * (cw / 3)
            local y = T + 100
            for _, gi in ipairs(groups) do
                local group = ENTRIES[gi]
                local q = search_text:lower()
                local function match(e) return q == "" or e[2]:lower():find(q, 1, true) or key_label(e[1]):lower():find(q, 1, true) end
                local any = false
                for _, e in ipairs(group[2]) do if match(e) then any = true break end end
                if any then
                o[#o + 1] = text(x, y, 7, group[1]:upper(), 20, true)
                y = y + 30
                for ei, e in ipairs(group[2]) do if match(e) then
                    local id = "k" .. gi .. "_" .. ei
                    local label = capture == e and "press a key…" or key_label(e[1])
                    local kw = math.max(30, len(label) * 8.2 + 16)
                    local r = { x, y, x + kw, y + 21 }
                    help_geo[id] = r
                    local hv, cap = help_hot == id, capture == e
                    o[#o + 1] = shape(rrect(r[1], r[2], r[3], r[4], 6), cap and "FFD87F" or "FFFFFF", cap and "00" or (hv and "B0" or "E0"), "FFFFFF", hv and "50" or "90", 1)
                    o[#o + 1] = string.format("{\\an5\\pos(%d,%d)\\fn" .. FONT .. "\\b1\\fs14\\bord%s\\shad0\\1c&H%s&\\3c&H000000&\\3a&H80&}%s",
                        F(x + kw / 2), F(y + 11), cap and 0 or 1.2, cap and "000000" or "FFFFFF", label)
                    o[#o + 1] = text(x + 132, y + 11, 4, e[2], 15, false, "20")
                    y = y + 25
                end end
                y = y + 12
                end
            end
        end
    else
        local y = T + 100
        for _, b in ipairs(BUTTONS) do
            o[#o + 1] = icon(x0 + 16, y + 14, b[1], 28)
            o[#o + 1] = text(x0 + 46, y + 14, 4, b[2], 17, false, "10")
            y = y + 44
        end
    end
    help_geo.sheet = { 0, 0, W, 720 }
    help.data = table.concat(o, "\n")
    help:update()
end

-- capturing the new key: every key and common combination is caught while waiting
local CAPTURE_KEYS = {}
do
    local base = {}
    for c in ("abcdefghijklmnopqrstuvwxyz0123456789"):gmatch(".") do base[#base + 1] = c end
    for c in ("ABCDEFGHIJKLMNOPQRSTUVWXYZ"):gmatch(".") do CAPTURE_KEYS[#CAPTURE_KEYS + 1] = c end
    for _, k in ipairs({ "-", "=", "[", "]", ";", "'", ",", ".", "/", "\\", "`", "+", "_", "!", "@", "#", "$", "%", "^", "&", "*", "(", ")", "{", "}", ":", "\"", "<", ">", "?", "|", "~" }) do CAPTURE_KEYS[#CAPTURE_KEYS + 1] = k end
    local special = { "SPACE", "ENTER", "BS", "TAB", "DEL", "INS", "HOME", "END", "PGUP", "PGDWN", "LEFT", "RIGHT", "UP", "DOWN",
        "KP0", "KP1", "KP2", "KP3", "KP4", "KP5", "KP6", "KP7", "KP8", "KP9", "KP_ADD", "KP_SUBTRACT", "KP_MULTIPLY", "KP_DIVIDE", "KP_DEC", "KP_ENTER" }
    for i = 1, 12 do special[#special + 1] = "F" .. i end
    for _, k in ipairs(base) do CAPTURE_KEYS[#CAPTURE_KEYS + 1] = k end
    for _, k in ipairs(special) do CAPTURE_KEYS[#CAPTURE_KEYS + 1] = k end
    for _, mod in ipairs({ "Ctrl+", "Alt+", "Shift+", "Ctrl+Shift+" }) do
        for _, k in ipairs(special) do
            if not (mod == "Shift+" and k == "SPACE") then CAPTURE_KEYS[#CAPTURE_KEYS + 1] = mod .. k end
        end
        if mod ~= "Shift+" then for _, k in ipairs(base) do CAPTURE_KEYS[#CAPTURE_KEYS + 1] = mod .. k end end
        if mod == "Ctrl+" or mod == "Alt+" then for _, k in ipairs({ "-", "=", "+", "[", "]", ";", ",", ".", "/" }) do CAPTURE_KEYS[#CAPTURE_KEYS + 1] = mod .. k end end
    end
end
local function stop_capture()
    if not capture then return end
    capture = nil
    for i = 1, #CAPTURE_KEYS do mp.remove_key_binding("qh-cap" .. i) end
end
local function start_capture(entry)
    capture = entry
    for i, k in ipairs(CAPTURE_KEYS) do
        mp.add_forced_key_binding(k, "qh-cap" .. i, function()
            local e = capture
            stop_capture()
            -- mpv ignores Shift on Space/printable keys, so "Shift+SPACE" is really just Space
            local rest = k:match("^Shift%+(.+)$")
            if rest and (rest == "SPACE" or #rest == 1) then k = rest end
            rebind(e, k)
            draw_help()
        end)
    end
    draw_help()
end

local SEARCH_KEYS = {}
for c in ("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/+-"):gmatch(".") do SEARCH_KEYS[#SEARCH_KEYS + 1] = c end
for _, k in ipairs({ "SPACE", "BS", "ENTER", "KP_ENTER" }) do SEARCH_KEYS[#SEARCH_KEYS + 1] = k end
local function stop_search()
    search_all = false
    if not searching then return end
    searching = false
    for i = 1, #SEARCH_KEYS do mp.remove_key_binding("qh-s" .. i) end
end
local function start_search()
    if searching then return end
    searching = true
    for i, k in ipairs(SEARCH_KEYS) do
        mp.add_forced_key_binding(k, "qh-s" .. i, function()
            if search_all and k ~= "ENTER" and k ~= "KP_ENTER" then search_text = "" end -- typing over a selection replaces it
            search_all = false
            if k == "BS" then search_text = search_text:sub(1, -2)
            elseif k == "ENTER" or k == "KP_ENTER" then stop_search()
            elseif k == "SPACE" then search_text = search_text .. " "
            elseif #search_text < 24 then search_text = search_text .. k end
            draw_help()
        end, { repeatable = true })
    end
    draw_help()
end

local close_help
local function help_click(e)
    if e.event ~= "down" then return end
    local x, y = mouse()
    if not x then return end
    local id = nil
    for k, r in pairs(help_geo) do if k ~= "sheet" and inside(r, x, y) then id = k break end end
    if capture then stop_capture() help_msg = "" draw_help() if not id then return end end
    if searching and id ~= "search" then stop_search() draw_help() if not id then return end end
    if not id then
        -- clicking empty space on the sheet closes it (except on the key list while editing)
        close_help() return
    end
    if id == "search" then start_search() return
    elseif id == "search_clear" then search_text = "" stop_search()
    elseif id == "page_keys" or id == "page_buttons" then help_page = id:sub(6)
    elseif id == "reset" then reset_keys()
    else
        local gi, ei = id:match("^k(%d+)_(%d+)$")
        if gi then stop_search() start_capture(ENTRIES[tonumber(gi)][2][tonumber(ei)]) return end
    end
    draw_help()
end
close_help = function()
    stop_capture()
    stop_search()
    help_open = false
    help:remove()
    mp.set_property_native("user-data/help-open", false) -- top bar (title card) may show again
    for _, n in ipairs({ "qh-esc", "qh-click", "qh-tab", "qh-find", "qh-all", "qh-cbs" }) do mp.remove_key_binding(n) end
end
mp.add_key_binding(nil, "help", function()
    if help_open then close_help() return end
    if open then close() end
    help_open, help_msg = true, ""
    mp.set_property_native("user-data/help-open", true) -- uosc hides its top bar (title card) while the sheet is up
    mp.add_forced_key_binding("ESC", "qh-esc", function()
        if capture then stop_capture() help_msg = "" draw_help()
        elseif searching or search_text ~= "" then search_text = "" stop_search() draw_help()
        else close_help() end
    end)
    mp.add_forced_key_binding("Ctrl+f", "qh-find", function() if help_page == "keys" and not capture then start_search() end end)
    -- Ctrl+A selects the search text, Ctrl+Backspace clears it
    mp.add_forced_key_binding("Ctrl+a", "qh-all", function()
        if help_page ~= "keys" or capture then return end
        start_search() search_all = search_text ~= "" draw_help()
    end)
    mp.add_forced_key_binding("Ctrl+BS", "qh-cbs", function()
        if help_page ~= "keys" or capture then return end
        start_search() search_text, search_all = "", false draw_help()
    end)
    mp.add_forced_key_binding("MBTN_LEFT", "qh-click", help_click, { complex = true })
    mp.add_forced_key_binding("TAB", "qh-tab", function() help_page = help_page == "keys" and "buttons" or "keys" draw_help() end)
    draw_help()
end)
mp.observe_property("mouse-pos", "native", function()
    if not help_open then return end
    local x, y = mouse()
    if not x then return end
    local h = nil
    for k, r in pairs(help_geo) do if k ~= "sheet" and inside(r, x, y) then h = k break end end
    if h ~= help_hot then help_hot = h draw_help() end
end)
mp.observe_property("osd-dimensions", "native", function() if help_open then draw_help() end if open then draw() end end)

---------------------------------------------------------------- episode list (P): only when the folder has other videos
mp.add_key_binding(nil, "episodes", function()
    if (mp.get_property_number("playlist-count", 0) or 0) > 1 then mp.command("script-binding uosc/playlist") end
end)

---------------------------------------------------------------- one button for episodes + chapters
-- both exist: a small menu to pick one; only one: open it straight away
mp.add_key_binding(nil, "browse", function()
    local eps = mp.get_property_number("playlist-count", 0) or 0
    local chs = mp.get_property_number("chapters", 0) or 0
    if eps > 1 and chs > 0 then
        mp.commandv("script-message-to", "uosc", "open-menu", utils.format_json({ type = "browse", title = "Episodes & Chapters", items = {
            { title = "Episode List", hint = tostring(eps), value = { "script-binding", "uosc/playlist" } },
            { title = "Chapters", hint = tostring(chs), value = { "script-binding", "episodes/chapters" } },
        } }))
    elseif eps > 1 then mp.command("script-binding uosc/playlist")
    elseif chs > 0 then mp.command("script-binding episodes/chapters") end
end)

---------------------------------------------------------------- audio menu (tracks only)
mp.add_key_binding(nil, "audio-menu", function()
    local items = {}
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == "audio" then
            local name = table.concat({ t.lang or "", t.title or "" }, " "):gsub("^%s+", ""):gsub("%s+$", "")
            if name == "" then name = "Track " .. t.id end
            local ch = t["demux-channel-count"]
            local hint = ((t.codec or "") .. (ch and ("  " .. ch .. " ch") or "")):gsub("^%s+", "")
            items[#items + 1] = { title = name, hint = hint, active = t.selected, value = { "set", "aid", tostring(t.id) } }
        end
    end
    if #items == 0 then items[1] = { title = "No audio tracks", selectable = false } end
    mp.commandv("script-message-to", "uosc", "open-menu", utils.format_json({ type = "audio-tracks", title = "Audio", items = items }))
end)
