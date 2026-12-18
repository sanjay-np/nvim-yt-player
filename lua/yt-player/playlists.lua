---@mod yt-player.playlists Persistent local playlists
local M = {}

local utils = require("yt-player.utils")
local state_mod = require("yt-player.state")

local function get_path()
	return vim.fn.stdpath("data") .. "/yt-player-playlists.json"
end

--- Read all playlists
---@param read_only boolean|nil Skip corrupt-file recovery during command completion
---@return table { [playlist_name] = { {title, url, duration, added_at}, ... } }
function M.get_all(read_only)
	if read_only then
		return (utils.read_json_file(get_path(), {}))
	end
	return utils.read_json_store(get_path(), "playlists")
end

--- Write playlists to disk
local function save(data)
	if not utils.atomic_write_json(get_path(), data) then
		vim.notify("YT Control: Could not save playlists", vim.log.levels.ERROR)
		return false
	end
	return true
end

--- Save a track to a playlist
---@param playlist_name string
---@param track table
function M.add_track(playlist_name, track)
	if not track or not track.url or track.url == "" then
		return
	end
	if not playlist_name or playlist_name == "" then
		return
	end

	local lists = M.get_all()
	if type(lists[playlist_name]) ~= "table" then
		lists[playlist_name] = {}
	end

	-- Check for duplicate URL
	for _, item in ipairs(lists[playlist_name]) do
		if item.url == track.url then
			vim.notify("YT Control: Track already in playlist", vim.log.levels.WARN)
			return
		end
	end

	table.insert(lists[playlist_name], {
		title = track.title or "Unknown",
		url = track.url,
		duration = track.duration or 0,
		channel = track.channel or "",
		added_at = os.time(),
	})

	if save(lists) then
		vim.notify("YT Control: Added to '" .. playlist_name .. "'", vim.log.levels.INFO)
	end
end

--- Remove a track or an entire playlist
function M.remove_something(playlist_name, track_url)
	local lists = M.get_all()
	if not lists[playlist_name] then
		return false
	end

	if track_url then
		local found = false
		local filtered = {}
		for _, item in ipairs(lists[playlist_name]) do
			if item.url == track_url then
				found = true
			else
				table.insert(filtered, item)
			end
		end
		lists[playlist_name] = filtered
		if found then
			return save(lists)
		end
	else
		-- Remove the whole playlist
		lists[playlist_name] = nil
		return save(lists)
	end
	return false
end

--- Helper to prompt selecting/creating a playlist to save a track
function M.prompt_save(track)
	if not track or not track.url or track.url == "" then
		vim.notify("YT Control: Invalid track to save", vim.log.levels.ERROR)
		return
	end

	local lists = M.get_all()
	local list_names = vim.tbl_keys(lists)
	table.sort(list_names)
	table.insert(list_names, 1, "[Create New Playlist]")

	vim.ui.select(list_names, {
		prompt = "Save to Playlist:",
	}, function(choice)
		if not choice then
			return
		end

		if choice == "[Create New Playlist]" then
			vim.schedule(function()
				vim.ui.input({ prompt = "New Playlist Name: " }, function(input)
					if input and vim.trim(input) ~= "" then
						M.add_track(vim.trim(input), track)
					end
				end)
			end)
		else
			M.add_track(choice, track)
		end
	end)
end

--- Play all tracks from a playlist
---@param playlist_name string
---@return boolean started
function M.play_all(playlist_name)
	local lists = M.get_all()
	local tracks = lists[playlist_name] or {}
	if #tracks == 0 then
		vim.notify("YT Control: Playlist is empty", vim.log.levels.WARN)
		return false
	end

	local yt = require("yt-player")
	local mpv = require("yt-player.mpv")
	local state = state_mod

	state.current.playlist_meta = state.current.playlist_meta or {}
	state.current.artist_map = state.current.artist_map or {}

	for _, t in ipairs(tracks) do
		state.current.playlist_meta[t.url] = t.title or "Unknown"
		if t.channel and t.channel ~= "" then
			state.current.artist_map[t.url] = t.channel
		end
	end

	-- Start with first track
	if yt.load(tracks[1].url, tracks[1]) == false then
		vim.notify(string.format("YT Control: Could not start playlist '%s'", playlist_name), vim.log.levels.ERROR)
		return false
	end

	-- Append remaining tracks
	local queued, failed = 0, 0
	for i = 2, #tracks do
		if mpv.send_command({ "loadfile", tracks[i].url, "append-play" }) then
			queued = queued + 1
		else
			failed = failed + 1
		end
	end

	if failed > 0 then
		vim.notify(
			string.format("YT Control: Playing playlist '%s' (%d of %d tracks; %d could not be queued)", playlist_name, 1 + queued, #tracks, failed),
			vim.log.levels.WARN
		)
	else
		vim.notify(string.format("YT Control: Playing playlist '%s' (%d tracks)", playlist_name, #tracks), vim.log.levels.INFO)
	end
	return true
end

--- Append all tracks from a playlist to queue
---@param playlist_name string
---@return boolean queued_any
function M.queue_all(playlist_name)
	local lists = M.get_all()
	local tracks = lists[playlist_name] or {}
	if #tracks == 0 then
		vim.notify("YT Control: Playlist is empty", vim.log.levels.WARN)
		return false
	end

	local yt = require("yt-player")
	local queued = 0
	for _, t in ipairs(tracks) do
		if yt.queue(t, true) then
			queued = queued + 1
		end
	end

	if queued == 0 then
		vim.notify(string.format("YT Control: Could not queue playlist '%s'", playlist_name), vim.log.levels.ERROR)
		return false
	elseif queued < #tracks then
		vim.notify(
			string.format("YT Control: Queued %d of %d tracks from '%s'", queued, #tracks, playlist_name),
			vim.log.levels.WARN
		)
	else
		vim.notify(string.format("YT Control: Queued %d tracks from '%s'", queued, playlist_name), vim.log.levels.INFO)
	end
	return true
end

return M
