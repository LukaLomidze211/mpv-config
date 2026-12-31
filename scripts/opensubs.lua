-- Download subtitles from OpenSubtitles.com, from inside mpv.
-- Alt+D (or Settings panel -> Subtitles -> Subtitle file -> Download): searches by the file name
-- (show, season and episode, or movie and year), lists the results (most downloaded first),
-- and the one you pick is saved next to the video (so it loads by itself next time) and turned on.
-- Settings: script-opts/opensubs.conf (api_key, languages).
local mp = require "mp"
local utils = require "mp.utils"
do local m = require "mp.utils" local fj = m.format_json m.format_json = function(v) return (fj(v)) end end -- (one result on every mpv version)
local options = require "mp.options"

local o = { api_key = "", languages = "en" }
options.read_options(o, "opensubs")

local CURL = "C:\\Windows\\System32\\curl.exe"
local API = "https://api.opensubtitles.com/api/v1"
local UA = "mpvsubs v1.0"

local function flash(icon, text)
    mp.commandv("script-message-to", "golive", "flash", icon, text)
end

local function urlencode(s)
    return (s:gsub("[^%w%-_%.~ ]", function(c) return string.format("%%%02X", c:byte()) end):gsub(" ", "+"))
end

local function curl(args, cb)
    local a = { CURL, "-s", "-L", "-m", "20", "-H", "Api-Key: " .. o.api_key, "-H", "User-Agent: " .. UA, "-H", "Accept: application/json" }
    for _, x in ipairs(args) do a[#a + 1] = x end
    mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true, args = a },
        function(ok, res)
            -- last request + answer, for finding problems: ~~/opensubs-debug.txt
            local f = io.open(mp.command_native({ "expand-path", "~~/opensubs-debug.txt" }), "w")
            if f then
                f:write(table.concat(args, " "), "\n\nstatus: ", tostring(res and res.status), "\n\n", (res and res.stdout or ""):sub(1, 4000),
                    "\n\n", (res and res.stderr or "")) f:close()
            end
            cb(ok and res and res.status == 0 and res.stdout or nil)
        end)
end

-- "Show.Name.S01E02.1080p.WEB" -> title "Show Name", season 1, episode 2 ; "Movie (2013) 1080p" -> "Movie", year 2013
local function parse(name)
    local base = name:gsub("%.[%w]+$", "")
    local clean = base:gsub("[%._]", " "):gsub("%b[]", " "):gsub("%s+", " ")
    local info = { full = clean }
    local pre, s, e = clean:match("^(.-)[Ss](%d%d?)[%s%.]?[Ee](%d%d?%d?)")
    if not pre then pre, s, e = clean:match("^(.-)(%d%d?)x(%d%d)") end
    if pre and pre:match("%S") then
        info.title, info.season, info.episode = pre, tonumber(s), tonumber(e)
    else
        local t, y = clean:match("^(.-)[%s%(]((19%d%d))[%s%)]")
        if not t then t, y = clean:match("^(.-)[%s%(]((20%d%d))[%s%)]") end
        if not t then t, y = clean:match("^(.-)%(?((19%d%d))%)?$") end
        if not t then t, y = clean:match("^(.-)%(?((20%d%d))%)?$") end
        if t and t:match("%S") then info.title, info.year = t, tonumber(y)
        else info.title = clean:gsub("%s%(?%d%d%d%d?p.*$", "") end
    end
    info.title = info.title:gsub("[%s%-%(]+$", ""):gsub("^%s+", "")
    return info
end

local video_dir, video_base = nil, nil
local current_name = nil

