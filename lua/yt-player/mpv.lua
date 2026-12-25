local M = {}

local uv = vim.uv or vim.loop
local state_mod = require("yt-player.state")
local yt_utils = require("yt-player.utils")
local positions = require("yt-player.positions")

M.config = {}
M.mpv_job_id = nil
M.ipc_pipe = nil
M.ipc_connected = false
M.ipc_socket_path = vim.fn.stdpath("cache") .. "/nvim-yt-player/ipc.sock"
M.client_registry_path = vim.fn.stdpath("cache") .. "/nvim-yt-player/clients.json"
M.is_external_client = false
M.current_url = ""

M.shutting_down = false
M.version = nil -- e.g. "mpv v0.42.0", known once connected

-- IPC buffer (mpv sends JSON strings separated by newlines)
local ipc_buffer = ""
local ipc_generation = 0
local IPC_BUFFER_MAX = 1024 * 1024 -- 1MB limit to prevent unbounded growth

-- Pending commands to send once IPC is connected
local pending_commands = {}

-- Map request_id to property names so we can parse asynchronous get_property responses
local request_id_counter = 0
M.request_map = {}

-- mpv's pause setting persists across tracks, even while the UI shows loading or EOF.
local last_pause = nil
local idle = false
local entry_id, pending_seek, pending_title
-- A real title is recorded/notified once, after the current file's metadata
-- (and therefore its artist) has arrived.
local pending_track, metadata_ready, real_title_seen, track_title
local track_seq = 0

-- Error log lines for the current file. yt-dlp's reason for a failure arrives
-- here just before the end-file event, which only carries a generic error.
local load_errors = {}
-- The track a new player starts with, until IPC is connected.
local startup_url
-- Receives mpv's output while send_last() waits for a reply.
local on_last_data
-- An offline queue fails track after track; stop notifying after a few in a row.
local MAX_REPORTED_FAILURES = 3
local failures = 0
-- The last track played to its end, rather than being stopped or failing.
local finished = false

-- Properties stored in mpv itself, so every attached Neovim sees one value.
-- Needs mpv 0.36+; on older versions each instance keeps its own.
local SHARED_PREFIX = "user-data/yt-player/"
local shared_handlers = {
	[SHARED_PREFIX .. "radio"] = "yt-player.radio",
	[SHARED_PREFIX .. "sleep"] = "yt-player.sleep",
}

--- Publish a value to every Neovim attached to this player.
---@param name string  "radio" or "sleep"
---@param value any
function M.share(name, value)
	if M.is_running() then
		M.send_command({ "set_property", SHARED_PREFIX .. name, value })
	end
end

--- Seek once on file-loaded, never on a later replay of the same queue entry.
function M.load_with_seek(filename, mode, position)
	request_id_counter = request_id_counter + 1
	pending_seek = { request_id = request_id_counter, filename = filename, position = position }
	if not M.send_command({ "loadfile", filename, mode }, request_id_counter) then
		pending_seek = nil
	end
end

--- Whether load_with_seek() already takes care of where an entry starts.
---@param id number|nil
---@param url string
---@return boolean
function M.will_seek(id, url)
	if not pending_seek then return false end
	if pending_seek.id then return pending_seek.id == id end
	return pending_seek.filename == url
end

--- Whether the queue is where the user left it. While a resumed track loads or
--- tracks fail one after another, as they do offline, the saved place is better.
---@return boolean
function M.is_settled()
	local loading = pending_seek and (not pending_seek.id or pending_seek.id == entry_id)
	return not loading and failures == 0
end

local function read_registry()
	local data, _ = yt_utils.read_json_file(M.client_registry_path, {})
	return type(data) == "table" and data or {}
end

local function write_registry(data)
	yt_utils.atomic_write_json(M.client_registry_path, data)
end

local function with_registry_lock(fn)
	return yt_utils.with_file_lock(M.client_registry_path, fn)
end

local function cleanup_registry()
	local clients = read_registry()
	local active = {}
	for _, pid in ipairs(clients) do
		if type(pid) == "number" and uv.kill(pid, 0) == 0 then
			table.insert(active, pid)
		end
	end
	write_registry(active)
	return active
end

local function register_client()
	with_registry_lock(function()
		local active = cleanup_registry()
		local my_pid = vim.fn.getpid()
		for _, pid in ipairs(active) do
			if pid == my_pid then return end
		end
		table.insert(active, my_pid)
		write_registry(active)
	end)
end

local function unregister_client()
	return with_registry_lock(function()
		local clients = read_registry()
		local active = {}
		local my_pid = vim.fn.getpid()
		for _, pid in ipairs(clients) do
			if pid ~= my_pid and type(pid) == "number" and uv.kill(pid, 0) == 0 then
				table.insert(active, pid)
			end
		end
		write_registry(active)
		return active
	end)
end

