---@mod yt-player.prefetch Look up the next track before the current one ends
---
--- mpv asks yt-dlp for a track's stream only when it is due, which takes seconds.
--- So a script inside mpv asks for the next one early, and a stand-in for yt-dlp
--- hands mpv the answer. All of it runs in mpv: once per player, however many
--- Neovims share it, and also while none is open.
local M = {}

local uv = vim.uv or vim.loop

local HELPER = [=[
#!/bin/sh
# mpv runs this instead of yt-dlp. If the track has been looked up already, print
# the result, otherwise run yt-dlp. See prefetch.lua in nvim-yt-player.
dir=${0%/*}
for url; do :; done
if [ -f "$dir/result" ] && [ "$(head -n 1 "$dir/result")" = "$url" ]; then
	exec tail -n +2 "$dir/result"
fi
printf '%s\n' "$@" > "$dir/arguments"
exec yt-dlp "$@"
]=]

local SCRIPT = [=[
local mp = require 'mp'

-- YouTube's links work for 6 hours, in which the track also has to be played.
local MAX_AGE = 60 * 60
-- Seconds the queue has to stay as it is, so that skipping through it costs nothing.
local SETTLE = 5
-- Seconds before the end of a long track to replace a result that got too old.
local REFRESH = 120

-- Leave a yt-dlp chosen in mpv's own configuration alone.
local function has_own_ytdlp()
    if (mp.get_property_native("options/script-opts") or {})["ytdl_hook-ytdl_path"] then return true end
    if mp.find_config_file("yt-dlp") then return true end
    local file = io.open(mp.find_config_file("script-opts/ytdl_hook.conf") or "", "r")
    local content = file and file:read("*a") or ""
    if file then file:close() end
    return ("\n" .. content):find("\n[ \t]*ytdl_path[ \t]*=[ \t]*[^%s]") ~= nil
end
if has_own_ytdlp() then return end
-- The second one is for a cache directory that forbids running programs.
mp.commandv("change-list", "script-opts", "append", "ytdl_hook-ytdl_path=" .. DIR .. "/yt-dlp:yt-dlp")

local upcoming = {} -- the next track: { url, since, job, done }
local result = {}   -- what has been looked up last: { url, time }
local waiting       -- the hook that keeps mpv from loading a track being looked up
local loading       -- address of the current track until it plays

local function forget_result()
    result = {}
    os.remove(DIR .. "/result")
end

local function store(url, output)
    local file = io.open(DIR .. "/result.new", "w")
    if not file then return end
    local complete = file:write(url, "\n", output)
    complete = file:close() and complete
    if complete and os.rename(DIR .. "/result.new", DIR .. "/result") then
        result = { url = url, time = os.time() }
    end
end

local function is_fresh(url)
    -- The clock on the wall also counts the time the computer sleeps.
    return result.url == url and os.time() - result.time < MAX_AGE
end

local patience -- timer that runs while mpv waits
local function continue()
    if waiting then waiting:cont() end
    waiting = nil
    patience:kill()
end
-- mpv waits for the hook even if the user has moved on, and doesn't announce that.
patience = mp.add_periodic_timer(0.1, function()
    if mp.get_property_native("playback-abort") then continue() end
end)
patience:kill()

local function look_up(track)
    -- With the options mpv itself uses, known once it has loaded a track.
    local file = io.open(DIR .. "/arguments", "r")
    if not file then return end
    local args = { "yt-dlp" }
    for line in file:lines() do args[#args + 1] = line end
    file:close()
    args[#args] = track.url

    track.job = mp.command_native_async({
        name = "subprocess", args = args, playback_only = false, capture_stdout = true, capture_stderr = true,
    }, function(success, output)
        track.job, track.done = nil, true
        if success and output.status == 0 and output.stdout:find("^%s*{") then
            store(track.url, output.stdout)
        elseif result.url == track.url then
            forget_result() -- it was too old
        end
        if track == upcoming then continue() end
    end)
end

--- Address of the track after the current one, if mpv needs yt-dlp for it.
local function next_url()
    local index = mp.get_property_number("playlist-pos", -1) + 1
    if index < 1 then return end
    if index >= mp.get_property_number("playlist-count", 0) then
        if mp.get_property("loop-playlist") == "no" then return end
        index = 0
    end
    local url = mp.get_property("playlist/" .. index .. "/filename", "")
    if url:find("^ytdl://") then return (url:gsub("^ytdl://", "")) end
    if url:find("^https?://[%w.]*youtube%.com/") or url:find("^https?://youtu%.be/") then return url end
end

mp.add_periodic_timer(1, function()
    -- Only while something plays: a track that is still loading comes first.
    if not mp.get_property_number("time-pos") or mp.get_property_native("pause") then return end
    local url, now = next_url(), os.time()
    if url ~= upcoming.url then
        if upcoming.job then mp.abort_async_command(upcoming.job) end
        upcoming = { url = url, since = now }
    end
    if not url or upcoming.job or now - upcoming.since < SETTLE or is_fresh(url) then return end
    if upcoming.done and mp.get_property_number("playtime-remaining", math.huge) > REFRESH then return end
    if upcoming.done and result.url ~= url then return end -- it failed, and mpv will report why
    look_up(upcoming)
end)

-- Before mpv's own hook, which runs yt-dlp.
mp.add_hook("on_load", 9, function(hook)
    local url = mp.get_property("stream-open-filename", ""):gsub("^ytdl://", "")
    if upcoming.job and upcoming.url == url then
        hook:defer()
        waiting = hook
        patience:resume()
    elseif result.url == url and not is_fresh(url) then
        forget_result()
    end
    loading = url
end)
mp.register_event("playback-restart", function()
    -- mpv reports this also if it could not play anything.
    if mp.get_property("audio-params/samplerate") then loading = nil end
end)

-- The links only work from the address they were requested from, so not after
-- changing networks. Ask again before mpv gives up on the track.
local function ask_again()
    if loading and loading == result.url then
        forget_result()
        mp.commandv("playlist-play-index", "current")
    end
end
mp.add_hook("on_load_fail", 9, ask_again)
-- Often mpv only opens the stream after loading. By then it differs from skipping
-- the track in that no other one is up next.
mp.add_hook("on_unload", 9, function()
    local position = mp.get_property_number("playlist-playing-pos", -1)
    if position >= 0 and position == mp.get_property_number("playlist-current-pos", -1) then ask_again() end
end)

mp.register_event("shutdown", function()
    forget_result()
    os.remove(DIR .. "/arguments")
end)
]=]

--- mpv may be reading the old version.
local function write(path, content, mode)
	local fd = uv.fs_open(path .. ".new", "w", mode)
	if not fd then return false end
	local written = uv.fs_write(fd, content, 0)
	uv.fs_close(fd)
	return written == #content and uv.fs_rename(path .. ".new", path) ~= nil
end

local function directory()
	return vim.fn.stdpath("cache") .. "/nvim-yt-player/prefetch"
end

--- Remove what an mpv that was killed could not.
function M.clean()
	for _, name in ipairs({ "result", "result.new", "arguments" }) do
		os.remove(directory() .. "/" .. name)
	end
end

--- Put the files in place for a new mpv.
---@return string|nil path of the script to load
function M.install()
	local dir = directory()
	-- mpv splits its list of programs there. Results can hold login cookies, hence the mode.
	if vim.fn.has("win32") == 1 or dir:find(":", 1, true) or not pcall(vim.fn.mkdir, dir, "p", 448) then return end
	M.clean()
	local script = dir .. "/prefetch.lua"
	if write(dir .. "/yt-dlp", HELPER, 448) and write(script, string.format("local DIR = %q\n", dir) .. SCRIPT, 384) then
		return script
	end
end

return M
