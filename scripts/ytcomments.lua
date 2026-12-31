-- YouTube comments on the right side of YouTube videos (read-only), same panel look as the stream chat.
-- Y (or the Comments button on the bar) shows/hides it. Comments are only fetched the first time you open it.
-- Mouse wheel over the panel scrolls it; click "replies" to open/close them; click a line with a time (12:34) to jump there.
local mp = require "mp"
local utils = require "mp.utils"

local overlay = mp.create_osd_overlay("ass-events")
overlay.z = -5

local MAX_COMMENTS = "250,120,all,6" -- total, top-level, replies, replies per comment
local ACCENT = "FFC47C" -- BGR of 7CC4FF (same light blue as the rest of the UI)

local url, visible, loading, err = nil, false, false, nil
local comments, total_count, req = {}, nil, nil
local scroll, max_scroll = 0, 0
local hits = {}          -- clickable rows {y1, y2, act}
local box = nil          -- {x1, y1, x2, y2}
local inside = false

local function is_youtube(p)
    return p and (p:match("youtube%.com/watch") or p:match("youtu%.be/") or p:match("youtube%.com/shorts/")
        or p:match("youtube%.com/live/")) and true or false
end

local function esc(s)
    return (s:gsub("\\", "\\\226\129\160"):gsub("{", "\\{"):gsub("}", "\\}"))
end

local function chars(s)
    local t = {}
    for c in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do t[#t + 1] = c end
    return t
end

local function cw(c)
    if #c > 1 then return #c >= 4 and 1.1 or 0.62 end
    if c:match("[ilI.,:;'|!]") then return 0.28 end
    if c:match("[mwMW]") then return 0.85 end
    if c:match("[A-Z]") then return 0.64 end
    if c == " " then return 0.3 end
    return 0.52
end

local function wrap(text, maxw)
    local out = {}
    for para in (text .. "\n"):gmatch("([^\n]*)\n") do
        local cur, w, word, ww = {}, 0, {}, 0
        local function flush_word()
            if #word == 0 then return end
            if w + ww > maxw and #cur > 0 then out[#out + 1] = table.concat(cur); cur, w = {}, 0 end
            for _, c in ipairs(word) do
                local x = cw(c)
                if w + x > maxw and #cur > 0 then out[#out + 1] = table.concat(cur); cur, w = {}, 0 end
                cur[#cur + 1] = c; w = w + x
            end
            word, ww = {}, 0
        end
        for _, c in ipairs(chars(para)) do
            if c == " " then
                flush_word()
                if #cur > 0 then cur[#cur + 1] = " "; w = w + cw(" ") end
            else
                word[#word + 1] = c; ww = ww + cw(c)
            end
        end
        flush_word()
        out[#out + 1] = table.concat(cur)
    end
    -- drop trailing empty lines
    while #out > 1 and out[#out] == "" do out[#out] = nil end
    return out
end

local function rrect(x1, y1, x2, y2, r)
    local k = r * 0.4477
    return string.format(
        "m %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f",
        x1 + r, y1, x2 - r, y1, x2 - k, y1, x2, y1 + k, x2, y1 + r,
        x2, y2 - r, x2, y2 - k, x2 - k, y2, x2 - r, y2,
        x1 + r, y2, x1 + k, y2, x1, y2 - k, x1, y2 - r,
        x1, y1 + r, x1, y1 + k, x1 + k, y1, x1 + r, y1)
end

local function short_num(n)
    n = tonumber(n) or 0
    if n >= 1e6 then return (string.format("%.1fM", n / 1e6):gsub("%.0M", "M")) end
    if n >= 1e3 then return (string.format("%.1fK", n / 1e3):gsub("%.0K", "K")) end
    return tostring(math.floor(n))
end

local function ago(c)
    local t = c._time_text or c.time_text
    if t and t ~= "" then return t end
    if not c.timestamp then return "" end
    local d = os.time() - c.timestamp
    local units = { { 31536000, "year" }, { 2592000, "month" }, { 604800, "week" }, { 86400, "day" }, { 3600, "hour" }, { 60, "minute" } }
    for _, u in ipairs(units) do
        if d >= u[1] then local n = math.floor(d / u[1]) return n .. " " .. u[2] .. (n > 1 and "s" or "") .. " ago" end
    end
    return "just now"
end

-- first time like 1:23 or 1:02:03 in a line -> seconds
local function first_time(s)
    for a, b, c in s:gmatch("(%d+):(%d%d):?(%d?%d?)") do
        local secs
        if c ~= "" then secs = tonumber(a) * 3600 + tonumber(b) * 60 + tonumber(c)
        else secs = tonumber(a) * 60 + tonumber(b) end
        local dur = mp.get_property_native("duration") or math.huge
        if secs and secs < dur then return secs end
    end
end

-- light-blue the times inside an (already escaped) line
local function color_times(line)
    return (line:gsub("(%d+:%d%d:?%d?%d?)", "{\\1c&H" .. ACCENT .. "&}%1{\\1c&HFFFFFF&}"))
end

-- profile pictures: downloaded once (only the ones on screen), cut into a circle, drawn with overlay-add
local AV = 64
local AV_DIR = mp.command_native({ "expand-path", "~~/cache/ytav" })
local av_busy, av_queue, av_running = {}, {}, 0
local OV_FIRST, OV_LAST = 48, 63 -- overlay slots (thumbfast and the Ctrl+Space screen use lower ones)
local ov_shown = {}
local render
local function av_key(u)
    local h1, h2 = 5381, 0
    for i = 1, #u do local b = u:byte(i) h1 = (h1 * 33 + b) % 4294967296 h2 = (h2 * 31 + b) % 1000000007 end
    return string.format("%08x%08x", h1, h2)
end
local function av_file(u) return utils.join_path(AV_DIR, av_key(u) .. ".bgra") end
local function av_pump()
    while av_running < 4 and #av_queue > 0 do
        local u = table.remove(av_queue, 1)
        av_running = av_running + 1
        local out = av_file(u)
        local img = out .. ".img"
        mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true,
            args = { "C:\\Windows\\System32\\curl.exe", "-s", "-L", "-m", "15", "-o", img, u } }, function(ok)
            mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
                args = { "mpv", "--no-config", "--msg-level=all=no", img, "--frames=1",
                    "--vf=lavfi=[scale=" .. AV .. ":" .. AV .. ",format=rgba," ..
                    "geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)':a='255*clip(W/2-hypot(X-W/2+0.5,Y-H/2+0.5)+0.5,0,1)'," ..
                    "premultiply=inplace=1,format=bgra]",
                    "--of=rawvideo", "--ovc=rawvideo", "--o=" .. out .. ".part" } }, function()
                os.remove(img)
                local f = io.open(out .. ".part", "rb")
                local size = f and f:seek("end") or 0
                if f then f:close() end
                -- only use it once it's complete
                if size == AV * AV * 4 then os.rename(out .. ".part", out) else os.remove(out .. ".part") end
                av_running = av_running - 1
                av_pump()
                if render then render() end
            end)
        end)
    end