local function save_and_load(link, fname, lang)
    local ext = (fname or ""):match("%.(%w+)$") or "srt"
    local target
    if video_dir then
        target = utils.join_path(video_dir, video_base .. "." .. (lang or "en") .. "." .. ext)
    end
    local function get(path, then_fail)
        mp.command_native_async({ name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
            args = { CURL, "-s", "-L", "-m", "30", "-o", path, link } }, function(ok, res)
            if ok and res.status == 0 and utils.file_info(path) and utils.file_info(path).size > 50 then
                mp.commandv("sub-add", path, "select", "OpenSubtitles", lang or "")
                flash("subtitles", "Subtitles Downloaded")
            elseif then_fail then then_fail()
            else mp.osd_message("Download failed", 3) end
        end)
    end
    local temp = utils.join_path(os.getenv("TEMP") or ".", "mpv-opensubs-" .. os.time() .. "." .. ext)
    if target then get(target, function() get(temp) end) else get(temp) end
end

mp.register_script_message("dl", function(file_id, lang)
    mp.osd_message("Downloading subtitles...", 10)
    curl({ "-X", "POST", "-H", "Content-Type: application/json", "--data-binary", '{"file_id":' .. file_id .. '}', API .. "/download" },
        function(out)
            mp.osd_message("", 0)
            local d = out and utils.parse_json(out)
            if type(d) ~= "table" or not d.link then
                local m = type(d) == "table" and (d.message or d.errors and d.errors[1]) or "no answer"
                mp.osd_message("Download failed: " .. tostring(m), 5)
                mp.msg.error("opensubs download: " .. tostring(out))
                return
            end
            save_and_load(d.link, d.file_name, lang)
            if d.remaining then mp.msg.info("downloads left today: " .. tostring(d.remaining)) end
        end)
end)

local function short_count(n)
    n = tonumber(n) or 0
    if n >= 1000000 then return string.format("%.1fM", n / 1000000):gsub("%.0M", "M") end
    if n >= 1000 then return string.format("%.0fk", n / 1000) end
    return tostring(n)
end

local function nice_release(r)
    r = (r or ""):gsub("%.[Ss][Rr][Tt]$", ""):gsub("[%._]", " "):gsub("%s+", " ")
    return r:gsub("^%s+", ""):gsub("%s+$", "")
end

