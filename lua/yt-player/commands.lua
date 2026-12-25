---@mod yt-player.commands User commands
local M = {}

local function build_subcommands()
	local yt = function()
		return require("yt-player")
	end

	local function parse_time_str(str)
		if type(str) ~= "string" or str == "" then
			return nil
		end
		-- Plain seconds (optionally fractional); reject negative/overflow values.
		if str:match("^%d+%.?%d*$") then
			if str:sub(-1) == "." then
				return nil
			end
			local num = tonumber(str)
			if not num or num == math.huge then
				return nil
			end
			return num
		end
		-- MM:SS or HH:MM:SS; every field must be present and numeric.
		local parts = {}
		for p in (str .. ":"):gmatch("([^:]*):") do
			if not p:match("^%d+$") then
				return nil
			end
			table.insert(parts, tonumber(p))
		end
		if #parts == 2 then
			if parts[2] >= 60 then
				return nil
			end
			return parts[1] * 60 + parts[2]
		elseif #parts == 3 then
			if parts[2] >= 60 or parts[3] >= 60 then
				return nil
			end
			return parts[1] * 3600 + parts[2] * 60 + parts[3]
		end
		return nil
	end

	--- A URL or an existing file as mpv expects it, or nil for a search query.
	local function to_location(args)
		if args:match("^%a[%w+.-]*://") then return args end
		if args:match("^~?/") or args:match("^%.%.?/") then
			local path = vim.fn.fnamemodify(vim.fs.normalize(args), ":p")
			if (vim.uv or vim.loop).fs_stat(path) then return path end
		end
	end

	--- Find the track for a command argument. mpv could search by itself, but
	--- only once the entry plays: until then the queue would show no track.
	local function find_track(args, callback)
		args = require("yt-player.utils").sanitize_url(args)
		if args == "" then
			vim.notify("YT Control: Provide a URL or search query", vim.log.levels.ERROR)
			return
		end
		local location = to_location(args)
		if location then return callback({ url = location }) end
		vim.notify("YT Control: Searching for '" .. args .. "'...", vim.log.levels.INFO)
		require("yt-player.search").search(args, 1, 0, function(results, err)
			if results[1] then return callback(results[1]) end
			local reason = err and ": " .. (err:match("[^\n]+") or err) or ""
			vim.notify("YT Control: Nothing found for '" .. args .. "'" .. reason, vim.log.levels.ERROR)
		end)
	end

	return {
		play = {
			impl = function(args)
				args = vim.trim(args or "")
				if args ~= "" then
					yt().load(to_location(args) or "ytdl://ytsearch:" .. args)
				else
					if not require("yt-player.mpv").attach_if_running() then
						vim.notify("YT Control: mpv is not running. Play a track/URL first.", vim.log.levels.WARN)
						return
					end
					local state = yt().get_state()
					if state.connected and (state.playlist_pos or 0) < 0 then
						vim.notify("YT Control: Nothing to resume. Play a track/URL first.", vim.log.levels.WARN)
						return
					end
					yt().command({ "set_property", "pause", false })
				end
			end,
			desc = "Play URL/search query or resume",
			nargs = "?",
		},
		pause = {
			impl = function()
				yt().command({ "set_property", "pause", true })
			end,
			desc = "Pause playback",
			require_running = true,
		},
		toggle = {
			impl = function()
				yt().command({ "cycle", "pause" })
			end,
			desc = "Toggle play/pause",
			require_running = true,
		},
		stop = {
			impl = function()
				yt().command({ "stop" })
			end,
			desc = "Stop playback",
			require_running = true,
		},
		next = {
			impl = function()
				yt().command({ "playlist-next", "weak" })
			end,
			desc = "Next track",
			require_running = true,
		},
		prev = {
			impl = function()
				yt().command({ "playlist-prev", "weak" })
			end,
			desc = "Previous track",
			require_running = true,
		},
		mute = {
			impl = function()
				yt().command({ "cycle", "mute" })
			end,
			desc = "Toggle mute",
			require_running = true,
		},
		seek = {
			impl = function(args)
				local s = parse_time_str(vim.trim(args or ""))
				if s then
					yt().command({ "seek", s, "absolute" })
				else
					vim.notify("YT Control: Invalid seconds or MM:SS format", vim.log.levels.ERROR)
				end
			end,
			desc = "Seek to position (seconds or MM:SS)",
			nargs = 1,
			require_running = true,
		},
		seek_rel = {
			impl = function(args)
				local s = tonumber(args)
				if s then
					yt().command({ "seek", s, "relative" })
				else
					vim.notify("YT Control: Invalid seconds", vim.log.levels.ERROR)
				end
			end,
			desc = "Seek relative (+/- seconds)",
			nargs = 1,
			require_running = true,
		},
		chapter = {
			impl = function(args)
				local chapters = require("yt-player.chapters")
				args = vim.trim(args or ""):lower()
				if args == "" then
					chapters.pick()
				elseif args == "next" or args == "prev" then
					chapters.step(args == "next" and 1 or -1)
				elseif args:match("^%d+$") then
					chapters.go(tonumber(args))
				else
					vim.notify("YT Control: Use `next`, `prev` or a chapter number", vim.log.levels.ERROR)
				end
			end,
			desc = "Choose a chapter, or go to one: next | prev | <number>",
			nargs = "?",
			require_running = true,
		},
		volume = {
			impl = function(args)
				local v = tonumber(args)
				if v and v >= 0 and v <= 100 then
					yt().command({ "set_property", "volume", v })
				else
					vim.notify("YT Control: Volume must be 0-100", vim.log.levels.ERROR)
				end
			end,
			desc = "Set volume (0-100)",
			nargs = 1,
			require_running = true,
		},
		even_volume = {
			impl = function(args)
				args = vim.trim(args or ""):lower()
				local even_volume = require("yt-player.even_volume")
				if args == "on" or args == "off" then
					even_volume.set(args == "on")
				else
					even_volume.toggle()
				end
			end,
			desc = "Play quiet and loud tracks equally loud (toggle | on | off)",
			nargs = "?",
		},
		vol_up = {
			impl = function()
				yt().command({ "add", "volume", 5 })
			end,
			desc = "Volume +5",
			require_running = true,
		},
		vol_down = {
			impl = function()
				yt().command({ "add", "volume", -5 })
			end,
			desc = "Volume -5",
			require_running = true,
		},
		speed = {
			impl = function(args)
				args = vim.trim(args or "")
				if args == "" then
					-- No arg: show current speed
					local state = require("yt-player.state").get_current()
					vim.notify("YT Control: Speed " .. require("yt-player.utils").format_speed(state.speed), vim.log.levels.INFO)
					return
				end

				-- Named shortcuts
				if args == "up" then
					yt().command({ "add", "speed", 0.25 })
					return
				end
				if args == "down" then
					yt().command({ "add", "speed", -0.25 })
					return
				end

				-- Relative: +N or -N
				if args:match("^[+-]") then
					local delta = tonumber(args)
					if delta then
						yt().command({ "add", "speed", delta })
					else
						vim.notify("YT Control: Invalid speed delta '" .. args .. "'", vim.log.levels.ERROR)
					end
					return
				end

				-- Absolute: N
				local r = tonumber(args)
				if r and r >= 0.25 and r <= 3 then
					yt().command({ "set_property", "speed", r })
				else
					vim.notify("YT Control: Speed must be 0.25–3.0 (or 'up'/'down'/'+N'/'-N')", vim.log.levels.ERROR)
				end
			end,
			desc = "Set/adjust speed: <N> | up | down | +N | -N",
			nargs = "?",
			require_running = true,
		},
		shuffle = {
			impl = function()
				yt().command({ "playlist-shuffle" })
			end,
			desc = "Shuffle playlist",
			require_running = true,
		},
		repeat_toggle = {
			impl = function()
				local mode = yt().cycle_repeat()
				if mode then
					vim.notify("YT Control: 🔁 Repeat " .. mode, vim.log.levels.INFO)
				end
			end,
			desc = "Cycle repeat mode (Track → Queue → Off)",
			require_running = true,
		},
		player = {
			impl = function()
				require("yt-player.mpv").attach_if_running()
				require("yt-player.player").toggle_panel()
			end,
			desc = "Toggle player side-panel",
		},
		mini = {
			impl = function()
				require("yt-player.mpv").attach_if_running()
				require("yt-player.player").toggle_float()
			end,
			desc = "Toggle floating player window",
		},
		search = {
			impl = function(args)
				require("yt-player.ui.hub").open(2, args)
			end,
			desc = "Search YouTube inside the Hub",
			nargs = "?",
		},
		channel = {
			impl = function()
				local state = require("yt-player.state").get_current()
				local track = state.playlist[state.playlist_pos + 1]
				if track then
					require("yt-player.ui.hub").show_channel(track)
				else
					vim.notify("YT Control: Nothing is playing", vim.log.levels.WARN)
				end
			end,
			desc = "Show more from the current track's channel",
			require_running = true,
		},
		queue = {
			impl = function(args)
				find_track(args, function(track)
					if yt().queue(track) == false then
						vim.notify("YT Control: Could not queue '" .. (track.title or track.url) .. "'", vim.log.levels.ERROR)
					end
				end)
			end,
			desc = "Add a URL/search query to the queue",
			nargs = 1,
		},
		play_next = {
			impl = function(args)
				find_track(args, function(track)
					local name = track.title or track.url
					if yt().play_next({ track }) > 0 then
						vim.notify("YT Control: Playing next → " .. name, vim.log.levels.INFO)
					else
						vim.notify("YT Control: Could not queue '" .. name .. "'", vim.log.levels.ERROR)
					end
				end)
			end,
			desc = "Play a URL/search query after the current track",
			nargs = 1,
		},
		queue_save = {
			impl = function(args)
				if not require("yt-player.mpv").ipc_connected then
					vim.notify("YT Control: Still connecting to the player. Try again in a moment.", vim.log.levels.WARN)
				elseif args == "" then
					require("yt-player.playlists").prompt_save_queue()
				else
					require("yt-player.playlists").save_queue(args)
				end
			end,
			desc = "Save the queue as a playlist",
			nargs = "?",
			require_running = true,
		},
		queue_edit = {
			impl = function()
				require("yt-player.ui.hub").open(3)
			end,
			desc = "Interactive Queue Management inside the Hub",
		},
		queue_playlist = {
			impl = function(args)
				if not args or args == "" then
					vim.notify("YT Control: Provide a playlist URL", vim.log.levels.ERROR)
					return
				end
				require("yt-player.search").fetch_playlist(args)
			end,
			desc = "Queue an entire YouTube Playlist",
			nargs = 1,
		},
		history = {
			impl = function(args)
				-- Tab completion offers `:YT history clear`
				if vim.trim(args or "") == "clear" then
					require("yt-player.history").clear()
					return
				end
				require("yt-player.ui.hub").open(5)
			end,
			desc = "Browse play history inside the Hub (or `clear` it)",
			nargs = "?",
		},
		history_clear = {
			impl = function()
				require("yt-player.history").clear()
			end,
			desc = "Clear play history",
		},
		playlists = {
			impl = function(args)
				require("yt-player.ui.hub").open_playlists(args)
			end,
			desc = "Browse local playlists or select one by name",
			nargs = "?",
		},
		radio = {
			impl = function(args)
				args = vim.trim(args or ""):lower()
				-- Radio is shared by every Neovim attached to the player
				require("yt-player.mpv").attach_if_running()
				local radio = require("yt-player.radio")
				if args == "on" or args == "off" then
					radio.set(args == "on")
				else
					radio.toggle()
				end
			end,
			desc = "Toggle autoplay radio mode (toggle | on | off)",
			nargs = "?",
		},
		resume = {
			impl = function()
				require("yt-player.session").restore()
			end,
			desc = "Resume last playback session",
		},
		sleep = {
			impl = function(args)
				local sleep = require("yt-player.sleep")
				-- The timer is shared by every Neovim attached to the player
				require("yt-player.mpv").attach_if_running()
				args = vim.trim(args or ""):lower()
				if args == "" then
					local left = sleep.remaining()
					if left then
						vim.notify(
							"YT Control: Sleep timer in " .. require("yt-player.utils").format_time(left),
							vim.log.levels.INFO
						)
					else
						vim.notify("YT Control: No sleep timer set (use `:YT sleep 30m`)", vim.log.levels.INFO)
					end
					return
				end
				if args == "cancel" or args == "off" then
					if not sleep.cancel() then
						vim.notify("YT Control: No sleep timer to cancel", vim.log.levels.INFO)
					end
					return
				end
				local seconds = sleep.parse_duration(args)
				if not seconds then
					vim.notify("YT Control: Invalid duration '" .. args .. "' (try 30, 30m, 1h, 90s)", vim.log.levels.ERROR)
					return
				end
				sleep.start(seconds)
			end,
			desc = "Pause playback after a delay (e.g. 30m, 1h, cancel)",
			nargs = "?",
		},
	}
