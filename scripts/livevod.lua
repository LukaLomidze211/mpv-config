-- Rewind a Twitch live stream like YouTube live: the "Rewind" button on a live stream opens the
-- broadcast's own VOD (the one being recorded right now) in the same window, at about the moment
-- you were watching. There the whole broadcast can be scrubbed (previews, chat replay work as on
-- any VOD). The "Live" button on that VOD goes back to the live stream.
--
-- A VOD that is still recording has a growing playlist that mpv would treat as live (no seeking),
-- so it is opened from a snapshot of that playlist marked as finished; near its end the snapshot
-- is refreshed at the same moment, so it keeps playing on into the newest part.
local mp = require "mp"
local utils = require "mp.utils"
do local m = require "mp.utils" local fj = m.format_json m.format_json = function(v) return (fj(v)) end end -- (one result on every mpv version)

local CURL = "C:\\Windows\\System32\\curl.exe"
-- Streamlink: its usual install places, else whatever "streamlink" is on PATH
local function find_streamlink()
    local u = require "mp.utils"
    for _, p in ipairs({ (os.getenv("LOCALAPPDATA") or "") .. "\\Programs\\Streamlink\\bin\\streamlink.exe",
        (os.getenv("ProgramFiles") or "C:\\Program Files") .. "\\Streamlink\\bin\\streamlink.exe" }) do
        if u.file_info(p) then return p end
    end
    return "streamlink"
end
local STREAMLINK = find_streamlink()
local CID = "kimne78kx3ncx6brgo4mv6wki5h1ko"
local SNAP = (os.getenv("TEMP") or "C:\\Windows\\Temp") .. "\\mpv-livevod.m3u8"

local live_login, live_vod = nil, nil -- on a live stream: channel + id of the VOD being recorded
local rec = {}                        -- VOD id -> channel login, for VODs that are still recording
local cur_rec = nil                   -- the playing VOD is still recording: its channel
local last_refresh = 0
local titles = {} -- channel -> its live title ("Name  ·  Game  ·  Title")

local function flag(name, v) mp.set_property_native("user-data/" .. name, v) end
flag("live-vod", false)
flag("vod-live", false)
flag("twitch-vod", false)

local function gql(query, cb)
    local body = utils.format_json({ query = query })
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { CURL, "-s", "-m", "8", "-H", "Client-Id: " .. CID, "-H", "Content-Type: application/json",
            "--data-binary", body, "https://gql.twitch.tv/gql" } },
        function(ok, res)
            local data = ok and res and res.stdout and utils.parse_json(res.stdout)
            cb(type(data) == "table" and type(data.data) == "table" and data.data or nil)
        end)
end

local function vod_id(path) return (path or ""):match("twitch%.tv/videos/(%d+)") end

local function check()
    live_login, live_vod, cur_rec = nil, nil, nil
    flag("live-vod", false)
    flag("vod-live", false)
    local path = mp.get_property("path", "")
    flag("twitch-vod", vod_id(path) ~= nil)
    if path == "-" then
        local author = (mp.get_property("media-title") or ""):match("^(.-)%s+·%s")
        local login = author and author:lower():gsub("%s+", "")
        if not login or not login:match("^[%w_]+$") then return end
        gql('{u:user(login:"' .. login .. '"){stream{archiveVideo{id}} videos(first:1,type:ARCHIVE,sort:TIME){edges{node{id status}}}}}', function(d)
            local u = d and d.u
            if type(u) ~= "table" or mp.get_property("path", "") ~= "-" then return end
            local id = type(u.stream) == "table" and type(u.stream.archiveVideo) == "table" and u.stream.archiveVideo.id
            if not id then
                local e = type(u.videos) == "table" and type(u.videos.edges) == "table" and u.videos.edges[1]
                local n = type(e) == "table" and e.node
                if type(n) == "table" and n.status == "RECORDING" then id = n.id end
            end
            if not id then return end -- the channel doesn't keep VODs
            live_login, live_vod = login, tostring(id)
            titles[login] = mp.get_property("media-title")
            rec[live_vod] = login
            flag("live-vod", true)
        end)
        return
    end
    local id = vod_id(path)
    if not id then return end
    if rec[id] then cur_rec = rec[id] flag("vod-live", true) end -- known right away (opened with Rewind)
    gql('{v:video(id:"' .. id .. '"){status owner{login}}}', function(d)
        local v = d and d.v
        if type(v) ~= "table" or vod_id(mp.get_property("path", "")) ~= id then return end
        if v.status == "RECORDING" and type(v.owner) == "table" and v.owner.login then
            rec[id] = v.owner.login
            cur_rec = v.owner.login
            flag("vod-live", true)
        end
    end)
