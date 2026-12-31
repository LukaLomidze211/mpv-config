-- Twitch chat on the right side of streams (read-only), and chat replay on Twitch VODs
-- (VOD messages appear at the moment they were sent in the broadcast, with that time in front; follows seeking).
-- Emotes: Twitch, BTTV, FFZ and 7TV, as still pictures.
-- Y (or the Chat button on the bar) shows/hides it; the choice is remembered.
-- Drag it anywhere to move it, drag the bottom-left corner to resize it,
-- right-click it (or click the gear, bottom right) for settings. Position, size and settings are remembered.
local mp = require "mp"
local utils = require "mp.utils"
do local m = require "mp.utils" local fj = m.format_json m.format_json = function(v) return (fj(v)) end end -- (one result on every mpv version)

local overlay = mp.create_osd_overlay("ass-events")
overlay.z = -5
local meas = mp.create_osd_overlay("ass-events") -- invisible, only used to measure text widths
meas.hidden, meas.compute_bounds = true, true

local STATE = mp.command_native({ "expand-path", "~~/twitchchat-state.txt" })
local CONF = mp.command_native({ "expand-path", "~~/twitchchat-settings.json" })
local HELPER = mp.command_native({ "expand-path", "~~/bin/twitchchat.ps1" })
local EMO_DIR = mp.command_native({ "expand-path", "~~/cache/emotes" })
local TEMP = os.getenv("TEMP") or os.getenv("TMP") or "."
local CLIENT = "Client-Id: kimne78kx3ncx6brgo4mv6wki5h1ko"

local msgs, status = {}, nil
local shown_name
local channel, outfile, offset, partial, timer = nil, nil, 0, "", nil
local MAX = 80
local DEBUG = mp.command_native({ "expand-path", "~~/twitchchat-debug.txt" })
local function dbg(...)
    local f = io.open(DEBUG, "a")
    if f then f:write(os.date("%H:%M:%S "), table.concat({ ... }, " "), "\n") f:close() end
end
os.remove(DEBUG)

---------------------------------------------------------------- settings
local function read_state()
    local f = io.open(STATE, "r")
    if not f then return true end
    local s = f:read("*l"); f:close()
    return s ~= "off"
end
local visible = read_state()
local function save_state()
    local f = io.open(STATE, "w")
    if f then f:write(visible and "on" or "off"); f:close() end
end

-- box = {x1, y1, x2, y2} as fractions of the window (nil = default spot on the right)
local DEFAULTS = { size = 1.0, bg = 0.72, stamps = true, emotes = true, animated = true, badges = true }
-- Every setting (size, background, switches, position) is kept per channel: store.chans[login].
-- A channel without its own value uses the general one (what was set before this existed).
local box_key = nil -- channel login of what's playing (live, or the VOD's channel)
local store = {}
do
    local f = io.open(CONF, "r")
    local saved = f and utils.parse_json(f:read("*a") or "") or nil
    if f then f:close() end
    for k, v in pairs(DEFAULTS) do store[k] = v end
    if type(saved) == "table" then for k, v in pairs(saved) do store[k] = v end end
    if type(store.chans) ~= "table" then store.chans = {} end
    if type(store.boxes) == "table" then -- older per-channel positions
        for k, b in pairs(store.boxes) do
            if type(store.chans[k]) ~= "table" then store.chans[k] = {} end
            if store.chans[k].box == nil then store.chans[k].box = b end
        end
        store.boxes = nil
    end
end
local cfg = setmetatable({}, {
    __index = function(_, k)
        local c = box_key and store.chans[box_key]
        if type(c) == "table" and c[k] ~= nil then return c[k] end
        return store[k]
    end,
    __newindex = function(_, k, v)
        if box_key then
            if type(store.chans[box_key]) ~= "table" then store.chans[box_key] = {} end
            store.chans[box_key][k] = v
        else store[k] = v end
    end,
})
local function save_cfg()
    local f = io.open(CONF, "w")
    if f then f:write(utils.format_json(store)) f:close() end
end

---------------------------------------------------------------- text helpers
local PALETTE = { "FF4A4A", "4AA8FF", "3DDC84", "FFB13B", "C27CFF", "FF6FB5", "5FE3E3", "F2E55C" }
local function color_for(name, hex)
    if hex and hex:match("^#%x%x%x%x%x%x$") then hex = hex:sub(2)
    else
        local h = 0
        for i = 1, #name do h = (h * 31 + name:byte(i)) % 1000003 end
        hex = PALETTE[h % #PALETTE + 1]
    end
    -- dark names are unreadable on black: lift them
    local r, g, b = tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16)
    local lum = 0.299 * r + 0.587 * g + 0.114 * b
    if lum < 90 then
        local k = 90 / math.max(lum, 1)
        r, g, b = math.min(255, math.floor(r * k + 60)), math.min(255, math.floor(g * k + 60)), math.min(255, math.floor(b * k + 60))
    end
    return string.format("%02X%02X%02X", b, g, r)
end

local function esc(s)
    return (s:gsub("\\", "\\\226\129\160"):gsub("{", "\\{"):gsub("}", "\\}"))
end

