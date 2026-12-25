---@mod yt-player.playlists Persistent local playlists
local M = {}

local utils = require("yt-player.utils")
local state_mod = require("yt-player.state")

local function get_path()
	return vim.fn.stdpath("data") .. "/yt-player-playlists.json"
end

--- All playlists. Shared and cached: copy before modifying it.
---@param read_only boolean|nil Skip corrupt-file recovery during command completion
---@return table { [playlist_name] = { {title, url, duration, added_at}, ... } }
function M.get_all(read_only)
	if read_only then
		return (utils.read_json_file(get_path(), {}))
	end
	return utils.read_json_cached(get_path(), "playlists")
end

--- A fresh copy to edit and save
local function load()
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

--- Match a playlist name exactly, or ignoring case when that is unambiguous.
---@param name string
---@return string|nil match
---@return boolean ambiguous
function M.find_name(name)
	local lists = M.get_all()
	if lists[name] then return name, false end
	local match
	for candidate in pairs(lists) do
		if candidate:lower() == name:lower() then
			if match then return nil, true end
			match = candidate
		end
	end
	return match, false
end

local function to_entry(track)
	return {
		title = track.title or "Unknown",
		url = track.url,
		duration = track.duration or 0,
		channel = track.channel or "",
		added_at = os.time(),
	}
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

	local lists = load()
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

	table.insert(lists[playlist_name], to_entry(track))

	if save(lists) then
		vim.notify("YT Control: Added to '" .. playlist_name .. "'", vim.log.levels.INFO)
	end
end

--- Save several tracks at once, creating the playlist if needed. Tracks it
--- already holds are left as they are.
---@param playlist_name string
---@param tracks table[]
---@return boolean saved
function M.add_tracks(playlist_name, tracks)
	local lists = load()
	local list = type(lists[playlist_name]) == "table" and lists[playlist_name] or {}
	lists[playlist_name] = list
	local present, added = {}, 0
	for _, item in ipairs(list) do present[item.url] = true end
	for _, track in ipairs(tracks) do
		if not present[track.url] then
			present[track.url] = true
			table.insert(list, to_entry(track))
			added = added + 1
		end
	end
	if added == 0 then
		vim.notify(string.format("YT Control: All tracks are already in '%s'", playlist_name), vim.log.levels.WARN)
		return false
	end
	if not save(lists) then return false end
	local skipped = #tracks - added
	vim.notify(string.format("YT Control: Saved %d track(s) to '%s'%s", added, playlist_name,
		skipped > 0 and string.format(" (%d already there)", skipped) or ""), vim.log.levels.INFO)
	return true
end

local function played_tracks()
	local played = {}
	for _, item in ipairs(require("yt-player.history").get()) do
		if item.url then played[item.url] = item end
	end
	return played
end

--- A track ready to save, filled in with what is known about it.
---@param item table queue, search, playlist or history item
---@param played table|nil history by URL, to describe many tracks at once
---@return table track
function M.describe(item, played)
	local state = state_mod.get_current()
	local url = item.filename or item.url
	local known = (played or played_tracks())[url] or {}
	local duration = state_mod.track_duration(item)
	return {
		url = url,
		-- An unknown title stays a URL, which the Hub resolves when shown.
		title = utils.known_title(item, state) or known.title or url,
		duration = duration > 0 and duration or known.duration,
		channel = item.channel or (state.artist_map or {})[url] or known.channel,
	}
end

--- The active queue as playlist tracks
local function queue_tracks()
	local played, tracks = played_tracks(), {}
	for _, item in ipairs(state_mod.get_current().playlist or {}) do
		if (item.filename or item.url or "") ~= "" then
			table.insert(tracks, M.describe(item, played))
		end
	end
	if #tracks == 0 then
		vim.notify("YT Control: The queue is empty", vim.log.levels.WARN)
		return nil
	end
	return tracks
end

--- Save the whole queue to a named playlist
---@param playlist_name string
---@return boolean saved
function M.save_queue(playlist_name)
	local tracks = queue_tracks()
	if not tracks then return false end
	local match, ambiguous = M.find_name(playlist_name)
	if ambiguous then
		vim.notify("YT Control: Ambiguous playlist name '" .. playlist_name .. "'", vim.log.levels.WARN)
		return false
	end
	return M.add_tracks(match or playlist_name, tracks)
