---@mod yt-player.radio YouTube Autoplay Radio Engine
local M = {}

local ytdlp = require("yt-player.ytdlp")

M.is_fetching = false
M.active_handle = nil
M.failed_video_ids = {}
M.cooldown_seconds = 60
-- Bumped on every fetch and cancel; a callback from an older fetch is ignored
M.generation = 0

--- Cancel any active recommendation fetch job
function M.cancel()
	M.generation = M.generation + 1
	if M.active_handle then
		-- Signal only. The yt-dlp runner drains the pipes and reaps the child.
		pcall(function()
			if not M.active_handle:is_closing() then
				M.active_handle:kill(15) -- SIGTERM
			end
		end)
		M.active_handle = nil
	end
	M.failed_video_ids = {}
	local state_mod = require("yt-player.state")
	local state = state_mod.get_current()
	state.radio_fetching = false
end

--- Toggle radio mode
function M.toggle()
	local state_mod = require("yt-player.state")
	local state = state_mod.get_current()
	state.radio_enabled = not state.radio_enabled

	if state.radio_enabled then
		M.failed_video_ids = {}
		vim.notify("YT Control: 📻 Autoplay Radio: ON", vim.log.levels.INFO)
		M.check_and_trigger()
	else
		M.cancel()
		vim.notify("YT Control: 📻 Autoplay Radio: OFF", vim.log.levels.INFO)
	end

	pcall(vim.cmd, "redrawstatus!")
end

M.extract_video_id = require("yt-player.utils").extract_video_id

--- Asynchronously fetch related tracks for a video via yt-dlp Mix list
---@param video_id string
---@param limit number
---@param callback fun(tracks: table[], err: string|nil)
---@return uv_process_t|nil handle
function M.get_related_tracks(video_id, limit, callback)
	local mix_url = string.format("https://www.youtube.com/watch?v=%s&list=RD%s", video_id, video_id)
	-- The first Mix entry is the track already playing.
	return ytdlp.tracks(mix_url, 1, limit or 5, callback)
end

-- mpv's global title may still belong to the previous track. Only use
-- metadata tied to this video, including the single video yt-dlp returns
-- instead of a playlist when YouTube has no Mix.
local function search_query(state, current, video_id, tracks, history)
	local valid = require("yt-player.state").is_track_title
	local title = (state.playlist_meta or {})[current.filename]
	local channel = (state.artist_map or {})[current.filename]
	if not valid(title) then title = current.title end
	for _, source in ipairs({ tracks, history }) do
		for _, item in ipairs(source) do
			if M.extract_video_id(item.url) == video_id then
				if not valid(title) then title = item.title end
				if not channel or channel == "" then channel = item.channel end
			end
		end
	end
	if valid(title) and vim.trim(title) ~= "" then
		return vim.trim(title .. " " .. (channel or "")), channel
	end
end

