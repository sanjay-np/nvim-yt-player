---@mod yt-player Plugin entry point
local M = {}

M.config = {
	statusline = {
		enabled = true,
		format = "{icon} {title} - {artist} [{position}/{duration}]",
		icon_playing = "▶",
		icon_paused = "⏸",
		truncate_title = 30,
		progress_width = 10,
	},

	search = {
		limit = 10,
	},

	notifications = {
		enabled = true,
		notify_on_track_change = true,
		format = "▶ {title} - {artist}",
		icon_playing = "▶",
		timeout = 3000,
	},

	player = {
		queue_display_limit = 10, -- Minimum/Maximum number of upcoming tracks to show in the player UI
	},

	keymaps = {
		enabled = false,
		prefix = "<leader>y",
		play = "p",
		pause = "s",
		toggle = "t",
		next = "n",
		prev = "b",
		mute = "m",
		volume_up = "+",
		volume_down = "-",
		seek_forward = "f",
		seek_backward = "r",
		speed_up = ">",
		speed_down = "<",
	},

	radio = {
		enabled = true,
		limit = 5,
	},

	youtube = {
		-- Leave empty to let yt-dlp choose the playback clients.
		player_client = "",
		-- Browser whose YouTube login to use for playback and playlist imports,
		-- e.g. "firefox" or "chrome:Profile 1". Leave empty to stay signed out.
		cookies_from_browser = "",
	},

	-- Continue tracks of at least this many minutes where you left them. Set to
	-- false to always start at the beginning.
	remember_position = 20,

	-- Look up the next track while the current one plays, for a shorter gap. Set to
	-- false to look it up only when it is due.
	prefetch = true,

	even_volume = false, -- Set to true to play quiet and loud tracks equally loud

	keep_playing = false, -- Set to true to keep the music on after the last Neovim closes

	sponsorblock = false, -- Set to true to enable auto-skipping

	sleep = {
		-- What `:YT sleep <duration>` does when it fires: "pause" or "stop".
		action = "pause",
	},

	ui = {
		nerd_fonts = "auto", -- true, false, or "auto"
		theme = "auto", -- "auto" (follows the editor background), "light", "dark"
		border = "rounded", -- "rounded", "single", "double", "solid", "none"
		visualizer = "wave", -- "wave", "bars", "dots", "none"
		cover_art = true, -- Display YouTube thumbnails in the Deck, mini player, and Search
		mini = {
			position = "top_right", -- "top_right", "bottom_right", "center"
			width = 54,
		},
	},
}

function M.setup(opts)
	M.config = vim.tbl_deep_extend("force", M.config, opts or {})

	require("yt-player.ui.theme").setup(M.config.ui)

	M.mpv = require("yt-player.mpv")
	M.state = require("yt-player.state")
	M.status = require("yt-player.status")

	M.mpv.setup(M.config)
	M.state.setup(M.config)
	require("yt-player.notify").setup(M.config.notifications)
	M.status.setup(M.config.statusline)
	require("yt-player.commands").setup(M.config)

	local player_opts = vim.tbl_deep_extend("force", M.config.player or {}, {
		visualizer_style = M.config.ui.visualizer,
		position = M.config.ui.mini and M.config.ui.mini.position or "top_right",
		width = M.config.ui.mini and M.config.ui.mini.width or 54,
	})
	require("yt-player.player").setup(player_opts)

	if M.config.keymaps.enabled then
		require("yt-player.keymaps").setup(M.config.keymaps)
	end

	vim.g.yt_control_loaded = true

	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = vim.api.nvim_create_augroup("YTControlCleanup", { clear = true }),
		callback = function()
			pcall(function()
				require("yt-player.session").save()
			end)
			-- May hand a running sleep timer over to mpv, so stop that afterwards.
			pcall(function()
				M.mpv.shutdown()
			end)
			pcall(function()
				require("yt-player.sleep").stop()
			end)
		end,
	})
end

--- Send a raw mpv IPC command table
function M.command(cmd_table)
	return M.mpv.send_command(cmd_table)
end

--- Cycle repeat, disabling the previous loop before enabling the next one.
---@return string|nil mode New mode if the commands were sent or queued
function M.cycle_repeat()
	local mode = require("yt-player.state").repeat_mode()
	local function set_loop(property, value)
		return M.command({ "set_property", property, value })
	end
	if mode == "Track" then
		if set_loop("loop-file", "no") and set_loop("loop-playlist", "inf") then return "Queue" end
	elseif mode == "Queue" then
		if set_loop("loop-playlist", "no") then return "Off" end
	else
		if set_loop("loop-file", "inf") then return "Track" end
	end
end

--- Load a URL or search into mpv
function M.load(url, item)
	if item then
		-- Radio can finish its Mix request before mpv reports the media title.
		M.state.remember({ url = url, title = item.title, channel = item.channel, duration = item.duration })
	end
	return M.mpv.load_url(url)
