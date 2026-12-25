---@mod yt-player.session Persistent session save and auto-resume
local M = {}

local utils = require("yt-player.utils")

local function session_path()
	return vim.fn.stdpath("data") .. "/yt-player-session.json"
end

--- Save current playback session to disk
function M.save()
	-- Only save if mpv is running and there is an active playlist
	local ok_mpv, mpv = pcall(require, "yt-player.mpv")
	if not ok_mpv or not mpv.is_running() then
		return
	end

	local ok_state, state_mod = pcall(require, "yt-player.state")
	if not ok_state then
		return
	end

	local state = state_mod.get_current()
	if not state.connected or not state.playlist or #state.playlist == 0 or (state.playlist_pos or 0) < 0 then
		return
	end

	local data = {
		playlist = state.playlist,
		playlist_pos = state.playlist_pos or 0,
		position = state.position or 0,
		volume = state.volume or 100,
		speed = state.speed or 1,
		loop_file = state.loop_file or "no",
		loop_playlist = state.loop_playlist or "no",
		playlist_meta = state.playlist_meta or {},
		artist_map = state.artist_map or {},
		duration_map = state.duration_map or {},
	}

	utils.atomic_write_json(session_path(), data)
end

--- Fill in titles, artists and lengths from a saved session.
---@param data table|nil  defaults to the session on disk
function M.recall(data)
	data = data or utils.read_json_file(session_path(), {})
	local current = require("yt-player.state").current
	for _, name in ipairs({ "playlist_meta", "artist_map", "duration_map" }) do
		local known = current[name] or {}
		current[name] = known
		for url, value in pairs(type(data[name]) == "table" and data[name] or {}) do
			if known[url] == nil then known[url] = value end
		end
	end
end

--- Restore playback session from disk
function M.restore()
	local data, is_corrupt = utils.read_json_file(session_path(), {})
	local tracks, selected = {}, nil
	if not is_corrupt and type(data.playlist) == "table" then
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
end

return M