local function chars(s)
    local t = {}
    for c in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do t[#t + 1] = c end
    return t
end

-- rough width in "em" (only used if mpv can't measure)
local function cw(c)
    if #c > 1 then return #c >= 4 and 1.1 or 0.62 end
    if c:match("[ilI.,:;'|!]") then return 0.28 end
    if c:match("[mwMW]") then return 0.85 end
    if c:match("[A-Z]") then return 0.64 end
    if c == " " then return 0.3 end
    return 0.52
end

-- real text width in pixels (measured by mpv, remembered)
local W_, H_ = 1920, 1080
local measured_once, fallback_once = false, false
local wcache, wcache_n = {}, 0
local function raw_w(s, fs, bold)
    meas.res_x, meas.res_y = W_, H_
    meas.data = string.format("{\\an7\\pos(0,0)\\fs%d\\b%d\\bord0\\shad0}%s", fs, bold and 1 or 0, esc(s))
    local r = meas:update()
    if type(r) == "table" and r.x1 and r.x0 and r.x1 > r.x0 then return r.x1 - r.x0 end
end
local function tw(s, fs, bold)
    if s == "" then return 0 end
    local key = fs .. (bold and "b" or "") .. s
    local v = wcache[key]
    if v then return v end
    -- "|word|" minus "||": the measured box has some padding, this cancels it out
    local a, b = raw_w("|" .. s .. "|", fs, bold), raw_w("||", fs, bold)
    if a and b then v = math.max(0, a - b)
        if not measured_once then measured_once = true dbg("measure ok", s, v) end
    else
        if not fallback_once then fallback_once = true dbg("measure FAILED, guessing widths", s, type(r)) end
        v = 0
        for _, c in ipairs(chars(s)) do v = v + cw(c) * fs * (bold and 1.05 or 1) end
    end
    if wcache_n > 6000 then wcache, wcache_n = {}, 0 end
    wcache[key], wcache_n = v, wcache_n + 1
    return v
end
local function space_w(fs) return math.max(1, tw(" ", fs) > 0 and tw(" ", fs) or fs * 0.28) end

local function rrect(x1, y1, x2, y2, r)
    local k = r * 0.4477
    return string.format(
        "m %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f",
        x1 + r, y1, x2 - r, y1, x2 - k, y1, x2, y1 + k, x2, y1 + r,
        x2, y2 - r, x2, y2 - k, x2 - k, y2, x2 - r, y2,
        x1 + r, y2, x1 + k, y2, x1, y2 - k, x1, y2 - r,
        x1, y1 + r, x1, y1 + k, x1 + k, y1, x1 + r, y1)
end

---------------------------------------------------------------- emotes
-- name -> {key, url} for BTTV / FFZ / 7TV (channel + global); Twitch emotes come marked in each message.
local EMO_H = 56 -- stored height in pixels
local third = {}
local emo = {} -- key -> { url, file, w, state = "busy"|"ok"|"bad" }
local emo_queue, emo_running = {}, 0
local pieces_of_ref -- set below
local render -- forward
local redraw_soon = false
local lists_changed = false

-- each emote: <key>.bgra = the still picture, <key>.anim.bgra = all frames one after another (15 per second)
local ANIM_FPS, ANIM_MAX = 15, 75
local function read_size(path)
    local info = utils.file_info(path)
    return info and info.size or 0
end
-- two kinds of work: "still" (download + first frame; quick, done first so the emote shows at once)
-- and "anim" (all the frames; slower, done afterwards when nothing else is waiting)
local anim_queue, anim_running = {}, 0
local function emo_get(key, url, still)
    local e = emo[key]
    if e then return e end
    e = { key = key, url = url, file = utils.join_path(EMO_DIR, key .. ".bgra"), still = still }
    e.afile = utils.join_path(EMO_DIR, key .. ".anim.bgra")
    e.img = e.file .. ".img"
    emo[key] = e
    local size = read_size(e.file)
    if size > 0 and size % (EMO_H * 4) == 0 then
        e.w, e.state = math.floor(size / (EMO_H * 4)), "ok"
        local as = read_size(e.afile)
        local fsz = e.w * EMO_H * 4
        if as > 0 and as % fsz == 0 then e.frames = math.floor(as / fsz)
        elseif not still and not utils.file_info(e.file .. ".still") then
            anim_queue[#anim_queue + 1] = key -- saved before animation existed: make the frames now (once)
        end
    else
        e.state = "busy"
        emo_queue[#emo_queue + 1] = key
    end
    return e
end

local VF = "scale=-2:" .. EMO_H .. ":flags=lanczos,format=rgba,premultiply=inplace=1,format=bgra"
local function convert(img, extra, out, done)
    local args = { "mpv", "--no-config", "--msg-level=all=no", img, "--of=rawvideo", "--ovc=rawvideo",
        "--image-display-duration=0", "--o=" .. out }
    for _, a in ipairs(extra) do args[#args + 1] = a end
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true, args = args }, done)
end
local function download(e, done)
    if utils.file_info(e.img) then done() return end
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true,
        args = { "C:\\Windows\\System32\\curl.exe", "-s", "-L", "-m", "15", "-o", e.img, e.url } }, done)
end

local function emo_pump()
    if not utils.file_info(EMO_DIR) then
        mp.command_native({ name = "subprocess", playback_only = false, capture_stderr = true,
            args = { "cmd", "/c", "mkdir", (EMO_DIR:gsub("/", "\\")) } })
    end
    -- stills first (up to 6 at once)
    while emo_running < 6 and #emo_queue > 0 do
        local e = emo[table.remove(emo_queue, 1)]
        emo_running = emo_running + 1
        download(e, function()
            convert(e.img, { "--frames=1", "--vf=lavfi=[" .. VF .. "]" }, e.file .. ".part", function()
                local size = read_size(e.file .. ".part")
                if size > 0 and size % (EMO_H * 4) == 0 then
                    os.rename(e.file .. ".part", e.file)
                    e.w, e.state = math.floor(size / (EMO_H * 4)), "ok"
                    if e.still then os.remove(e.img) else anim_queue[#anim_queue + 1] = e.key end
                else
                    os.remove(e.file .. ".part")
                    os.remove(e.img)
                    e.state = "bad"
                end
                emo_running = emo_running - 1
                redraw_soon = true
                emo_pump()
            end)
        end)
    end
    -- then the moving frames (up to 3 at once, only when no still is waiting)
    while cfg.animated and #emo_queue == 0 and anim_running < 3 and #anim_queue > 0 do
        local e = emo[table.remove(anim_queue, 1)]
        anim_running = anim_running + 1
        download(e, function()
            convert(e.img, { "--frames=" .. ANIM_MAX, "--vf=lavfi=[fps=" .. ANIM_FPS .. "," .. VF .. "]" }, e.afile .. ".part", function()
                local fsz = (e.w or 1) * EMO_H * 4
                local as = read_size(e.afile .. ".part")
                if e.w and as > fsz and as % fsz == 0 then
                    os.rename(e.afile .. ".part", e.afile)
                    e.frames = math.floor(as / fsz)
                    redraw_soon = true
                else
                    os.remove(e.afile .. ".part")
                    local m = io.open(e.file .. ".still", "w") if m then m:close() end
                end
                os.remove(e.img)
                anim_running = anim_running - 1
                emo_pump()
            end)
        end)
    end
end

-- start getting the emotes of messages before they're on screen (VOD chat is loaded ahead)
local function prefetch(list)
    if not cfg.emotes then return end
    for _, m in ipairs(list) do
        for _, p in ipairs(pieces_of_ref(m)) do
            if p.emote then emo_get(p.emote, p.url) end
        end
    end
    emo_pump()
end

local function http_json(url, cb)
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { "curl.exe", "-s", "-L", "-m", "15", "-H", "Accept: application/json", url } }, function(_, r)
        local raw = r and r.stdout or ""
        local d = raw ~= "" and utils.parse_json(raw)
        cb(type(d) == "table" and d or nil, raw)
    end)
