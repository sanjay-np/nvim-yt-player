---@mod yt-player.session Persistent session save and auto-resume
local M = {}

local uv = vim.uv or vim.loop
local utils = require("yt-player.utils")
local state_mod = require("yt-player.state")

-- How often to look for changes, and to save if only the position has changed.
local CHECK_MS, POSITION_SECONDS = 5000, 30

local timer, saved, saved_position

local function session_path()
	return vim.fn.stdpath("data") .. "/yt-player-session.json"
end

--- The queue from before the current player started. Playing one track would
--- otherwise overwrite the queue `:YT resume` is meant to bring back.
local function previous_path()
	return vim.fn.stdpath("data") .. "/yt-player-session-previous.json"
end

local function has_tracks(data)
	return type(data.playlist) == "table" and #data.playlist > 0
end

--- The session on disk, set aside first if it is from an earlier player.
local function last_session(player)
	local last = utils.read_json_file(session_path(), {})
	if not player or last.player == player or not has_tracks(last) then return last end
	return utils.with_file_lock(session_path(), function()
		-- Another Neovim may have been faster.
		last = utils.read_json_file(session_path(), {})
		if last.player ~= player and has_tracks(last) then
			os.rename(session_path(), previous_path())
		end
		return last
	end)
end

--- Save the queue and what was playing.
---@param finished boolean|nil  the queue has played to its end: start over next time
---@return boolean|nil saved
function M.save(finished)
	local mpv = require("yt-player.mpv")
	local state = state_mod.get_current()
	local playlist = state.playlist or {}
	if not mpv.is_running() or not state.connected or #playlist == 0 then return end
	if not finished and ((state.playlist_pos or 0) < 0 or not mpv.is_settled()) then return end

	local player = mpv.player_id()
	local last = last_session(player)
	-- Keep what this or another Neovim knows about the tracks in the queue. The
	-- rest would pile up for good.
	local function about_queue(name)
		local known, stored, kept = state[name] or {}, last[name], {}
		stored = type(stored) == "table" and stored or {}
		for _, item in ipairs(playlist) do
			local url = item.filename
			if url then kept[url] = known[url] or stored[url] end
		end
		return kept
	end
	return utils.atomic_write_json(session_path(), {
		player = player,
		playlist = playlist,
		playlist_pos = not finished and state.playlist_pos or 0,
		position = state.position or 0,
		volume = state.volume or 100,
		speed = state.speed or 1,
		loop_file = state.loop_file or "no",
		loop_playlist = state.loop_playlist or "no",
		playlist_meta = about_queue("playlist_meta"),
		artist_map = about_queue("artist_map"),
		duration_map = about_queue("duration_map"),
	})
end

--- Save if something has changed. Every Neovim attached to the player does this,
--- so a position another one has just saved is left alone.
local function check()
	if not timer then return end
	local state = state_mod.get_current()
	local now = {
		playlist = state.playlist, playlist_pos = state.playlist_pos,
		volume = state.volume, speed = state.speed,
		loop_file = state.loop_file, loop_playlist = state.loop_playlist,
	}
	if vim.deep_equal(now, saved) then
		if state.position == saved_position then return end
		local stat = uv.fs_stat(session_path())
		if stat and math.abs(os.time() - stat.mtime.sec) < POSITION_SECONDS then return end
	end
	if not M.save() then return end
	saved, saved_position = now, state.position
	require("yt-player.positions").save()
end
M._check = check

--- Keep the saved session up to date while connected to a player.
function M.watch()
	M.unwatch()
	timer = uv.new_timer()
	timer:start(CHECK_MS, CHECK_MS, vim.schedule_wrap(check))
end

function M.unwatch()
	if timer then
		timer:stop()
		timer:close()
	end
	timer, saved, saved_position = nil, nil, nil
end

--- Fill in titles, artists and lengths from a saved session.
---@param data table|nil  defaults to the session on disk
function M.recall(data)
	data = data or utils.read_json_file(session_path(), {})
	local current = state_mod.current
	for _, name in ipairs({ "playlist_meta", "artist_map", "duration_map" }) do
		local known = current[name] or {}
		current[name] = known
		for url, value in pairs(type(data[name]) == "table" and data[name] or {}) do
			if known[url] == nil then known[url] = value end
		end
	end
end

--- The session to bring back: the last one or, while something is playing, the
--- one before it. The two then swap places, so resuming again switches back.
local function to_restore()
	local mpv, state = require("yt-player.mpv"), state_mod.get_current()
	-- Just attached, what it plays isn't known yet. Most likely something.
	local playing = mpv.attach_if_running() and (not state.connected
		or #(state.playlist or {}) > 0 and (state.playlist_pos or 0) >= 0 and mpv.is_settled())
	if playing then M.save() end
	local last = utils.read_json_file(session_path(), {})
	local is_current = playing and last.player ~= nil and last.player == mpv.player_id()
	if has_tracks(last) and not is_current then return last end

	local previous = utils.read_json_file(previous_path(), {})
	if is_current and has_tracks(previous) then
		previous.player = last.player
		if utils.atomic_write_json(previous_path(), last) then
			utils.atomic_write_json(session_path(), previous)
		end
	end
	return previous
end

--- Restore playback session from disk
function M.restore()
	local data = to_restore()
	local tracks, selected = {}, nil
	if has_tracks(data) then
		for index, item in ipairs(data.playlist) do
			if type(item) == "table" and type(item.filename) == "string" and item.filename ~= "" then
				table.insert(tracks, item.filename)
				if index - 1 == (data.playlist_pos or 0) then
					selected = #tracks
				end
			end
		end
	end
	if #tracks == 0 then
		vim.notify("YT Control: No saved session found", vim.log.levels.WARN)
		return
	end

	local mpv = require("yt-player.mpv")

	if not mpv.is_running() and not mpv.start() then
		return
	end
	vim.notify("YT Control: Resuming saved session...", vim.log.levels.INFO)

	-- Restore playlist metadata so UI is immediately accurate
	M.recall(data)

	-- IPC preserves command order even during startup. Timers can fire too early
	-- for a stream or interrupt another track selected after :YT resume.
	for i, filename in ipairs(tracks) do
		local mode = i == 1 and "replace" or "append"
		if i == selected and type(data.position) == "number" and data.position > 0 then
			mpv.load_with_seek(filename, mode, data.position)
		else
			mpv.send_command({ "loadfile", filename, mode })
		end
	end
	if selected and selected > 1 then
		mpv.send_command({ "playlist-play-index", selected - 1 })
	end
	-- mpv rejects a volume above its maximum, which older sessions may hold
	mpv.send_command({ "set_property", "volume", math.min(tonumber(data.volume) or 100, 100) })
	mpv.send_command({ "set_property", "speed", data.speed or 1 })
	mpv.send_command({ "set_property", "loop-file", data.loop_file or "no" })
	mpv.send_command({ "set_property", "loop-playlist", data.loop_playlist or "no" })
	require("yt-player").forget_removed()
	-- Until the next check, mpv has the whole queue again.
	if timer then M.watch() end
end

return M
