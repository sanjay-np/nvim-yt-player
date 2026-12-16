---@mod yt-player.search YouTube search and playlist import via yt-dlp
local M = {}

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

--- Flat search often omits dates. Request just the selected video's metadata.
function M.fetch_upload_date(id, callback)
	local date
	local ok, job = pcall(vim.fn.jobstart, {
		"yt-dlp", "--ignore-config", "--no-playlist", "--skip-download", "--ignore-no-formats-error",
		"--socket-timeout", "6", "--retries", "0", "--extractor-retries", "0",
		"--extractor-args", "youtube:player_client=web;player_skip=js,configs;skip=hls,dash",
		"--print", "%(upload_date,release_date)s", "--", "https://www.youtube.com/watch?v=" .. id,
	}, {
		stdout_buffered = true,
		on_stdout = function(_, lines)
			date = lines[1] and lines[1]:match("^(%d%d%d%d%d%d%d%d)%s*$")
		end,
		on_exit = function(_, code) callback(code == 0 and date or nil) end,
	})
	if ok and job > 0 then return job end
	callback(nil)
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
		local state = state_mod.get_current()
		for _, item in ipairs(items) do
			-- append-play also starts playback when the queue is idle.
			if mpv.send_command({ "loadfile", item.url, "append-play" }) then
				state.playlist_meta[item.url] = item.title
				if item.channel ~= "" then state.artist_map[item.url] = item.channel end
				queued = queued + 1
			else
				failed = true
			end
		end
	end)
end

return M