--- True when an mpv process is accepting connections on the shared socket.
--- sockconnect is synchronous, so callers get a definite answer before deciding
--- whether to spawn a new player.
local function socket_is_live()
	if vim.fn.getftype(M.ipc_socket_path) ~= "socket" then
		return false
	end
	local ok, chan = pcall(vim.fn.sockconnect, "pipe", M.ipc_socket_path, { rpc = false })
	if ok and type(chan) == "number" and chan > 0 then
		pcall(vim.fn.chanclose, chan)
		return true
	end
	return false
end

--- Tells the running player from earlier ones: each creates its own socket file.
---@return string|nil
function M.player_id()
	local stat = uv.fs_stat(M.ipc_socket_path)
	return stat and table.concat({ stat.ino, stat.mtime.sec, stat.mtime.nsec }, ":") or nil
end

--- Control an mpv started by another Neovim instance instead of owning one.
local function attach_to_running()
	M.is_external_client = true
	register_client()
	-- mpv's queue only holds URLs; the session has the titles that go with them.
	pcall(function()
		require("yt-player.session").recall()
	end)
	M._connect_ipc_with_retry(0)
end

--- Attach to a player started by another instance after this one launched.
---@return boolean attached  true if this instance now controls a running player
function M.attach_if_running()
	if M.is_running() then
		return true
	end
	if M.shutting_down or not socket_is_live() then
		return false
	end
	attach_to_running()
	return true
end

function M.setup(config)
	M.config = config
	M.shutting_down = false

	-- Ensure cache directory exists
	local cache_dir = vim.fn.stdpath("cache") .. "/nvim-yt-player"
	if vim.fn.isdirectory(cache_dir) == 0 then
		vim.fn.mkdir(cache_dir, "p")
	end

	-- Re-running setup (e.g. re-sourcing the config) must not open a second
	-- IPC connection alongside the one already in use.
	if M.is_running() or M.ipc_pipe then
		return
	end

	-- Auto-connect if another instance is already running mpv
	if socket_is_live() then
		attach_to_running()
	end
end

-- A minimal SponsorBlock script for mpv. It is written to the cache directory
-- and rewritten whenever this text changes, so fixes reach existing installs.
local SPONSORBLOCK_SCRIPT = [[
local mp = require 'mp'
local utils = require 'mp.utils'
local msg = require 'mp.msg'

-- JSON array of categories, percent-encoded: curl treats a raw "[" as URL globbing.
local CATEGORIES = "%5B%22sponsor%22%2C%22intro%22%2C%22outro%22%2C%22interaction%22%2C%22selfpromo%22%2C%22music_offtopic%22%5D"

local segments = nil
local current_id = nil

local function video_id_from(path)
    for _, pattern in ipairs({ "v=([%w_%-]+)", "youtu%.be/([%w_%-]+)", "embed/([%w_%-]+)", "shorts/([%w_%-]+)" }) do
        local id = path:match(pattern)
        if id then return id end
    end
end

mp.register_event("file-loaded", function()
    segments = nil
    local video_id = video_id_from(mp.get_property("path", ""))
    current_id = video_id
    if not video_id or #video_id ~= 11 then return end

    msg.info("Fetching SponsorBlock for " .. video_id)
    local url = "https://sponsor.ajay.app/api/skipSegments?videoID=" .. video_id .. "&categories=" .. CATEGORIES

    mp.command_native_async({
        name = "subprocess",
        args = {"curl", "-sf", "--globoff", url},
        capture_stdout = true,
        playback_only = false,
    }, function(success, res)
        -- Ignore a late reply for a track that is no longer playing.
        if video_id ~= current_id then return end
        if success and res.status == 0 and res.stdout and res.stdout ~= "" then
            local parsed = utils.parse_json(res.stdout)
            if type(parsed) == "table" then
                segments = parsed
                msg.info("SponsorBlock segments loaded for " .. video_id)
            end
        end
    end)
end)

mp.add_periodic_timer(1, function()
    if not segments then return end
    local pos = mp.get_property_number("time-pos")
    if not pos then return end

    for _, seg in ipairs(segments) do
        if seg.segment and pos >= seg.segment[1] and pos < seg.segment[2] then
            msg.info("Skipping sponsor segment: " .. seg.category)
            mp.set_property_number("time-pos", seg.segment[2])
            mp.osd_message("Skipped " .. seg.category, 3)
            return
        end
    end
end)
]]

local function ensure_sponsorblock_script()
	local script_path = vim.fn.stdpath("cache") .. "/yt_sponsorblock.lua"
	local existing = io.open(script_path, "r")
	if existing then
		local content = existing:read("*a")
		existing:close()
		if content == SPONSORBLOCK_SCRIPT then
			return script_path
		end
	end

	yt_utils.ensure_dir(script_path)
	local f = io.open(script_path, "w")
	if f then
		f:write(SPONSORBLOCK_SCRIPT)
		f:close()
		return script_path
	end
	return nil
end
M._ensure_sponsorblock_script = ensure_sponsorblock_script