end

--- Append a track to the mpv queue (or start playback if mpv isn't running).
---@param item table { url: string, title: string|nil, channel: string|nil, duration: number|nil }
---@param silent boolean|nil
function M.queue(item, silent)
	if not item or not item.url or item.url == "" then
		return
	end
	local mpv = M.mpv
	M.state.remember(item)
	if not mpv.attach_if_running() then
		return mpv.load_url(item.url)
	end
	if not mpv.send_command({ "loadfile", item.url, "append-play" }) then
		return false
	end
	if not silent then
		vim.notify("YT Control: Queued → " .. (item.title or item.url), vim.log.levels.INFO)
	end
	return true
end

--- Queue tracks to play right after the current one, keeping their order.
--- Starts playing the first one if nothing is playing.
---@param items table[] list of { url: string, title: string|nil, channel: string|nil, duration: number|nil }
---@return number queued
function M.play_next(items)
	local mpv, state = M.mpv, M.state.current
	local tracks = vim.tbl_filter(function(item)
		return type(item.url) == "string" and item.url ~= ""
	end, items)
	local queued = 0
	local running = mpv.attach_if_running()
	if not running or (state.connected and (state.playlist_pos or 0) < 0) then
		-- No current track to follow: the first one starts, the rest line up.
		for _, item in ipairs(tracks) do
			if M.queue(item, true) then queued = queued + 1 end
		end
		return queued
	end

	for _, item in ipairs(tracks) do M.state.remember(item) end
	if mpv.can_insert_next() then
		-- Each track goes directly after the current one, so insert the last first.
		for index = #tracks, 1, -1 do
			if mpv.send_command({ "loadfile", tracks[index].url, "insert-next-play" }) then queued = queued + 1 end
		end
		return queued
	end
	-- Older mpv can only append, so move each track up from the end of the queue.
	local count, target = #(state.playlist or {}), (state.playlist_pos or 0) + 1
	for _, item in ipairs(tracks) do
		if mpv.send_command({ "loadfile", item.url, "append-play" }) then
			if count > target then
				mpv.send_command({ "playlist-move", count + queued, target + queued })
			end
			queued = queued + 1
		end
	end
	return queued
end

-- Tracks removed from the queue, newest last.
local removed = {}

--- Remove a track from the queue; undo_remove() brings it back.
---@param index number
---@return boolean removed
function M.remove(index)
	local state = require("yt-player.state").current
	local queue = vim.list_slice(state.playlist or {})
	local item, current = queue[index], (state.playlist_pos or 0) + 1
	if not item or not require("yt-player.mpv").send_command({ "playlist-remove", index - 1 }) then return false end
	table.insert(removed, { item = item, index = index, position = index == current and state.position or nil })
	-- mpv reports the new queue a moment later. The next removal can come sooner.
	table.remove(queue, index)
	state.playlist = queue
	if index < current then state.playlist_pos = current - 2
	elseif index == current and index > #queue then state.playlist_pos = -1 end
	return true
end

--- Put the track removed last back where it was, without interrupting another.
---@return number|nil index  where it is now
function M.undo_remove()
	local mpv, state_mod = require("yt-player.mpv"), require("yt-player.state")
	local state, entry = state_mod.current, removed[#removed]
	if not entry then
		vim.notify("YT Control: Nothing to undo", vim.log.levels.INFO)
		return
	end
	local queue = vim.list_slice(state.playlist or {})
	local url, title, count = entry.item.filename, entry.item.title, #queue
	local index = math.min(entry.index, count + 1)
	if entry.position and (state.playlist_pos or 0) < 0 then
		-- It was playing and nothing took its place, so go on from there.
		mpv.load_with_seek(url, "append-play", entry.position)
	elseif not mpv.send_command({ "loadfile", url, "append" }) then
		return
	end
	if index <= count then mpv.send_command({ "playlist-move", count, index - 1 }) end
	table.remove(removed)
	state_mod.remember({ url = url, title = title })
	table.insert(queue, index, { filename = url, title = title })
	state.playlist = queue
	if (state.playlist_pos or 0) >= index - 1 then state.playlist_pos = state.playlist_pos + 1 end
	return index
end

--- The queue was replaced, so its removed tracks have no place to go back to.
function M.forget_removed()
	removed = {}
end

-- The statusline helpers run on every redraw, possibly before setup() (e.g.
-- lualine loads first and :YT later runs setup), so they must not assume it ran.

function M.statusline()
	return M.status and M.status.get_statusline() or ""
end

function M.get_state()
	return require("yt-player.state").get_current()
end

function M.is_connected()
	return M.mpv ~= nil and M.mpv.is_running() and M.mpv.ipc_connected
end

return M