end

local subcommands = build_subcommands()
local suggestions = {
	speed = { "up", "down", "0.5", "0.75", "1.0", "1.25", "1.5", "1.75", "2.0" },
	radio = { "toggle", "on", "off" },
	volume = { "0", "25", "50", "75", "100" },
	seek_rel = { "+5", "-5", "+10", "-10", "+30", "-30", "+60", "-60" },
	seek = { "0", "30", "60", "120", "300" },
	history = { "clear" },
	chapter = { "next", "prev" },
	even_volume = { "toggle", "on", "off" },
	sleep = { "5m", "10m", "15m", "30m", "1h", "cancel" },
}

function M.complete(_, cmdline, cursor)
	-- ArgLead can include text to the right of the cursor.
	local args = cmdline:sub(1, cursor):match("%f[%w]YT%s+(.*)$") or ""
	local subcmd, lead = args:match("^(%S+)%s+(.*)$")
	local candidates, prefix = {}, ""
	if not subcmd then
		lead = args
		candidates = vim.tbl_keys(subcommands)
	elseif subcmd == "playlists" or subcmd == "queue_save" then
		candidates = vim.tbl_keys(require("yt-player.playlists").get_all(true))
		-- Match the entire name, but Neovim replaces only the current word.
		prefix = lead:match("^(.*%s)") or ""
	else
		candidates = suggestions[subcmd] or {}
	end

	local matches = {}
	for _, item in ipairs(candidates) do
		if type(item) == "string" and vim.startswith(item:lower(), lead:lower()) then
			table.insert(matches, item:sub(#prefix + 1))
		end
	end
	table.sort(matches)
	return matches
end

function M.execute(opts)
	local args_str = vim.trim(opts.args or "")

	-- Extract subcommand and its arguments
	local delim = args_str:find(" ")
	local subcmd_name = delim and args_str:sub(1, delim - 1) or args_str
	local subcmd_args = delim and vim.trim(args_str:sub(delim + 1)) or ""

	if subcmd_name == "" then
		require("yt-player.ui.hub").toggle()
		return
	end

	local subcmd = subcommands[subcmd_name]
	if not subcmd then
		vim.notify("YT Control: Unknown command '" .. subcmd_name .. "'", vim.log.levels.ERROR)
		return
	end

	-- Another Neovim may have started the shared player after this one launched
	if subcmd.require_running and not require("yt-player.mpv").attach_if_running() then
		vim.notify("YT Control: mpv is not running. Play a track/URL first.", vim.log.levels.WARN)
		return
	end

	subcmd.impl(subcmd_args)
end

function M.setup(config)
	M.config = config
	vim.api.nvim_create_user_command("YT", M.execute, {
		desc = "YT Control Master Command",
		nargs = "*",
		complete = M.complete,
	})
end

return M