--- Check playback status and trigger recommendation fetch if queue is ending
function M.check_and_trigger()
	local state_mod = require("yt-player.state")
	local state = state_mod.get_current()

	-- Guard clauses
	if not state.radio_enabled then
		return
	end
	if state.radio_fetching then
		return
	end

	local mpv = require("yt-player.mpv")
	if not mpv.is_running() or not mpv.ipc_connected then
		return
	end

	local plist = state.playlist or {}
	if #plist == 0 then
		return
	end

	-- Check if we are on the last track in the playlist (0-indexed pos)
	local is_last_track = (state.playlist_pos or 0) >= #plist - 1
	if not is_last_track then
		return
	end

	local current_track = plist[(state.playlist_pos or 0) + 1]
	if not current_track then
		return
	end

	local filename = current_track.filename or ""
	local video_id = M.extract_video_id(filename)
	if not video_id then
		-- Graceful skip: not a YouTube URL
		return
	end

	local now = os.time()
	local cooldown = M.cooldown_seconds or 60
	for id, failed_at in pairs(M.failed_video_ids) do
		if now - failed_at >= cooldown then
			M.failed_video_ids[id] = nil
		end
	end
	if M.failed_video_ids[video_id] then
		return
	end

	local config = require("yt-player").config
	local limit = math.floor(tonumber(config.radio and config.radio.limit) or 5)
	if limit < 1 then
		return
	end

	state.radio_fetching = true
	vim.notify("YT Radio: Fetching recommendations based on active track...", vim.log.levels.INFO)

	M.generation = M.generation + 1
	local generation = M.generation
	-- Look beyond the first results in case some are already known.
	local count = limit + 10
	local query, channel
	local function on_results(tracks, err)
		-- Cancelled (radio toggled off) or superseded by a newer fetch
		if generation ~= M.generation then
			return
		end
		M.active_handle = nil
		state.radio_fetching = false

		-- Guard clause: verify radio mode is still enabled before queuing
		if not state.radio_enabled then
			return
		end

		-- The user may have moved on while yt-dlp ran (played another track,
		-- queued more, stopped mpv). Only extend the queue if the track we
		-- fetched for is still the last one; otherwise re-check for whatever is
		-- playing now, so the new track gets its own recommendations.
		local plist_now = state.playlist or {}
		local pos_now = state.playlist_pos or 0
		local current_now = plist_now[pos_now + 1]
		if
			not mpv.is_running()
			or not mpv.ipc_connected
			or not current_now
			or M.extract_video_id(current_now.filename) ~= video_id
			or pos_now < #plist_now - 1
		then
			M.check_and_trigger()
			return
		end

		-- Load history to deduplicate
		local history = {}
		local ok_hist, history_mod = pcall(require, "yt-player.history")
		if ok_hist then
			history = history_mod.get() or {}
		end

		-- Different YouTube URLs can point to the same video.
		local existing = {}
		for _, item in ipairs(plist_now) do
			if item.filename then
				existing[M.extract_video_id(item.filename) or item.filename] = true
			end
		end
		for _, item in ipairs(history) do
			if item.url then
				existing[M.extract_video_id(item.url) or item.url] = true
			end
		end

		-- For search results, prefer the original channel. Keep YouTube's
		-- order within each group and leave Mix ordering untouched.
		local preferred, others = {}, {}
		for _, track in ipairs(tracks or {}) do
			local key = M.extract_video_id(track.url) or track.url
			if key and key ~= "" and not existing[key] then
				existing[key] = true
				local same_channel = channel and channel ~= "" and track.channel == channel
				table.insert(same_channel and preferred or others, track)
			end
		end
		local candidates = vim.list_extend(preferred, others)

		if #candidates == 0 and not query then
			query, channel = search_query(state, current_now, video_id, tracks or {}, history)
			if query then
				state.radio_fetching = true
				M.active_handle = require("yt-player.search").search(query, count, 0, on_results)
				return
			end
		end

		local added_count = 0
		for _, track in ipairs(candidates) do
			if added_count >= limit then
				break
			end
			-- "append-play" also resumes an mpv that went idle at the end of the
			-- queue; plain "append" would queue the tracks and stay silent.
			if mpv.send_command({ "loadfile", track.url, "append-play" }) then
				-- Record metadata only for tracks that actually reached mpv
				state.playlist_meta = state.playlist_meta or {}
				state.artist_map = state.artist_map or {}
				state.playlist_meta[track.url] = track.title or "Unknown"
				if track.channel and track.channel ~= "" then
					state.artist_map[track.url] = track.channel
				end
				added_count = added_count + 1
			end
		end

		if added_count > 0 then
			M.failed_video_ids[video_id] = nil
			vim.notify(string.format("YT Radio: Queued %d recommended track(s)", added_count), vim.log.levels.INFO)
		else
			-- No new unique tracks were found to add; record failure cooldown to prevent loop
			M.failed_video_ids[video_id] = os.time()
			if err then
				vim.notify("YT Radio: Error - " .. err, vim.log.levels.WARN)
			end
		end
	end
	M.active_handle = M.get_related_tracks(video_id, count, on_results)
end

return M