end
mp.register_event("file-loaded", check)
mp.register_event("end-file", function()
    flag("live-vod", false)
    flag("vod-live", false)
end)

-- the playlist of a VOD that's still recording -> a finished snapshot in a local file
mp.add_hook("on_load", 60, function()
    local id = vod_id(mp.get_property("path", ""))
    if not id or not rec[id] then return end
    local url = mp.get_property("stream-open-filename", "")
    -- yt-dlp's answer (all qualities in one edl://): take the best (Source) playlist from it
    if url:match("^edl://") then url = url:match("(https?://[^,;]-/chunked/[^,;]-%.m3u8)") or url:match("(https?://[^,;]-%.m3u8)") or url end
    if not url:match("^https?://") or url:match("twitch%.tv/videos") then
        local r = mp.command_native({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
            args = { "yt-dlp", "--no-warnings", "-g", "-f", "best[height<=?1080]/best", "https://www.twitch.tv/videos/" .. id } })
        url = r and r.stdout and r.stdout:match("(https?://%S+)") or nil
        if not url then return end
    end
    local r = mp.command_native({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
        args = { CURL, "-s", "-L", "-m", "10", url } })
    local text = r and r.status == 0 and r.stdout or ""
    if not text:match("#EXTM3U") or not text:match("#EXTINF") then return end
    if text:match("#EXT%-X%-STREAM%-INF") then return end -- a master playlist: leave it to mpv
    local base = url:gsub("[?#].*$", ""):match("^(.*/)")
    local out = {}
    for line in text:gmatch("[^\r\n]+") do
        if line:match("^#EXT%-X%-ENDLIST") or line:match("^#EXT%-X%-PLAYLIST%-TYPE") then
            -- dropped (added back below)
        elseif line:match("^#") then
            out[#out + 1] = line:gsub('URI="([^"]+)"', function(u)
                return 'URI="' .. (u:match("^https?://") and u or base .. u) .. '"'
            end)
        else
            out[#out + 1] = line:match("^https?://") and line or base .. line
        end
    end
    table.insert(out, 2, "#EXT-X-PLAYLIST-TYPE:VOD")
    out[#out + 1] = "#EXT-X-ENDLIST"
    local f = io.open(SNAP, "w")
    if not f then return end
    f:write(table.concat(out, "\n"), "\n")
    f:close()
    mp.set_property("stream-open-filename", SNAP)
    -- the local playlist points at Twitch's servers: allow those
    -- open it as a video straight away (not as a playlist, which would replace the VOD's address)
    mp.set_property("file-local-options/demuxer", "lavf")
    mp.set_property("file-local-options/demuxer-lavf-format", "hls")
    mp.set_property("file-local-options/load-unsafe-playlists", "no")
    mp.set_property_native("file-local-options/demuxer-lavf-o",
        { protocol_whitelist = "file,http,https,tcp,tls,crypto,data", allowed_extensions = "ALL" })
end)

-- near the end of the snapshot: take a fresh one at the same moment
mp.observe_property("time-pos", "number", function(_, pos)
    if not cur_rec or not pos then return end
    local dur = mp.get_property_number("duration")
    if not dur or pos < dur - 6 then return end
    if mp.get_time() - last_refresh < 20 then return end
    last_refresh = mp.get_time()
    mp.commandv("loadfile", mp.get_property("path"), "replace", "-1", "start=" .. math.max(0, pos - 1))
end)

-- Rewind (on a live stream): the recording VOD, about where you are
mp.add_key_binding(nil, "rewind", function()
    if not live_vod then mp.osd_message("This channel doesn't keep past broadcasts", 3) return end
    local behind = mp.get_property_native("user-data/live-behind") or 0
    rec[live_vod] = live_login
    mp.osd_message("Opening the whole broadcast…", 3)
    mp.commandv("loadfile", "https://www.twitch.tv/videos/" .. live_vod, "replace", "-1",
        "start=-" .. string.format("%d", math.floor(behind + 20)))
end)

-- Live (on the recording VOD): back to the live stream in this same window. Streamlink serves the
-- stream on a local port; the VOD keeps playing until it's ready, then the window switches over.
-- The file is opened as "-" (like a normal Streamlink stream, so chat, the live bar etc. all work)
-- and the hook below points it at the local port.
local PORT = 53117
local SLLOG = mp.command_native({ "expand-path", "~~/livevod-streamlink.txt" }):gsub("/", "\\")
local live_title = nil
local live_url = nil      -- set while switching: the local Streamlink address
local served = false      -- this window plays from our own Streamlink server
local switching = false

mp.observe_property("media-title", "string", function(_, t)
    if mp.get_property("path", "") == "-" and t and live_login then titles[live_login] = t end
end)

local function kill_server()
    mp.command_native_async({ name = "subprocess", playback_only = false, detach = true,
        args = { "powershell", "-NoProfile", "-WindowStyle", "Hidden", "-Command",
            "Get-CimInstance Win32_Process -Filter \"Name like 'streamlink%'\" | ? { $_.CommandLine -match 'external-http-port " .. PORT .. "' } | % { taskkill /F /T /PID $_.ProcessId }" } },
        function() end)
end

mp.add_hook("on_load", 5, function()
    if mp.get_property("path", "") == "-" and live_url then
        mp.set_property("stream-open-filename", live_url)
        if live_title then mp.set_property("file-local-options/force-media-title", live_title) end
        live_url, live_title = nil, nil
        served = true
    end
end)
mp.register_event("end-file", function()
    if served then served = false kill_server() end
end)
mp.register_event("shutdown", function() if served then kill_server() end end)

mp.add_key_binding(nil, "live", function()
    local login = cur_rec
    if not login or switching then return end
    switching = true
    mp.osd_message("Going live…", 30)
    mp.add_timeout(0.1, function()
        -- one PowerShell: first close an old server of ours, then start the new one (two separate
        -- commands raced: the slow "close" could kill the server that had just started)
        local ps = "Get-CimInstance Win32_Process -Filter \"Name like 'streamlink%'\" | ? { $_.CommandLine -match 'external-http-port " .. PORT .. "' } | % { taskkill /F /T /PID $_.ProcessId } ; "
            .. "cmd /c '" .. STREAMLINK .. " twitch.tv/" .. login .. " --player-external-http --player-external-http-port " .. PORT .. " > " .. SLLOG .. " 2>&1'"
        mp.command_native_async({ name = "subprocess", playback_only = false, detach = true,
            args = { "powershell", "-NoProfile", "-WindowStyle", "Hidden", "-Command", ps } }, function() end)
        local url = "http://127.0.0.1:" .. PORT .. "/"
        local tries = 0
        local function probe()
            tries = tries + 1
            mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
                args = { CURL, "-s", "-o", "NUL", "-m", "4", "-w", "%{http_code}", url } }, function(_, res)
                local code = res and res.stdout or ""
                if code:match("^2") then
                    switching = false
                    mp.osd_message("", 0)
                    live_url = url
                    live_title = titles[login] or (login .. "  ·  Live")
                    mp.commandv("loadfile", "-", "replace")
                    mp.add_timeout(1.5, function() mp.commandv("script-message-to", "golive", "flash", "live_tv", "Live") end)
                elseif tries < 50 then
                    mp.add_timeout(0.5, probe)
                else
                    switching = false
                    mp.osd_message("Couldn't open the live stream", 3)
                end
            end)
        end
        mp.add_timeout(2.5, probe)
    end)
end)
