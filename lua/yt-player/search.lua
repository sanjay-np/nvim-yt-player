---@mod yt-player.search YouTube search and playlist import via yt-dlp
local M = {}

local utils = require("yt-player.utils")
local ytdlp = require("yt-player.ytdlp")
local state_mod = require("yt-player.state")

-- =============================================================================
-- SEARCH CORE LOGIC
-- =============================================================================

--- Search YouTube asynchronously using yt-dlp
--- Returns results via callback: list of { title, url, duration, channel, id, upload_date, thumbnail }
---@param query string  Search query
---@param count number|nil  Number of results (default 10)
---@param offset number|nil  Number of results to skip (default 0)
---@param callback fun(results: table[], err: string|nil)
function M.search(query, count, offset, callback)
	count = count or 10
	if type(offset) == "function" then
		callback = offset
		offset = 0
	else
		offset = offset or 0
	end

	return ytdlp.tracks("ytsearchall:" .. query, offset, count, callback)
end

--- Request single fields of a video, which is faster than resolving it.
---@param id string  Video ID
---@param template string  yt-dlp output template
---@param callback fun(line: string|nil)
---@return number|nil job
local function print_fields(id, template, callback)
	local line
	local ok, job = pcall(vim.fn.jobstart, {
		"yt-dlp", "--ignore-config", "--no-playlist", "--skip-download", "--ignore-no-formats-error",
		"--socket-timeout", "6", "--retries", "0", "--extractor-retries", "0",
		"--extractor-args", "youtube:player_client=web;player_skip=js,configs;skip=hls,dash",
		"--print", template, "--", "https://www.youtube.com/watch?v=" .. id,
	}, {
		stdout_buffered = true,
		on_stdout = function(_, lines)
			line = lines[1]
		end,
		on_exit = function(_, code) callback(code == 0 and line or nil) end,
	})
	if ok and job > 0 then return job end
	callback(nil)
end

--- Flat search often omits dates, so look up the selected video's.
function M.fetch_upload_date(id, callback)
	return print_fields(id, "%(upload_date,release_date)s", function(line)
		callback(line and line:match("^(%d%d%d%d%d%d%d%d)%s*$"))
	end)
end

--- Find the channel a track is from.
---@param item table { url|filename: string, channel?: string, channel_url?: string }
---@param callback fun(channel: { name: string|nil, url: string }|nil)
---@return number|nil job  when it has to be looked up
function M.find_channel(item, callback)
	local url = item.url or item.filename or ""
	local channels = state_mod.get_current().channel_map
	if item.channel_url then return callback({ name = item.channel, url = item.channel_url }) end
	if channels[url] then return callback(channels[url]) end

	local id = utils.extract_video_id(url)
	if not id then return callback(nil) end
	return print_fields(id, "%(channel_url)s %(channel,uploader)s", function(line)
		local link, name = (line or ""):match("^(https?://%S+) (.-)%s*$")
		if link then channels[url] = { name = name, url = link } end
		callback(channels[url])
	end)
end

--- List a channel's videos, newest first.
---@param channel { name: string|nil, url: string }
---@param count number
---@param offset number  Number of videos to skip
---@param callback fun(results: table[], err: string|nil)
function M.channel_videos(channel, count, offset, callback)
	local name = channel.name or ""
	-- YouTube generates "Artist - Topic" channels for music. They list nothing, but
	-- searching for the name finds their tracks.
	local source = name:find(" %- Topic$") and 'ytsearchall:"' .. name .. '"' or channel.url .. "/videos"
	return ytdlp.tracks(source, offset, count, function(results, err)
		for _, item in ipairs(results) do
			-- A channel's own list doesn't repeat whose videos they are.
			if item.channel == "" then item.channel, item.channel_url = name, channel.url end
		end
		callback(results, err)
	end)
end

--- Fetch a full YouTube playlist and append all tracks to mpv queue
---@param url string  Playlist URL
function M.fetch_playlist(url)
	if vim.fn.executable("yt-dlp") == 0 then
		vim.notify("YT Control: yt-dlp is not installed", vim.log.levels.ERROR)
		return
	end

	local mpv = require("yt-player.mpv")
	if not mpv.is_running() and not mpv.start() then return end

	vim.notify("YT Control: Fetching playlist...", vim.log.levels.INFO)
	local queued, failed = 0, false
	return ytdlp.tracks(url, nil, nil, function(_, err)
		if err or failed or queued == 0 then
			vim.notify("YT Control: Could not queue the full playlist (" .. queued .. " queued)", vim.log.levels.ERROR)
		else
			vim.notify("YT Control: Finished queuing playlist!", vim.log.levels.INFO)
		end
	end, function(items)
		for _, item in ipairs(items) do
			-- append-play also starts playback when the queue is idle.
			if mpv.send_command({ "loadfile", item.url, "append-play" }) then
				state_mod.remember(item)
				queued = queued + 1
			else
				failed = true
			end
		end
	end)
end

return M