end
local function gql(query, cb)
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { "curl.exe", "-s", "-m", "8", "-H", CLIENT, "-H", "Content-Type: application/json",
            "--data-binary", utils.format_json({ query = query }), "https://gql.twitch.tv/gql" } }, function(_, r)
        local d = r and r.stdout and utils.parse_json(r.stdout)
        cb(type(d) == "table" and type(d.data) == "table" and d.data or nil)
    end)
end

local function count(t) return type(t) == "table" and #t or 0 end
local function add_bttv(list)
    dbg("bttv", count(list))
    for _, e in ipairs(type(list) == "table" and list or {}) do
        if type(e) == "table" and e.id and e.code then
            third[e.code] = { key = "bttv_" .. e.id, url = "https://cdn.betterttv.net/emote/" .. e.id .. "/2x" }
        end
    end
end
local function add_ffz(list)
    dbg("ffz", count(list))
    for _, e in ipairs(type(list) == "table" and list or {}) do
        if type(e) == "table" and e.id and e.code then
            local im = type(e.images) == "table" and (e.images["2x"] or e.images["1x"]) or nil
            third[e.code] = { key = "ffz_" .. e.id, url = im or ("https://cdn.frankerfacez.com/emote/" .. e.id .. "/2") }
        end
    end
end
local function add_7tv(list)
    dbg("7tv", count(list))
    for _, e in ipairs(type(list) == "table" and list or {}) do
        if type(e) == "table" and e.id and e.name then
            -- pick a format every mpv reads: gif for moving ones, png for still ones, webp if that's all there is
            local data = type(e.data) == "table" and e.data or {}
            local host = type(data.host) == "table" and data.host or {}
            local have = {}
            for _, f in ipairs(type(host.files) == "table" and host.files or {}) do
                if type(f) == "table" and f.name then have[f.name] = true end
            end
            local pickf = (data.animated and have["2x.gif"] and "2x.gif") or (have["2x.png"] and "2x.png") or (have["2x.gif"] and "2x.gif") or "2x.webp"
            local base = type(host.url) == "string" and ("https:" .. host.url:gsub("^https?:", "")) or ("https://cdn.7tv.app/emote/" .. e.id)
            third[e.name] = { key = "7tv_" .. e.id, url = base .. "/" .. pickf }
        end
    end
end