end

-- What was removed, newest last: { name, tracks } for a whole playlist, or
-- { name, tracks, indices } for a track, which older files can hold twice.
local removed = {}

--- Remove a track or an entire playlist; undo_remove() brings it back.
function M.remove_something(playlist_name, track_url)
	local lists = load()
	local list = lists[playlist_name]
	if not list then
		return false
	end

	local entry = { name = playlist_name, tracks = list }
	if track_url then
		local kept = {}
		entry.tracks, entry.indices = {}, {}
		for index, item in ipairs(list) do
			if item.url == track_url then
				table.insert(entry.tracks, item)
				table.insert(entry.indices, index)
			else
				table.insert(kept, item)
			end
		end
		if #entry.tracks == 0 then return false end
		lists[playlist_name] = kept
	else
		lists[playlist_name] = nil
	end
	if not save(lists) then return false end
	table.insert(removed, entry)
	return true
end

--- Put back the track or playlist removed last.
---@return string|nil name  the playlist it is in
---@return number|nil index  where a track is now
function M.undo_remove()
	local entry = removed[#removed]
	if not entry then
		vim.notify("YT Control: Nothing to undo", vim.log.levels.INFO)
		return
	end
	local lists, name = load(), entry.name
	local list = lists[name]
	if not entry.indices then
		if list then
			vim.notify(string.format("YT Control: Rename '%s' first; the deleted playlist has the same name", name), vim.log.levels.WARN)
			return
		end
		lists[name] = entry.tracks
	else
		-- Another Neovim may have changed the playlist since.
		list = list or {}
		lists[name] = list
		local present = {}
		for _, item in ipairs(list) do present[item.url] = true end
		for i, item in ipairs(entry.tracks) do
			if not present[item.url] then table.insert(list, math.min(entry.indices[i], #list + 1), item) end
		end
	end
	if not save(lists) then return end
	table.remove(removed)
	if not entry.indices then
		vim.notify(string.format("YT Control: Restored playlist '%s'", name), vim.log.levels.INFO)
		return name
	end
	for index, item in ipairs(list) do
		if item.url == entry.tracks[1].url then return name, index end
	end
end

--- Keep what undo_remove() knows in line with a playlist's new name.
function M.renamed(old, new)
	for _, entry in ipairs(removed) do
		if entry.name == old then entry.name = new end
	end
end

--- Swap a track with the one before (-1) or after it (1).
---@param playlist_name string
---@param index number
---@param delta number
---@param url string  the track expected there, in case the file has changed
---@return boolean moved
function M.move_track(playlist_name, index, delta, url)
	local lists = load()
	local list = lists[playlist_name] or {}
	local target = index + delta
	if not list[index] or list[index].url ~= url or not list[target] then return false end
	list[index], list[target] = list[target], list[index]
	return save(lists)
end

--- Ask for an existing or new playlist
---@param prompt string
---@param callback fun(playlist_name: string)
local function pick_playlist(prompt, callback)
	local lists = M.get_all()
	local list_names = vim.tbl_keys(lists)
	table.sort(list_names)
	table.insert(list_names, 1, "[Create New Playlist]")

	vim.ui.select(list_names, {
		prompt = prompt,
	}, function(choice)
		if not choice then
			return
		end

		if choice == "[Create New Playlist]" then
			vim.schedule(function()
				vim.ui.input({ prompt = "New Playlist Name: " }, function(input)
					if input and vim.trim(input) ~= "" then
						callback(vim.trim(input))
					end
				end)
			end)
		else
			callback(choice)
		end
	end)
end

--- Helper to prompt selecting/creating a playlist to save a track
function M.prompt_save(track)
	if not track or not track.url or track.url == "" then
		vim.notify("YT Control: Invalid track to save", vim.log.levels.ERROR)
		return
	end
	pick_playlist("Save to Playlist:", function(name)
		M.add_track(name, track)
	end)
end

--- Prompt for a playlist to save the whole queue to
function M.prompt_save_queue()
	local tracks = queue_tracks()
	if not tracks then return end
	pick_playlist(string.format("Save queue (%d tracks) to playlist:", #tracks), function(name)
		M.add_tracks(name, tracks)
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

	for _, t in ipairs(tracks) do state_mod.remember(t) end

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
