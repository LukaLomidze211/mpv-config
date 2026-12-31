-- Trakt scrobbler: logs what you watch to trakt.tv (shows and movies, not streams).
-- First time: a code shows up on screen -> open trakt.tv/activate and type it. After that it's automatic.
-- Ctrl+T shows what Trakt thinks you're watching (and starts the login if you're logged out).
local mp = require "mp"
local utils = require "mp.utils"
do local m = require "mp.utils" local fj = m.format_json m.format_json = function(v) return (fj(v)) end end -- (one result on every mpv version)
local options = require "mp.options"

local o = { client_id = "", client_secret = "", min_minutes = 5, omdb_key = "" }
options.read_options(o, "trakt")

local CURL = "C:\\Windows\\System32\\curl.exe"
local API = "https://api.trakt.tv"
local TOKENS = mp.command_native({ "expand-path", "~~/trakt-login.json" })

local tok = nil
do
    local f = io.open(TOKENS, "r")
    if f then tok = utils.parse_json(f:read("*a") or ""); f:close() end
end
local function save_tokens()
    local f = io.open(TOKENS, "w")
    if f then f:write(utils.format_json(tok)); f:close() end
end

local cur, cur_label, started, matched = nil, nil, false, nil
local missed = nil -- title Trakt couldn't find (shown on Ctrl+T)
local send

local function note(text, secs) mp.osd_message("Trakt: " .. text, secs or 3) end