local function show(results, heading)
    -- one row per release (the most downloaded one), most downloaded first
    local best, order = {}, {}
    for _, r in ipairs(results) do
        local a = r.attributes or {}
        local f = a.files and a.files[1]
        if f and f.file_id then
            local name = nice_release(a.release ~= "" and a.release or f.file_name)
            local key = name:lower() .. "|" .. (a.language or "") .. "|" .. tostring(a.hearing_impaired)
            local n = tonumber(a.download_count) or 0
            if not best[key] then order[#order + 1] = key end
            if not best[key] or n > best[key].n then best[key] = { n = n, a = a, f = f, name = name } end
        end
    end
    -- subtitles made for the same kind of release as your file (Blu-ray / WEB / TV / DVD) fit its
    -- timing best: those come first, then by downloads
    local function source(t)
        t = (t or ""):lower()
        if t:match("blu%-?ray") or t:match("bdrip") or t:match("brrip") or t:match("bdremux") then return "bluray" end
        if t:match("web[%s%.%-]?dl") or t:match("webrip") or t:match("[%s%.%-]web[%s%.%-]") or t:match("amzn") or t:match("nf[%s%.]") then return "web" end
        if t:match("hdtv") or t:match("pdtv") or t:match("tvrip") then return "tv" end
        if t:match("dvd") then return "dvd" end
    end
    local my_src = source(current_name or "")
    local my_group = (current_name or ""):gsub("%.[%w]+$", ""):match("%-(%w+)$")
    local list = {}
    for _, k in ipairs(order) do
        local e = best[k]
        e.same_group = my_group and e.name:lower():match("%-" .. my_group:lower() .. "$") ~= nil
        e.same = e.same_group or (my_src ~= nil and source(e.name) == my_src)
        list[#list + 1] = e
    end
    table.sort(list, function(x, y)
        if x.same_group ~= y.same_group then return x.same_group end
        if x.same ~= y.same then return x.same end
        return x.n > y.n
    end)
    local multi_lang = o.languages:find(",") ~= nil
    local items = {}
    for i, e in ipairs(list) do
        local a = e.a
        local tags = {}
        if multi_lang then tags[#tags + 1] = (a.language or ""):upper() end
        if a.moviehash_match then tags[#tags + 1] = "Exact" end
        if e.same_group then tags[#tags + 1] = "Same release"
        elseif e.same then tags[#tags + 1] = "Same source" end
        if a.hearing_impaired then tags[#tags + 1] = "HI" end
        if a.ai_translated or a.machine_translated then tags[#tags + 1] = "AI" end
        tags[#tags + 1] = short_count(e.n) .. " ↓"
        items[#items + 1] = {
            title = e.name,
            hint = table.concat(tags, "  ·  "),
            icon = i == 1 and "star" or (a.hearing_impaired and "closed_caption" or "subtitles"),
            bold = i == 1,
            value = { "script-message-to", "opensubs", "dl", tostring(e.f.file_id), a.language or "" },
        }
        if #items >= 30 then break end
    end
    if #items == 0 then mp.osd_message("No subtitles found", 3) return end
    mp.commandv("script-message-to", "quickpanel", "close-panel")
    mp.commandv("script-message-to", "uosc", "open-menu", utils.format_json({
        type = "opensubs", title = "Subtitles  ·  " .. heading,
        footnote = "Same release / source as your file first (best timing), then most downloaded  ·  HI = hard of hearing  ·  Alt+Z syncs",
        items = items, search_style = "on_demand",
    }))
end

local function search()
    if o.api_key == "" then mp.osd_message("Subtitle downloads aren't set up yet: add a free OpenSubtitles key (see EXTRAS.md)", 5) return end
    local path = mp.get_property("path") or ""
    if path == "" then return end
    local name
    if path:match("^%a+://") or path == "-" then
        video_dir, video_base = nil, nil
        name = mp.get_property("media-title") or ""
    else
        local full = utils.join_path(mp.get_property("working-directory") or "", path)
        video_dir, name = utils.split_path(full)
        video_base = name:gsub("%.[%w]+$", "")
    end
    current_name = name
    local info = parse(name)
    -- the API wants the parameters in alphabetical order (otherwise it answers with a redirect)
    local q = { "languages=" .. urlencode(o.languages:lower():gsub("%s", "")), "order_by=download_count", "order_direction=desc", "query=" .. urlencode(info.title:lower()) }
    if info.season then q[#q + 1] = "season_number=" .. info.season q[#q + 1] = "episode_number=" .. info.episode end
    if info.year then q[#q + 1] = "year=" .. info.year end
    table.sort(q)
    local heading = info.title .. (info.season and string.format("  ·  S%02dE%02d", info.season, info.episode) or "")
        .. (info.year and ("  ·  " .. info.year) or "")
    mp.osd_message("Searching subtitles: " .. heading, 10)
    curl({ API .. "/subtitles?" .. table.concat(q, "&") }, function(out)
        local d = out and utils.parse_json(out)
        local data = type(d) == "table" and d.data or nil
        if type(data) == "table" and #data > 0 then mp.osd_message("", 0) show(data, heading) return end
        if type(d) == "table" and d.message then mp.osd_message("OpenSubtitles: " .. d.message, 5) return end
        -- nothing: try the whole file name
        curl({ API .. "/subtitles?languages=" .. urlencode(o.languages:lower():gsub("%s", "")) .. "&order_by=download_count&order_direction=desc&query=" .. urlencode(info.full:lower()) },
            function(out2)
                mp.osd_message("", 0)
                local d2 = out2 and utils.parse_json(out2)
                local data2 = type(d2) == "table" and d2.data or {}
                if out2 == nil then mp.osd_message("Couldn't reach OpenSubtitles", 4) return end
                show(data2, info.full)
            end)
    end)
end
mp.add_key_binding(nil, "search", search)