end
local function av_ready(u)
    if not u then return nil end
    local f = av_file(u)
    if utils.file_info(f) then return f end
    if not av_busy[u] then
        av_busy[u] = true
        if not utils.file_info(AV_DIR) then
            mp.command_native({ name = "subprocess", playback_only = false, capture_stderr = true,
                args = { "cmd", "/c", "mkdir", (AV_DIR:gsub("/", "\\")) } })
        end
        av_queue[#av_queue + 1] = u
        av_pump()
    end
end
local function clear_overlays(keep)
    for id in pairs(ov_shown) do
        if not (keep and keep[id]) then mp.command_native({ "overlay-remove", id }) ov_shown[id] = nil end
    end
end

render = function()
    hits = {}
    if not visible or not url then overlay:remove() box = nil clear_overlays() return end
    local dim = mp.get_property_native("osd-dimensions")
    if not dim or dim.w == 0 then return end
    local W, H = dim.w, dim.h
    local fs = math.max(13, math.floor(H * 0.021))
    local pad = math.floor(fs * 0.7)
    local pw = math.floor(math.max(W * 0.24, fs * 18))
    local x2 = W - math.floor(fs * 0.8)
    local x1 = x2 - pw
    local top = math.floor(H * 0.12)
    local bottom = math.floor(H * 0.80)
    local lh = math.floor(fs * 1.28)
    local maxw = (pw - pad * 2) / fs * 1.12 -- the width guess runs a bit wide, so allow a little more
    box = { x1 = x1, y1 = top, x2 = x2, y2 = bottom }

    local out = {}
    out[#out + 1] = string.format("{\\an7\\pos(0,0)\\bord1.4\\shad0\\1c&H000000&\\1a&H48&\\3c&HFFFFFF&\\3a&HB0&\\p1}%s",
        rrect(x1, top, x2, bottom, math.floor(fs * 0.7)))
    local style = string.format("\\fs%d\\bord1.2\\shad0\\3c&H000000&\\3a&H40&", fs)
    local head = "Comments"
    local sub = loading and "Loading..." or err or (total_count and short_num(total_count)) or (#comments > 0 and tostring(#comments)) or nil
    out[#out + 1] = string.format("{\\an7\\pos(%d,%d)%s\\b1\\1c&HFFFFFF&\\1a&H30&}%s{\\b0\\1a&H80&}%s",
        x1 + pad, math.floor(top + pad * 0.6), style, head, sub and ("  ·  " .. esc(sub)) or "")
    local list_top = math.floor(top + pad * 0.6 + lh * 1.5)
    local list_bot = bottom - pad
    -- thin divider under the header
    out[#out + 1] = string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&HFFFFFF&\\1a&HD0&\\p1}m %d %d l %d %d l %d %d l %d %d",
        x1 + pad, list_top - math.floor(lh * 0.35), x2 - pad, list_top - math.floor(lh * 0.35),
        x2 - pad, list_top - math.floor(lh * 0.35) + 1, x1 + pad, list_top - math.floor(lh * 0.35) + 1)

    -- lay out everything at y relative to the list start (scroll moves it)
    local rows, y = {}, 0
    local function add(text, indent, act, size)
        rows[#rows + 1] = { y = y, text = text, indent = indent or 0, act = act, fs = size }
        y = y + lh * (size and size / fs or 1)
    end
    local small = math.floor(fs * 0.85)
    for _, c in ipairs(comments) do
        local function one(cm, indent)
            local av_em = indent > 0 and 1.7 or 2.2 -- profile picture size
            local ind_em = (indent > 0 and 2.6 or 0) + av_em + 0.55
            local name = esc(cm.author or "?")
            local who = cm.author_is_uploader and ("{\\1c&H" .. ACCENT .. "&}" .. name .. " ✓") or ("{\\1c&HE0E0E0&}" .. name)
            local pin = cm.is_pinned and "{\\1c&HB0B0B0&}Pinned  ·  " or ""
            -- drop the "x ago" part when the name line would run into the like button
            local function width(str) local w = 0 for _, ch in ipairs(chars(str)) do w = w + cw(ch) end return w end
            local base = width((cm.is_pinned and "Pinned  ·  " or "") .. (cm.author or "?") .. " ✓  ") * 1.05
            local t = ago(cm)
            local like_em = 1.3 + width(short_num((cm.like_count or 0) + 1)) * 0.85
            local meta = (base + width(t) * 0.85 > maxw - ind_em - like_em) and "" or esc(t)
            add(string.format("{\\b1}%s%s{\\b0\\1c&H909090&\\fs%d}  %s", pin, who, small, meta), ind_em)
            rows[#rows].avatar = { cm = cm, x_em = ind_em - av_em - 0.55, size_em = av_em }
            rows[#rows].like = cm
            for _, line in ipairs(wrap(cm.text or "", maxw - ind_em)) do
                local t = first_time(line)
                add("{\\1c&HFFFFFF&}" .. color_times(esc(line)), ind_em, t and { seek = t } or nil)
            end
            -- short comments: leave room for the whole picture
            local min_h = av_em * fs * 1.05
            local last = rows[#rows]
            local name_row_y = rows[#rows].y
            for i = #rows, 1, -1 do if rows[i].avatar and rows[i].avatar.cm == cm then name_row_y = rows[i].y break end end
            if y - name_row_y < min_h then y = name_row_y + min_h end
        end
        one(c, 0)
        local n = #c.replies
        if n > 0 or (c.reply_count or 0) > 0 then
            local shown = n
            local label
            if c.open then label = "▾ Hide replies"
            elseif shown > 0 then
                label = "▸ " .. ((c.reply_count and c.reply_count > shown) and (shown .. " of " .. short_num(c.reply_count)) or tostring(shown))
                    .. (shown == 1 and " reply" or " replies")
            end
            if label then add("{\\b1\\1c&H" .. ACCENT .. "&\\fs" .. small .. "}" .. label, 2.75, { toggle = c }, small) end
            if c.open then for _, r in ipairs(c.replies) do one(r, 1) end end
        end
        y = y + math.floor(lh * 0.55)
    end
    if #comments == 0 and not loading then
        add("{\\1c&HB0B0B0&}" .. (err and "Couldn't load comments" or "No comments"), 0)
    end

    max_scroll = math.max(0, y - (list_bot - list_top))
    scroll = math.max(0, math.min(scroll, max_scroll))
    local clip = string.format("\\clip(%d,%d,%d,%d)", x1, list_top - 2, x2, list_bot)
    local osd_font = mp.get_property("osd-font") or "sans-serif"
    local pics, next_id = {}, OV_FIRST
    local sb_room = max_scroll > 0 and math.floor(pad * 0.6) or 0
    for _, r in ipairs(rows) do
        local ry = list_top + r.y - scroll
        local rh = lh * (r.fs and r.fs / fs or 1)
        if ry + rh >= list_top and ry <= list_bot then
            out[#out + 1] = string.format("{\\an7\\pos(%d,%d)\\q2%s%s%s\\1a&H00&}%s",
                x1 + pad + math.floor(r.indent * fs), math.floor(ry), style, r.fs and ("\\fs" .. r.fs) or "", clip, r.text)
            if r.act then hits[#hits + 1] = { y1 = math.max(ry, list_top), y2 = math.min(ry + rh, list_bot), act = r.act } end
            -- like button (only pretend: it just lights up and counts you)
            if r.like then
                local cm = r.like
                local n = (cm.like_count or 0) + (cm.liked and 1 or 0)
                local col = cm.liked and ACCENT or "C8C8C8"
                local rx = x2 - pad - sb_room
                local isz = math.floor(small * 1.12)
                local txt = string.format("{\\an9\\pos(%d,%d)%s%s\\1c&H%s&\\fs%d}{\\fnMaterialIconsRound-Regular\\fs%d}%s{\\fn%s\\fs%d}%s",
                    rx, math.floor(ry + fs * 0.06), style, clip, col, small, isz, cm.liked and "thumb_up" or "thumb_up_off_alt",
                    osd_font, small, n > 0 and (" " .. short_num(n)) or "")
                out[#out + 1] = txt
                local wdt = isz + (n > 0 and (#short_num(n) + 1) * small * 0.58 or 0)
                hits[#hits + 1] = { x1 = rx - wdt - 6, x2 = rx + 4, y1 = math.max(ry - 4, list_top), y2 = math.min(ry + rh + 4, list_bot),
                    act = { like = cm } }
            end
            -- profile picture (a round placeholder with the first letter until it has loaded)
            if r.avatar then
                local a = r.avatar
                local size = math.floor(a.size_em * fs)
                local ax = x1 + pad + math.floor(a.x_em * fs)
                local ay = math.floor(ry + fs * 0.12)
                local file = av_ready(a.cm.author_thumbnail)
                if file and ay >= list_top and ay + size <= list_bot and next_id <= OV_LAST then
                    pics[#pics + 1] = { id = next_id, x = ax, y = ay, s = size, file = file }
                    next_id = next_id + 1
                else
                    local letter = (a.cm.author or "?"):gsub("^@", ""):match("[%z\1-\127\194-\244][\128-\191]*") or "?"
                    out[#out + 1] = string.format("{\\an7\\pos(0,0)\\bord0\\shad0%s\\1c&H505050&\\1a&H20&\\p1}%s",
                        clip, rrect(ax, ay, ax + size, ay + size, size / 2))
                    out[#out + 1] = string.format("{\\an5\\pos(%d,%d)%s%s\\b1\\fs%d\\1c&HFFFFFF&}%s",
                        math.floor(ax + size / 2), math.floor(ay + size / 2), style, clip, math.floor(size * 0.5), esc(letter:upper()))
                end
            end
        end
    end
    local keep = {}
    for _, p in ipairs(pics) do
        keep[p.id] = true
        mp.command_native({ "overlay-add", p.id, math.floor(p.x), math.floor(p.y), p.file, 0, "bgra", AV, AV, AV * 4, p.s, p.s })
        ov_shown[p.id] = true
    end
    clear_overlays(keep)
    -- scrollbar
    if max_scroll > 0 then
        local track = list_bot - list_top
        local th = math.max(fs * 1.5, track * track / (track + max_scroll))
        local ty = list_top + (track - th) * (scroll / max_scroll)
        local sx = x2 - math.floor(pad * 0.45)
        out[#out + 1] = string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&HFFFFFF&\\1a&H90&\\p1}%s",
            rrect(sx - 2, ty, sx + 2, ty + th, 2))
    end
    overlay.res_x, overlay.res_y = W, H
    overlay.data = table.concat(out, "\n")
    overlay:update()
end

-- mouse over the panel: wheel scrolls it, clicks act on it (outside the panel everything works as usual)
local function on_wheel(dir)
    return function()
        scroll = scroll + dir * math.floor((mp.get_property_native("osd-dimensions") or { h = 1080 }).h * 0.021 * 1.28 * 3)
        render()
    end
end
local function on_click()
    local m = mp.get_property_native("mouse-pos") or {}
    for i = #hits, 1, -1 do -- last added first, so the like button wins over its row
        local h = hits[i]
        if m.y and m.y >= h.y1 and m.y <= h.y2 and (not h.x1 or (m.x >= h.x1 and m.x <= h.x2)) then
            if h.act.like then
                h.act.like.liked = not h.act.like.liked
                render()
            elseif h.act.toggle then
                h.act.toggle.open = not h.act.toggle.open
                render()
            elseif h.act.seek then
                mp.commandv("seek", h.act.seek, "absolute")
                mp.osd_message(string.format("Jumped to %d:%02d", math.floor(h.act.seek / 60), h.act.seek % 60), 1)
            end
            return
        end
    end
end
local function set_inside(v)
    if v == inside then return end
    inside = v
    if v then
        mp.add_forced_key_binding("WHEEL_UP", "ytc-wheel-up", on_wheel(-1))
        mp.add_forced_key_binding("WHEEL_DOWN", "ytc-wheel-down", on_wheel(1))
        mp.add_forced_key_binding("MBTN_LEFT", "ytc-click", on_click)
        mp.add_forced_key_binding("MBTN_LEFT_DBL", "ytc-dbl", function() end)
    else
        mp.remove_key_binding("ytc-wheel-up")
        mp.remove_key_binding("ytc-wheel-down")
        mp.remove_key_binding("ytc-click")
        mp.remove_key_binding("ytc-dbl")
    end
end
mp.observe_property("mouse-pos", "native", function(_, m)
    if not m or not box or not visible then set_inside(false) return end
    set_inside(m.hover ~= false and m.x >= box.x1 and m.x <= box.x2 and m.y >= box.y1 and m.y <= box.y2)
end)

local function fetch()
    if loading or #comments > 0 or not url then return end
    loading, err = true, nil
    render()
    local my_url = url
    req = mp.command_native_async({
        name = "subprocess", capture_stdout = true, capture_stderr = true, playback_only = false,
        args = { "yt-dlp", "--no-warnings", "--skip-download", "--write-comments", "--no-playlist",
            "--extractor-args", "youtube:max_comments=" .. MAX_COMMENTS .. ";comment_sort=top",
            "-O", "%(.{comment_count,comments})j", my_url },
    }, function(ok, res)
        req = nil
        if my_url ~= url then return end
        loading = false
        local data = ok and res and res.status == 0 and utils.parse_json(res.stdout or "")
        if not data then
            err = "Couldn't load"
            render()
            return
        end
        total_count = data.comment_count
        local by_id, list = {}, {}
        for _, c in ipairs(data.comments or {}) do
            c.replies = {}
            if not c.parent or c.parent == "root" then
                list[#list + 1] = c
                by_id[c.id] = c
            end
        end
        for _, c in ipairs(data.comments or {}) do
            if c.parent and c.parent ~= "root" and by_id[c.parent] then table.insert(by_id[c.parent].replies, c) end
        end
        -- pinned first, then most liked (YouTube's "Top" order mostly is this already)
        table.sort(list, function(a, b)
            if (a.is_pinned or false) ~= (b.is_pinned or false) then return a.is_pinned or false end
            return (a.like_count or 0) > (b.like_count or 0)
        end)
        for _, c in ipairs(list) do c.reply_count = c.reply_count or #c.replies end
        comments = list
        render()
    end)
end

local function reset()
    if req then mp.abort_async_command(req) req = nil end
    comments, total_count, loading, err, scroll = {}, nil, false, nil, 0
    set_inside(false)
    overlay:remove()
    clear_overlays()
    box = nil
end

local function update()
    local p = mp.get_property("path")
    local live = mp.get_property_native("user-data/live")
    local yt = is_youtube(p) and not live
    mp.set_property_native("user-data/yt-comments", yt or false)
    if not yt then
        if url then reset() url = nil end
        return
    end
    if p ~= url then reset() url = p end
    if visible then fetch() end
    render()
end

mp.register_event("file-loaded", update)
mp.observe_property("user-data/live", "native", function() update() end)
mp.observe_property("osd-dimensions", "native", function() render() end)
mp.register_event("end-file", function() reset() url = nil mp.set_property_native("user-data/yt-comments", false) end)

local function toggle()
    if not url then return end
    visible = not visible
    if visible then fetch() end
    if not visible then set_inside(false) end
    render()
    mp.osd_message(visible and "Comments On" or "Comments Off", 1)
end
mp.add_key_binding(nil, "toggle", toggle)
-- Y is shared with the stream chat: whichever one applies to what's playing reacts
mp.register_script_message("chat-toggle", function() if url then toggle() end end)