local badge_url = {}   -- "set/version" -> picture
local chan_badge = {}  -- channel's own, win over global ones
local badges_for = nil
local function load_badges(uid)
    if badges_for == (uid or "global") then return end
    badges_for = uid or "global"
    chan_badge = {}
    local function take(list, into)
        for _, b in ipairs(type(list) == "table" and list or {}) do
            if type(b) == "table" and b.setID and b.version and type(b.imageURL) == "string" then
                into[b.setID .. "/" .. b.version] = b.imageURL
            end
        end
    end
    if next(badge_url) == nil then
        gql('{badges{setID version imageURL(size:DOUBLE)}}', function(d)
            take(d and d.badges, badge_url)
            dbg("badges global", tostring(d and type(d.badges) == "table" and #d.badges or 0))
            redraw_soon = true
        end)
    end
    if uid then
        gql(string.format('{user(id:"%s"){broadcastBadges{setID version imageURL(size:DOUBLE)}}}', uid), function(d)
            local u = d and type(d.user) == "table" and d.user
            take(u and u.broadcastBadges, chan_badge)
            dbg("badges channel", tostring(u and type(u.broadcastBadges) == "table" and #u.broadcastBadges or 0))
            redraw_soon = true
        end)
    end
end

local loaded_for = "none"
local function load_third_party(uid)
    uid = uid and tostring(uid) or nil
    load_badges(uid)
    dbg("channel id", tostring(uid))
    if loaded_for == (uid or "global") then return end
    loaded_for = uid or "global"
    third = {}
    local function done() lists_changed = true end
    -- globals first, channel ones afterwards (channel names win)
    http_json("https://api.betterttv.net/3/cached/emotes/global", function(d) add_bttv(d) done() end)
    http_json("https://api.betterttv.net/3/cached/frankerfacez/emotes/global", function(d) add_ffz(d) done() end)
    http_json("https://7tv.io/v3/emote-sets/global", function(d) add_7tv(d and d.emotes) done() end)
    if not uid then return end
    http_json("https://api.betterttv.net/3/cached/users/twitch/" .. uid, function(d)
        if d then add_bttv(d.channelEmotes) add_bttv(d.sharedEmotes) end done() end)
    http_json("https://api.betterttv.net/3/cached/frankerfacez/users/twitch/" .. uid, function(d) add_ffz(d) done() end)
    http_json("https://7tv.io/v3/users/twitch/" .. uid, function(d, raw)
        local set = d and type(d.emote_set) == "table" and d.emote_set or nil
        if set and type(set.emotes) == "table" and #set.emotes > 0 then add_7tv(set.emotes) done() return end
        local set_id = (set and set.id) or (d and d.emote_set_id)
        dbg("7tv user reply:", (raw or ""):sub(1, 300):gsub("\n", " "))
        if set_id then
            http_json("https://7tv.io/v3/emote-sets/" .. set_id, function(d2, raw2)
                if not (d2 and d2.emotes) then dbg("7tv set reply:", (raw2 or ""):sub(1, 300):gsub("\n", " ")) end
                add_7tv(d2 and d2.emotes) done()
            end)
        end
    end)
end

-- a message as pieces: { {text = "word"}, {emote = key, url = ..., name = "Kappa"} }
local third_ver = 0
local function pieces_of(m)
    local ver = loaded_for .. "#" .. tostring(cfg.emotes) .. "#" .. third_ver
    if m.pieces and m.pieces_v == ver then return m.pieces end
    local out = {}
    for _, f in ipairs(m.frags or { { text = m.text or "" } }) do
        if f.emote_id and cfg.emotes then
            out[#out + 1] = { emote = "tw_" .. f.emote_id, name = f.text,
                url = "https://static-cdn.jtvnw.net/emoticons/v2/" .. f.emote_id .. "/default/dark/2.0" }
        else
            for word in (f.text or ""):gmatch("%S+") do
                local t = cfg.emotes and third[word]
                if t then out[#out + 1] = { emote = t.key, url = t.url, name = word }
                else out[#out + 1] = { text = word } end
            end
        end
    end
    m.pieces, m.pieces_v = out, ver
    return out
end
pieces_of_ref = pieces_of

---------------------------------------------------------------- layout + drawing
local box = nil       -- current panel rectangle in pixels
local geo = {}        -- title bar / grip / gear areas for the mouse
local ov_used = 0     -- pictures on screen (overlay ids 0..29, then 48..63; YouTube comments' slots, never in use on Twitch)
local OV_MAX = 46
local function ov_id(i) return i <= 30 and i - 1 or 48 + (i - 31) end

-- position + size (per channel, through cfg); false = this channel was reset to the default spot
local function cur_box()
    local b = cfg.box
    if type(b) == "table" and b[4] then return b end
end
local function set_box(b) cfg.box = b end

local function panel_rect(W, H, fs)
    if cur_box() then
        local b = cur_box()
        local w = math.min(W, math.max(fs * 10, (b[3] - b[1]) * W))
        local h = math.min(H, math.max(fs * 6, (b[4] - b[2]) * H))
        local x1 = math.max(0, math.min(W - w, b[1] * W))
        local y1 = math.max(0, math.min(H - h, b[2] * H))
        return math.floor(x1), math.floor(y1), math.floor(x1 + w), math.floor(y1 + h)
    end
    local pw = math.floor(math.max(W * 0.21, fs * 16))
    local x2 = W - math.floor(fs * 0.8)
    return x2 - pw, math.floor(H * 0.12), x2, math.floor(H * 0.80)
end

local function clock(t)
    t = math.floor(t)
    local h, m, s = math.floor(t / 3600), math.floor(t / 60) % 60, t % 60
    return h > 0 and string.format("%d:%02d:%02d", h, m, s) or string.format("%d:%02d", m, s)
end

-- lay one message out into lines of positioned pieces
-- highlighted chat events (live): colour + icon per kind
NOTE_ICON = { sub = "star", resub = "star", subgift = "redeem", submysterygift = "redeem", giftpaidupgrade = "star",
    primepaidupgrade = "star", anongiftpaidupgrade = "star", raid = "groups", announcement = "campaign",
    viewermilestone = "local_fire_department", cheer = "diamond", highlight = "auto_awesome", bitsbadgetier = "diamond" }
local NOTE_RGB = { -- RRGGBB
    sub = "9147FF", resub = "9147FF", giftpaidupgrade = "9147FF", primepaidupgrade = "00A8FC", anongiftpaidupgrade = "9147FF",
    subgift = "FF5FB2", submysterygift = "FF5FB2", raid = "FF9A2E", announcement = "3FA9FF",
    viewermilestone = "FF7A2E", cheer = "F2C94C", bitsbadgetier = "F2C94C", highlight = "00C7AC" }
function note_color(kind) -- as ASS BBGGRR
    local h = NOTE_RGB[kind] or "9147FF"
    return h:sub(5, 6) .. h:sub(3, 4) .. h:sub(1, 2)
end

local function layout(m, fs, maxw, eh)
    local sw = space_w(fs)
    local lines = { {} }
    local x = 0
    local function put(item, w)
        if x > 0 and x + w > maxw then lines[#lines + 1] = {} x = 0 end
        item.x, item.w = x, w
        table.insert(lines[#lines], item)
        x = x + w + sw
    end
    if m.note then
        -- the highlight's own line: "X subscribed for 12 months, currently on a 5 month streak!"
        local icon = NOTE_ICON[m.note.kind] or "star"
        put({ kind = "icon", s = icon, color = note_color(m.note.kind) }, fs * 1.15)
        for word in (m.note.sys or ""):gmatch("%S+") do put({ kind = "sys", s = word }, tw(word, fs, true)) end
        if not m.text or m.text == "" then return lines end
        lines[#lines + 1] = {} x = 0
    end
    if m.t and cfg.stamps then
        local sfs = math.floor(fs * 0.82)
        local st = clock(m.t)
        put({ kind = "stamp", s = st, fs = sfs }, tw(st, sfs))
    end
    if cfg.badges and m.badges then
        local bh = math.floor(fs * 1.05)
        local n = 0
        for _, b in ipairs(m.badges) do
            local url = chan_badge[b] or badge_url[b]
            if url and n < 3 then
                n = n + 1
                local own = chan_badge[b] and (badges_for or "") or "g"
                local e = emo_get("badge_" .. own .. "_" .. b:gsub("[^%w]", "_"), url, true)
                if e.state ~= "bad" then put({ kind = "emote", e = e, h = bh }, e.w and (e.w / EMO_H * bh) or bh) end
            end
        end
    end
    put({ kind = "name", s = m.name .. ":", color = color_for(m.name, m.color) }, tw(m.name .. ":", fs, true))
    for _, p in ipairs(pieces_of(m)) do
        if p.emote then
            local e = emo_get(p.emote, p.url)
            if e.state == "bad" then
                put({ kind = "text", s = p.name }, tw(p.name, fs))
            else
                local w = e.w and (e.w / EMO_H * eh) or eh -- not loaded yet: keeps a square spot
                put({ kind = "emote", e = e, name = p.name }, w)
            end
        else
            local s = p.text
            local w = tw(s, fs)
            if w > maxw then -- a word longer than the panel: break it up
                local cur = ""
                for _, c in ipairs(chars(s)) do
                    if cur ~= "" and tw(cur .. c, fs) > maxw then put({ kind = "text", s = cur }, tw(cur, fs)) cur = "" end
                    cur = cur .. c
                end
                if cur ~= "" then put({ kind = "text", s = cur }, tw(cur, fs)) end
            else
                put({ kind = "text", s = s }, w)
            end
        end
    end
    return lines
end

shown_pics = {}
local anim_frame = 0
function draw_pics(only_moving)
    for i, p in ipairs(shown_pics) do
        local e = p.e
        local moving = cfg.animated and e.frames and e.frames > 1
        if not only_moving or moving then
            local file, off = e.file, 0
            if moving then file, off = e.afile, (anim_frame % e.frames) * e.w * EMO_H * 4 end
            mp.command_native({ "overlay-add", ov_id(i), p.x, p.y, file, off, "bgra", p.sw, EMO_H, p.sw * 4, p.w, p.h })
        end
    end
end
mp.add_periodic_timer(1 / ANIM_FPS, function()
    if not cfg.animated or #shown_pics == 0 then return end
    anim_frame = anim_frame + 1
    draw_pics(true)
end)

render = function()
    if not visible or not channel then
        overlay:remove()
        for i = 1, ov_used do mp.command_native({ "overlay-remove", ov_id(i) }) end
        ov_used, box, shown_pics = 0, nil, {}
        return
    end
    local dim = mp.get_property_native("osd-dimensions")
    if not dim or dim.w == 0 then return end
    local W, H = dim.w, dim.h
    W_, H_ = W, H
    local fs = math.max(11, math.floor(H * 0.021 * (cfg.size or 1)))
    local pad = math.floor(fs * 0.7)
    local x1, top, x2, bottom = panel_rect(W, H, fs)
    box = { x1 = x1, y1 = top, x2 = x2, y2 = bottom }
    local eh = math.floor(fs * 1.35)        -- emote height on screen
    local lh = math.max(math.floor(fs * 1.3), eh + 2)
    local maxw = (x2 - x1) - pad * 2
    local foot_h = math.floor(fs * 1.5) -- small bottom strip: resize corner, status, gear

    -- lay out from the newest message upwards until the box is full
    local blocks, used, room = {}, 0, bottom - top - foot_h - math.floor(pad * 0.6)
    -- live: when you're behind live (rewound / paused), show the chat of that moment, like YouTube
    local last = #msgs
    if not vod then
        local behind = mp.get_property_native("user-data/live-behind") or 0
        if behind > 2 then
            local cut = mp.get_time() - behind + 1
            while last > 0 and msgs[last].at and msgs[last].at > cut do last = last - 1 end
        end
    end
    for i = last, 1, -1 do
        local lines = layout(msgs[i], fs, maxw, eh)
        lines.note = msgs[i].note
        local gap = math.floor(lh * (lines.note and 0.45 or 0.15))
        local need = #lines * lh + gap
        if used + need > room then break end
        used = used + need
        table.insert(blocks, 1, lines)
    end

    local out = {}
    local bg_a = string.format("%02X", math.floor(255 * (1 - (cfg.bg or 0.72))))
    out[#out + 1] = string.format("{\\an7\\pos(0,0)\\bord1.4\\shad0\\1c&H000000&\\1a&H%s&\\3c&HFFFFFF&\\3a&HB0&\\p1}%s",
        bg_a, rrect(x1, top, x2, bottom, math.floor(fs * 0.7)))
    local style = string.format("\\fs%d\\bord1.2\\shad0\\3c&H000000&\\3a&H40&", fs)
    -- bottom strip: resize corner (left), status (middle, only while loading etc.), gear (right)
    local fy = math.floor(bottom - foot_h / 2 - 1)
    if status then
        out[#out + 1] = string.format("{\\an4\\pos(%d,%d)\\fs%d\\bord1\\shad0\\3c&H000000&\\1c&HFFFFFF&\\1a&H80&\\clip(%d,%d,%d,%d)}%s",
            x1 + math.floor(fs * 1.6), fy, math.floor(fs * 0.8), x1, top, math.floor(x2 - fs * 2), bottom, esc(status))
    end
    local gx = x2 - pad - math.floor(fs * 0.45)
    out[#out + 1] = string.format("{\\an5\\pos(%d,%d)\\fnMaterialIconsRound-Regular\\fs%d\\bord1\\shad0\\3c&H000000&\\1c&HFFFFFF&\\1a&H%s&}settings",
        gx, fy, math.floor(fs * 1.05), geo.hover_gear and "00" or "80")
    local g = math.floor(fs * 0.8)
    out[#out + 1] = string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&HFFFFFF&\\1a&H%s&\\p1}m %d %d l %d %d l %d %d",
        geo.hover_grip and "30" or "B0", x1 + 4, bottom - 4 - g, x1 + 4 + g, bottom - 4, x1 + 4, bottom - 4)
    geo.gear = { x1 = gx - fs, y1 = bottom - foot_h - 2, x2 = x2, y2 = bottom }
    geo.grip = { x1 = x1, y1 = bottom - g * 1.8, x2 = x1 + g * 1.8, y2 = bottom }
    geo.head = box -- drag anywhere else on the chat to move it

    -- messages, stacked from the bottom
    local pics = {}
    local y = math.floor(bottom - foot_h - used)
    local base = x1 + pad
    for _, lines in ipairs(blocks) do
        if lines.note then -- highlighted: tinted card with a coloured bar on the left
            local c = note_color(lines.note.kind)
            local cy1, cy2 = y - math.floor(lh * 0.12), y + #lines * lh + math.floor(lh * 0.12)
            out[#out + 1] = string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\1a&HA8&\\p1}%s", c,
                rrect(x1 + math.floor(pad * 0.35), cy1, x2 - math.floor(pad * 0.35), cy2, math.floor(fs * 0.35)))
            out[#out + 1] = string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\1a&H00&\\p1}%s", c,
                rrect(x1 + math.floor(pad * 0.35), cy1, x1 + math.floor(pad * 0.35) + math.max(3, math.floor(fs * 0.22)), cy2, 1))
        end
        for _, line in ipairs(lines) do
            local cy = y + lh / 2
            -- consecutive text pieces are drawn as one, starting at the first piece's spot
            local run, run_x = {}, nil
            local function flush()
                if run_x then
                    out[#out + 1] = string.format("{\\an4\\pos(%d,%d)\\q2%s\\1a&H00&}%s", math.floor(base + run_x), math.floor(cy), style, table.concat(run, " "))
                end
                run, run_x = {}, nil
            end
            for _, it in ipairs(line) do
                if it.kind == "emote" then
                    flush()
                    local e = it.e
                    if e.state == "ok" and #pics < OV_MAX then
                        local ph = it.h or eh
                        pics[#pics + 1] = { e = e, sw = e.w, x = math.floor(base + it.x), y = math.floor(cy - ph / 2),
                            w = math.max(1, math.floor(it.w)), h = ph }
                    end
                else
                    local txt
                    if it.kind == "stamp" then txt = string.format("{\\b0\\1c&H9A9A9A&\\fs%d}%s{\\fs%d}", it.fs, esc(it.s), fs)
                    elseif it.kind == "name" then txt = string.format("{\\b1\\1c&H%s&}%s{\\b0\\1c&HFFFFFF&}", it.color, esc(it.s))
                    elseif it.kind == "sys" then txt = "{\\b1\\1c&HFFFFFF&}" .. esc(it.s) .. "{\\b0}"
                    elseif it.kind == "icon" then
                        txt = string.format("{\\fnMaterialIconsRound-Regular\\1c&H%s&}%s{\\fn\\1c&HFFFFFF&}", it.color, it.s)
                    else txt = "{\\1c&HFFFFFF&}" .. esc(it.s) end
                    run_x = run_x or it.x
                    run[#run + 1] = txt
                end
            end
            flush()
            y = y + lh
        end
        y = y + math.floor(lh * (lines.note and 0.45 or 0.15))
    end
    overlay.res_x, overlay.res_y = W, H
    overlay.data = table.concat(out, "\n")
    overlay:update()
    shown_pics = pics
    draw_pics()
    for i = #pics + 1, ov_used do mp.command_native({ "overlay-remove", ov_id(i) }) end
    ov_used = #pics
    emo_pump()
end

mp.add_periodic_timer(0.2, function()
    if lists_changed then
        -- a channel's emote list arrived: words may be emotes now; look ahead in what's loaded
        lists_changed = false
        third_ver = third_ver + 1
        redraw_soon = true
        if vod and vod.buf then prefetch(vod.buf) end
    end
    if redraw_soon then
        redraw_soon = false
        render()
    end
end)

---------------------------------------------------------------- live chat
local dirty = false
local function live_frags(text, emotes)
    -- IRC "emotes" tag: id:start-end,start-end/id:... (character positions)
    if not emotes or emotes == "" then return nil end
    local spans = {}
    for id, ranges in emotes:gmatch("([^:/]+):([^/]+)") do
        for a, b in ranges:gmatch("(%d+)-(%d+)") do spans[#spans + 1] = { tonumber(a) + 1, tonumber(b) + 1, id } end
    end
    table.sort(spans, function(p, q) return p[1] < q[1] end)
    local cps = chars(text)
    local out, pos = {}, 1
    for _, sp in ipairs(spans) do
        if sp[1] >= pos and sp[2] <= #cps then
            if sp[1] > pos then out[#out + 1] = { text = table.concat(cps, "", pos, sp[1] - 1) } end
            out[#out + 1] = { text = table.concat(cps, "", sp[1], sp[2]), emote_id = sp[3] }
            pos = sp[2] + 1
        end
    end
    if pos <= #cps then out[#out + 1] = { text = table.concat(cps, "", pos, #cps) } end
    return out
end

-- live messages are kept for ~the part of the stream mpv holds, so rewinding shows that moment's chat
LIVE_KEEP = 4000
local last_cut_draw = 0
mp.observe_property("user-data/live-behind", "native", function(_, b)
    if not vod and channel and visible and b and (b > 2 or last_cut_draw > 2) then last_cut_draw = b or 0 render() end
end)

local function poll()
    if not outfile then return end
    local f = io.open(outfile, "rb")
    if not f then return end
    local size = f:seek("end")
    if size < offset then offset = 0 end
    if size > offset then
        f:seek("set", offset)
        local data = partial .. f:read(size - offset)
        offset = size
        partial = ""
        for line, nl in data:gmatch("([^\n]*)(\n?)") do
            if nl == "" then partial = line break end
            local color, name, emotes, badges, text = line:match("^M\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t(.*)$")
            if not name then
                color, name, emotes, text = line:match("^M\t([^\t]*)\t([^\t]*)\t([^\t]*)\t(.*)$")
            end
            if name then
                local bl = {}
                for b in (badges or ""):gmatch("[^,]+") do bl[#bl + 1] = b end -- "moderator/1,subscriber/12"
                msgs[#msgs + 1] = { color = color, name = name, text = text, frags = live_frags(text, emotes), badges = bl, at = mp.get_time() }
                if #msgs > LIVE_KEEP then table.remove(msgs, 1) end
                status = nil
                dirty = true
            elseif line:match("^N\t") then
                local kind, sys, ncolor, nname, nemotes, nbadges, ntext = line:match("^N\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t(.*)$")
                if kind then
                    local bl = {}
                    for b in (nbadges or ""):gmatch("[^,]+") do bl[#bl + 1] = b end
                    if nname == "" then nname = "Anonymous" end
                    msgs[#msgs + 1] = { color = ncolor, name = nname, text = ntext, frags = ntext ~= "" and live_frags(ntext, nemotes) or nil,
                        badges = bl, at = mp.get_time(), note = { kind = kind, sys = sys } }
                    if #msgs > LIVE_KEEP then table.remove(msgs, 1) end
                    dirty = true
                end
            else
                local st = line:match("^S\t(.*)$")
                if st then status = st:match("^Connected") and nil or st dirty = true end
            end
        end
    end
    f:close()
    if dirty then dirty = false render() end
end

---------------------------------------------------------------- VOD chat replay
-- Twitch keeps every VOD's chat with the second it was sent. It's fetched in pages as the video
-- plays (only while the chat is shown), and the panel shows what had been said up to that moment.
local HASH = "b70a3591ff0f4e0313d126c6a1502d79a1c02baebb288227c582044aa76adf6a" -- Twitch's own "comments" request
local vod = nil
local function vod_id() return (mp.get_property("path") or ""):match("twitch%.tv/videos/(%d+)") end

local function vod_fetch(offset_s)
    if not vod or vod.busy then return end
    vod.busy = true
    local gen = vod.gen
    local body = '[{"operationName":"VideoCommentsByOffsetOrCursor","variables":{' ..
        string.format('"videoID":"%s","contentOffsetSeconds":%d', vod.id, math.max(0, math.floor(offset_s))) ..
        '},"extensions":{"persistedQuery":{"version":1,"sha256Hash":"' .. HASH .. '"}}}]'
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { "curl.exe", "-s", "-m", "10", "-H", CLIENT,
            "-H", "Content-Type: text/plain;charset=UTF-8", "--data-binary", body, "https://gql.twitch.tv/gql" } },
        function(_, r)
            if not vod or vod.gen ~= gen then return end -- seeked or closed meanwhile
            vod.busy = false
            local d = r and r.stdout and utils.parse_json(r.stdout)
            d = type(d) == "table" and d[1] or d
            local c = type(d) == "table" and type(d.data) == "table" and type(d.data.video) == "table" and d.data.video.comments
            if type(c) ~= "table" then
                -- try again in a few seconds; only say so when nothing could be loaded at all
                vod.fails = (vod.fails or 0) + 1
                vod.retry_at = mp.get_time() + math.min(30, 3 * vod.fails)
                if #vod.buf == 0 and vod.fails >= 3 then status = "Chat replay isn't available" render() end
                return
            end
            vod.fails = 0
            local added = 0
            vod.seen = vod.seen or {}
            for _, e in ipairs(c.edges or {}) do
                local n = type(e) == "table" and e.node
                if type(n) == "table" and n.contentOffsetSeconds then
                    local frags = {}
                    local m = type(n.message) == "table" and n.message or {}
                    for _, f in ipairs(type(m.fragments) == "table" and m.fragments or {}) do
                        if type(f) == "table" and type(f.text) == "string" then
                            local id = type(f.emote) == "table" and (f.emote.emoteID or f.emote.id) or nil
                            frags[#frags + 1] = { text = (f.text:gsub("[\t\r\n]", " ")), emote_id = id }
                        end
                    end
                    local who = type(n.commenter) == "table" and (n.commenter.displayName or n.commenter.login) or "?"
                    local off = n.contentOffsetSeconds
                    local key = n.id or (off .. who)
                    if not vod.seen[key] and (off >= (vod.upto or -1) - 0.001 or #vod.buf == 0) then
                        vod.seen[key] = true
                        added = added + 1
                        local bl = {}
                        for _, b in ipairs(type(m.userBadges) == "table" and m.userBadges or {}) do
                            if type(b) == "table" and b.setID and b.version then bl[#bl + 1] = b.setID .. "/" .. b.version end
                        end
                        vod.buf[#vod.buf + 1] = { t = off, name = who, color = type(m.userColor) == "string" and m.userColor or nil, frags = frags, badges = bl }
                    end
                end
            end
            if added > 0 then
                local new = {}
                for i = #vod.buf - added + 1, #vod.buf do new[#new + 1] = vod.buf[i] end
                prefetch(new)
            end
            if #vod.buf > 0 then vod.upto = math.max(vod.upto or 0, vod.buf[#vod.buf].t) end
            local more = type(c.pageInfo) == "table" and c.pageInfo.hasNextPage
            vod.more = more and true or false
            -- next page starts at the last loaded second (repeats are skipped); a page with nothing new moves on a second
            vod.next_off = (vod.upto or 0) + (added == 0 and 1 or 0)
            if added == 0 then vod.upto = vod.next_off end
            if not more then vod.upto = math.huge end
            status = nil
            vod.shown = -1
        end)
end

local function vod_tick()
    if not vod or not visible then return end
    if vod.retry_at and mp.get_time() < vod.retry_at then return end
    vod.retry_at = nil
    local t = mp.get_property_number("time-pos")
    if not t then return end
    if vod.from == nil or t < vod.from or (vod.upto ~= math.huge and not vod.busy and t > (vod.upto or 0) + 90) then
        vod.gen = vod.gen + 1
        vod.busy = false
        vod.buf, vod.from, vod.upto, vod.more, vod.next_off, vod.fails, vod.seen = {}, math.max(0, t - 60), nil, false, nil, 0, {}
        status = "Loading chat..."
        vod_fetch(vod.from)
        render()
        return
    end
    if vod.more and not vod.busy and (vod.upto or 0) - t < 60 then vod_fetch(vod.next_off or vod.upto)
    elseif not vod.busy and #vod.buf == 0 and vod.upto == nil and (vod.fails or 0) > 0 then vod_fetch(vod.from) end
    local n = 0
    for i = 1, #vod.buf do if vod.buf[i].t <= t then n = i else break end end
    if n ~= vod.shown then
        vod.shown = n
        msgs = {}
        for i = math.max(1, n - MAX + 1), n do msgs[#msgs + 1] = vod.buf[i] end
        render()
    end
    if n > 2000 then
        for _ = 1, n - 1000 do table.remove(vod.buf, 1) end
        vod.from, vod.shown = vod.buf[1].t, -1
    end
end

---------------------------------------------------------------- start / stop
local session_n = 0
local function stop()
    vod = nil
    if timer then timer:kill() timer = nil end
    if outfile then os.remove(outfile .. ".run") os.remove(outfile) end
    channel, outfile, msgs, status, offset, partial = nil, nil, {}, nil, 0, ""
    render()
end

local function channel_from_title()
    local t = mp.get_property("media-title") or ""
    local author = t:match("^(.-)%s+·%s") or t
    author = author:lower():gsub("%s+", "")
    if author:match("^[%w_]+$") and #author >= 3 then return author end
    local p = mp.get_property("path") or ""
    return p:match("twitch%.tv/([%w_]+)")
end

local function start()
    if channel then return end
    local ch = channel_from_title()
    if not ch then return end
    channel = ch
    box_key = ch:lower()
    shown_name = (mp.get_property("media-title") or ""):match("^(.-)%s+·%s")
    status = "Connecting..."
    session_n = (session_n or 0) + 1
    outfile = utils.join_path(TEMP, "mpv-chat-" .. mp.get_property("pid") .. "-" .. session_n .. ".txt")
    os.remove(outfile)
    local run = io.open(outfile .. ".run", "w") if run then run:close() end
    offset, partial, msgs = 0, "", {}
    mp.command_native_async({
        name = "subprocess", detach = true, playback_only = false,
        args = { "powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
            "-WindowStyle", "Hidden", "-File", HELPER, ch, outfile, mp.get_property("pid") },
    }, function() end)
    timer = mp.add_periodic_timer(0.3, poll)
    gql(string.format('{user(login:"%s"){id}}', ch), function(d)
        load_third_party(d and type(d.user) == "table" and d.user.id or nil)
    end)
    render()
end

local function start_replay(id)
    if vod and vod.id == id then return end
    stop()
    vod = { id = id, buf = {}, gen = 0, shown = -1 }
    channel = "vod"
    box_key = nil
    local by = mp.get_property("metadata/by-key/uploader") or mp.get_property("metadata/by-key/artist")
    shown_name = "Chat Replay" .. (by and by ~= "" and ("  ·  " .. by) or "")
    msgs, status = {}, nil
    timer = mp.add_periodic_timer(0.25, vod_tick)
    gql(string.format('{video(id:"%s"){owner{id login displayName}}}', id), function(d)
        local o = d and type(d.video) == "table" and d.video.owner
        if type(o) == "table" and o.login then box_key = o.login:lower() end
        if type(o) == "table" and o.displayName then shown_name = "Chat Replay  ·  " .. o.displayName end
        render()
        load_third_party(type(o) == "table" and o.id or nil)
    end)
    render()
end

local function update()
    local id = vod_id()
    if id and not mp.get_property_native("user-data/live") then start_replay(id) return end
    if vod then stop() end
    if mp.get_property_native("user-data/live") then start() elseif channel then stop() end
end

mp.observe_property("user-data/live", "native", update)
mp.observe_property("media-title", "string", function() if not channel then update() end end)
mp.observe_property("osd-dimensions", "native", function() render() end)
mp.register_event("end-file", stop)
mp.register_event("file-loaded", update)
mp.register_event("shutdown", stop)

---------------------------------------------------------------- mouse: move, resize, settings
local drag = nil -- { mode = "move"|"size", mx, my, b = {x1,y1,x2,y2} }
local inside = false
local function hit(r, m) return r and m.x and m.x >= r.x1 and m.x <= r.x2 and m.y >= r.y1 and m.y <= r.y2 end

local function settings_menu()
    local function item(title, cmd, active) return { title = title, value = cmd, active = active, keep_open = true } end
    local function switch(title, key)
        return { title = title, value = { "script-message-to", "twitchchat", "chat-set", key, cfg[key] and "false" or "true" },
            icon = cfg[key] and "toggle_on" or "toggle_off", hint = cfg[key] and "On" or "Off", keep_open = true }
    end
    local function sel(list, key, cur)
        local items = {}
        for _, p in ipairs(list) do
            local on = math.abs((cur or 0) - p[2]) < 0.001
            local it = item(p[1], { "script-message-to", "twitchchat", "chat-set", key, tostring(p[2]) }, on)
            it.icon = on and "radio_button_checked" or "radio_button_unchecked"
            items[#items + 1] = it
        end
        return items
    end
    local menu = { type = "chat_settings", title = "Chat Settings", items = {
        { title = "Text Size", hint = string.format("%d%%", math.floor((cfg.size or 1) * 100 + 0.5)),
            items = sel({ { "Small", 0.8 }, { "Medium", 1.0 }, { "Large", 1.2 }, { "Extra Large", 1.45 } }, "size", cfg.size) },
        { title = "Background", hint = string.format("%d%%", math.floor((cfg.bg or 0) * 100 + 0.5)),
            items = sel({ { "None", 0 }, { "Light", 0.35 }, { "Medium", 0.55 }, { "Dark", 0.72 }, { "Solid", 0.9 } }, "bg", cfg.bg) },
        switch("Emotes", "emotes"),
        switch("Animated Emotes", "animated"),
        switch("Badges", "badges"),
        switch("Timestamps (VODs)", "stamps"),
        { title = "Reset Position and Size", value = { "script-message-to", "twitchchat", "chat-set", "box", "reset" }, icon = "restart_alt" },
    } }
    return menu
end
local set_inside_ref
local function open_settings()
    if set_inside_ref then set_inside_ref(false) end
    mp.commandv("script-message-to", "uosc", "open-menu", utils.format_json(settings_menu()))
end

mp.register_script_message("chat-set", function(key, val)
    if key == "box" then
        cfg.box = box_key and false or nil
    elseif key == "emotes" or key == "stamps" or key == "animated" or key == "badges" then cfg[key] = val == "true"
    else cfg[key] = tonumber(val) end
    wcache, wcache_n = {}, 0
    third_ver = third_ver + 1
    save_cfg()
    render()
    if key ~= "box" then mp.commandv("script-message-to", "uosc", "update-menu", utils.format_json(settings_menu())) end
end)

local function on_button(e)
    local m = mp.get_property_native("mouse-pos") or {}
    if e.event == "down" then
        if hit(geo.gear, m) then open_settings() return end
        if not box then return end
        local b = { box.x1, box.y1, box.x2, box.y2 }
        if hit(geo.grip, m) then drag = { mode = "size", mx = m.x, my = m.y, b = b }
        elseif hit(geo.head, m) then drag = { mode = "move", mx = m.x, my = m.y, b = b } end
    elseif e.event == "up" then
        if drag then drag = nil save_cfg() end
    end
end
local last_raise = 0
mp.set_key_bindings({
    { "mbtn_left", function() on_button({ event = "up" }) end, function() on_button({ event = "down" }) end },
    { "mbtn_left_dbl", function() end },
    { "mbtn_right", function() end, function() open_settings() end },
}, "chat-mouse-group", "force")
local function set_inside(v)
    if v then
        -- uosc keeps putting its own click handling on top; put ours back on top while over the chat
        local now = mp.get_time()
        if not inside or now - last_raise > 0.25 then
            last_raise = now
            mp.enable_key_bindings("chat-mouse-group")
        end
    end
    if v == inside then return end
    inside = v
    if v then mp.add_timeout(0.15, function() if inside then mp.enable_key_bindings("chat-mouse-group") end end)
    else mp.disable_key_bindings("chat-mouse-group") end
    -- uosc also steps back from the mouse while one of mpv's own menus is open: say one is, while over the chat
    mp.set_property_native("user-data/mpv/context-menu/open", v)
end
set_inside_ref = set_inside
mp.observe_property("mouse-pos", "native", function(_, m)
    if not m then return end
    if drag then
        local W, H = W_, H_
        local dx, dy = m.x - drag.mx, m.y - drag.my
        local b = drag.b
        local x1, y1, x2, y2 = b[1], b[2], b[3], b[4]
        if drag.mode == "move" then
            local w, h = x2 - x1, y2 - y1
            x1 = math.max(0, math.min(W - w, x1 + dx)) y1 = math.max(0, math.min(H - h, y1 + dy))
            x2, y2 = x1 + w, y1 + h
        else -- resize from the bottom-left corner (the top-right corner stays put)
            x1 = math.max(0, math.min(x2 - 160, x1 + dx))
            y2 = math.min(H, math.max(y1 + 120, y2 + dy))
        end
        set_box({ x1 / W, y1 / H, x2 / W, y2 / H })
        render()
        return
    end
    -- (not while a uosc menu is open, e.g. these settings: that menu needs the mouse)
    local ins = visible and box ~= nil and m.hover ~= false and not mp.get_property_native("user-data/uosc/menu/type")
        and hit(box, m) or false
    set_inside(ins)
    local hg, hr = ins and hit(geo.gear, m) or false, ins and hit(geo.grip, m) or false
    if hg ~= (geo.hover_gear or false) or hr ~= (geo.hover_grip or false) then
        geo.hover_gear, geo.hover_grip = hg, hr
        render()
    end
end)

local function toggle()
    visible = not visible
    save_state()
    if vod then vod.shown = -1 end
    if not visible then set_inside(false) end
    render()
    mp.osd_message(visible and "Chat On" or "Chat Off", 1)
end
mp.add_key_binding(nil, "toggle", toggle)
mp.add_key_binding(nil, "settings", open_settings)
-- Y is shared with YouTube comments: whichever one applies to what's playing reacts
mp.register_script_message("chat-toggle", function() if channel then toggle() end end)