-- one web request with curl; cb(status, json) or, without cb, returns status, json
local function http(method, path, body, cb)
    local args = { CURL, "-s", "-m", "15", "-X", method, API .. path,
        "-H", "Content-Type: application/json", "-H", "trakt-api-version: 2",
        "-H", "trakt-api-key: " .. o.client_id, "-w", "\n%{http_code}" }
    -- lookups (search, cast) are public: an old / expired login must not break them
    if tok and tok.access_token and method ~= "GET" and not path:match("^/oauth") then
        args[#args + 1] = "-H"; args[#args + 1] = "Authorization: Bearer " .. tok.access_token
    end
    if body then args[#args + 1] = "--data-raw"; args[#args + 1] = utils.format_json(body) end
    local cmd = { name = "subprocess", args = args, capture_stdout = true, capture_stderr = true,
        playback_only = false }
    local function done(res)
        local out = (res and res.stdout) or ""
        local text, code = out:match("^(.*)\n(%d+)%s*$")
        local ok_code = tonumber(code) and tonumber(code) < 300
        local f = (not ok_code and (tonumber(code) ~= 400 or path:match("^/oauth")) and tonumber(code) ~= 429) and io.open(mp.command_native({ "expand-path", "~~/trakt-debug.txt" }), "a")
        if f then f:write(os.date("%H:%M:%S "), method, " ", path, " -> ", code or "?", " ", (text or out):sub(1, 400),
            " | stderr: ", ((res and res.stderr) or ""):sub(1, 200), "\n") f:close() end
        return tonumber(code) or 0, text and text ~= "" and utils.parse_json(text) or nil
    end
    if cb then
        mp.command_native_async(cmd, function(_, res) cb(done(res)) end)
    else
        return done(mp.command_native(cmd))
    end
end

---------------------------------------------------------------- login (device code)
local logging_in = false
local function login()
    if logging_in then return end
    if o.client_id == "" then note("not set up yet - add a free Trakt app key (see EXTRAS.md)", 5) return end
    logging_in = true
    -- new Trakt apps have no secret: sign-in is protected with PKCE (a random verifier + its SHA-256)
    math.randomseed(os.time() + math.floor(mp.get_time() * 1000))
    local chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    local v = {}
    for i = 1, 64 do local n = math.random(1, #chars) v[i] = chars:sub(n, n) end
    local verifier = table.concat(v)
    local ps = mp.command_native({ name = "subprocess", capture_stdout = true, playback_only = false,
        args = { "powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
            "$h=[Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::ASCII.GetBytes('" .. verifier ..
            "'));[Convert]::ToBase64String($h).TrimEnd('=').Replace('+','-').Replace('/','_')" } })
    local challenge = ((ps and ps.stdout) or ""):gsub("%s", "")
    local req = { client_id = o.client_id }
    if challenge ~= "" then req.code_challenge = challenge req.code_challenge_method = "S256" end
    local function got_code(code, d)
        if code == 400 and req.code_challenge then
            -- older style: retry without PKCE
            req.code_challenge, req.code_challenge_method, challenge = nil, nil, ""
            http("POST", "/oauth/device/code", req, got_code)
            return
        end
        if code ~= 200 or not d then logging_in = false note("couldn't start login (" .. code .. ")", 4) return end
        mp.set_property("clipboard/text", d.user_code)
        note("go to trakt.tv/activate and enter  " .. d.user_code .. "   (copied)", d.expires_in or 600)
        local deadline, timer = mp.get_time() + (d.expires_in or 600), nil
        timer = mp.add_periodic_timer(d.interval or 5, function()
            if mp.get_time() > deadline then timer:kill() logging_in = false note("login timed out, press Ctrl+T to retry", 4) return end
            local body = { code = d.device_code, client_id = o.client_id }
            if challenge ~= "" then body.code_verifier = verifier end
            if o.client_secret ~= "" then body.client_secret = o.client_secret end
            http("POST", "/oauth/device/token", body,
                function(c, t)
                    if c == 200 and t and t.access_token and logging_in then
                        timer:kill() logging_in = false
                        tok = { access_token = t.access_token, refresh_token = t.refresh_token,
                            expires_at = (t.created_at or os.time()) + (t.expires_in or 86400) }
                        save_tokens()
                        note("logged in ✓", 3)
                        -- log the video that's already playing
                        if cur and not mp.get_property_native("pause") then started = true send("start") end
                    elseif c == 404 or c == 409 or c == 410 or c == 418 then
                        timer:kill() logging_in = false note("login cancelled, press Ctrl+T to retry", 4)
                    end -- 400 = still waiting for you to type the code
                end)
        end)
    end
    http("POST", "/oauth/device/code", req, got_code)
end

local function refresh()
    if not (tok and tok.refresh_token) then return false end
    local body = { refresh_token = tok.refresh_token, client_id = o.client_id,
        redirect_uri = "urn:ietf:wg:oauth:2.0:oob", grant_type = "refresh_token" }
    if o.client_secret ~= "" then body.client_secret = o.client_secret end
    local c, t = http("POST", "/oauth/token", body)
    if c == 200 and t and t.access_token then
        tok = { access_token = t.access_token, refresh_token = t.refresh_token,
            expires_at = (t.created_at or os.time()) + (t.expires_in or 86400) }
        save_tokens()
        return true
    end
    return false
end
local function ensure_token()
    if not (tok and tok.access_token) then return false end
    if tok.expires_at and os.time() > tok.expires_at - 86400 then return refresh() end
    return true
end

---------------------------------------------------------------- what is this file?
local function clean(s)
    s = s:gsub("%b[]", " "):gsub("%b{}", " ")
    s = s:gsub("[%._]", " "):gsub("%s+%-%s*$", ""):gsub("%s+", " ")
    return (s:gsub("^[%s%-]+", ""):gsub("[%s%-]+$", ""))
end

local function identify()
    local path = mp.get_property("path") or ""
    if path == "-" or path:match("^%a+://") then return nil end
    local dir, file = utils.split_path(path)
    local name = file:gsub("%.[^%.]+$", "")
    local flat = name:gsub("[%._]", " ")
    -- episodes: S01E02 / 1x02
    local pre, s, e = flat:match("^(.-)[Ss](%d%d?)%s*[%-]?%s*[Ee](%d%d?%d?)")
    if not pre then pre, s, e = flat:match("^(.-)%f[%d](%d%d?)x(%d%d%d?)%f[%D]") end
    if pre then
        local show = clean(pre)
        local year = show:match("%(?((19%d%d))%)?%s*$") or show:match("%s((20%d%d))%)?%s*$")
        if year then show = clean(show:gsub("%(?" .. year .. "%)?%s*$", "")) end
        if show == "" then
            -- "S01E02.mkv" inside "Show Name/Season 1/" -> take the folder names
            local parts = {}
            for p in dir:gmatch("[^\\/]+") do parts[#parts + 1] = p end
            for i = #parts, 1, -1 do
                local p = clean(parts[i])
                if not p:lower():match("^season") and not p:lower():match("^s%d+$") and p ~= "" then show = p break end
            end
        end
        if show == "" then return nil end
        local item = { show = { title = show }, episode = { season = tonumber(s), number = tonumber(e) } }
        if year then item.show.year = tonumber(year) end
        return item, string.format("%s S%02dE%02d", show, tonumber(s), tonumber(e))
    end
    -- anime style: "[Group] Show - 05 (1080p)", "Show S2 - 05", "Show Season 2 - 05", "Show EP05"
    do
        local a = flat:gsub("%b[]", " "):gsub("%b()", function(x) return x:match("^%(%d%d%d%d%)$") and x or " " end)
        a = a:gsub("%s+", " "):gsub("^%s+", "")
        local show, sn, n = a:match("^(.-)%s+[Ss](%d%d?)%s+%-%s+(%d+)%f[%D]")
        if not show then show, sn, n = a:match("^(.-)%s+[Ss]eason%s+(%d+)%s+%-%s+(%d+)%f[%D]") end
        if not show then show, n = a:match("^(.-)%s+%-%s+(%d+)%f[%D]") end
        if not show then show, n = a:match("^(.-)%s+[Ee][Pp]?%s?(%d+)%f[%D]") end
        if not show then show, n = a:match("^(.-)%s+[Ee]pisode%s+(%d+)%f[%D]") end
        n = tonumber(n)
        -- "Title - 2 (2000)" with a year in brackets is a movie, not an episode
        if show and n and not (n >= 1900 and n <= 2100) and not a:match("%((%d%d%d%d)%)") then
            show = clean(show)
            if show ~= "" then
                -- a "Season 2" folder decides the season
                if not sn then
                    for p in dir:gmatch("[^\\/]+") do
                        local fs = p:lower():match("^season%s*(%d+)$") or p:lower():match("^s(%d+)$")
                        if fs then sn = fs end
                    end
                end
                local item = { show = { title = show }, abs = n, season = tonumber(sn) }
                return item, sn and string.format("%s S%02dE%02d", show, tonumber(sn), n) or (show .. " - " .. n)
            end
        end
    end
    -- movies: Title (Year) / Title.Year.1080p...  (the last believable year wins: "Blade Runner 2049 2017")
    local maxy = tonumber(os.date("%Y")) + 1
    local best
    for pos, y in flat:gmatch("()%f[%d]((%d%d%d%d))%f[%D]") do
        local n = tonumber(y)
        if n >= 1900 and n <= maxy and pos > 1 then best = { pos = pos, year = n } end
    end
    if best then
        local title = clean(flat:sub(1, best.pos - 1):gsub("[%(%[]%s*$", ""))
        if title ~= "" then
            return { movie = { title = title, year = best.year } }, title .. " (" .. best.year .. ")"
        end
    end
    -- no year at all ("Toy Story 4.mkv"): search by the name alone, cut at the first release tag
    local lower = flat:lower()
    local cut = #flat + 1
    for _, tag in ipairs({ "2160p", "1080p", "720p", "480p", "bluray", "blu ray", "web dl", "webrip", "web", "hdrip",
        "dvdrip", "brrip", "x264", "x265", "h264", "h265", "hevc", "remux", "proper", "extended", "uncut" }) do
        local p = lower:find("%f[%w]" .. tag:gsub(" ", "[ %%-]") .. "%f[%W]")
        if p and p > 1 and p < cut then cut = p end
    end
    local title = clean(flat:sub(1, cut - 1))
    if title ~= "" and title:match("%a") then
        -- no year in the file name: a "The Batman (2022)" folder (or the window title) can still tell
        local year
        local function norm(x) return (x or ""):lower():gsub("[^%w]", "") end
        local folder = dir:gsub("[\\/]+$", ""):match("([^\\/]+)$") or ""
        local ff = folder:gsub("[%._]", " ")
        local ft, fy = ff:match("^(.-)[%s%(%[]+((19%d%d))[%)%]]?")
        if not ft then ft, fy = ff:match("^(.-)[%s%(%[]+((20%d%d))[%)%]]?") end
        if ft and norm(clean(ft)) == norm(title) then year = tonumber(fy) end
        if not year then
            local mt = (mp.get_property("media-title") or ""):gsub("[%._]", " ")
            local mtt, my = mt:match("^(.-)[%s%(%[]+(%d%d%d%d)[%)%]]?")
            if mtt and norm(clean(mtt)) == norm(title) and tonumber(my) and tonumber(my) >= 1900 then year = tonumber(my) end
        end
        if year then return { movie = { title = title, year = year } }, title .. " (" .. year .. ")" end
        return { movie = { title = title } }, title
    end
    return nil
end

---------------------------------------------------------------- scrobbling
local function urlenc(str)
    return (str:gsub("[^%w%-%._~ ]", function(c) return string.format("%%%02X", c:byte()) end):gsub(" ", "%%20"))
end

-- look the title up on Trakt first, so names like "Kill Bill Vol 1" still find "Kill Bill: Vol. 1"
-- Trakt's search is fuzzy ("The Batman" can bring up "Batman: Knightfall Part 2"), so take the top 10
-- and pick the best: same title first, then the right year, then the most watched
local function norm_title(x)
    x = (x or ""):lower():gsub("&", " and "):gsub("[^%w%s]", " ")
    x = (" " .. x .. " "):gsub("%s+", " ")
    return (x:gsub("^ ", ""):gsub(" $", ""))
end
local function pick_best(list, kind, q, year)
    local nq = norm_title(q)
    local nq_nothe = nq:gsub("^the ", "")
    local best, bs = nil, -math.huge
    for i, r in ipairs(list or {}) do
        local t = r[kind]
        if t then
            local nt = norm_title(t.title)
            local sc = 0
            if nt == nq then sc = sc + 100
            elseif nt:gsub("^the ", "") == nq_nothe then sc = sc + 90
            elseif nt:find(nq, 1, true) == 1 then sc = sc + 30
            elseif nt:find(nq, 1, true) then sc = sc + 15 end
            if year and t.year then
                local d = math.abs(t.year - year)
                sc = sc + (d == 0 and 60 or (d == 1 and 35 or -20))
            end
            sc = sc + math.log((tonumber(t.votes) or 0) + 1) * 3 -- popular ones win a tie
            sc = sc - i * 0.5 -- and Trakt's own order a little
            if sc > bs then best, bs = t, sc end
        end
    end
    return best
end
local function resolve(item, label, cb)
    local kind = item.movie and "movie" or "show"
    local q = item.movie and item.movie.title or item.show.title
    local year = item.movie and item.movie.year or item.show.year
    local base = "/search/" .. kind .. "?limit=10&extended=full&query=" .. urlenc(q)
    http("GET", base .. (year and ("&years=" .. (year - 1) .. "-" .. (year + 1)) or ""), nil, function(code, res)
        local hit = code == 200 and type(res) == "table" and pick_best(res, kind, q, year)
        if not hit and year then
            http("GET", base, nil, function(c2, r2)
                cb(c2 == 200 and type(r2) == "table" and pick_best(r2, kind, q, year) or nil)
            end)
            return
        end
        cb(hit or nil)
    end)
end

local last_progress, done = nil, false
local function progress()
    local pos, dur = mp.get_property_number("time-pos"), mp.get_property_number("duration")
    if not pos or not dur or dur <= 0 then return last_progress end
    if mp.get_property_native("eof-reached") then pos = dur end
    last_progress = math.max(0, math.min(100, pos / dur * 100))
    return last_progress
end
mp.observe_property("time-pos", "number", function() if cur then progress() end end)

send = function(action, sync)
    if not cur or o.client_id == "" or done then return end
    local p = progress()
    if not p then return end
    -- past 80% Trakt only takes "stop" (= watched); a pause there is refused
    if action == "pause" and p >= 80 then action = "stop" end
    if action == "start" and p >= 99 then return end
    if action == "stop" and p >= 80 then done = true end
    if not ensure_token() then return end
    local body = {}
    for k, v in pairs(cur) do body[k] = v end
    body.progress = p
    local function handle(code, res)
        if code == 401 and refresh() then return end
        if code == 404 then
            missed = cur_label
            matched = false
            cur = nil
        elseif code == 201 and res then
            local t = (res.show and res.episode) and string.format("%s S%02dE%02d", res.show.title, res.episode.season, res.episode.number)
                or (res.movie and (res.movie.title .. " (" .. (res.movie.year or "?") .. ")")) or cur_label
            matched = t
        end
    end
    if sync then handle(http("POST", "/scrobble/" .. action, body))
    else http("POST", "/scrobble/" .. action, body, handle) end
end

-- keep the login fresh: Trakt logins only last a few days, so renew it a day early, every time
-- something is played (renewing gives a new one, so as long as mpv gets used it never runs out)
local function keep_login()
    if not (tok and tok.access_token) then return end
    if tok.expires_at and os.time() > tok.expires_at - 86400 and not refresh() then
        note("login ran out - press Ctrl+T to sign in again", 5)
    end
end

mp.register_event("file-loaded", function()
    keep_login()
    cur, cur_label, started, matched = nil, nil, false, nil
    last_progress, done, missed = nil, false, nil
    local dur = mp.get_property_number("duration") or 0
    if dur > 0 and dur < o.min_minutes * 60 then return end
    local item, label = identify()
    if not item or o.client_id == "" then return end
    if not (tok and tok.access_token) then login() end
    local path = mp.get_property("path")
    resolve(item, label, function(hit)
        if mp.get_property("path") ~= path then return end
        if not hit then matched = false missed = label return end
        if item.movie then
            cur = { movie = { ids = hit.ids } }
            cur_label = hit.title .. " (" .. (hit.year or "?") .. ")"
        elseif item.abs and not item.season then
            -- "Show - 27": count through Trakt's seasons to find which season episode 27 is in
            http("GET", "/shows/" .. hit.ids.trakt .. "/seasons?extended=full", nil, function(code, seasons)
                if mp.get_property("path") ~= path then return end
                local s, e = 1, item.abs
                if code == 200 and type(seasons) == "table" then
                    table.sort(seasons, function(a, b) return (a.number or 0) < (b.number or 0) end)
                    local left = item.abs
                    for _, se in ipairs(seasons) do
                        local count = se.episode_count or se.aired_episodes or 0
                        if (se.number or 0) > 0 and count > 0 then
                            if left <= count then s, e = se.number, left break end
                            left = left - count
                        end
                    end
                end
                cur = { show = { ids = hit.ids }, episode = { season = s, number = e } }
                cur_label = string.format("%s S%02dE%02d", hit.title, s, e)
                if not mp.get_property_native("pause") then started = true send("start") end
            end)
            return
        else
            local ep = item.episode or { season = item.season, number = item.abs }
            cur = { show = { ids = hit.ids }, episode = ep }
            cur_label = string.format("%s S%02dE%02d", hit.title, ep.season, ep.number)
        end
        if not mp.get_property_native("pause") then started = true send("start") end
    end)
end)

mp.register_event("playback-restart", function()
    if cur and not mp.get_property_native("pause") and not started then started = true send("start") end
end)

mp.observe_property("pause", "bool", function(_, paused)
    if not cur then return end
    if paused then
        if started then started = false send("pause") end
    else
        if not started then started = true send("start") end
    end
end)

local function finish()
    if cur and (progress() or 0) > 1 then
        -- under 80% a "stop" is just a pause on Trakt's side; above it, it's marked watched
        send("stop", true)
    end
    cur, started = nil, false
end
mp.observe_property("eof-reached", "bool", function(_, eof)
    if eof and cur and not done then started = false send("stop") end
end)
mp.register_event("end-file", finish)
mp.register_event("shutdown", finish)

mp.add_key_binding(nil, "status", function()
    if o.client_id == "" then note("not set up yet - add a free Trakt app key (see EXTRAS.md)", 5) return end
    if not (tok and tok.access_token) or not ensure_token() then login() return end
    if missed and not matched then note("couldn't find " .. missed .. " on Trakt", 3)
    elseif matched then note("watching " .. matched, 3)
    elseif cur then note("checking " .. cur_label .. "…", 3)
    else note("this file isn't logged (stream, clip, or name not recognised)", 3) end
end)

---------------------------------------------------------------- cast (Alt+C)
-- Who's in this? A panel of the cast with photos (and guest stars / key crew).
-- Click an actor = what else they've been in.
local cast_cache = {} -- path -> { heading, entries }

local function plural(n, w) return n .. " " .. w .. (n == 1 and "" or "s") end
local function role(p)
    local c = p.characters and #p.characters > 0 and table.concat(p.characters, " / ") or p.character
    return (c and c ~= "") and c or nil
end
local function pick_image(obj, kind)
    local im = obj and obj.images and obj.images[kind]
    local u = type(im) == "table" and im[1] or (type(im) == "string" and im) or nil
    if not u or u == "" then return nil end
    if not u:match("^https?://") then u = "https://" .. u:gsub("^//", "") end
    return u
end
local function entry(p, hint)
    local person = p.person or {}
    return { name = person.name or "?", hint = hint, img = pick_image(person, "headshot"),
        id = tostring(person.ids and (person.ids.slug or person.ids.trakt) or ""), imdb = person.ids and person.ids.imdb or "" }
end

---- pictures: downloaded once and cut to shape (round photos for people, rounded posters for titles)
local SHAPES = {
    round = { w = 160, h = 160 },
    poster = { w = 200, h = 300 },
}
local AV_DIR = mp.command_native({ "expand-path", "~~/cache/cast" })
local av_busy, av_queue, av_running = {}, {}, 0
local av_have = {} -- pictures known to be on disk (saves a disk check per picture per redraw)
local panel_render
local function av_key(u)
    local h1, h2 = 5381, 0
    for i = 1, #u do local b = u:byte(i) h1 = (h1 * 33 + b) % 4294967296 h2 = (h2 * 31 + b) % 1000000007 end
    return string.format("%08x%08x", h1, h2)
end
local function av_file(u, shape) return utils.join_path(AV_DIR, av_key(u) .. "-" .. shape .. ".bgra") end
local function av_pump()
    while av_running < 5 and #av_queue > 0 do
        local job = table.remove(av_queue, 1)
        local u, shape = job[1], job[2]
        local sz = SHAPES[shape]
        av_running = av_running + 1
        local out = av_file(u, shape)
        local img = out .. ".img"
        local W, H = sz.w, sz.h
        local alpha
        if shape == "round" then
            alpha = "255*clip(W/2-hypot(X-W/2+0.5,Y-H/2+0.5)+0.5,0,1)"
        else
            local R = 14 -- corner radius
            alpha = string.format("255*clip(%d-hypot(max(0,max(%d-X,X-(W-1-%d))),max(0,max(%d-Y,Y-(H-1-%d))))+0.5,0,1)", R, R, R, R, R)
        end
        mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true,
            args = { CURL, "-s", "-L", "-m", "15", "-o", img, u } }, function()
            -- fill the shape (crop the middle; for faces a bit towards the top)
            local ycrop = shape == "round" and "(ih-" .. H .. ")/4" or "(ih-" .. H .. ")/2"
            mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
                args = { "mpv", "--no-config", "--msg-level=all=no", img, "--frames=1",
                    "--vf=lavfi=[scale=" .. W .. ":" .. H .. ":force_original_aspect_ratio=increase," ..
                    "crop=" .. W .. ":" .. H .. ":(iw-" .. W .. ")/2:" .. ycrop .. ",format=rgba," ..
                    "geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)':a='" .. alpha .. "'," ..
                    "premultiply=inplace=1,format=bgra]",
                    "--of=rawvideo", "--ovc=rawvideo", "--o=" .. out .. ".part" } }, function()
                os.remove(img)
                local f = io.open(out .. ".part", "rb")
                local size = f and f:seek("end") or 0
                if f then f:close() end
                if size == W * H * 4 then os.rename(out .. ".part", out) else os.remove(out .. ".part") end
                av_running = av_running - 1
                av_pump()
                if panel_render then panel_render() end
            end)
        end)
    end
