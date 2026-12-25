---@mod yt-player.positions Continue long tracks where they were left
local M = {}

local utils = require("yt-player.utils")
local state_mod = require("yt-player.state")

-- Seconds from the start or end of a track within which there is no place to keep.
local MARGIN = 60
local MAX_ENTRIES = 200

-- The track mpv is loading or playing: { id, url, loaded, duration, position },
-- `start` until it has begun there, and `saved`, the position on disk.
local track

local function store_path()
	return vim.fn.stdpath("data") .. "/yt-player-positions.json"
end

--- Every link to a video leads to the same place.
local function key(url)
	return utils.extract_video_id(url) or url
end

--- Shortest track to remember in seconds, nil when turned off.
local function min_length()
	local minutes = require("yt-player").config.remember_position
	if minutes == true then minutes = 20 end
	return type(minutes) == "number" and minutes > 0 and minutes * 60 or nil
end

--- Where to continue a track, nil to play it from the start.
---@param url string
---@return number|nil seconds
function M.get(url)
	local min = min_length()
	-- A link to a certain moment says where to start itself.
	if not min or url:find("[?&#]t=") or url:find("[?&]start=") then return end
	local entry = utils.read_json_cached(store_path(), "positions")[key(url)]
	if type(entry) ~= "table" or (tonumber(entry.duration) or 0) < min then return end
	return tonumber(entry.position)
end

--- Keep the place in the current track, or drop it once the track is finished.
function M.save()
	local min = min_length()
	if not min or not track or not track.url or (track.duration or 0) < min then return end
	local position = track.position
	if not position or position < MARGIN or position == track.saved then return end
	track.saved = position

	local name, finished = key(track.url), track.duration - position < MARGIN
	utils.with_file_lock(store_path(), function()
		local entries = utils.read_json_store(store_path(), "positions")
		if finished and not entries[name] then return end
		entries[name] = not finished
			and { position = math.floor(position), duration = math.floor(track.duration), at = os.time() } or nil
		local names = vim.tbl_keys(entries)
		if #names > MAX_ENTRIES then
			table.sort(names, function(a, b) return (entries[a].at or 0) > (entries[b].at or 0) end)
			for index = MAX_ENTRIES + 1, #names do entries[names[index]] = nil end
		end
		utils.atomic_write_json(store_path(), entries)
	end)
end

function M.clear()
	os.remove(store_path())
end

--- Find out which track is loading, and have it start at its place.
---@param fallback string|nil  its URL, for an mpv that doesn't tell queue entries apart
local function identify(fallback)
	if track.url then return end
	for _, item in ipairs(track.id and state_mod.current.playlist or {}) do
		if item.id == track.id then track.url = item.filename end
	end
	if not track.id then track.url = fallback end
	if not track.url then return end

	local mpv = require("yt-player.mpv")
	track.start = not mpv.will_seek(track.id, track.url) and M.get(track.url) or nil
	if track.start and not track.loaded then
		-- Rather than seeking later: nothing is heard or downloaded in vain.
		mpv.send_command({ "set_property", "file-local-options/start", tostring(track.start) })
	end
end

local function check_start()
	local start = track.start
	if track.position < start - 5 then
		-- The option came too late, so seek. A live stream has no such place.
		if not track.duration then return end
		track.start = nil
		if track.duration < start then return end
		require("yt-player.mpv").send_command({ "seek", start, "absolute" })
	end
	track.start = nil
	-- The message with the track's title follows within about half a second and
	-- would replace this one.
	local current = track
	vim.defer_fn(function()
		if track ~= current then return end
		require("yt-player.notify").info(string.format("Continuing at %s (:YT seek 0 starts over)", utils.format_time(start)))
	end, 1000)
end

---@param id number|nil  mpv's ID of the queue entry
function M.on_start(id)
	track = { id = id }
	identify()
end

---@param url string
function M.on_loaded(url)
	if not track then return end
	track.loaded = true
	identify(url)
end

function M.on_end()
	M.save()
	track = nil
end

--- Follow the properties of mpv that matter here.
---@param name string
---@param value any
function M.observe(name, value)
	if name == "playlist" and track then
		identify()
	elseif name == "playlist" then
		-- This Neovim connected in the middle of a track.
		for _, item in ipairs(value or {}) do
			if item.playing then
				local duration = state_mod.current.duration or 0
				track = { id = item.id, url = item.filename, loaded = true, duration = duration > 0 and duration or nil }
			end
		end
	elseif track and type(value) == "number" then
		if name == "duration" then track.duration = value end
		if name == "time-pos" and track.loaded then
			track.position = value
			if track.start then check_start() end
		end
	end
end

return M
