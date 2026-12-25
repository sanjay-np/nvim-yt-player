---@mod yt-player.state Centralized playback state
local M = {}

local uv = vim.uv or vim.loop

M.config = {}

M.current = {
	title = nil,
	artist = nil,
	album = nil,
	duration = 0,
	position = 0,
	playing = false,
	volume = 100,
	muted = false,
	speed = 1,
	connected = false,
	playlist = {},
	playlist_pos = 0,
	playlist_count = 0,
	playlist_meta = {},
	artist_map = {},
	duration_map = {},
	channel_map = {},
	chapters = {},
	even_volume = false,
	radio_enabled = true,
	radio_fetching = false,
}

function M.setup(config)
	M.config = config
	M.current.even_volume = config.even_volume == true
	if M.config.radio and M.config.radio.enabled ~= nil then
		M.current.radio_enabled = M.config.radio.enabled ~= false
	end
end

-- Throttle statusline redraws to max 5/sec
local last_redraw = 0

-- Titles shown while a track loads or after it ends, plus the raw URL/filename
-- mpv reports before yt-dlp resolves the real title. None is a track change.
local PLACEHOLDER_TITLES = { ["Loading..."] = true, ["Finished"] = true, ["Unknown"] = true }

function M.is_track_title(title)
	return type(title) == "string"
		and vim.trim(title) ~= ""
		and not PLACEHOLDER_TITLES[title]
		and not title:match("^https?://")
		and not title:match("^ytdl://")
		and not title:match("^watch%?v=")
		-- Pre-load media-title for youtu.be links is the bare 11-char video ID.
		and not (title:match("^[%w_-]+$") and #title == 11)
end

--- Keep what is known about a track. mpv's queue only holds URLs, plus titles
--- for entries it has already opened.
---@param item table { url: string, title?: string, channel?: string, channel_url?: string, duration?: number }
function M.remember(item)
	local state, url = M.current, item.url
	for _, name in ipairs({ "playlist_meta", "artist_map", "duration_map", "channel_map" }) do
		state[name] = state[name] or {}
	end
	local title = item.title
	if type(title) == "string" and title ~= "" and title ~= "Unknown" and not title:match("^%a+://") then
		state.playlist_meta[url] = title
	end
	if item.channel and item.channel ~= "" then
		state.artist_map[url] = item.channel
	end
	if item.channel_url then
		state.channel_map[url] = { name = item.channel, url = item.channel_url }
	end
	local duration = tonumber(item.duration)
	if duration and duration > 0 then
		state.duration_map[url] = duration
	end
end

--- Length of a queue, playlist, history or search item in seconds, 0 if unknown.
---@param item table
---@return number
function M.track_duration(item)
	local duration = tonumber(item.duration or item.length_sec)
	if duration and duration > 0 then return duration end
	return (M.current.duration_map or {})[item.filename or item.url] or 0
end

function M.update(data)
	-- Track-change notifications are emitted by the mpv title/metadata handler,
	-- once both the real title and the new track's artist are known.
	local playing_changed = data.playing ~= nil and data.playing ~= M.current.playing
	-- Shallow merge (avoids tbl_deep_extend overhead on frequent time-pos updates)
	for k, v in pairs(data) do
		M.current[k] = v
	end

	-- Trigger Radio check on track/playlist updates
	if data.playlist_pos or data.playlist then
		pcall(function()
			require("yt-player.radio").check_and_trigger()
		end)
	end

	local now = uv.now()
	if playing_changed or now - last_redraw > 200 then
		last_redraw = now
		pcall(vim.cmd, "redrawstatus!")
	end
end

function M.set_idle()
	local state = M.current
	state.title, state.artist, state.album, state.metadata = nil, nil, nil, nil
	state.playing, state.position, state.duration = false, 0, 0
	state.playlist_pos = -1
	pcall(vim.cmd, "redrawstatus!")
end

function M.set_connected(connected)
	M.current.connected = connected
	if connected then
		pcall(vim.cmd, "redrawstatus!")
	else
		M.current.playlist, M.current.playlist_count = {}, 0
		M.current.chapters = {}
		M.set_idle()
	end
end

function M.repeat_mode(state)
	state = state or M.current
	if state.loop_file and state.loop_file ~= "no" then return "Track" end
	if state.loop_playlist and state.loop_playlist ~= "no" then return "Queue" end
	return "Off"
end

function M.get_current()
	return M.current
end

return M