end
local function av_ready(u, shape)
    if not u then return nil end
    shape = shape or "round"
    local f = av_file(u, shape)
    if av_have[f] then return f end
    if utils.file_info(f) then av_have[f] = true return f end
    local key = u .. "|" .. shape
    if not av_busy[key] then
        av_busy[key] = true
        if not utils.file_info(AV_DIR) then
            mp.command_native({ name = "subprocess", playback_only = false, capture_stderr = true,
                args = { "cmd", "/c", "mkdir", (AV_DIR:gsub("/", "\\")) } })
        end
        av_queue[#av_queue + 1] = { u, shape }
        av_pump()
    end
end

---- the panel (two pages: the cast, and one person's movies & shows)
local panel = mp.create_osd_overlay("ass-events")
local P = { query = "", open = false, mode = "cast", path = nil, scroll = 0, hits = {}, ov = {}, hover = nil, max_scroll = 0, person = nil }
local OV_FIRST, OV_LAST = 0, 40
local function ui_font() return mp.get_property("osd-font") ~= "" and mp.get_property("osd-font") or "Arial" end
local function esc(t) return (tostring(t or ""):gsub("\\", "\\\\"):gsub("{", "\\{"):gsub("}", "\\}"):gsub("\n", " ")) end
local function rrect(x1, y1, x2, y2, r)
    local k = r * 0.4477
    return string.format(
        "m %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f",
        x1 + r, y1, x2 - r, y1, x2 - k, y1, x2, y1 + k, x2, y1 + r,
        x2, y2 - r, x2, y2 - k, x2 - k, y2, x2 - r, y2,
        x1 + r, y2, x1 + k, y2, x1, y2 - k, x1, y2 - r,
        x1, y1 + r, x1, y1 + k, x1 + k, y1, x1 + r, y1)
end
local function circle(cx, cy, r) return rrect(cx - r, cy - r, cx + r, cy + r, r) end
-- cut text to fit a width (rough per-character widths)
-- text widths are measured by mpv itself (exact for whatever font is set), and remembered
local meas = mp.create_osd_overlay("ass-events")
meas.compute_bounds, meas.hidden = true, true
local width_cache, width_n = {}, 0
local function text_w(s, fs)
    s = tostring(s or "")
    if s == "" then return 0 end
    local key = s .. "@" .. string.format("%.1f", fs)
    local c = width_cache[key]
    if c then return c end
    local w, h = mp.get_osd_size()
    if not w or w <= 0 then w, h = 1920, 1080 end
    meas.res_x, meas.res_y = w, h
    local font = mp.get_property("osd-font") ~= "" and mp.get_property("osd-font") or "Arial"
    meas.data = "{\\an7\\pos(0,0)\\fn" .. font .. "\\fs" .. string.format("%.2f", fs) .. "\\b1\\bord0\\shad0}" ..
        s:gsub("\\", "\\\\"):gsub("{", "\\{"):gsub("}", "\\}")
    local r = meas:update()
    local res
    if r and r.x0 and r.x1 and r.x1 > r.x0 then
        res = r.x1 - r.x0
    else
        -- (fallback guess)
        local n = 0
        for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
            n = n + ((ch:match("[ilIj%.,'|!:;]") and 0.30) or (ch:match("[mwMW]") and 0.85) or (ch:match("%u") and 0.66) or 0.54)
        end
        res = n * fs
    end
    if not measured_logged then
        measured_logged = true
        local f = io.open(mp.command_native({ "expand-path", "~~/trakt-debug.txt" }), "a")
        if f then f:write(os.date("%H:%M:%S "), "measure '", s, "' fs=", fs, " -> ", res, (r and r.x1) and " (mpv)" or " (guess)", "\n") f:close() end
    end
    width_n = width_n + 1
    if width_n > 3000 then width_cache, width_n = {}, 0 end
    width_cache[key] = res
    return res
end
local function fit(t, fs, maxw)
    t = tostring(t or "")
    if text_w(t, fs) <= maxw then return t end
    local chars = {}
    for ch in t:gmatch("[%z\1-\127\194-\244][\128-\191]*") do chars[#chars + 1] = ch end
    -- longest start that still fits with "…" (binary search: only a few measurements)
    local lo, hi = 0, #chars - 1
    while lo < hi do
        local mid = math.floor((lo + hi + 1) / 2)
        local cand = table.concat(chars, "", 1, mid):gsub("%s+$", "") .. "…"
        if text_w(cand, fs) <= maxw then lo = mid else hi = mid - 1 end
    end
    return table.concat(chars, "", 1, lo):gsub("%s+$", "") .. "…"
end
local function initials(name)
    local a = {}
    for wd in tostring(name):gmatch("%S+") do if wd:match("^%w") then a[#a + 1] = wd:sub(1, 1):upper() end end
    if #a == 0 then return "?" end
    return #a == 1 and a[1] or (a[1] .. a[#a])
end
local function clear_ov(keep)
    for id in pairs(P.ov) do
        if not (keep and keep[id]) then mp.command_native({ "overlay-remove", id }) P.ov[id] = nil end
    end
end

-- actor page: sort (Popular = most votes on Trakt) and show only movies / shows; remembered
SORTS = { { "popular", "Known For" }, { "newest", "Newest" }, { "oldest", "Oldest" }, { "rating", "Top Rated" }, { "az", "A-Z" } }
FILTERS = { { "all", "All" }, { "movie", "Movies" }, { "show", "TV" } }
local VIEW_FILE = mp.command_native({ "expand-path", "~~/cast-view.txt" })
P.sort, P.filter = "popular", "all"
do
    local f = io.open(VIEW_FILE, "r")
    if f then
        local a, b = (f:read("*a") or ""):match("(%w+)%s+(%w+)")
        f:close()
        for _, x in ipairs(SORTS) do if x[1] == a then P.sort = a end end
        for _, x in ipairs(FILTERS) do if x[1] == b then P.filter = b end end
    end
end
function save_view()
    local f = io.open(VIEW_FILE, "w")
    if f then f:write(P.sort, " ", P.filter) f:close() end
end
-- "Known For": how popular the title is AND how big their part in it was, so one episode of a huge
-- show doesn't beat a lead role. popularity = Trakt votes (log scale, so mid-size hits still count)
billing_db = {}
local BILLING_FILE = mp.command_native({ "expand-path", "~~/cache/cast/billing.json" })
do
    local f = io.open(BILLING_FILE, "r")
    if f then billing_db = utils.parse_json(f:read("*a") or "") or {} f:close() end
end
function save_billing()
    if not utils.file_info(AV_DIR) then
        mp.command_native({ name = "subprocess", playback_only = false, capture_stderr = true,
            args = { "cmd", "/c", "mkdir", (AV_DIR:gsub("/", "\\")) } })
    end
    local f = io.open(BILLING_FILE, "w")
    if f then f:write(utils.format_json(billing_db)) f:close() end
end
function known_score(it)
    -- popularity matters a lot (like IMDb's "Known for"): votes ^ 0.7
    local pop = ((it.votes or 0) + 20) ^ 0.7
    local part = 0
    if it.acting then
        part = 1
        if it.kind == "movie" then
            -- billing in the movie's cast = size of the part: 1st/2nd billed ~1, 5th ~0.45, 15th ~0.1
            if it.billing then
                local b = math.max(0, it.billing - 1)
                part = 1 / (1 + 0.3 * b + 0.03 * b * b)
            else
                part = 0.45
            end
        else
            local eps = tonumber(it.eps) or 0
            if eps <= 0 then
                part = 0.15
            else
                -- share of the show they were in (main cast ~1, a guest spot ~0.05)
                local total = (it.aired and it.aired > 0) and it.aired or math.max(eps, 22)
                local share = math.min(1, eps / total)
                share = math.max(share, math.min(1, eps / 60)) -- a long run counts even in a very long show
                part = share ^ 0.6
            end
        end
        local r = (it.role or ""):lower()
        if r:match("uncredited") then part = part * 0.15 end
        if r:match("archive") then part = part * 0.05 end
        if r:match("cameo") then part = part * 0.3 end
        if r:match("^self") or r:match("^himself") or r:match("^herself") then part = part * 0.2 end
        if r:match("%(voice%)") and it.kind == "movie" then part = part * 0.85 end
        if r == "" then part = part * 0.6 end -- no character name usually means a tiny part
    end
    -- behind the camera counts too: they made it (Superbad = written by Seth Rogen)
    local crew = it.crew_rank or 0
    part = math.max(part, crew)
    if it.acting and crew > 0 then part = math.min(1, part + crew * 0.25) end
    -- a series they carried is many hours of screen time: weigh it up by episodes (30+ eps = x2.5)
    if it.kind == "show" then
        local eps = tonumber(it.eps) or 0
        if (it.crew_rank or 0) >= 1 and it.aired then eps = math.max(eps, it.aired) end -- creator / showrunner
        part = part * (1 + 1.5 * math.min(1, eps / 30))
    end
    return pop * math.max(part, 0.005)
end
-- Lead / Main / Supporting / Minor (movies, from billing) and Main / Recurring / Guest (shows, from episodes)
function part_label(it)
    local r = (it.role or ""):lower()
    if r:match("uncredited") or r:match("archive") or r:match("cameo") then return "Cameo" end
    if it.kind == "movie" then
        local b = it.billing
        if not b then return nil end
        return b <= 1 and "Lead" or (b <= 4 and "Main" or (b <= 12 and "Supporting" or "Minor"))
    end
    local eps = tonumber(it.eps) or 0
    if eps <= 0 then return nil end
    local total = (it.aired and it.aired > 0) and it.aired or math.max(eps, 22)
    local share = math.max(eps / total, math.min(1, eps / 60))
    return share >= 0.5 and "Main" or (share >= 0.15 and "Recurring" or "Guest")
end
function make_hint2(it)
    local h = {}
    if it.year then h[#h + 1] = tostring(it.year) end
    local pl = it.acting and part_label(it) or nil
    if it.crew_job then pl = pl and (pl .. " + " .. it.crew_job) or it.crew_job end
    if pl then h[#h + 1] = pl end
    if it.eps and it.eps > 0 then h[#h + 1] = plural(it.eps, "ep") end
    it.hint2 = table.concat(h, "  ·  ")
end
function person_view(list)
    local v = {}
    if list.ranking and P.sort == "popular" then return v end
    for _, it in ipairs(list) do
        if P.filter == "all" or it.kind == P.filter then v[#v + 1] = it end
    end
    local by = P.sort
    for _, it in ipairs(v) do if it.known == nil then it.known = known_score(it) end end
    table.sort(v, function(a, b)
        if by == "popular" and a.known ~= b.known then return a.known > b.known end
        if by == "rating" then
            -- ratings with only a handful of votes don't count for much
            local ra = (a.votes or 0) >= 50 and (a.rating or 0) or 0
            local rb = (b.votes or 0) >= 50 and (b.rating or 0) or 0
            if ra ~= rb then return ra > rb end
        end
        if by == "az" and (a.name or ""):lower() ~= (b.name or ""):lower() then return (a.name or ""):lower() < (b.name or ""):lower() end
        if by == "oldest" and (a.year or 0) ~= (b.year or 0) then
            return (a.year or 9999) < (b.year or 9999)
        end
        if (a.year or 0) ~= (b.year or 0) then return (a.year or 0) > (b.year or 0) end
        return (a.name or "") < (b.name or "")
    end)
    return v
end

-- word-wrap into at most maxl lines (the last one cut with … if needed)
local function wrap_text(t, f, maxw, maxl)
    local lines, cur = {}, ""
    for word in tostring(t or ""):gmatch("%S+") do
        local try = cur == "" and word or (cur .. " " .. word)
        if text_w(try, f) <= maxw or cur == "" then cur = try
        else lines[#lines + 1] = cur cur = word end
    end
    if cur ~= "" then lines[#lines + 1] = cur end
    if #lines > maxl then
        local rest = table.concat(lines, " ", maxl)
        for i = #lines, maxl + 1, -1 do lines[i] = nil end
        lines[maxl] = rest
    end
    for i, l in ipairs(lines) do lines[i] = fit(l, f, maxw) end
    return lines
end
---- ratings on hover: IMDb + Rotten Tomatoes (OMDb, needs omdb_key in trakt.conf) and Letterboxd
local RATINGS_FILE = mp.command_native({ "expand-path", "~~/cache/cast/ratings-v5.json" })
local ratings = {}
do
    local f = io.open(RATINGS_FILE, "r")
    if f then ratings = utils.parse_json(f:read("*a") or "") or {} f:close() end
end
local ratings_busy, ratings_save_pending = {}, false
imdb_vals = {} -- IMDb ratings looked up this session (id -> "8.3")
local function save_ratings()
    if ratings_save_pending then return end
    ratings_save_pending = true
    mp.add_timeout(2, function()
        ratings_save_pending = false
        -- only ratings that were actually found are saved (an empty answer is retried next time)
        local keep = {}
        for k, v in pairs(ratings) do if v.imdb or v.rt or v.lb then keep[k] = v end end
        local f = io.open(RATINGS_FILE, "w")
        if f then f:write(utils.format_json(keep)) f:close() end
    end)
end
-- IMDb publishes every title's rating in a free file (datasets.imdbws.com, for personal use).
-- It's fetched once a week (~8 MB) and unpacked next to the cast pictures.
IMDB_DB = mp.command_native({ "expand-path", "~~/cache/cast/imdb-ratings.tsv" })
IMDB_ICON = mp.command_native({ "expand-path", "~~/assets/imdb-icon.bgra" }) -- (the IMDb badge picture, 96x96)
local imdb_dl = false
function imdb_db_ready()
    local fi = utils.file_info(IMDB_DB)
    local fresh = fi and fi.size > 1000000 and (os.time() - (fi.mtime or 0)) < 7 * 86400
    if not fresh and not imdb_dl then
        imdb_dl = true
        local dest = IMDB_DB:gsub("/", "\\")
        local ps = "$ErrorActionPreference='Stop'; $gz=Join-Path $env:TEMP 'mpv-imdb-ratings.gz'; " ..
            "Invoke-WebRequest 'https://datasets.imdbws.com/title.ratings.tsv.gz' -OutFile $gz -UseBasicParsing; " ..
            "New-Item -ItemType Directory -Force (Split-Path '" .. dest .. "') | Out-Null; " ..
            "$tmp='" .. dest .. ".part'; $in=[IO.File]::OpenRead($gz); " ..
            "$g=New-Object IO.Compression.GZipStream($in,[IO.Compression.CompressionMode]::Decompress); " ..
            "$out=[IO.File]::Create($tmp); $g.CopyTo($out); $out.Close(); $g.Close(); $in.Close(); " ..
            "Move-Item -Force $tmp '" .. dest .. "'; Remove-Item $gz"
        mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
            args = { "powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", ps } }, function(_, res)
            imdb_dl = false
            local f = io.open(mp.command_native({ "expand-path", "~~/trakt-debug.txt" }), "a")
            if f then f:write(os.date("%H:%M:%S "), "imdb ratings file: status=", tostring(res and res.status), " ",
                ((res and res.stderr) or ""):gsub("%s+", " "):sub(1, 200), "\n") f:close() end
            if P.open then panel_render() end
        end)
    end
    return fi ~= nil and fi.size > 1000000
end
local rlog_n = 0
local function rlog(src, id, res, extra)
    if rlog_n >= 40 then return end
    rlog_n = rlog_n + 1
    local f = io.open(mp.command_native({ "expand-path", "~~/trakt-debug.txt" }), "a")
    if f then
        local out = (res and res.stdout or ""):gsub("%s+", " ")
        f:write(os.date("%H:%M:%S "), "ratings2 ", src, " ", id, " status=", tostring(res and res.status), " len=", #(res and res.stdout or ""),
            " ", extra or "", " | ", out:sub(1, 160), " | err: ", ((res and res.stderr) or ""):sub(1, 120), "\n")
        f:close()
    end
end
-- Rotten Tomatoes answers "Maintenance" when asked too often: its requests go out at most one a second
local rt_next = 0
local function rt_later(fn, urgent)
    local now = mp.get_time()
    -- the title under the mouse skips the queue
    if urgent then rt_next = math.max(rt_next, now + 1.0) fn() return end
    local at = math.max(now, rt_next)
    rt_next = at + 1.0
    if at <= now then fn() else mp.add_timeout(at - now, fn) end
end
local function fetch_ratings(e)
    local id = e.imdb
    if not id or id == "" or ratings_busy[id] then return end
    local r = ratings[id]
    -- kept for a week (a day if nothing was found, in case a site was just slow)
    if r and r.t and not r.retry and not (r.imdb_pending and imdb_db_ready()) and not (r.imdb and not r.rt and os.time() - r.t > 120)
        and os.time() - r.t < ((r.imdb or r.rt or r.lb) and 7 * 86400 or 120) then return end
    ratings_busy[id] = true
    -- shown as soon as each site answers (IMDb is near-instant, Rotten Tomatoes can take seconds)
    r = { t = os.time(), loading = true }
    ratings[id] = r
    if imdb_vals[id] then r.imdb = imdb_vals[id] end
    local left = 0
    local function done()
        left = left - 1
        if left > 0 then
            if P.open then panel_render() end
            return
        end
        r.loading = nil
        ratings_busy[id] = nil
        save_ratings()
        if P.open then panel_render() end
    end
    local after_omdb = {} -- (with an OMDb key, the RT site is only asked when OMDb has no RT score)
    if o.omdb_key ~= "" then
        left = left + 1
        mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
            args = { CURL, "-s", "-m", "12", "https://www.omdbapi.com/?i=" .. id .. "&apikey=" .. o.omdb_key } }, function(_, res)
            local j = res and res.stdout and utils.parse_json(res.stdout)
            if type(j) == "table" and j.Response == "True" then
                if j.imdbRating and j.imdbRating ~= "N/A" then r.imdb = r.imdb or j.imdbRating end
                for _, x in ipairs(j.Ratings or {}) do
                    if x.Source == "Rotten Tomatoes" then r.rt = r.rt or x.Value end
                end
                if j.Metascore and j.Metascore ~= "N/A" then r.mc = j.Metascore end
            elseif type(j) == "table" and j.Error then
                r.err = j.Error
            end
            if not r.rt and after_omdb.rt then after_omdb.rt() end
            done()
        end)
    end
    local UA = "mpv-cast-panel/1.0"
    -- IMDb: from IMDb's own free ratings file (downloaded once a week, searched on disk)
    if r.imdb then
        -- (already looked up for the whole page at once)
    elseif imdb_db_ready() then
        left = left + 1
        mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
            args = { "C:\\Windows\\System32\\findstr.exe", "/B", "/L", id, (IMDB_DB:gsub("/", "\\")) } }, function(_, res)
            for line in ((res and res.stdout) or ""):gmatch("[^\r\n]+") do
                local tid, rating = line:match("^(tt%d+)\t([%d%.]+)")
                if tid == id then r.imdb = string.format("%.1f", tonumber(rating)) break end
            end
            rlog("imdb", id, res, r.imdb)
            done()
        end)
    else
        r.imdb_pending = true
    end
    -- Rotten Tomatoes: their search page, matched by title and year. Shows have no score there
    -- (it's per season), so for those the show's own page is read. RT is slow and sometimes answers
    -- "Maintenance": tried up to 5 times.
    local function rt_page(url, attempt)
        rt_later(function() mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
            args = { CURL, "-s", "-L", "-m", "20", "-A", UA, url } }, function(_, res)
            local html = res and res.stdout or ""
            if (res and res.status == 28 or (html:find("Maintenance", 1, true) and #html < 5000)) and attempt < 5 then
                mp.add_timeout(3 * attempt, function() rt_page(url, attempt + 1) end)
                return
            end
            if res and res.status == 28 or (html:find("Maintenance", 1, true) and #html < 5000) then r.retry = true end
            local v = html:match('"criticsScore"%s*:%s*{[^}]-"score"%s*:%s*"?(%d+)')
                or html:match('slot="criticsScore"[^>]*>%s*(%d+)%%')
                or html:match('"tomatometerScore"%s*:%s*{[^}]-"score"%s*:%s*"?(%d+)')
            if v then r.rt = v .. "%" end
            rlog("rt-page", id, res, (r.rt or "-") .. " " .. url)
            done()
        end) end, P.hover == e and attempt == 1)
    end
    local function rt_search(attempt)
        rt_later(function() mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
            args = { CURL, "-s", "-L", "-m", "20", "-A", UA, "https://www.rottentomatoes.com/search?search=" .. urlenc(e.name or "") } }, function(_, res)
            local html = res and res.stdout or ""
            if (res and res.status == 28 or (html:find("Maintenance", 1, true) and #html < 5000)) and attempt < 5 then
                mp.add_timeout(3 * attempt, function() rt_search(attempt + 1) end)
                return
            end
            if res and res.status == 28 or (html:find("Maintenance", 1, true) and #html < 5000) then r.retry = true end
            local want = e.kind == "movie" and "movie" or "tvSeries"
            local section = html:match('<search%-page%-result[^>]-type="' .. want .. '"(.-)</search%-page%-result>') or ""
            local best
            for row in section:gmatch("<search%-page%-media%-row(.-)</search%-page%-media%-row>") do
                -- (movies and shows spell the attributes differently: tomatometer-score / tomatometerscore)
                local score = row:match('tomatometer%-?score="(%d+)"')
                local year = tonumber(row:match('release%-?year="(%d+)"') or row:match('start%-?year="(%d+)"'))
                local title = row:match('data%-qa="info%-name"[^>]*>%s*(.-)%s*</a>')
                local href = row:match('href="(https://www%.rottentomatoes%.com/[^"]+)"')
                if title and norm_title(title) == norm_title(e.name) then
                    local d = (year and e.year) and math.abs(year - e.year) or 5
                    if d <= 1 and (not best or d < best.d) then best = { d = d, score = score, href = href } end
                end
            end
            rlog("rt", id, res, ((best and best.score) or "-") .. " section=" .. #section)
            if best and best.score then
                r.rt = best.score .. "%"
                done()
            elseif best and best.href then
                rt_page(best.href, 1)
            else
                done()
            end
        end) end, P.hover == e and attempt == 1)
    end
    if o.omdb_key ~= "" then
        after_omdb.rt = function() left = left + 1 rt_search(1) end
    else
        left = left + 1
        rt_search(1)
    end
    -- (Letterboxd isn't fetched: it answers scripts with a Cloudflare bot check)
    if left == 0 then left = 1 done() end
end
-- a whole actor page's IMDb ratings in one pass over the file (so hovering shows them at once),
-- then Rotten Tomatoes for the first titles in the background, two at a time
local function prefetch_ratings(list)
    if imdb_db_ready() then
        local want, n = {}, 0
        for _, it in ipairs(list) do
            if it.imdb and it.imdb ~= "" and not imdb_vals[it.imdb] then want[#want + 1] = it.imdb n = n + 1 end
        end
        if n > 0 then
            local tmp = (os.getenv("TEMP") or "C:\\Windows\\Temp") .. "\\mpv-cast-ids.txt"
            local f = io.open(tmp, "w")
            if f then
                f:write(table.concat(want, "\n"), "\n")
                f:close()
                mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
                    args = { "C:\\Windows\\System32\\findstr.exe", "/B", "/L", "/I", "/G:" .. tmp, (IMDB_DB:gsub("/", "\\")) } }, function(_, res)
                    local wanted = {}
                    for _, x in ipairs(want) do wanted[x] = true end
                    for line in ((res and res.stdout) or ""):gmatch("[^\r\n]+") do
                        local tid, rating = line:match("^(tt%d+)\t([%d%.]+)")
                        if tid and wanted[tid] then
                            imdb_vals[tid] = string.format("%.1f", tonumber(rating))
                            local r = ratings[tid]
                            if r and not r.imdb then r.imdb = imdb_vals[tid] end
                        end
                    end
                    if P.open then panel_render() end
                end)
            end
        end
    end
    local queue = {}
    for i = 1, math.min(#list, 15) do queue[#queue + 1] = list[i] end
    local function pump()
        local busy = 0
        for _ in pairs(ratings_busy) do busy = busy + 1 end
        while busy < 2 and #queue > 0 do
            local it = table.remove(queue, 1)
            if it.imdb and it.imdb ~= "" and not ratings_busy[it.imdb] then
                fetch_ratings(it)
                busy = busy + 1
            end
        end
        if #queue > 0 then mp.add_timeout(0.5, pump) end
    end
    pump()
end
-- the ratings line for a hovered title (ASS), or nil
local function ratings_line(e)
    if not e.imdb or e.imdb == "" then return nil end
    fetch_ratings(e)
    local r = ratings[e.imdb]
    if not r then return "{\\1c&HFFFFFF&\\1a&H90&}Loading ratings…" end
    if r.loading and not r.imdb and not r.rt then return "{\\1c&HFFFFFF&\\1a&H90&}Loading ratings…" end
    if r.imdb_pending and not r.imdb and not r.rt then return "{\\1c&HFFFFFF&\\1a&H90&}Getting IMDb ratings (first time)…" end
    -- a list of { icon, text } chips (drawn with little icons), or a plain message
    local chips = {}
    if r.imdb then chips[#chips + 1] = { icon = "star", text = r.imdb } end
    if r.rt then chips[#chips + 1] = { icon = "tomato", text = r.rt } end
    if r.loading and not r.rt then chips[#chips + 1] = { icon = "tomato", text = "…", dim = true } end
    if #chips == 0 then
        return "{\\1c&HFFFFFF&\\1a&H90&}No ratings found"
    end
    return chips
end
-- icons for the ratings line: a yellow star (IMDb) and a red tomato (Rotten Tomatoes)
local function icon_star(x, y, s)
    local pts = {}
    for i = 0, 9 do
        local a = -math.pi / 2 + i * math.pi / 5
        local rr = (i % 2 == 0) and s / 2 or s * 0.21
        pts[#pts + 1] = string.format("%.1f %.1f", x + rr * math.cos(a), y + rr * math.sin(a))
    end
    return "m " .. pts[1] .. " l " .. table.concat(pts, " ", 2)
end
local function icon_tomato(x, y, s, rrect_fn)
    local rr = s * 0.46
    local body = rrect_fn(x - rr, y - rr * 0.9 + s * 0.06, x + rr, y + rr * 0.9 + s * 0.06, rr * 0.9)
    -- leaves: a small flat star on top
    local pts = {}
    local cy = y - rr * 0.72
    for i = 0, 9 do
        local a = -math.pi / 2 + i * math.pi / 5
        local lr = (i % 2 == 0) and s * 0.30 or s * 0.09
        pts[#pts + 1] = string.format("%.1f %.1f", x + lr * math.cos(a), cy + lr * math.sin(a) * 0.55)
    end
    return body, "m " .. pts[1] .. " l " .. table.concat(pts, " ", 2)
end
local draw_panel
local HOV_BG = "2B272A" -- the hovered card (solid, so a grown card hides the row under it)
panel_render = function()
    local ok, err = pcall(draw_panel)
    if not ok then
        mp.msg.error("cast panel: " .. tostring(err))
        P.open = false
        panel:remove()
        clear_ov()
        for _, n in ipairs({ "cast-wu", "cast-wd", "cast-click", "cast-dbl", "cast-esc", "cast-bs", "cast-up", "cast-down", "cast-pgup", "cast-pgdn" }) do
            mp.remove_key_binding(n)
        end
        mp.commandv("script-message-to", "uosc", "disable-elements", mp.get_script_name(), "")
        mp.commandv("disable-section", "cast-wheel")
        mp.osd_message("Cast panel error (see trakt-debug)", 3)
        local f = io.open(mp.command_native({ "expand-path", "~~/trakt-debug.txt" }), "a")
        if f then f:write(os.date("%H:%M:%S "), "cast panel: ", tostring(err), "\n") f:close() end
    end
end
-- the player colour picked in Settings (quickpanel publishes it as user-data/accent, RRGGBB)
local function accent()
    local rgb = tostring(mp.get_property_native("user-data/accent") or "FFFFFF"):gsub("^#", "")
    if not rgb:match("^%x%x%x%x%x%x$") then rgb = "FFFFFF" end
    local r, g, b = tonumber(rgb:sub(1, 2), 16), tonumber(rgb:sub(3, 4), 16), tonumber(rgb:sub(5, 6), 16)
    local light = (0.299 * r + 0.587 * g + 0.114 * b) / 255 > 0.72
    return rgb:sub(5, 6) .. rgb:sub(3, 4) .. rgb:sub(1, 2), light
end
draw_panel = function()
    if not P.open then panel:remove() clear_ov() return end
    local c = cast_cache[P.path]
    local dim = mp.get_property_native("osd-dimensions")
    if not dim or dim.w == 0 then return end
    local person_mode = P.mode == "person" and P.person
    if not person_mode and not c then return end
    local W, H = dim.w, dim.h
    panel.res_x, panel.res_y = W, H
    local ACC, ACC_LIGHT = accent()
    local k = H / 1080
    local fs = math.floor(25 * k)
    local font = ui_font()
    local cw_ = math.floor(math.min(W * 0.88, 1500 * k))
    local x1 = math.floor((W - cw_) / 2)
    local x2 = x1 + cw_
    local y1, y2 = math.floor(H * 0.07), math.floor(H * 0.93)
    local pad = math.floor(34 * k)
    local out = {}
    local function add(s) out[#out + 1] = s end
    P.hits = {}
    local used_ov, keep = OV_FIRST, {}
    local tip -- the hovered card that grew to show its full text
    local function put_image(file, sw, sh, x, y, w, h)
        if not file or used_ov > OV_LAST then return false end
        -- a picture under the grown card only shows the part below it (pictures sit on top of the panel)
        local off = 0
        if tip and tip.bottom and x < tip.x2 and x + w > tip.x1 and y < tip.bottom and y + h > tip.y - 10 * k then
            local cut = tip.bottom - y
            if cut >= h - 4 then return true end
            local rows = math.ceil(cut * sh / h)
            off = rows * sw * 4
            y = y + rows * h / sh
            h = h - rows * h / sh
            sh = sh - rows
        end
        local id = used_ov
        used_ov = used_ov + 1
        local args = { "overlay-add", id, math.floor(x), math.floor(y), file, off, "bgra", sw, sh, sw * 4, math.floor(w), math.floor(h) }
        -- only (re)load a picture when it actually moved or changed: reloading all of them on every
        -- hover is what made hovering lag
        local sig = table.concat(args, "|", 3)
        if P.ov[id] ~= sig then
            mp.command_native(args)
            P.ov[id] = sig
        end
        keep[id] = true
        return true
    end
    -- dim the video, then the card
    add(string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H000000&\\1a&H70&\\p1}m 0 0 l %d 0 l %d %d l 0 %d{\\p0}", W, W, H, H))
    add(string.format("{\\an7\\pos(0,0)\\bord%.1f\\shad0\\1c&H140F12&\\1a&H18&\\3c&HFFFFFF&\\3a&HD8&\\p1}%s{\\p0}",
        1.2 * k, rrect(x1, y1, x2, y2, math.floor(26 * k))))
    -- header
    local hy = y1 + pad
    local tx = x1 + pad
    local function head_button(label, icon_txt, xr, action, yy, active, small)
        -- a pill button, xr = its right edge; returns its left edge
        local bfs = math.floor(fs * (small and 0.72 or 0.8))
        local bw = math.floor(#label * bfs * 0.56 + (small and 28 or 40) * k)
        local bh = math.floor(fs * (small and 1.4 or 1.6))
        local bx1, by1 = xr - bw, (yy or hy) - math.floor(bh * 0.18)
        local hit = { x1 = bx1, y1 = by1, x2 = xr, y2 = by1 + bh, action = action }
        local hov = P.hover == hit.action
        local fill, fa = "FFFFFF", hov and "C0" or "EC"
        if active then fill, fa = ACC, hov and "30" or (ACC_LIGHT and "28" or "48") end
        add(string.format("{\\an7\\pos(0,0)\\bord%.1f\\shad0\\1c&H%s&\\1a&H%s&\\3c&H%s&\\3a&H%s&\\p1}%s{\\p0}",
            1 * k, fill, fa, active and ACC or "FFFFFF", active and "20" or "B0", rrect(bx1, by1, xr, by1 + bh, math.floor(bh / 2))))
        add(string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs%d\\b1\\bord0\\shad0\\1c&HFFFFFF&}%s",
            math.floor((bx1 + xr) / 2), math.floor(by1 + bh / 2), font, bfs, esc(label)))
        if small and not active then out[#out] = out[#out]:gsub("\\b1", "\\b1\\1a&H40&", 1) end
        if active and ACC_LIGHT then out[#out] = out[#out]:gsub("\\1c&HFFFFFF&", "\\1c&H101010&", 1) end
        P.hits[#P.hits + 1] = hit
        return bx1
    end
    -- search box (just start typing; Backspace deletes, Esc clears)
    local function search_box(xr, yy, w)
        local bh = math.floor(fs * 1.6)
        local bx1, by1 = xr - w, yy - math.floor(bh * 0.18)
        local active = P.query ~= ""
        local caret = P.blink_on and ("{\\1a&H00&\\1c&H" .. ACC .. "&}|{\\1c&HFFFFFF&}") or "{\\1a&HFF&}|{\\1a&H00&}"
        add(string.format("{\\an7\\pos(0,0)\\bord%.1f\\shad0\\1c&H000000&\\1a&H60&\\3c&H%s&\\3a&H%s&\\p1}%s{\\p0}",
            1.2 * k, active and ACC or "FFFFFF", active and "30" or "C0", rrect(bx1, by1, xr, by1 + bh, math.floor(bh / 2))))
        -- magnifier
        local mx, my, mr = bx1 + bh * 0.55, by1 + bh * 0.46, bh * 0.17
        add(string.format("{\\an7\\pos(0,0)\\bord%.1f\\shad0\\1a&HFF&\\3c&HFFFFFF&\\3a&H60&\\p1}%s{\\p0}", 1.6 * k, circle(mx, my, mr)))
        add(string.format("{\\an7\\pos(0,0)\\bord%.1f\\shad0\\1a&HFF&\\3c&HFFFFFF&\\3a&H60&\\p1}m %.1f %.1f l %.1f %.1f{\\p0}",
            1.0 * k, mx + mr * 0.75, my + mr * 0.75, mx + mr * 1.7, my + mr * 1.7))
        local shown = esc(fit(P.query, fs * 0.8, w - bh * 1.4))
        local txt
        if active and P.sel then
            -- Ctrl+A: the whole text is selected (typing replaces it, Backspace clears it)
            local tw = text_w(P.query, fs * 0.8) + 6 * k
            local tx1 = bx1 + bh * 0.95 - 3 * k
            add(string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H" .. ACC .. "&\\1a&H50&\\p1}%s{\\p0}",
                rrect(tx1, by1 + bh * 0.2, math.min(tx1 + tw, xr - bh * 0.4), by1 + bh * 0.8, 4 * k)))
            txt = shown
        elseif active then
            txt = shown .. caret
        else
            txt = caret .. "{\\1a&H90&}Type to search"
        end
        add(string.format("{\\an4\\pos(%d,%d)\\fn%s\\fs%d\\bord0\\shad0\\1c&HFFFFFF&}%s",
            math.floor(bx1 + bh * 0.95), math.floor(by1 + bh / 2), font, math.floor(fs * 0.8), txt))
        return bx1
    end
    local view_top
    local cells -- list of rows
    local shape, cellw, cellh, imw, imh
    if person_mode then
        local pr = P.person
        -- their photo, name, then Back / IMDb buttons
        local hs = math.floor(64 * k)
        local f = av_ready(pr.img, "round")
        add(string.format("{\\an7\\pos(0,0)\\bord%.1f\\shad0\\1c&H2A2228&\\3c&HFFFFFF&\\3a&HC8&\\p1}%s{\\p0}", 2 * k, circle(tx + hs / 2, hy + hs / 2 - 6 * k, hs / 2)))
        if not put_image(f, SHAPES.round.w, SHAPES.round.h, tx, hy - 6 * k, hs, hs) then
            add(string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs%d\\b1\\bord0\\shad0\\1c&HFFFFFF&\\1a&H50&}%s", tx + hs / 2, hy + hs / 2 - 6 * k, font, math.floor(hs * 0.36), esc(initials(pr.name))))
        end
        add(string.format("{\\an7\\pos(%d,%d)\\fn%s\\fs%d\\b1\\bord0\\shad0\\1c&HFFFFFF&}%s",
            tx + hs + math.floor(18 * k), hy - 4 * k, font, math.floor(fs * 1.45), esc(pr.name)))
        add(string.format("{\\an7\\pos(%d,%d)\\fn%s\\fs%d\\bord0\\shad0\\1c&HFFFFFF&\\1a&H80&}%s",
            tx + hs + math.floor(18 * k), hy + fs * 1.6, font, math.floor(fs * 0.8),
            pr.list and (plural(#pr.list, "title") .. "  ·  {\\1a&H00&\\1c&H3FB8F5&}■ Movie  {\\1c&HE1D04D&}■ TV show{\\1c&HFFFFFF&\\1a&H80&}") or "Loading…"))
        local xr = x2 - pad
        xr = head_button("Back to Cast", nil, xr, "back") - math.floor(12 * k)
        if pr.imdb and pr.imdb ~= "" then xr = head_button("IMDb", nil, xr, "imdb") - math.floor(12 * k) end
        search_box(xr, hy, math.floor(300 * k))
        -- sort and show-only pills on the second line
        local py2 = hy + math.floor(fs * 2.05)
        local xr2 = x2 - pad
        for i = #SORTS, 1, -1 do
            xr2 = head_button(SORTS[i][2], nil, xr2, "sort:" .. SORTS[i][1], py2, P.sort == SORTS[i][1], true) - math.floor(6 * k)
        end
        add(string.format("{\\an6\\pos(%d,%d)\\fn%s\\fs%d\\bord0\\shad0\\1c&HFFFFFF&\\1a&H90&}Sort", xr2 - math.floor(6 * k), py2 + math.floor(fs * 0.52), font, math.floor(fs * 0.72)))
        xr2 = xr2 - math.floor(70 * k)
        for i = #FILTERS, 1, -1 do
            xr2 = head_button(FILTERS[i][2], nil, xr2, "filter:" .. FILTERS[i][1], py2, P.filter == FILTERS[i][1], true) - math.floor(6 * k)
        end
        view_top = hy + hs + math.floor(fs * 1.5)
        -- 5 big posters per row, bigger text
        shape = "poster"
        cellw = math.floor((cw_ - pad * 2) / 5)
        imw = math.floor(math.min(cellw * 0.62, 172 * k)) -- (two rows fit on screen)
        imh = math.floor(imw * 1.5)
        cellh = imh + math.floor(fs * 4.7)
    else
        add(string.format("{\\an7\\pos(%d,%d)\\fn%s\\fs%d\\b1\\bord0\\shad0\\1c&HFFFFFF&}Cast  {\\b0\\1a&H70&\\fs%d}%s",
            tx, hy, font, math.floor(fs * 1.45), math.floor(fs * 1.0), esc(c.heading)))
        search_box(x2 - pad, hy, math.floor(330 * k))
        view_top = hy + math.floor(fs * 2.6)
        shape, imw = "round", math.floor(124 * k)
        imh = imw
        cellw, cellh = math.floor(196 * k), imh + math.floor(fs * 3.4)
    end
    local cols = math.max(2, math.floor((cw_ - pad * 2) / cellw))
    cellw = math.floor((cw_ - pad * 2) / cols)
    local entries = person_mode and person_view(P.person.list or {}) or c.entries
    if P.query ~= "" then
        local q = P.query:lower()
        local found, sec = {}, nil
        for _, e in ipairs(entries) do
            if e.section then sec = e
            elseif ((e.name or "") .. " " .. (e.hint or "") .. " " .. (e.hint2 or "")):lower():find(q, 1, true) then
                if sec then found[#found + 1] = sec sec = nil end
                found[#found + 1] = e
            end
        end
        entries = found
        if #found == 0 and not (P.person and P.mode == "person" and P.person.list and P.person.list.ranking and P.sort == "popular") then
            add(string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs%d\\bord0\\shad0\\1c&HFFFFFF&\\1a&H80&}Nothing matches \"%s\"",
                math.floor((x1 + x2) / 2), math.floor((view_top + y2) / 2), font, fs, esc(P.query)))
        end
    end
    local view_h = y2 - pad - view_top
    local rows = {}
    local rowh_title = math.floor(fs * 2.0)
    local cur_row = nil
    for _, e in ipairs(entries) do
        if e.section then
            rows[#rows + 1] = { title = e.section, h = rowh_title }
            cur_row = nil
        else
            if not cur_row or #cur_row.people >= cols then
                cur_row = { people = {}, h = cellh }
                rows[#rows + 1] = cur_row
            end
            cur_row.people[#cur_row.people + 1] = e
        end
    end
    local total = 0
    for _, r in ipairs(rows) do total = total + r.h end
    local last_start, acc = #rows, 0
    for i = #rows, 1, -1 do
        acc = acc + rows[i].h
        if acc > view_h then break end
        last_start = i
    end
    P.max_scroll = math.max(0, last_start - 1)
    P.scroll = math.max(0, math.min(P.scroll, P.max_scroll))
    local y = view_top
    for ri = P.scroll + 1, #rows do
        local r = rows[ri]
        if y + r.h > y2 - pad + 2 then break end
        if r.title then
            add(string.format("{\\an1\\pos(%d,%d)\\fn%s\\fs%d\\b1\\bord0\\shad0\\1c&H" .. ACC .. "&}%s", x1 + pad + math.floor(10 * k),
                y + r.h - math.floor(fs * 0.45), font, math.floor(fs * 0.9), esc(r.title:upper())))
        else
            for ci, e in ipairs(r.people) do
                local cx = x1 + pad + (ci - 1) * cellw + math.floor(cellw / 2)
                local iy = y + math.floor(6 * k)
                local hx1, hy1, hx2, hy2 = cx - math.floor(cellw / 2) + math.floor(6 * k), y - math.floor(2 * k), cx + math.floor(cellw / 2) - math.floor(6 * k), y + cellh - math.floor(8 * k)
                local hov = P.hover ~= nil and P.hover == e
                local clickable = not person_mode or (e.imdb and e.imdb ~= "")
                if hov and clickable then
                    add(string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\1a&H00&\\p1}%s{\\p0}", HOV_BG, rrect(hx1, hy1, hx2, hy2, math.floor(18 * k))))
                end
                local ix1 = cx - imw / 2
                -- movies get a gold frame, shows a teal one (the one you're watching / hovering: violet)
                local KIND = { movie = "3FB8F5", show = "E1D04D" }
                local kc = person_mode and KIND[e.kind]
                local ring = (hov and clickable) and ACC or (e.now and ACC or (kc or "FFFFFF"))
                local ringa = (hov and clickable) and "00" or (e.now and "30" or (kc and "40" or "C8"))
                local frame = shape == "round" and circle(cx, iy + imh / 2, imw / 2) or rrect(ix1, iy, ix1 + imw, iy + imh, math.floor(14 * imw / SHAPES.poster.w))
                add(string.format("{\\an7\\pos(0,0)\\bord%.1f\\shad0\\1c&H2A2228&\\3c&H%s&\\3a&H%s&\\p1}%s{\\p0}",
                    ((hov and clickable) or e.now or kc) and 3.2 * k or 2.2 * k, ring, ringa, frame))
                local f = av_ready(e.img, shape)
                if not put_image(f, SHAPES[shape].w, SHAPES[shape].h, ix1, iy, imw, imh) then
                    if shape == "round" then
                        add(string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs%d\\b1\\bord0\\shad0\\1c&HFFFFFF&\\1a&H50&}%s",
                            cx, math.floor(iy + imh / 2), font, math.floor(imw * 0.34), esc(initials(e.name))))
                    else
                        -- no poster (yet): the title's initials and a film / TV mark
                        add(string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs%d\\b1\\bord0\\shad0\\1c&HFFFFFF&\\1a&H60&}%s",
                            cx, math.floor(iy + imh / 2), font, math.floor(imw * 0.28), esc(initials(e.name))))
                    end
                end
                local ty = iy + imh + math.floor(fs * 0.5)
                local nfs = person_mode and math.floor(fs * 1.08) or fs
                local hfs = person_mode and math.floor(fs * 0.9) or math.floor(fs * 0.78)
                local f3s = person_mode and math.floor(fs * 0.82) or math.floor(fs * 0.74)
                local gap = person_mode and 1.22 or 1.0 -- line spacing grows with the text
                local room = cellw - 34 * k -- text keeps clear of the hovered card's edges
                -- bottom line: MOVIE / TV tag, then year · part · eps (cut to the card; full text on hover)
                local line3, l3_full, l3_cut
                if (e.hint2 and e.hint2 ~= "") or (person_mode and e.kind) then
                    local tag = kc and (e.kind == "movie" and "MOVIE" or "TV") or nil
                    local full = (e.hint2 or ""):gsub("  ·  ", " · ")
                    local room3 = room - 6 * k
                    if tag then
                        local left = room3 - text_w(tag, f3s) * 1.12 - text_w(" · ", f3s)
                        local rest = full ~= "" and fit(full, f3s, left) or ""
                        l3_cut = rest ~= full
                        line3 = string.format("{\\b1\\1a&H00&\\1c&H%s&}%s{\\b0\\1c&HFFFFFF&\\1a&HA0&}%s", kc, tag,
                            rest ~= "" and (" · " .. esc(rest)) or "")
                        l3_full = tag .. (full ~= "" and (" · " .. full) or "")
                    else
                        local f = fit(full, f3s, room3)
                        l3_cut = f ~= full
                        line3 = esc(f)
                        l3_full = full
                    end
                end
                local cut = fit(e.name, nfs, room) ~= tostring(e.name or "") or (e.hint and fit(e.hint, hfs, room) ~= e.hint) or l3_cut
                local rline = (hov and person_mode) and ratings_line(e) or nil
                if hov and (cut or rline) then
                    -- hovered and something is cut short: the card grows and shows everything in full (drawn last)
                    tip = { cx = cx, y = ty, x1 = hx1, x2 = hx2, y2 = hy2, name = e.name, hint = e.hint, nfs = nfs, hfs = hfs, room = room, e = e, f3s = f3s, kc = kc }
                    tip.nl = wrap_text(e.name, nfs, room, 3)
                    tip.hl = e.hint and wrap_text(e.hint, hfs, room, 3) or {}
                    tip.l3 = l3_full and wrap_text(l3_full, f3s, room, 3) or {}
                    tip.rline = rline
                    tip.bottom = math.max(hy2, ty + #tip.nl * nfs * 1.12 + 2 * k + #tip.hl * hfs * 1.22 + #tip.l3 * f3s * 1.3
                        + (rline and f3s * 1.7 or 0) + 16 * k)
                    line3 = nil
                else
                    add(string.format("{\\an8\\pos(%d,%d)\\fn%s\\fs%d\\b1\\bord0\\shad0\\1c&HFFFFFF&}%s",
                        cx, ty, font, nfs, esc(fit(e.name, nfs, room))))
                    if e.hint then
                        add(string.format("{\\an8\\pos(%d,%d)\\fn%s\\fs%d\\b0\\bord0\\shad0\\1c&HFFFFFF&\\1a&H78&}%s",
                            cx, ty + math.floor(fs * 1.15 * gap), font, hfs, esc(fit(e.hint, hfs, room))))
                    end
                end
                if line3 then
                    -- (clipped to the card as a last safety net)
                    add(string.format("{\\an8\\pos(%d,%d)\\clip(%d,0,%d,%d)\\fn%s\\fs%d\\b0\\bord0\\shad0\\1c&HFFFFFF&\\1a&HA0&}%s",
                        cx, ty + math.floor(fs * (e.hint and 2.15 or 1.15) * gap), math.floor(hx1 + 4 * k), math.floor(hx2 - 4 * k), H,
                        font, f3s, line3))
                end
                if clickable then P.hits[#P.hits + 1] = { x1 = hx1, y1 = hy1, x2 = hx2, y2 = hy2, e = e } end
            end
        end
        y = y + r.h
    end
    if tip then
        -- the hovered card grows downwards to show the whole name / role (wrapped, no bubble)
        local nl, hl = tip.nl, tip.hl
        local lh_n, lh_h = tip.nfs * 1.12, tip.hfs * 1.22
        local bottom = tip.bottom
        add(string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\1a&H00&\\p1}%s{\\p0}", HOV_BG,
            rrect(tip.x1, tip.y - 10 * k, tip.x2, bottom, math.floor(18 * k))))
        local yy = tip.y
        for _, l in ipairs(nl) do
            add(string.format("{\\an8\\pos(%d,%d)\\fn%s\\fs%d\\b1\\bord0\\shad0\\1c&HFFFFFF&}%s", tip.cx, math.floor(yy), font, tip.nfs, esc(l)))
            yy = yy + lh_n
        end
        yy = yy + 2 * k
        for _, l in ipairs(hl) do
            add(string.format("{\\an8\\pos(%d,%d)\\fn%s\\fs%d\\b0\\bord0\\shad0\\1c&HFFFFFF&\\1a&H60&}%s", tip.cx, math.floor(yy), font, tip.hfs, esc(l)))
            yy = yy + lh_h
        end
        yy = yy + 3 * k
        for i, l in ipairs(tip.l3 or {}) do
            local t = esc(l)
            -- the MOVIE / TV tag keeps its colour
            if i == 1 and tip.kc then
                t = t:gsub("^(%u+)", "{\\b1\\1a&H00&\\1c&H" .. tip.kc .. "&}%1{\\b0\\1c&HFFFFFF&\\1a&HA0&}", 1)
            end
            add(string.format("{\\an8\\pos(%d,%d)\\fn%s\\fs%d\\b0\\bord0\\shad0\\1c&HFFFFFF&\\1a&HA0&}%s",
                tip.cx, math.floor(yy), font, tip.f3s, t))
            yy = yy + tip.f3s * 1.3
        end
        if type(tip.rline) == "string" then
            add(string.format("{\\an8\\pos(%d,%d)\\fn%s\\fs%d\\bord0\\shad0}%s", tip.cx, math.floor(yy + 5 * k), font, tip.f3s, tip.rline))
        elseif type(tip.rline) == "table" then
            -- icon + value, chips side by side, centred
            local fsz = tip.f3s * 1.05
            local isz = fsz * 1.05
            local gap_i, gap_c = 6 * k, 18 * k
            local total = 0
            local has_logo = utils.file_info(IMDB_ICON) ~= nil
            for i, c in ipairs(tip.rline) do
                c.w = text_w(c.text, fsz)
                c.isz = (c.icon == "star" and has_logo) and math.floor(fsz * 1.45) or isz
                total = total + c.isz + gap_i + c.w + (i > 1 and gap_c or 0)
            end
            local x = tip.cx - total / 2
            local cy = yy + 5 * k + fsz * 0.62
            for i, c in ipairs(tip.rline) do
                if i > 1 then x = x + gap_c end
                local ix = x + c.isz / 2
                if c.icon == "star" and has_logo then
                    -- the IMDb badge picture (a picture, so it's drawn on top like the posters)
                    local args = { "overlay-add", 41, math.floor(x), math.floor(cy - c.isz / 2), IMDB_ICON, 0, "bgra", 96, 96, 384, c.isz, c.isz }
                    local sig = table.concat(args, "|", 3)
                    if P.ov[41] ~= sig then mp.command_native(args) P.ov[41] = sig end
                    keep[41] = true
                elseif c.icon == "star" then
                    add(string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H18C5F5&\\1a&H%s&\\p1}%s{\\p0}", c.dim and "80" or "00", icon_star(ix, cy, isz)))
                else
                    local body, leaves = icon_tomato(ix, cy, isz, rrect)
                    add(string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H2A3CE8&\\1a&H%s&\\p1}%s{\\p0}", c.dim and "90" or "00", body))
                    add(string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H3FA83A&\\1a&H%s&\\p1}%s{\\p0}", c.dim and "90" or "00", leaves))
                end
                x = x + c.isz + gap_i
                add(string.format("{\\an4\\pos(%d,%d)\\fn%s\\fs%d\\b1\\bord0\\shad0\\1c&HFFFFFF&\\1a&H%s&}%s",
                    math.floor(x), math.floor(cy), font, math.floor(fsz), c.dim and "90" or "10", esc(c.text)))
                x = x + c.w
            end
        end
    end
    if person_mode and P.person.list and P.person.list.ranking and P.sort == "popular" then
        add(string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs%d\\bord0\\shad0\\1c&HFFFFFF&\\1a&H80&}Ranking by the size of their roles…",
            math.floor((x1 + x2) / 2), math.floor((view_top + y2) / 2), font, fs))
    elseif person_mode and P.person.list and #entries == 0 and P.query == "" then
        add(string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs%d\\bord0\\shad0\\1c&HFFFFFF&\\1a&H80&}Nothing else listed", (x1 + x2) / 2, (view_top + y2) / 2, font, fs))
    end
    P.sb = nil
    if P.max_scroll > 0 then
        -- scrollbar: drag the thumb or click the track
        local frac = P.scroll / P.max_scroll
        local bx = x2 - math.floor(14 * k)
        local th = math.max(math.floor(50 * k), math.floor(view_h * view_h / math.max(total, 1)))
        local by = view_top + math.floor((view_h - th) * frac)
        local hot = P.sb_drag or (P.hover == "scrollbar")
        local wdt = hot and 5 or 3.5
        add(string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&HFFFFFF&\\1a&HEC&\\p1}%s{\\p0}", rrect(bx - wdt * k, view_top, bx + wdt * k, view_top + view_h, wdt * k)))
        add(string.format("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\1a&H%s&\\p1}%s{\\p0}", hot and ACC or "FFFFFF", hot and "10" or "90",
            rrect(bx - wdt * k, by, bx + wdt * k, by + th, wdt * k)))
        P.sb = { top = view_top, h = view_h, th = th, max = P.max_scroll }
        P.hits[#P.hits + 1] = { x1 = bx - 16 * k, y1 = view_top, x2 = x2, y2 = view_top + view_h, action = "scrollbar" }
    end
    clear_ov(keep)
    panel.data = table.concat(out, "\n")
    panel:update()
end

local close_panel, show_cast, open_person
local function hit_at(m)
    if not m then return nil end
    for _, h in ipairs(P.hits) do
        if m.x >= h.x1 and m.x <= h.x2 and m.y >= h.y1 and m.y <= h.y2 then return h end
    end
end
local function open_url(url)
    mp.command_native_async({ name = "subprocess", args = { "explorer.exe", url }, playback_only = false }, function() end)
end
local function bind_panel(on)
    local names = { "cast-wu", "cast-wd", "cast-click", "cast-dbl", "cast-esc", "cast-bs", "cast-up", "cast-down", "cast-pgup", "cast-pgdn", "cast-type", "cast-cbs", "cast-sela", "cast-paste" }
    if not on then
        for _, n in ipairs(names) do mp.remove_key_binding(n) end
        mp.commandv("disable-section", "cast-wheel")
        -- give uosc its bar back
        mp.commandv("script-message-to", "uosc", "disable-elements", mp.get_script_name(), "")
        return
    end
    -- uosc's bar takes the mouse wheel for itself, so hide it while the panel is open
    mp.commandv("script-message-to", "uosc", "disable-elements", mp.get_script_name(), "timeline,controls,volume,top_bar,skip_button")
    local function sc(d) return function() wheel_log(d) P.scroll = P.scroll + d panel_render() end end
    local function back()
        if P.mode == "person" then P.mode, P.scroll, P.hover, P.query = "cast", P.cast_scroll or 0, nil, "" panel_render() else close_panel() end
    end
    -- the wheel goes in its own input section; re-enabling it puts it back on top of uosc's
    -- (the section calls named bindings, which get the wheel's size: touchpads send many small steps)
    mp.commandv("define-section", "cast-wheel", "WHEEL_UP script-binding trakt/cast-wheel-up\nWHEEL_DOWN script-binding trakt/cast-wheel-down", "force")
    mp.commandv("enable-section", "cast-wheel")
    mp.add_timeout(0.25, function()
        if P.open then mp.commandv("disable-section", "cast-wheel") mp.commandv("enable-section", "cast-wheel") end
    end)
    mp.add_forced_key_binding("UP", "cast-up", sc(-1), { repeatable = true })
    mp.add_forced_key_binding("DOWN", "cast-down", sc(1), { repeatable = true })
    mp.add_forced_key_binding("PGUP", "cast-pgup", sc(-3))
    mp.add_forced_key_binding("PGDWN", "cast-pgdn", sc(3))
    local function changed() P.scroll = 0 P.blink_on = true panel_render() end
    -- Esc: clear the search, then go back to the cast, then close
    mp.add_forced_key_binding("ESC", "cast-esc", function()
        if P.query ~= "" then P.query = "" P.sel = false changed()
        elseif P.mode == "person" then back()
        else close_panel() end
    end)
    -- Backspace only ever edits the search
    mp.add_forced_key_binding("BS", "cast-bs", function()
        if P.sel then P.query = "" P.sel = false
        else P.query = P.query:gsub("[%z\1-\127\194-\244][\128-\191]*$", "") end
        changed()
    end, { repeatable = true })
    mp.add_forced_key_binding("ctrl+BS", "cast-cbs", function()
        if P.sel then P.query = "" P.sel = false else P.query = P.query:gsub("%s*[^%s]*$", "") end
        changed()
    end, { repeatable = true })
    mp.add_forced_key_binding("ctrl+a", "cast-sela", function() if P.query ~= "" then P.sel = true panel_render() end end)
    mp.add_forced_key_binding("ctrl+v", "cast-paste", function()
        local t = mp.get_property("clipboard/text") or ""
        t = t:gsub("[\r\n\t]+", " "):gsub("^%s+", ""):gsub("%s+$", "")
        if t == "" then return end
        if P.sel then P.query = "" P.sel = false end
        P.query = (P.query .. t):sub(1, 80)
        changed()
    end)
    mp.add_forced_key_binding("ANY_UNICODE", "cast-type", function(t)
        if t.event ~= "down" and t.event ~= "repeat" and t.event ~= "press" then return end
        local ch = t.key_text
        if not ch or ch == "" or ch:byte() < 32 then return end
        if P.sel then P.query = "" P.sel = false end
        if P.query == "" and ch == " " then return end
        P.query = P.query .. ch
        P.scroll = 0
        P.blink_on = true
        panel_render()
    end, { complex = true, repeatable = true })
    mp.add_forced_key_binding("MBTN_LEFT_DBL", "cast-dbl", function() end)
    mp.add_forced_key_binding("MBTN_LEFT", "cast-click", function(ev)
        if ev.event == "up" then
            if P.sb_drag then P.sb_drag = nil panel_render() end
            return
        end
        if ev.event ~= "down" and ev.event ~= "press" then return end
        local m = mp.get_property_native("mouse-pos")
        local h = hit_at(m)
        if not h then return end
        local a = h.action or ""
        if a == "scrollbar" and P.sb then
            local sb = P.sb
            local my = m.y
            local thumb_y = sb.top + (sb.h - sb.th) * (P.scroll / sb.max)
            -- grab the thumb where you clicked it, or jump so the thumb centres on the click
            P.sb_drag = { off = (my >= thumb_y and my <= thumb_y + sb.th) and (my - thumb_y) or sb.th / 2 }
            scroll_to_mouse(my)
            return
        end
        if a == "back" then back()
        elseif a:match("^sort:") then P.sort = a:sub(6) P.scroll = 0 save_view() panel_render()
        elseif a:match("^filter:") then P.filter = a:sub(8) P.scroll = 0 save_view() panel_render()
        elseif a == "imdb" then open_url("https://www.imdb.com/name/" .. P.person.imdb .. "/")
        elseif h.e and P.mode == "person" then open_url("https://www.imdb.com/title/" .. h.e.imdb .. "/")
        elseif h.e then open_person(h.e) end
    end, { complex = true })
end
-- the blinking text cursor in the search box
P.blink_on = true
local blink_timer = mp.add_periodic_timer(0.55, function()
    if not P.open then return end
    P.blink_on = not P.blink_on
    panel_render()
end)
blink_timer:kill()
close_panel = function()
    if not P.open then return end
    blink_timer:kill()
    P.open = false
    bind_panel(false)
    panel_render()
end
show_cast = function(path)
    if not cast_cache[path] then return end
    mp.commandv("script-message-to", "quickpanel", "close-panel")
    mp.commandv("script-message-to", "uosc", "close-menu")
    if P.path ~= path then P.scroll = 0 end
    if P.mode == "person" then P.scroll = P.cast_scroll or 0 end
    P.open, P.path, P.hover, P.mode, P.query, P.sel = true, path, nil, "cast", "", false
    bind_panel(true)
    P.blink_on = true
    blink_timer:kill()
    blink_timer:resume()
    panel_render()
end
function scroll_to_mouse(my)
    local sb = P.sb
    if not sb or not P.sb_drag then return end
    local frac = (my - P.sb_drag.off - sb.top) / math.max(1, sb.h - sb.th)
    P.scroll = math.floor(math.max(0, math.min(1, frac)) * sb.max + 0.5)
    panel_render()
end
-- wheel / touchpad: small touchpad steps add up to one row; at most one row every 70 ms so a quick
-- swipe doesn't fly to the bottom (a normal mouse wheel notch = one row)
local wheel_acc, wheel_last = 0, 0
local function on_wheel(dir, t)
    if not P.open then return end
    if t and t.event == "up" then return end
    local scale = (t and tonumber(t.scale)) or 1
    if scale <= 0 then scale = 1 end
    if (wheel_acc > 0 and dir < 0) or (wheel_acc < 0 and dir > 0) then wheel_acc = 0 end -- changed direction
    wheel_acc = wheel_acc + dir * math.min(scale, 1)
    local now = mp.get_time()
    if math.abs(wheel_acc) >= 1 and now - wheel_last >= 0.07 then
        local step = wheel_acc > 0 and 1 or -1
        wheel_acc = 0
        wheel_last = now
        P.scroll = P.scroll + step
        panel_render()
    elseif math.abs(wheel_acc) >= 1 then
        wheel_acc = wheel_acc > 0 and 1 or -1 -- too soon: don't pile up
    end
end
mp.add_key_binding(nil, "cast-wheel-up", function(t) on_wheel(-1, t) end, { complex = true })
mp.add_key_binding(nil, "cast-wheel-down", function(t) on_wheel(1, t) end, { complex = true })
-- (temporary) note when the wheel reaches the panel, to find out what's eating it
local wheel_logged = 0
function wheel_log(d)
    if wheel_logged >= 10 then return end
    wheel_logged = wheel_logged + 1
    local f = io.open(mp.command_native({ "expand-path", "~~/trakt-debug.txt" }), "a")
    if f then f:write(os.date("%H:%M:%S "), "cast wheel ", d, " scroll=", P.scroll, " max=", P.max_scroll, "\n") f:close() end
end
local rebind_timer
mp.observe_property("mouse-pos", "native", function(_, m)
    if not P.open then return end
    if P.sb_drag and m then scroll_to_mouse(m.y) return end
    if rebind_timer then rebind_timer:kill() end
    rebind_timer = mp.add_timeout(0.08, function()
        if not P.open then return end
        mp.commandv("disable-section", "cast-wheel")
        mp.commandv("enable-section", "cast-wheel")
    end)
    local h = hit_at(m)
    local v = h and (h.e or h.action) or nil
    if v ~= P.hover then P.hover = v panel_render() end
end)
mp.observe_property("osd-dimensions", "native", function() if P.open then panel_render() end end)
mp.register_event("end-file", function() close_panel() end)

local function build_cast(target, heading, path)
    local entries = {}
    local function add_list(list, guest)
        for _, p in ipairs(list or {}) do
            local hint = role(p)
            if not guest and p.episode_count and p.episode_count > 0 then
                hint = (hint and (hint .. "  ·  ") or "") .. plural(p.episode_count, "ep")
            end
            entries[#entries + 1] = entry(p, hint)
            if #entries >= 120 then break end
        end
    end
    local function finish(main, guests, crew)
        if main and #main > 0 then
            add_list(main)
        end
        if guests and #guests > 0 then
            entries[#entries + 1] = { section = "Guest Stars" }
            add_list(guests, true)
        end
        local seen, key = {}, {}
        for _, dep in ipairs({ "directing", "writing", "created by" }) do
            for _, p in ipairs((crew or {})[dep] or {}) do
                local job = (p.jobs and p.jobs[1]) or p.job or dep
                local nm = p.person and p.person.name
                if nm and not seen[nm] and (job == "Director" or job == "Writer" or job == "Screenplay" or dep == "created by") then
                    seen[nm] = true
                    key[#key + 1] = entry(p, dep == "created by" and "Creator" or job)
                end
                if #key >= 6 then break end
            end
        end
        if #key > 0 then
            entries[#entries + 1] = { section = "Crew" }
            for _, it in ipairs(key) do entries[#entries + 1] = it end
        end
        if #entries == 0 then note("no cast listed for " .. heading, 3) return end
        cast_cache[path] = { heading = heading, entries = entries }
        if mp.get_property("path") == path then mp.osd_message("", 0) show_cast(path) end
    end
    local X = "?extended=images"
    if target.movie then
        http("GET", "/movies/" .. target.movie.ids.trakt .. "/people" .. X, nil, function(code, r)
            if code ~= 200 or type(r) ~= "table" then note("couldn't load the cast", 3) return end
            finish(r.cast, nil, r.crew)
        end)
    elseif target.episode then
        local sid = target.show.ids.trakt
        http("GET", "/shows/" .. sid .. "/people" .. X, nil, function(c1, show)
            local ep = target.episode
            http("GET", string.format("/shows/%s/seasons/%d/episodes/%d/people%s", sid, ep.season, ep.number, X), nil, function(c2, epp)
                if c1 ~= 200 and c2 ~= 200 then note("couldn't load the cast", 3) return end
                local main = c1 == 200 and type(show) == "table" and show.cast or (c2 == 200 and type(epp) == "table" and epp.cast) or {}
                local guests = c2 == 200 and type(epp) == "table" and epp.guest_stars or nil
                local crew = (c2 == 200 and type(epp) == "table" and epp.crew) or (type(show) == "table" and show.crew) or nil
                if crew and type(show) == "table" and show.crew and show.crew["created by"] then crew["created by"] = show.crew["created by"] end
                finish(main, guests, crew)
            end)
        end)
    else
        http("GET", "/shows/" .. target.show.ids.trakt .. "/people" .. X, nil, function(code, r)
            if code ~= 200 or type(r) ~= "table" then note("couldn't load the cast", 3) return end
            finish(r.cast, nil, r.crew)
        end)
    end
end

local function cast()
    if P.open then close_panel() return end
    if o.client_id == "" then note("not set up yet - add a free Trakt app key (see EXTRAS.md)", 5) return end
    local path = mp.get_property("path") or ""
    if cast_cache[path] then show_cast(path) return end
    if cur and cur_label then
        mp.osd_message("Loading cast…", 5)
        build_cast(cur, cur_label, path)
        return
    end
    local item, label = identify()
    if not item then note("can't tell what this is from the file name", 3) return end
    mp.osd_message("Loading cast…", 5)
    resolve(item, label, function(hit)
        if not hit then note("couldn't find " .. label .. " on Trakt", 3) return end
        if item.movie then
            build_cast({ movie = { ids = hit.ids } }, hit.title .. " (" .. (hit.year or "?") .. ")", path)
        elseif item.episode then
            build_cast({ show = { ids = hit.ids }, episode = item.episode },
                string.format("%s S%02dE%02d", hit.title, item.episode.season, item.episode.number), path)
        else
            build_cast({ show = { ids = hit.ids } }, hit.title, path)
        end
    end)
end
mp.add_key_binding(nil, "cast", cast)

-- an actor's other movies and shows, newest first (posters)
local person_cache = {}
open_person = function(e)
    if not e.id or e.id == "" then return end
    P.cast_scroll = P.scroll
    P.mode, P.scroll, P.hover, P.query, P.sel = "person", 0, nil, "", false
    P.person = { name = e.name, imdb = e.imdb, img = e.img, id = e.id, list = person_cache[e.id] }
    panel_render()
    if person_cache[e.id] then prefetch_ratings(person_view(person_cache[e.id])) return end
    local path = mp.get_property("path") or ""
    local here = cast_cache[path] and cast_cache[path].heading or ""
    local here_title = here:gsub("%s+S%d+E%d+$", ""):gsub("%s+%(%d+%)$", ""):lower()
    local id = e.id
    http("GET", "/people/" .. id .. "/movies?extended=full,images", nil, function(c1, movies)
        http("GET", "/people/" .. id .. "/shows?extended=full,images", nil, function(c2, shows)
            local list = {}
            for _, m in ipairs((c1 == 200 and type(movies) == "table" and movies.cast) or {}) do
                local mv = m.movie
                if mv then list[#list + 1] = { acting = true, name = mv.title, year = mv.year, role = role(m), kind = "movie", tid = mv.ids and mv.ids.trakt,
                    votes = tonumber(mv.votes) or 0, rating = tonumber(mv.rating) or 0,
                    img = pick_image(mv, "poster"), imdb = mv.ids and mv.ids.imdb or "" } end
            end
            for _, s in ipairs((c2 == 200 and type(shows) == "table" and shows.cast) or {}) do
                local r = role(s)
                local self = r and (r:lower():match("^self") or r:lower():match("^himself") or r:lower():match("^herself"))
                local sh = s.show
                if sh and not self then
                    list[#list + 1] = { acting = true, tid = sh.ids and sh.ids.trakt, name = sh.title, year = sh.year, role = r, kind = "show", eps = s.episode_count,
                        votes = tonumber(sh.votes) or 0, rating = tonumber(sh.rating) or 0, aired = tonumber(sh.aired_episodes),
                        img = pick_image(sh, "poster"), imdb = sh.ids and sh.ids.imdb or "" }
                end
            end
            -- writer / director / creator / producer credits: added to the same title, or as their own
            local by_id = {}
            for _, it in ipairs(list) do by_id[it.kind .. ":" .. tostring(it.tid)] = it end
            local DEPT = { directing = { 1.0, "Director" }, writing = { 0.85, "Writer" }, ["created by"] = { 1.0, "Creator" },
                production = { 0.35, "Producer" } }
            local function add_crew(crew, kind)
                if type(crew) ~= "table" then return end
                for dept, entries in pairs(crew) do
                    local d = DEPT[dept]
                    if d and type(entries) == "table" then
                        for _, c in ipairs(entries) do
                            local t = c[kind]
                            local jobs = c.jobs or (c.job and { c.job }) or {}
                            local rank, job = d[1], d[2]
                            if dept == "production" then
                                local j = (jobs[1] or ""):lower()
                                if j:match("executive") then rank = 0.2 elseif not j:match("^producer") then rank = 0.15 end
                            end
                            if dept == "directing" and (jobs[1] or ""):lower() ~= "director" then rank = 0.2 end
                            if t and t.ids then
                                local key = kind .. ":" .. tostring(t.ids.trakt)
                                local it = by_id[key]
                                if not it then
                                    it = { acting = false, tid = t.ids.trakt, name = t.title, year = t.year, kind = kind,
                                        votes = tonumber(t.votes) or 0, rating = tonumber(t.rating) or 0, aired = tonumber(t.aired_episodes),
                                        img = pick_image(t, "poster"), imdb = t.ids.imdb or "" }
                                    by_id[key] = it
                                    list[#list + 1] = it
                                end
                                if rank > (it.crew_rank or 0) then it.crew_rank, it.crew_job = rank, job end
                            end
                        end
                    end
                end
            end
            add_crew(c1 == 200 and type(movies) == "table" and movies.crew, "movie")
            add_crew(c2 == 200 and type(shows) == "table" and shows.crew, "show")
            table.sort(list, function(a, b)
                if (a.year or 0) ~= (b.year or 0) then return (a.year or 0) > (b.year or 0) end
                return (a.name or "") < (b.name or "")
            end)
            for _, it in ipairs(list) do
                it.hint = it.acting and it.role or it.crew_job
                make_hint2(it)
                it.now = (it.name or ""):lower() == here_title
            end
            person_cache[id] = list
            if P.person and P.person.id == id then P.person.list = list panel_render() end
            -- then look up their billing in their best-known movies (most voted first), a few at a time,
            -- and re-rank as the answers come in
            -- (saved to disk, so an actor you've opened before is ranked instantly; the first time the
            -- grid waits for it instead of shuffling around)
            local movies = {}
            for _, it in ipairs(list) do if it.kind == "movie" and it.tid and it.acting then movies[#movies + 1] = it end end
            table.sort(movies, function(a, b) return (a.votes or 0) > (b.votes or 0) end)
            local queue, running = {}, 0
            for i = 1, math.min(#movies, 40) do
                local it = movies[i]
                local b = billing_db[id .. "|" .. tostring(it.tid)]
                if b then it.billing = b it.known = nil make_hint2(it)
                else queue[#queue + 1] = it end
            end
            -- start the posters downloading while it ranks
            local byv = {}
            for _, it in ipairs(list) do byv[#byv + 1] = it end
            table.sort(byv, function(a, b) return (a.votes or 0) > (b.votes or 0) end)
            for i = 1, math.min(#byv, 24) do av_ready(byv[i].img, "poster") end
            local finished = false
            local function finish()
                if finished then return end
                finished = true
                list.ranking = nil
                save_billing()
                prefetch_ratings(person_view(list))
                if P.open and P.person and P.person.id == id then panel_render() end
            end
            if #queue == 0 then finish() return end
            list.ranking = true
            if P.open and P.person and P.person.id == id then panel_render() end
            mp.add_timeout(6, finish) -- never wait longer than this
            local left = #queue
            local function redraw() end
            local function pump()
                while running < 8 and #queue > 0 do
                    local it = table.remove(queue, 1)
                    running = running + 1
                    http("GET", "/movies/" .. it.tid .. "/people", nil, function(c, r)
                        running = running - 1
                        if c == 200 and type(r) == "table" and type(r.cast) == "table" then
                            local pos = nil
                            for i, p in ipairs(r.cast) do
                                local ids = p.person and p.person.ids or {}
                                if tostring(ids.slug) == id or tostring(ids.trakt) == id then pos = i - 1 break end
                            end
                            billing_db[id .. "|" .. tostring(it.tid)] = pos or #r.cast
                            -- late answers (after the time limit) only go to the saved list, so nothing jumps
                            if not finished then
                                it.billing = pos or #r.cast
                                it.known = nil
                                make_hint2(it)
                            end
                        end
                        left = left - 1
                        if left <= 0 then if finished then save_billing() else finish() end end
                        pump()
                    end)
                end
            end
            pump()
        end)
    end)
end
mp.register_script_message("cast-back", function() show_cast(mp.get_property("path") or "") end)
