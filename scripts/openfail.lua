-- When a video file can't be opened (e.g. it's still downloading and the part that says how to read
-- it isn't there yet), stay on it with a message, instead of jumping to the next video in the folder.
local mp = require "mp"

local failed_path, failed_shown = nil, nil

-- runs while the failed file is still the current one, so its path is known here
mp.add_hook("on_load_fail", 60, function()
    local path = mp.get_property("path") or ""
    if path == "" or path == "-" or path:match("^%a+://") then return end -- links / streams: as before
    failed_path = path
end)

mp.register_event("end-file", function(e)
    if e.reason ~= "error" or not failed_path then return end
    failed_shown = failed_path:match("([^/\\]+)$") or failed_path
    failed_path = nil
    -- mpv has already started the next video in the folder: stop it, keep the window open
    mp.set_property("force-window", "yes")
    mp.set_property("idle", "yes")
    mp.commandv("stop", "keep-playlist")
end)

mp.register_event("file-loaded", function() failed_path = nil end)

mp.observe_property("idle-active", "bool", function(_, idle)
    if idle and failed_shown then
        mp.osd_message("Couldn't open: " .. failed_shown .. "\nIf it's still downloading, wait a bit and open it again.", 10)
        failed_shown = nil
    end
end)