--- Start mpv with IPC enabled. If a url is provided, it plays before anything
--- queued in the meantime.
---@param url string|nil  Optional URL to play immediately
function M.start(url)
	if M.shutting_down then
		return false
	end

	if M.is_running() then
		if url then
			M.load_url(url)
		end
		register_client()
		return true
	end

	-- Another Neovim instance may have started mpv after this one ran setup().
	-- Attach to it: a second mpv would take over the socket path while the
	-- first kept playing, leaving two players running at once.
	if socket_is_live() then
		attach_to_running()
		if url then
			M.send_command({ "loadfile", url, "replace" })
		end
		return true
	end

	-- Ensure yt-dlp and mpv exist
	if vim.fn.executable("mpv") == 0 then
		vim.notify("YT Control: mpv is not installed or not in PATH", vim.log.levels.ERROR)
		return false
	end
	if vim.fn.executable("yt-dlp") == 0 then
		vim.notify("YT Control: yt-dlp is not installed or not in PATH", vim.log.levels.ERROR)
		return false
	end

	-- Nothing is listening, so any socket file left behind is stale
	vim.fn.delete(M.ipc_socket_path)

	local cmd = {
		"mpv",
		"--no-video",
		"--no-terminal",
		"--volume-max=100", -- mpv allows 130 by default; `:YT volume` stops at 100
		"--input-ipc-server=" .. M.ipc_socket_path,
	}

	-- Only override yt-dlp's playback clients when explicitly configured.
	local client = M.config.youtube and M.config.youtube.player_client
	if type(client) == "string" and client ~= "" then
		table.insert(cmd, "--ytdl-raw-options-append=extractor-args=youtube:player_client=" .. client)
	end
	local browser = require("yt-player.ytdlp").cookies_browser()
	if browser then
		table.insert(cmd, "--ytdl-raw-options-append=cookies-from-browser=" .. browser)
	end

	register_client()
	if M.config.sponsorblock then
		local script_path = ensure_sponsorblock_script()
		if script_path then
			table.insert(cmd, "--script=" .. script_path)
		end
	end

	local prefetch = M.config.prefetch ~= false and require("yt-player.prefetch").install()
	if prefetch then
		table.insert(cmd, "--script=" .. prefetch)
	end

	-- Wait for the first track, and stay alive after `:YT stop`, a failed track or
	-- the end of the queue.
	table.insert(cmd, "--idle=yes")

	local stderr_lines = {}

	M.mpv_job_id = vim.fn.jobstart(cmd, {
		detach = true,
		on_stderr = function(_, data)
			if data then
				for _, line in ipairs(data) do
					if line ~= "" then
						stderr_lines[#stderr_lines + 1] = line
					end
				end
			end
		end,
		on_exit = function(job_id, code)
			-- A job abandoned after a failed IPC connect can exit after a newer
			-- player has started; it must not tear down the newer one's state.
			if M.mpv_job_id ~= job_id then
				return
			end
			M.mpv_job_id = nil
			M.ipc_connected = false
			-- The player this Neovim controlled is gone; stop advertising a live
			-- client so the next instance can clean up its own player.
			pcall(unregister_client)
			M._cleanup_ipc()
			state_mod.set_connected(false)
			if code ~= 0 and code ~= 143 and code ~= 15 and not M.shutting_down then
				vim.schedule(function()
					local err_msg = #stderr_lines > 0 and ("\n" .. table.concat(stderr_lines, "\n")) or ""
					vim.notify("YT Control: mpv exited (code " .. code .. ")" .. err_msg, vim.log.levels.WARN)
				end)
			end
		end,
	})

	if M.mpv_job_id <= 0 then
		vim.notify("YT Control: Failed to start mpv process", vim.log.levels.ERROR)
		M.mpv_job_id = nil
		return false
	end

	-- Not on mpv's command line: its socket opens before it plays that, so a track
	-- queued right after this one could start instead.
	startup_url = url

	-- Wait briefly for socket to be created by mpv, then connect IPC
	M._connect_ipc_with_retry(0)

	return true
end

function M.is_running()
	return M.mpv_job_id ~= nil or M.is_external_client
end

--- Try to connect to IPC socket with retries (mpv needs a moment to create it)
---@param attempt number  Current retry attempt
function M._connect_ipc_with_retry(attempt)
	if M.shutting_down then
		return
	end
	if not M.is_running() then
		return
	end

	-- Playback starts once connected, so check often. Give up after 5 seconds.
	local max_attempts = 100
	local delay = 50 -- ms between retries
	local generation = ipc_generation

	vim.defer_fn(function()
		if generation ~= ipc_generation or M.shutting_down or not M.is_running() then
			return
		end

		M.ipc_pipe = uv.new_pipe(false)
		M.ipc_pipe:connect(M.ipc_socket_path, function(err)
			if generation ~= ipc_generation then return end
			if err then
				-- Clean up failed pipe
				pcall(function()
					if M.ipc_pipe and not M.ipc_pipe:is_closing() then
						M.ipc_pipe:close()
					end
				end)
				M.ipc_pipe = nil

				if attempt < max_attempts then
					vim.schedule(function()
						if generation ~= ipc_generation then return end
						M._connect_ipc_with_retry(attempt + 1)
					end)
				else
					vim.schedule(function()
						if generation ~= ipc_generation or M.shutting_down then
							return
						end
						local owned = M.mpv_job_id ~= nil
						if owned then
							local id = M.mpv_job_id
							M.mpv_job_id = nil
							pcall(vim.fn.jobstop, id)
						end
						pcall(unregister_client)
						M._cleanup_ipc()
						state_mod.set_connected(false)
						-- Only remove the socket of a player we started; an external
						-- client must not unlink another instance's live socket.
						if owned then
							vim.fn.delete(M.ipc_socket_path)
						end
					end)
				end
				return
			end

			-- Successfully connected!
			M.ipc_connected = true

			vim.schedule(function()
				if generation ~= ipc_generation or M.shutting_down then
					return
				end
				state_mod.set_connected(true)
				vim.notify("YT Control: Connected to mpv", vim.log.levels.INFO)

				-- Undo what leave_playing() set, before the queue can end
				M.send_command({ "set_property", "idle", "yes" })

				-- Report why a track fails (see load_errors)
				M.send_command({ "request_log_messages", "error" })

				-- Another Neovim's player keeps its own setting.
				if M.mpv_job_id and state_mod.current.even_volume then
					require("yt-player.even_volume").apply(true)
				end

				-- "append-play" keeps what another Neovim may already have queued
				if startup_url then
					M.send_command({ "loadfile", startup_url, "append-play" })
					startup_url = nil
				end

				-- Enable property observers
				M.send_command({ "observe_property", 14, "idle-active" })
				M.send_command({ "observe_property", 1, "time-pos" })
				M.send_command({ "observe_property", 2, "pause" })
				M.send_command({ "observe_property", 3, "duration" })
				M.send_command({ "observe_property", 4, "volume" })
				M.send_command({ "observe_property", 5, "mute" })
				M.send_command({ "observe_property", 6, "speed" })
				M.send_command({ "observe_property", 7, "media-title" })
				M.send_command({ "observe_property", 8, "playlist" })
				M.send_command({ "observe_property", 9, "playlist-pos" })
				M.send_command({ "observe_property", 10, "playlist-count" })
				M.send_command({ "observe_property", 11, "loop-file" })
				M.send_command({ "observe_property", 12, "loop-playlist" })
				M.send_command({ "observe_property", 13, "metadata" })
				M.send_command({ "observe_property", 15, SHARED_PREFIX .. "radio" })
				M.send_command({ "observe_property", 16, SHARED_PREFIX .. "sleep" })
				M.send_command({ "observe_property", 17, "chapter-list" })
				M.send_command({ "observe_property", 18, "af" })

				-- Fetch initial properties directly to populate the UI state immediately
				local function fetch_prop(prop_name)
					request_id_counter = request_id_counter + 1
					M.request_map[request_id_counter] = prop_name
					M.send_command({ "get_property", prop_name }, request_id_counter)
				end

				fetch_prop("mpv-version")
				fetch_prop("idle-active")
				fetch_prop("playlist")
				fetch_prop("playlist-pos")
				fetch_prop("pause")
				fetch_prop("media-title")
				fetch_prop("duration")
				fetch_prop("volume")
				fetch_prop("speed")
				fetch_prop("loop-file")
				fetch_prop("loop-playlist")
				fetch_prop("metadata")

				-- Flush any pending commands that were queued before IPC was ready
				M._flush_pending()
				require("yt-player.session").watch()
			end)

			M.ipc_pipe:read_start(function(read_err, data)
				if generation ~= ipc_generation then
					return
				end
				if M.shutting_down then
					if on_last_data then on_last_data(data) end
					return
				end
				if read_err or not data then
					-- Read error or EOF: mpv went away. An external client has no
					-- job on_exit to report this, so mark the state disconnected here
					-- and stop counting this Neovim as a live client.
					vim.schedule(function()
						if generation ~= ipc_generation then return end
						pcall(unregister_client)
						M._cleanup_ipc()
						state_mod.set_connected(false)
					end)
					return
				end

				ipc_buffer = ipc_buffer .. data
				M._process_ipc_buffer()
			end)
		end)
	end, delay)
end

--- Flush pending commands that were queued before IPC was ready
function M._flush_pending()
	local cmds = pending_commands
	pending_commands = {}
	for _, cmd in ipairs(cmds) do
		if type(cmd) == "table" and cmd.command_list then
			M.send_command(cmd.command_list, cmd.request_id)
		else
			M.send_command(cmd)
		end
	end
end

function M._process_ipc_buffer()
	-- Safety: truncate buffer if it grows too large (prevents memory exhaustion)
	if #ipc_buffer > IPC_BUFFER_MAX then
		ipc_buffer = ipc_buffer:sub(-(IPC_BUFFER_MAX / 2))
	end

	local lines_batch = {}
	local pos = 1
	while true do
		local newline_pos = ipc_buffer:find("\n", pos)
		if not newline_pos then
			break
		end

		local line = ipc_buffer:sub(pos, newline_pos - 1)
		pos = newline_pos + 1

		if line ~= "" then
			lines_batch[#lines_batch + 1] = line
		end
	end

	if pos > 1 then
		ipc_buffer = ipc_buffer:sub(pos)
	end

	if #lines_batch > 0 then
		local generation = ipc_generation
		vim.schedule(function()
			for _, line in ipairs(lines_batch) do
				if generation ~= ipc_generation or M.shutting_down then
					return
				end
				M._handle_ipc_message(line)
			end
		end)
	end
end

-- Property-to-state-key mapping table (avoids long if-else chain)
local prop_map = {
	["time-pos"] = { key = "position", default = 0 },
	["duration"] = { key = "duration", default = 0 },
	["volume"] = { key = "volume", default = 100 },
	["mute"] = { key = "muted", default = false },
	["speed"] = { key = "speed", default = 1 },
	["media-title"] = { key = "title", default = "Unknown" },
	["playlist"] = { key = "playlist", default = {} },
	["playlist-pos"] = { key = "playlist_pos", default = 0 },
	["playlist-count"] = { key = "playlist_count", default = 0 },
	["loop-file"] = { key = "loop_file", default = false },
	["loop-playlist"] = { key = "loop_playlist", default = false },
	["metadata"] = { key = "metadata", default = {} },
	["chapter-list"] = { key = "chapters", default = {} },
}

--- Current queue entry URL, falling back to the URL we asked mpv to load.
local function active_url(current)
	local url = M.current_url or ""
	local item = current.playlist and current.playlist_pos and current.playlist[current.playlist_pos + 1]
	if item and item.filename and item.filename ~= "" then
		url = item.filename
		M.current_url = url
	end
	return url
end

--- mpv exposes artist tags for local files and uploader/channel tags for
--- YouTube media, so accept both spellings.
local function metadata_artist(tags)
	tags = type(tags) == "table" and tags or {}
	local artist = tags.artist
		or tags.Artist
		or tags.ARTIST
		or tags.album_artist
		or tags.Album_Artist
		or tags.ALBUM_ARTIST
		or tags.uploader
		or tags.Uploader
		or tags.UPLOADER
		or tags.channel
		or tags.Channel
	if type(artist) == "string" and vim.trim(artist) ~= "" then
		return vim.trim(artist)
	end
end

local function mapped_artist(current, url)
	local mapped = url ~= "" and (current.artist_map or {})[url] or nil
	if type(mapped) == "string" and vim.trim(mapped) ~= "" then
		return vim.trim(mapped)
	end
end

local function known_artist(current, url, allow_metadata)
	local mapped = mapped_artist(current, url)
	if mapped then return mapped end
	-- mpv keeps the previous file's tags until the new file reports its own,
	-- so stale metadata must never be attributed to a new untagged track.
	if allow_metadata then
		return metadata_artist(current.metadata)
	end
end

--- The most useful line mpv logged for a failed file: yt-dlp's own error if
--- there is one, otherwise the first error, otherwise mpv's generic reason.
local function failure_reason(file_error)
	local reason
	for _, text in ipairs(load_errors) do
		local ytdlp_error = text:match("^ERROR:%s*(.+)")
		if ytdlp_error then
			-- Drop the "[youtube] <id>: " prefix; the track is already named.
			reason = ytdlp_error:gsub("^%[[^%]]+%]%s*[%w_%-]+:%s*", "")
			break
		elseif not reason and not text:match("^WARNING:") then
			reason = text
		end
	end
	return yt_utils.safe_truncate(reason or file_error or "unknown error", 200)
end

--- Tell the user which track could not be played, and why.
---@param url string
---@param file_error string|nil  mpv's generic reason
local function report_failure(url, file_error)
	failures = failures + 1
	if failures > MAX_REPORTED_FAILURES then return end
	local title = (state_mod.get_current().playlist_meta or {})[url]
	if not state_mod.is_track_title(title) then
		title = url:gsub("^ytdl://ytsearch%d*:", "")
	end
	local msg = string.format("YT Control: Could not play '%s': %s", title, failure_reason(file_error))
	if failures == MAX_REPORTED_FAILURES then
		msg = msg .. "\nMore tracks are failing; further errors are hidden until one plays."
	end
	if msg:find("[Ss]ign in") and not require("yt-player.ytdlp").cookies_browser() then
		msg = msg .. "\nYouTube wants a login for this. See :help yt-player-cookies"
	end
	vim.notify(msg, vim.log.levels.ERROR)
end

--- URL of a queue entry by mpv's entry ID, falling back to the current track.
local function entry_url(id)
	local current = state_mod.get_current()
	for _, item in ipairs(id and current.playlist or {}) do
		if item.id == id and item.filename then return item.filename end
	end
	return active_url(current)
end

--- Record and notify for a real title once its artist is available.
local function finish_pending_track(track)
	if not track or track ~= pending_track then return end
	pending_track = nil
	if track.seq ~= track_seq or M.shutting_down then return end
	local current = state_mod.get_current()
	local url = active_url(current)
	if url == "" then url = track.url end
	local artist = known_artist(current, url, metadata_ready) or ""
	require("yt-player.notify").track_change(track.title, artist)
	pcall(function()
		require("yt-player.history").add({
			title = track.title,
			url = url,
			channel = artist,
			duration = current.duration or track.duration or 0,
		})
	end)
end

function M._handle_ipc_message(line)
	if M.shutting_down then
		return
	end

	local ok, msg = pcall(vim.json.decode, line)
	if not ok or type(msg) ~= "table" then
		return
	end

	-- Resolve property name and data from observers or get_property responses
	local prop_name, prop_data, is_snapshot = nil, nil, false

	if msg.event == "property-change" then
		prop_name = msg.name
		prop_data = msg.data
	elseif pending_seek and msg.request_id == pending_seek.request_id then
		if msg.error ~= "success" then
			pending_seek = nil
		elseif type(msg.data) == "table" then
			pending_seek.id = msg.data.playlist_entry_id
		end
		return
	elseif msg.request_id then
		-- Initial get_property snapshots may still hold the pre-load URL or
		-- filename and empty metadata. Only observed property updates drive
		-- track changes, so the snapshot cannot mark a raw title as final.
		is_snapshot = true
		prop_name = M.request_map[msg.request_id]
		M.request_map[msg.request_id] = nil
		if msg.error == "success" and msg.data ~= nil then
			prop_data = msg.data
		end
	end

	if prop_data == vim.NIL then prop_data = nil end
	if prop_name then
		if shared_handlers[prop_name] then
			require(shared_handlers[prop_name]).on_shared(prop_data)
			return
		end
		if prop_name == "mpv-version" then
			M.version = prop_data
			return
		end
		if prop_name == "af" then
			require("yt-player.even_volume").on_filters(prop_data)
			return
		end
		if prop_name == "idle-active" then
			idle = prop_data == true
			if idle then
				if finished then require("yt-player.session").save(true) end
				finished = false
				pending_track = nil
				track_seq = track_seq + 1
				pending_title, real_title_seen, metadata_ready = nil, false, false
				state_mod.set_idle()
			end
			return
		end
		-- Special case: "pause" is inverted to "playing"
		if prop_name == "pause" then
			if type(prop_data) == "boolean" then
				last_pause = prop_data
				state_mod.update({ playing = not idle and not prop_data })
			end
			return
		end

		if prop_name == "media-title" then
			if is_snapshot or prop_data == nil or prop_data == "" then
				return
			end
			if pending_title then
				-- Before file-loaded mpv reports the raw URL/filename, not a track.
				pending_title = prop_data
			elseif not idle then
				real_title_seen = true
				M._on_media_title(prop_data)
			end
			return
		end

		local mapping = prop_map[prop_name]
		if mapping then
			state_mod.update({ [mapping.key] = prop_data or mapping.default })
			if not is_snapshot then positions.observe(prop_name, prop_data) end
		end

		-- Backfill duration in history once resolved by yt-dlp
		if prop_name == "duration" and type(prop_data) == "number" and prop_data > 0 then
			local active_url = M.current_url or ""
			local current = state_mod.get_current()
			if current.playlist and current.playlist_pos then
				local active_item = current.playlist[current.playlist_pos + 1]
				if active_item and active_item.filename and active_item.filename ~= "" then
					active_url = active_item.filename
				end
			end
			if active_url ~= "" then
				state_mod.remember({ url = active_url, duration = prop_data })
				pcall(function()
					require("yt-player.history").update_duration(active_url, prop_data)
				end)
			end
		end

		if prop_name == "metadata" and not is_snapshot then
			local tags = type(prop_data) == "table" and prop_data or {}
			metadata_ready = true
			local current = state_mod.get_current()
			local url = active_url(current)
			local artist = mapped_artist(current, url) or metadata_artist(tags) or ""
			state_mod.update({ artist = artist, album = tags.album or tags.Album or tags.ALBUM or "" })
			if tags.channel_url and url ~= "" then
				current.channel_map[url] = { name = tags.uploader, url = tags.channel_url }
			end
			-- When mpv reports the real title through metadata before the
			-- media-title change arrives, prefer it over a raw pre-load name.
			local meta_title = type(tags.title) == "string" and vim.trim(tags.title) or ""
			if pending_track and meta_title ~= "" and meta_title ~= pending_track.title
				and state_mod.is_track_title(meta_title) then
				state_mod.update({ title = meta_title })
				pending_track.title = meta_title
				track_title = meta_title
			end
			-- Finish on the next loop tick so a media-title update from the
			-- same IPC batch replaces any provisional pre-load title first.
			if pending_track then
				local track = pending_track
				vim.schedule(function()
					finish_pending_track(track)
				end)
			end
		end
	elseif msg.event == "log-message" then
		if #load_errors < 20 and type(msg.text) == "string" and vim.trim(msg.text) ~= "" then
			load_errors[#load_errors + 1] = vim.trim(msg.text)
		end
	elseif msg.event == "start-file" then
		idle = false
		load_errors = {}
		entry_id = msg.playlist_entry_id
		positions.on_start(entry_id)
		-- media-title can arrive before the playlist changes, or for a skipped file.
		pending_title = ""
		pending_track, track_title = nil, nil
		track_seq = track_seq + 1
		metadata_ready, real_title_seen = false, false
	elseif msg.event == "file-loaded" then
		idle = false
		positions.on_loaded(active_url(state_mod.get_current()))
		load_errors, failures = {}, 0
		local fallback = pending_title
		pending_title = nil
		-- Untagged local files keep their pre-load filename, so mpv may not emit
		-- another media-title. Give the real title a moment to arrive first.
		if fallback and fallback ~= "" then
			local seq = track_seq
			vim.defer_fn(function()
				if seq ~= track_seq or real_title_seen or M.shutting_down then return end
				M._on_media_title(fallback, true)
			end, 50)
		end
		if pending_seek then
			local current = state_mod.get_current()
			local item = current.playlist[current.playlist_pos + 1]
			-- Older mpv versions do not return an entry ID from loadfile.
			if (pending_seek.id and pending_seek.id == entry_id)
				or (not pending_seek.id and item and item.filename == pending_seek.filename) then
				M.send_command({ "seek", pending_seek.position, "absolute" })
				pending_seek = nil
			elseif not pending_seek.id then
				-- A different file loaded first: the seek target was superseded.
				pending_seek = nil
			end
		end
		-- An unchanged pause setting won't trigger another property-change.
		if last_pause ~= nil then
			state_mod.update({ playing = not last_pause })
		end
	elseif msg.event == "end-file" then
		positions.on_end()
		finished = msg.reason == "eof"
		if msg.reason == "error" then
			report_failure(entry_url(msg.playlist_entry_id), msg.file_error)
		end
		if pending_seek and pending_seek.id and pending_seek.id == msg.playlist_entry_id then
			pending_seek = nil
		elseif pending_seek and not pending_seek.id
			and (msg.reason == "error" or msg.reason == "stop" or msg.reason == "quit") then
			pending_seek = nil
		end
		-- A short track can end before its metadata/scheduled fallback arrives.
		-- Record it now while its state is still current.
		if pending_track then
			finish_pending_track(pending_track)
		end
		entry_id, pending_title = nil, nil
		pending_track, track_title = nil, nil
		track_seq = track_seq + 1
		metadata_ready, real_title_seen = false, false
		if msg.reason ~= "stop" and msg.reason ~= "quit" then
			state_mod.update({ playing = false, position = 0, title = "Finished" })
		end
	elseif msg.event == "idle" then
		idle = true
		pending_track, track_title = nil, nil
		track_seq = track_seq + 1
		pending_title, metadata_ready, real_title_seen = nil, false, false
		state_mod.set_idle()
	end
end

--- A real media-title means a new track. Set the title/artist immediately so the
--- UI clears stale values, then notify and record history once this file's
--- metadata has had a chance to arrive.
---@param title string|nil
---@param is_fallback boolean|nil  True for the pre-load filename fallback
function M._on_media_title(title, is_fallback)
	local current = state_mod.get_current()
	local url = active_url(current)

	-- Artist comes from search/radio/queue metadata first, then this file's own
	-- tags. While the file's metadata is still pending, clear the old artist
	-- instead of carrying it over to the new track.
	local artist = mapped_artist(current, url) or ""
	if artist == "" and metadata_ready then
		artist = metadata_artist(current.metadata) or ""
	end
	state_mod.update({ title = title or "Unknown", artist = artist })

	if not state_mod.is_track_title(title) then return end
	-- mpv can re-emit media-title for the same file (tag updates, stream
	-- metadata). It is still one track: refresh the display, notify once.
	if track_title == title then return end
	track_title = title

	track_seq = track_seq + 1
	local track = { title = title, url = url, duration = current.duration or 0, seq = track_seq }
	pending_track = track
	if is_fallback then
		-- A real title, when mpv has one, is emitted with or before metadata;
		-- allow that update to replace the filename before announcing it.
		vim.defer_fn(function()
			finish_pending_track(track)
		end, metadata_ready and 150 or 500)
	elseif metadata_ready then
		finish_pending_track(track)
	else
		-- The observed metadata update tells us this file's title is final.
		-- Wait for it (with a safety timeout) rather than announcing a
		-- provisional startup/pre-load title without its artist.
		vim.defer_fn(function()
			finish_pending_track(track)
		end, 500)
	end
end

--- Send a raw JSON IPC command to mpv
--- If IPC isn't connected yet but mpv is running, queue the command.
---@param command_list table E.g. {"set_property", "pause", true}
---@param request_id number|nil
function M.send_command(command_list, request_id)
	if M.shutting_down then
		return false
	end

	-- If IPC isn't ready yet but mpv is running, queue the command
	if not M.ipc_connected or not M.ipc_pipe then
		if M.is_running() then
			table.insert(pending_commands, { command_list = command_list, request_id = request_id })
			return true -- queued
		end
		return false
	end

	if M.ipc_pipe:is_closing() then
		return false
	end

	local payload = { command = command_list }
	if request_id then
		payload.request_id = request_id
	end

	local ok, json = pcall(vim.json.encode, payload)
	if not ok then
		return false
	end

	local written, request = pcall(function()
		return M.ipc_pipe:write(json .. "\n")
	end)
	return written and request ~= nil
end

--- Whether `loadfile` accepts "insert-next" (mpv 0.38+). Assume a recent mpv
--- when the version is unknown, as in development builds.
function M.can_insert_next()
	local major, minor = tostring(M.version or ""):match("(%d+)%.(%d+)")
	return not major or tonumber(major) > 0 or tonumber(minor) >= 38
end

--- High-level control function: Load URL
function M.load_url(url)
	-- Sanitize URL to prevent command injection
	url = yt_utils.sanitize_url(url)
	if url == "" then
		vim.notify("YT Control: Invalid URL", vim.log.levels.ERROR)
		return false
	end

	pending_seek = nil
	failures = 0 -- the user asked for this track, so always report its failure
	require("yt-player").forget_removed()
	if not M.is_running() then
		if not M.start(url) then return false end
	elseif not M.send_command({ "loadfile", url, "replace" }) then
		return false
	end

	M.current_url = url
	state_mod.update({
		title = "Loading...",
		playing = false,
		position = 0,
		duration = 0,
		artist = "",
	})
	return true
end

function M._cleanup_ipc()
	-- Scheduled retries, reads and EOF callbacks belong to the old connection.
	ipc_generation = ipc_generation + 1
	if state_mod.get_current().radio_fetching then
		require("yt-player.radio").cancel()
	end
	require("yt-player.sleep").on_disconnect()
	require("yt-player.session").unwatch()
	positions.on_end()
	require("yt-player").forget_removed()
	if M.ipc_pipe then
		pcall(function()
			M.ipc_pipe:read_stop()
			if not M.ipc_pipe:is_closing() then
				M.ipc_pipe:close()
			end
		end)
		M.ipc_pipe = nil
	end
	M.ipc_connected = false
	M.is_external_client = false
	ipc_buffer = ""
	last_pause = nil
	idle, finished = false, false
	entry_id, pending_seek, pending_title = nil, nil, nil
	pending_track, track_title = nil, nil
	track_seq = track_seq + 1
	metadata_ready, real_title_seen = false, false
	load_errors, failures, startup_url = {}, 0, nil
	M.request_map = {}
	M.version = nil
	M.current_url = ""
	-- Commands queued for a player that is gone must not replay into the next one
	pending_commands = {}
end

--- Send one last command while shutting down, and wait until mpv has run it.
--- mpv discards what it has not read yet when a client disconnects, so a command
--- followed directly by an exit can get lost.
---@param command_list table
---@return boolean ok
local function send_last(command_list)
	local pipe = M.ipc_pipe
	if not M.ipc_connected or not pipe or pipe:is_closing() then return false end

	request_id_counter = request_id_counter + 1
	local request_id, received, result = request_id_counter, "", nil
	on_last_data = function(data)
		if not data then
			result = result or false -- mpv went away
			return
		end
		received = received .. data
		for line in received:gmatch("([^\n]*)\n") do
			local ok, msg = pcall(vim.json.decode, line)
			if ok and type(msg) == "table" and msg.request_id == request_id then
				result = msg.error == "success"
			end
		end
		received = received:match("[^\n]*$")
	end
	local json = vim.json.encode({ command = command_list, request_id = request_id })
	if pcall(pipe.write, pipe, json .. "\n") then
		vim.wait(500, function() return result ~= nil end, 5, true)
	end
	on_last_data = nil
	return result == true
end

--- Let the player outlive the last Neovim, if configured and if it is playing.
--- A paused or idle one would only be left behind unnoticed.
---@return boolean left
local function leave_playing()
	if not M.config.keep_playing then return false end
	-- Closed before the connection was up: leave the player as it was found.
	if not M.ipc_connected then return M.is_external_client end
	if idle or last_pause then return false end

	local sleep = require("yt-player.sleep")
	if sleep.remaining() then
		-- Without its timer the music could go on all night, so rather quit then.
		local script = sleep.handover_script()
		return script ~= nil and send_last({ "load-script", script })
	end
	-- Exit at the end of the queue instead of waiting for commands.
	return send_last({ "set_property", "idle", "no" })
end

function M.shutdown()
	M.shutting_down = true

	local remaining = unregister_client()
	if not M.is_running() and not M.ipc_pipe then return end
	if #remaining > 0 or leave_playing() then
		M._cleanup_ipc()
		return
	end

	local reachable = M.ipc_connected
	send_last({ "quit" })
	M._cleanup_ipc()

	if M.mpv_job_id ~= nil then
		local id = M.mpv_job_id
		M.mpv_job_id, reachable = nil, true
		pcall(function()
			vim.fn.jobstop(id)
		end)
		require("yt-player.prefetch").clean()
	end

	-- Clean up the socket file, unless the player could not be told to quit:
	-- without its socket nothing could control it any more.
	if reachable then
		pcall(function()
			os.remove(M.ipc_socket_path)
		end)
	end
end

return M
