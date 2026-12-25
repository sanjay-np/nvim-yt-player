-- Run from the project root:
-- nvim --headless -u NONE -i NONE -n -c 'set rtp+=.' -c 'lua dofile("tests/core_spec.lua")'
-- Offline checks for playback, persistence and radio logic. mpv, yt-dlp and the
-- network are never used; data and cache paths point into a temp directory.
local function run()
	local root = vim.fn.tempname()
	vim.fn.stdpath = function(what)
		local dir = root .. "/" .. what
		vim.fn.mkdir(dir, "p")
		return dir
	end
	local notes = {}
	vim.notify = function(msg)
		table.insert(notes, msg)
	end

	local checks = 0
	local function check(condition, message)
		checks = checks + 1
		assert(condition, message)
	end

	local yt = require("yt-player")
	-- Statusline components (lualine) may render before setup() has run.
	check(pcall(yt.is_connected) and pcall(yt.statusline), "Statusline helpers throw before setup()")
	-- The plugin command can complete before setup, even halfway through a name.
	do
		local path = vim.fn.stdpath("data") .. "/yt-player-playlists.json"
		vim.fn.writefile({ '{"Alpha":[],"Late Night":[],"Late Morning":[],"Zulu":[]}' }, path)
		vim.cmd("runtime plugin/yt-player.lua")
		local function check_completions()
			local function matches(input, expected)
				local results = vim.fn.getcompletion(input, "cmdline")
				check(vim.deep_equal(results, expected), input .. " returned " .. vim.inspect(results))
			end
			matches("YT rep", { "repeat_toggle" })
			matches("YT radio o", { "off", "on" })
			matches("YT playlists L", { "Late Morning", "Late Night" })
			matches("YT playlists Late N", { "Night" })
			matches("YT playlists Late ", { "Morning", "Night" })
			matches("YT queue_save Late N", { "Night" })
			local complete = require("yt-player.commands").complete
			check(vim.deep_equal(complete("rad on", "YT rad on", 6), { "radio" }), "Ignored completion cursor")
		end
		check_completions()
		check(not vim.g.yt_control_loaded and not yt.mpv, "Completion initialized the player")
		vim.cmd("YT playlists Late Night")
		local hub = require("yt-player.ui.hub")
		check(vim.g.yt_control_loaded and hub.active_tab == 4, "First :YT command did not open playlists")
		check(hub.playlist_names[hub.selected_pl_idx] == "Late Night", "Lost multiword playlist name during setup")
		check_completions()
		hub.playlist_col = 2
		vim.cmd("YT playlists Zulu")
		check(hub.playlist_col == 1 and hub.selected_pl_idx == 4, "Named playlist did not focus the collection")
		vim.cmd("YT playlists Missing")
		check(hub.selected_pl_idx == 4 and notes[#notes]:find("Missing", 1, true), "Missing playlist did not warn")
		vim.cmd("YT playlists")
		check(hub.active_tab == 4 and hub.selected_pl_idx == 4, "Bare playlists command changed selection")
		vim.cmd("YT playlists late Night")
		check(hub.playlist_names[hub.selected_pl_idx] == "Late Night", "Lost case-insensitive completion prefix")
		vim.fn.writefile({ '{"Mix":[],"mix":[]}' }, path)
		vim.cmd("YT playlists Mix")
		check(hub.playlist_names[hub.selected_pl_idx] == "Mix", "Exact playlist name did not take priority")
		vim.cmd("YT playlists MIX")
		check(notes[#notes]:find("Ambiguous", 1, true) and hub.selected_pl_idx == 1, "Ambiguous playlist was selected")
		vim.fn.delete(path)
		vim.cmd("YT playlists Missing")
		check(#hub.playlist_names == 0 and notes[#notes]:find("Missing", 1, true), "Empty library did not warn")
		hub.close()
	end
	local mpv = require("yt-player.mpv")
	local state = require("yt-player.state")
	local utils = require("yt-player.utils")
	local radio = require("yt-player.radio")

	-- Unix socket paths are length-limited, so keep this one short.
	mpv.ipc_socket_path = string.format("/tmp/ytp-spec-%d.sock", vim.fn.getpid())

	-- Inspect the mpv arguments without launching playback.
	do
		local start, executable, connect = vim.fn.jobstart, vim.fn.executable, mpv._connect_ipc_with_retry
		local args
		vim.fn.executable = function() return 1 end
		vim.fn.jobstart = function(cmd) args = cmd; return 1 end
		mpv._connect_ipc_with_retry = function() end
		local prefix = "--ytdl-raw-options-append=extractor-args=youtube:player_client="
		check(yt.config.youtube.player_client == "" and mpv.start(), "Unexpected default playback client")
		check(not table.concat(args, " "):find("player_client", 1, true), "Default mpv launch forced a client")
		check(vim.tbl_contains(args, "--idle=yes"), "mpv would exit without a URL")
		check(vim.tbl_contains(args, "--volume-max=100"), "Volume keys can go past 100")
		mpv.mpv_job_id = nil
		-- A track queued right after it could start before one on the command line.
		check(mpv.start("https://youtu.be/aaaaaaaaaaa") and vim.tbl_contains(args, "--idle=yes")
			and not table.concat(args, " "):find("aaaaaaaaaaa", 1, true), "First track is on mpv's command line")
		mpv.mpv_job_id = nil
		yt.config.youtube.player_client = "android,tv_simply"
		check(mpv.start() and vim.tbl_contains(args, prefix .. "android,tv_simply"), "Lost configured playback clients")
		yt.config.youtube.player_client = ""
		mpv.mpv_job_id = nil
		check(not table.concat(args, " "):find("cookies", 1, true), "Playback used browser cookies without being asked to")
		yt.config.youtube.cookies_from_browser = "chrome:Profile 1"
		check(mpv.start() and vim.tbl_contains(args, "--ytdl-raw-options-append=cookies-from-browser=chrome:Profile 1"),
			"Playback ignored the browser login")
		mpv.mpv_job_id = nil

		-- Accounts used with yt-dlp can get banned: only imports may use the login.
		local ytdlp = require("yt-player.ytdlp")
		local run_ytdlp = ytdlp.run
		ytdlp.run = function(list) args = list end
		ytdlp.tracks("https://www.youtube.com/playlist?list=LL", nil, nil, function() end, function() end)
		local position
		for index, arg in ipairs(args) do
			if arg == "--cookies-from-browser" then position = index end
		end
		check(position and args[position + 1] == "chrome:Profile 1" and args[position + 2] == "--", "Playlist import ignored the browser login")
		require("yt-player.search").search("query", 5, 0, function() end)
		check(not vim.tbl_contains(args, "--cookies-from-browser"), "Search used the browser login")
		radio.get_related_tracks("aaaaaaaaaaa", 5, function() end)
		check(not vim.tbl_contains(args, "--cookies-from-browser"), "Radio used the browser login")
		yt.config.youtube.cookies_from_browser = ""
		ytdlp.tracks("https://www.youtube.com/playlist?list=LL", nil, nil, function() end, function() end)
		check(not vim.tbl_contains(args, "--cookies-from-browser"), "Import used browser cookies without being asked to")
		ytdlp.run = run_ytdlp
		vim.fn.jobstart, vim.fn.executable, mpv._connect_ipc_with_retry = start, executable, connect
	end

	-- A second Neovim attaches to a running player instead of spawning another.
	do
		-- Any listening socket stands in for mpv here.
		local server = vim.fn.serverstart(mpv.ipc_socket_path)
		local spawned, connects = 0, 0
		local real_jobstart, real_connect = vim.fn.jobstart, mpv._connect_ipc_with_retry
		vim.fn.jobstart = function()
			spawned = spawned + 1
			return 1
		end
		mpv._connect_ipc_with_retry = function()
			connects = connects + 1
		end
		check(mpv.start("https://www.youtube.com/watch?v=aaaaaaaaaaa") == true, "start() failed with a live socket")
		check(spawned == 0, "Spawned a second mpv while one was listening on the socket")
		check(mpv.is_external_client and connects == 1, "Did not attach to the running player")
		mpv.setup(yt.config)
		check(connects == 1, "Re-running setup opened a second IPC connection")
		mpv._cleanup_ipc()
		-- The first queue request in a late-attaching client must never replace playback.
		local send = mpv.send_command
		local command
		mpv.send_command = function(cmd)
			command = cmd
			return true
		end
		vim.cmd("YT queue https://youtu.be/aaaaaaaaaaa")
		check(mpv.is_external_client and command[3] == "append-play", ":YT queue replaced shared playback")
		mpv._cleanup_ipc()
		yt.queue({ url = "https://youtu.be/bbbbbbbbbbb" }, true)
		check(mpv.is_external_client and command[3] == "append-play", "queue() replaced shared playback")
		mpv._cleanup_ipc()
		mpv.send_command = send
		mpv.shutdown()
		check(vim.fn.getftype(mpv.ipc_socket_path) == "socket", "Detached shutdown removed another player's socket")
		mpv.shutting_down = false
		vim.fn.serverstop(server)
		vim.fn.jobstart, mpv._connect_ipc_with_retry = real_jobstart, real_connect
	end

	-- A retry scheduled by an old player must not connect to its replacement.
	do
		local defer, retry = vim.defer_fn
		vim.defer_fn = function(fn) retry = fn end
		mpv.is_external_client = true
		mpv._connect_ipc_with_retry(0)
		vim.defer_fn = defer
		mpv._cleanup_ipc()
		mpv.is_external_client = true
		retry()
		check(not mpv.ipc_pipe, "Stale retry attempted a second connection")
		mpv._cleanup_ipc()
	end

	do
		mpv.ipc_connected = true
		mpv.ipc_pipe = { is_closing = function() return false end, write = function() return nil, "closed" end }
		check(not mpv.send_command({ "stop" }), "Failed IPC write reported success")
		mpv.ipc_pipe, mpv.ipc_connected = nil, false
	end

	-- What closing the last Neovim does to the player. A small server stands in
	-- for mpv; like mpv, it only counts what it read before the client left.
	do
		local uv = vim.uv or vim.loop
		local sleep, session = require("yt-player.sleep"), require("yt-player.session")
		local server, client, received, reply_error, reply_delay
		local function names()
			return vim.tbl_map(function(command)
				return table.concat(vim.tbl_map(tostring, vim.list_slice(command, 1, 3)), " ")
			end, received)
		end
		local function open_player()
			received, reply_error, reply_delay = {}, "success", 0
			os.remove(mpv.ipc_socket_path)
			server = uv.new_pipe(false)
			assert(server:bind(mpv.ipc_socket_path))
			server:listen(1, function()
				client = uv.new_pipe(false)
				server:accept(client)
				local buffer = ""
				client:read_start(function(_, data)
					buffer = buffer .. (data or "")
					for line in buffer:gmatch("([^\n]*)\n") do
						local message = vim.json.decode(line)
						local function reply()
							if client:is_closing() then return end
							table.insert(received, message.command)
							client:write(vim.json.encode({ request_id = message.request_id or 0, error = reply_error }) .. "\n")
						end
						if reply_delay == 0 then
							reply()
						else
							local timer = uv.new_timer()
							timer:start(reply_delay, 0, function() timer:close(); reply() end)
						end
					end
					buffer = buffer:match("[^\n]*$")
				end)
			end)
		end
		local function attach()
			open_player()
			mpv.shutting_down = false
			check(mpv.attach_if_running(), "Did not attach to the stand-in player")
			check(vim.wait(3000, function() return #received > 20 end, 5), "Stand-in player got no commands")
		end
		local function event(name, data)
			mpv._handle_ipc_message(vim.json.encode({ event = "property-change", name = name, data = data }))
		end
		-- Shut down, then report what mpv got and whether its socket is still there.
		local function leave()
			received = {}
			mpv.shutdown()
			local result, kept = names(), vim.fn.getftype(mpv.ipc_socket_path) == "socket"
			if client and not client:is_closing() then client:close() end
			server:close()
			client = nil
			vim.wait(20, function() return false end)
			return result, kept
		end

		-- The first track goes out before those queued while mpv was starting, and
		-- after mpv was asked to report why a track fails.
		do
			local jobstart, executable = vim.fn.jobstart, vim.fn.executable
			vim.fn.executable = function() return 1 end
			vim.fn.jobstart = function(command, opts)
				if command[3] ~= "--af=help" then open_player(); return 9003 end
				opts.on_stdout(0, { "loudnorm" })
				opts.on_exit(0, 0)
				return 9004
			end
			state.current.even_volume = true
			for _, first in ipairs({ "u-first", "u-again" }) do
				mpv.shutting_down = false
				os.remove(mpv.ipc_socket_path)
				check(mpv.load_url(first) and not mpv.is_external_client, "Did not start a player")
				check(yt.queue({ url = "u-second" }, true) and yt.queue({ url = "u-third" }, true), "Could not queue while mpv starts")
				check(vim.wait(3000, function() return vim.tbl_contains(names(), "loadfile u-third append-play") end, 5), "Tracks were not queued")
				local order, position = {}, {}
				for index, name in ipairs(names()) do
					position[name] = index
					if name:find("^loadfile") then table.insert(order, name) end
				end
				check(vim.deep_equal(order, { "loadfile " .. first .. " append-play", "loadfile u-second append-play", "loadfile u-third append-play" }),
					"Wrong track plays first: " .. vim.inspect(order))
				check(position["request_log_messages error"] < position[order[1]], "A failing first track has no reason")
				local filter
				for name, index in pairs(position) do filter = name:find("^af add") and index or filter end
				check(filter and filter < position[order[1]], "The first track starts without even volume")
				check(state.current.title == "Loading...", "The first track is not shown while it loads")
				-- It fails before mpv has reported its queue.
				notes = {}
				mpv._handle_ipc_message(vim.json.encode({ event = "log-message", prefix = "ytdl_hook", level = "error", text = "ERROR: Gone\n" }))
				mpv._handle_ipc_message(vim.json.encode({ event = "end-file", reason = "error", playlist_entry_id = 1 }))
				check(#notes == 1 and notes[1]:find(first, 1, true) and notes[1]:find("Gone", 1, true), "Missed a failing first track: " .. vim.inspect(notes))
				leave()
			end
			vim.fn.jobstart, vim.fn.executable = jobstart, executable
			-- A player that takes over later must not get this track again.
			attach()
			check(not table.concat(names(), " "):find("loadfile", 1, true), "Attaching loaded a track")
			check(not table.concat(names(), " "):find("af add", 1, true), "Attaching changed another Neovim's player")
			leave()
			state.current.even_volume = false
			package.loaded["yt-player.even_volume"] = nil
			notes = {}
		end

		attach()
		check(names()[1] == "set_property idle yes", "Attaching did not stop mpv from exiting after the queue: " .. names()[1])
		event("pause", false)
		local commands, kept = leave()
		check(vim.deep_equal(commands, { "quit" }) and not kept, "Music went on without keep_playing: " .. vim.inspect(commands))

		yt.config.keep_playing = true
		attach()
		event("pause", false)
		reply_delay = 100 -- leaving before mpv has read the command would lose it
		commands, kept = leave()
		check(vim.deep_equal(commands, { "set_property idle no" }), "Player was not left playing: " .. vim.inspect(commands))
		check(kept, "Lost the socket of a player that keeps playing")

		-- Nothing audible is worth keeping.
		attach()
		event("pause", true)
		commands, kept = leave()
		check(vim.deep_equal(commands, { "quit" }) and not kept, "Left a paused player behind: " .. vim.inspect(commands))
		attach()
		event("pause", false)
		event("idle-active", true)
		check(vim.deep_equal((leave()), { "quit" }), "Left an idle player behind")

		-- mpv takes over a running sleep timer.
		attach()
		event("pause", false)
		sleep.on_shared({ deadline = 4102444800123, action = "stop", pid = 1 })
		commands, kept = leave()
		local script = vim.fn.stdpath("cache") .. "/nvim-yt-player/sleep_timer.lua"
		check(vim.deep_equal(commands, { "load-script " .. script }) and kept, "Sleep timer was not handed over: " .. vim.inspect(commands))
		attach()
		event("pause", false)
		sleep.on_shared({ deadline = 4102444800123, action = "stop", pid = 1 })
		reply_error = "error running command"
		commands, kept = leave()
		check(commands[2] == "quit" and not kept, "Music went on although its sleep timer was lost")

		-- Neovim can close before it has connected. It must not cut off a player
		-- that goes on, whatever this Neovim is configured to do.
		for _, keep in ipairs({ true, false }) do
			yt.config.keep_playing = keep
			open_player()
			mpv.shutting_down = false
			mpv.attach_if_running()
			commands, kept = leave()
			check(#commands == 0 and kept, "Closing early lost control of a running player")
		end
		yt.config.keep_playing = false

		-- The handed-over timer, run the way mpv would.
		local source = table.concat(vim.fn.readfile(script), "\n")
		check(source:find("4102444800123", 1, true), "Handover lost the deadline")
		local function run_timer(shared, action, idle_mode, late)
			local tick, killed, calls = nil, false, {}
			local fake = {
				set_property = function(name, value) table.insert(calls, name .. "=" .. value) end,
				get_property = function() return idle_mode end,
				get_property_native = function() return shared end,
				set_property_native = function(name, value) table.insert(calls, name .. "=" .. tostring(value)) end,
				command = function(name) table.insert(calls, name) end,
				add_periodic_timer = function(_, callback)
					tick = callback
					return { kill = function() killed = true end }
				end,
			}
			local deadline = (os.time() - late) * 1000
			if type(shared) == "table" and not shared.deadline then shared.deadline = deadline end
			local chunk = source:gsub("4102444800123", string.format("%.0f", deadline)):gsub('"stop"\n', '"' .. action .. '"\n', 1)
			local env = setmetatable({ require = function() return fake end }, { __index = _G })
			setfenv(assert(loadstring(chunk)), env)()
			tick()
			return table.concat(calls, " "), killed
		end
		local cleared = "user-data/yt-player/sleep=false"
		check(run_timer({}, "stop", "no", 1) == "idle=no " .. cleared .. " stop", "Handed-over timer did not stop playback")
		check(run_timer({}, "pause", "no", 1) == "idle=no " .. cleared .. " pause=true", "Handed-over timer did not pause playback")
		check(run_timer(nil, "pause", "no", 1):find("pause=true", 1, true), "Handed-over timer needs a shared value")
		local calls, killed = run_timer({}, "stop", "no", -60)
		check(calls == "idle=no" and not killed, "Handed-over timer fired early")
		calls, killed = run_timer(false, "stop", "no", 1)
		check(calls == "idle=no" and killed, "Cancelled timer still fired")
		calls, killed = run_timer({ deadline = 1 }, "stop", "no", 1)
		check(calls == "idle=no" and killed, "Replaced timer still fired")
		check(run_timer({}, "stop", "yes", 1) == "idle=no", "Timer did not leave an attached Neovim time to act")
		check(run_timer({}, "stop", "yes", 10):find(" stop", 1, true), "Timer relied on a Neovim that does not respond")

		-- mpv only knows the URLs of its queue; titles come from the last session.
		utils.atomic_write_json(vim.fn.stdpath("data") .. "/yt-player-session.json", {
			playlist_meta = { ["u-old"] = "Old title", ["u-kept"] = "Kept title" }, artist_map = { ["u-kept"] = "Artist" }, duration_map = { ["u-kept"] = 12 },
		})
		state.current.playlist_meta["u-old"] = "Newer title"
		attach()
		check(state.current.playlist_meta["u-kept"] == "Kept title" and state.current.artist_map["u-kept"] == "Artist"
			and state.current.duration_map["u-kept"] == 12, "Reopened Neovim lost the queue's titles")
		check(state.current.playlist_meta["u-old"] == "Newer title", "An old session replaced newer titles")
		local path = vim.fn.stdpath("data") .. "/yt-player-session.json"
		state.current.playlist, state.current.playlist_pos = { { filename = "u-kept" } }, 0
		session._check()
		check((utils.read_json_file(path, {}).playlist or {})[1], "Connecting did not start saving the queue")
		local unwatch, stopped = session.unwatch, false
		session.unwatch = function() stopped = true; unwatch() end
		leave()
		session.unwatch = unwatch
		check(stopped, "The timer runs on without a player")
		os.remove(path)
		state.current.playlist = { { filename = "u-kept" } }
		session._check()
		check(vim.fn.filereadable(path) == 0, "Disconnecting did not stop saving the queue")
		state.current.playlist = {}
		check(pcall(session.recall), "Attaching without a saved session failed")
		sleep.stop()
		state.current.playlist_meta, state.current.artist_map, state.current.duration_map = {}, {}, {}
		mpv.shutting_down = false
		notes = {}
	end

	-- Stub the transport for everything below.
	local sent = {}
	local shared = {} -- values published to other Neovim instances
	local last_request
	mpv.is_running = function()
		return true
	end
	mpv.ipc_connected = true
	mpv.send_command = function(command, request)
		if request then last_request = request end
		local name = type(command[2]) == "string" and command[2]:match("^user%-data/yt%-player/(.+)")
		if name then
			table.insert(shared, { name = name, value = command[3] })
			return true
		end
		table.insert(sent, command)
		return true
	end

	local function event(msg)
		mpv._handle_ipc_message(vim.json.encode(msg))
	end

	-- A track that cannot be played says which one and why.
	do
		local function log(text, prefix)
			event({ event = "log-message", prefix = prefix or "ytdl_hook", level = "error", text = text .. "\n" })
		end
		local function fail(id, file_error)
			event({ event = "end-file", reason = "error", playlist_entry_id = id, file_error = file_error or "loading failed" })
		end
		local known, unknown = "https://www.youtube.com/watch?v=aaaaaaaaaaa", "https://www.youtube.com/watch?v=bbbbbbbbbbb"
		state.current.playlist = { { filename = known, id = 1 }, { filename = unknown, id = 2 } }
		-- The queue may already point at the next track when the failure arrives.
		state.current.playlist_pos = 1
		state.current.playlist_meta = { [known] = "Known Song" }

		notes = {}
		event({ event = "start-file", playlist_entry_id = 1 })
		log("WARNING: [youtube] harmless")
		log("ERROR: [youtube] aaaaaaaaaaa: Sign in to confirm you're not a bot")
		log("youtube-dl failed: unexpected error occurred")
		fail(1, "unrecognized file format")
		local reason = "YT Control: Could not play 'Known Song': Sign in to confirm you're not a bot"
		check(#notes == 1 and vim.startswith(notes[1], reason), "Failure did not name the track and yt-dlp's reason: " .. vim.inspect(notes))
		check(notes[1]:find(":help yt-player-cookies", 1, true), "Login error did not mention the login option")

		-- Reasons must not leak into the next failure.
		event({ event = "start-file", playlist_entry_id = 2 })
		fail(2)
		check(#notes == 2 and notes[2]:find(unknown, 1, true) and notes[2]:find("loading failed", 1, true),
			"Failure without a log line lost mpv's reason: " .. vim.inspect(notes))

		-- An offline queue must not raise one error per track.
		for _ = 1, 5 do fail(2) end
		check(#notes == 3 and notes[3]:find("further errors are hidden", 1, true), "Repeated failures were not capped")
		event({ event = "file-loaded" })
		fail(2)
		check(#notes == 4, "Failures stayed hidden after a track played")
		for _ = 1, 5 do fail(2) end
		notes = {}
		mpv.load_url(known)
		log("Cannot open file: No such file or directory", "file")
		fail(1)
		check(#notes == 1 and notes[1]:find("No such file", 1, true), "A track the user picked failed silently")
		check(not notes[1]:find("login", 1, true), "Suggested a login for an unrelated failure")

		notes = {}
		yt.config.youtube.cookies_from_browser = "firefox"
		event({ event = "start-file", playlist_entry_id = 1 })
		log("ERROR: [youtube] aaaaaaaaaaa: Sign in to confirm you're not a bot")
		fail(1)
		check(notes[1] == reason, "Suggested a login that is already set up: " .. tostring(notes[1]))
		yt.config.youtube.cookies_from_browser = ""

		notes = {}
		for _, reason in ipairs({ "eof", "stop", "quit", "redirect" }) do
			event({ event = "end-file", reason = reason, playlist_entry_id = 1 })
		end
		check(#notes == 0, "A normal end of file was reported as a failure: " .. vim.inspect(notes))
		mpv._cleanup_ipc()
		mpv.ipc_connected = true
	end

	-- mpv stays open after stopping: nothing to show, and nothing to resume.
	do
		state.set_connected(true)
		event({ event = "property-change", name = "idle-active", data = true })
		check(yt.statusline() == "", "Idle player still shows in the statusline")
		sent, notes = {}, {}
		vim.cmd("YT play")
		check(#sent == 0 and notes[1]:find("Nothing to resume", 1, true), ":YT play was silent with nothing to resume")
		-- A queued track has no title until yt-dlp resolves it, but can be unpaused.
		event({ event = "property-change", name = "playlist-pos", data = 0 })
		vim.cmd("YT play")
		check(vim.deep_equal(sent, { { "set_property", "pause", false } }), ":YT play ignored a loading track")
		state.set_connected(false)
	end

	-- Apply mpv property feedback between commands, including recovery from both loops being on.
	do
		local function cycle(expected)
			sent = {}
			vim.cmd("YT repeat_toggle")
			for _, cmd in ipairs(sent) do
				check(cmd[1] == "set_property", "Repeat used an ambiguous toggle")
				event({ event = "property-change", name = cmd[2], data = cmd[3] })
				check(state.current.loop_file ~= "inf" or state.current.loop_playlist ~= "inf", "Both loops active")
			end
			check(state.repeat_mode() == expected and notes[#notes]:find("Repeat " .. expected, 1, true),
				"Wrong repeat mode or notification for " .. expected)
		end
		state.current.loop_file, state.current.loop_playlist = false, "no"
		cycle("Track")
		cycle("Queue")
		cycle("Off")
		state.current.loop_file, state.current.loop_playlist = "inf", "inf"
		cycle("Queue")
		cycle("Off")
	end

	-- yt-dlp can exit before its last stdout and stderr reads are delivered.
	do
		local uv = vim.uv or vim.loop
		local spawn, new_pipe, executable = uv.spawn, uv.new_pipe, vim.fn.executable
		local pipes, exit = {}
		vim.fn.executable = function() return 1 end
		uv.new_pipe = function()
			local pipe = {
				read_start = function(self, read) self.read = read end,
				close = function(self) self.closed = true end,
			}
			table.insert(pipes, pipe)
			return pipe
		end
		uv.spawn = function(_, _, callback)
			exit = callback
			return { close = function() end }
		end
		local search = require("yt-player.search")
		local results
		search.search("test", 2, 0, function(items) results = items end)
		pipes[1].read(nil, '{"url":"first"}\n{"title":"Sec')
		exit(0)
		vim.wait(10, function() return results ~= nil end)
		check(results == nil and not pipes[1].closed, "Search finished before draining stdout")
		pipes[1].read(nil, 'ond","url":"second","duration":null}')
		pipes[1].read(nil, nil)
		pipes[2].read(nil, nil)
		vim.wait(100, function() return results ~= nil end)
		check(#results == 2 and results[2].title == "Second", "Lost a split or unterminated search result")

		sent, notes = {}, {}
		search.fetch_playlist("https://www.youtube.com/playlist?list=test")
		pipes[3].read(nil, '{"url":"first"}\n{"url":"second"}')
		pipes[3].read(nil, nil)
		pipes[4].read(nil, nil)
		exit(0)
		uv.spawn, uv.new_pipe, vim.fn.executable = spawn, new_pipe, executable
		vim.wait(100, function() return #notes > 1 end)
		check(#sent == 2 and sent[2][2] == "second", "Playlist import lost the last track")
		check(pipes[3].closed and pipes[4].closed, "Import leaked a pipe")
	end

	-- mpv does not repeat the pause property when it stays the same across tracks.
	do
		state.set_connected(true)
		event({ event = "property-change", name = "idle-active", data = true })
		event({ event = "property-change", name = "pause", data = false })
		check(not state.current.playing and not state.current.title, "Idle mpv shows playing")
		event({ event = "property-change", name = "idle-active", data = false })
		event({ event = "property-change", name = "media-title", data = "Unknown" })
		yt.status.setup({ enabled = true, format = "{album}" })
		event({ event = "property-change", name = "metadata", data = { ALBUM = "First" } })
		check(yt.statusline() == "First", "Album tag missing from statusline")
		event({ event = "property-change", name = "metadata", data = { album = "Second" } })
		check(yt.statusline() == "Second", "Statusline cached an old album")
		yt.status.setup(yt.config.statusline)
		event({ event = "property-change", name = "pause", data = false })
		mpv.load_url("https://www.youtube.com/watch?v=aaaaaaaaaaa")
		event({ event = "file-loaded" })
		check(state.current.playing and yt.statusline():find("^▶"), "Replacement track still shows paused")

		event({ event = "end-file", reason = "eof" })
		check(not state.current.playing, "Finished track still shows playing")
		event({ event = "file-loaded" })
		check(state.current.playing, "Auto-advanced track still shows paused")

		event({ event = "property-change", name = "pause", data = true })
		mpv.load_url("https://www.youtube.com/watch?v=bbbbbbbbbbb")
		event({ event = "file-loaded" })
		check(not state.current.playing and yt.statusline():find("^⏸"), "Loading a paused track shows playing")
		event({ event = "property-change", name = "pause", data = false })
		event({ event = "idle" })
		check(not state.current.playing and not state.current.title, "Stopped player still shows a track")
		event({ event = "file-loaded" })
		state.set_connected(false)
		check(not state.current.playing and #state.current.playlist == 0, "Disconnected player kept stale playback")
	end

	-- :YT resume reloads the saved queue.
	do
		utils.atomic_write_json(vim.fn.stdpath("data") .. "/yt-player-session.json", {
			playlist = {
				{ filename = "https://www.youtube.com/watch?v=aaaaaaaaaaa" },
				{ filename = "https://www.youtube.com/watch?v=bbbbbbbbbbb" },
			},
			playlist_pos = 1,
			position = 42,
			volume = 35,
		})
		sent, notes = {}, {}
		require("yt-player.session").restore()
		check(
			sent[1][3] == "replace" and sent[2][3] == "append"
				and vim.deep_equal(sent[3], { "playlist-play-index", 1 })
				and vim.deep_equal(sent[4], { "set_property", "volume", 35 }),
			"Session restore did not reload the saved queue: " .. vim.inspect(notes)
		)
		event({ request_id = last_request, error = "success", data = { playlist_entry_id = 22 } })
		sent = {}
		event({ event = "start-file", playlist_entry_id = 21 })
		event({ event = "file-loaded" })
		check(#sent == 0, "Resume sought on the wrong queue entry")
		event({ event = "start-file", playlist_entry_id = 22 })
		event({ event = "file-loaded" })
		event({ event = "file-loaded" })
		check(#sent == 1 and vim.deep_equal(sent[1], { "seek", 42, "absolute" }), "Resume did not seek exactly once")
		require("yt-player.session").restore()
		mpv.load_url("https://youtu.be/ccccccccccc")
		sent = {}
		event({ request_id = last_request, error = "success", data = { playlist_entry_id = 23 } })
		event({ event = "start-file", playlist_entry_id = 23 })
		event({ event = "file-loaded" })
		check(#sent == 0, "Cancelled resume sought on a replacement track")

		-- mpv would reject this and leave the volume unchanged.
		utils.atomic_write_json(vim.fn.stdpath("data") .. "/yt-player-session.json", {
			playlist = { { filename = "https://www.youtube.com/watch?v=aaaaaaaaaaa" } }, volume = 130,
		})
		sent = {}
		require("yt-player.session").restore()
		check(vim.deep_equal(sent[2], { "set_property", "volume", 100 }), "Resume asked for a volume mpv rejects")
	end

	-- Older mpv replies to loadfile without a playlist entry ID; a failed or
	-- replaced load must not seek a later file with the same name.
	do
		local target = "https://www.youtube.com/watch?v=ddddddddddd"
		local other = "https://www.youtube.com/watch?v=eeeeeeeeeee"
		sent = {}
		mpv.load_with_seek(target, "replace", 42)
		local req = last_request
		event({ request_id = req, error = "success", data = {} })
		state.current.playlist, state.current.playlist_pos = { { filename = target } }, 0
		event({ event = "start-file" })
		event({ event = "end-file", reason = "error" })
		sent = {}
		event({ event = "start-file" })
		event({ event = "file-loaded" })
		check(#sent == 0, "Stale seek applied after the target failed: " .. vim.inspect(sent))

		mpv.load_with_seek(target, "replace", 42)
		req = last_request
		event({ request_id = req, error = "success", data = {} })
		state.current.playlist, state.current.playlist_pos = { { filename = other } }, 0
		event({ event = "start-file" })
		event({ event = "file-loaded" })
		sent = {}
		state.current.playlist, state.current.playlist_pos = { { filename = target } }, 0
		event({ event = "start-file" })
		event({ event = "file-loaded" })
		check(#sent == 0, "Superseded loadfile seek applied to a later replay: " .. vim.inspect(sent))
	end

	-- One track-change notification per track, with the artist, and none for
	-- the placeholder titles shown while loading or after the track ends.
	do
		local url = "https://www.youtube.com/watch?v=ccccccccccc"
		notes = {}
		mpv.load_url(url)
		state.current.artist_map[url] = "Some Artist"
		state.current.playlist, state.current.playlist_pos = { { filename = url } }, 0
		local function title(data)
			mpv._handle_ipc_message(vim.json.encode({ event = "property-change", name = "media-title", data = data }))
		end
		title("watch?v=ccccccccccc")
		check(#require("yt-player.history").get() == 0, "Placeholder title leaked into history")
		title("Real Song")
		mpv._handle_ipc_message(vim.json.encode({ event = "property-change", name = "metadata", data = {} }))
		check(vim.wait(100, function() return #notes > 0 end, 10), "Real title never finalized after metadata")
		check(require("yt-player.history").get()[1].channel == "Some Artist", "History lost the artist")
		mpv._handle_ipc_message(vim.json.encode({ event = "end-file", reason = "eof" }))
		check(
			#notes == 1 and notes[1]:find("Real Song - Some Artist", 1, true) ~= nil,
			"Unexpected track notifications: " .. vim.inspect(notes)
		)
		require("yt-player.notify").track_change("Solo", "")
		check(notes[#notes] == "YT Control: ▶ Solo", "Dangling separator without an artist: " .. notes[#notes])
	end

	-- A track is announced once, after its metadata, and only with its real title.
	do
		local history = require("yt-player.history")
		local url = "https://youtu.be/jNQXAC9IVRw"
		notes = {}
		state.current.playlist, state.current.playlist_pos = {}, 0
		state.current.artist_map, state.current.playlist_meta = {}, {}
		mpv.load_url(url)
		event({ event = "start-file", playlist_entry_id = 77 })
		event({ event = "property-change", name = "media-title", data = "jNQXAC9IVRw" })
		event({ event = "file-loaded" })
		event({ event = "property-change", name = "duration", data = 19 })
		event({ event = "property-change", name = "media-title", data = "Me at the zoo" })
		event({ event = "property-change", name = "metadata", data = { uploader = "jawed" } })
		check(vim.wait(100, function() return #notes > 0 end, 10), "Metadata did not finalize the track")
		check(
			#notes == 1 and notes[1]:find("Me at the zoo - jawed", 1, true) ~= nil,
			"Real title/uploader were not coalesced into one notification: " .. vim.inspect(notes)
		)
		local entry = history.get()[1]
		check(
			entry and entry.url == url and entry.title == "Me at the zoo" and entry.channel == "jawed" and entry.duration == 19,
			"History lost the metadata for a direct URL load: " .. vim.inspect(entry)
		)
		event({ event = "property-change", name = "media-title", data = "Me at the zoo" })
		check(#notes == 1, "A repeated media-title notified twice")
		event({ event = "end-file", reason = "eof" })
		check(#notes == 1, "Track change fired again when the file ended")
		vim.wait(220, function() return false end)
		check(#notes == 1, "Deferred fallback notified after the track ended")
	end

	-- Untagged local files must not inherit the previous track's artist, and the
	-- pre-load filename fallback must not double-notify when a real title arrives.
	do
		local history = require("yt-player.history")
		local tagged = "/music/Tagged Track.mp3"
		notes = {}
		state.current.playlist, state.current.playlist_pos = {}, 0
		mpv.load_url(tagged)
		event({ event = "start-file", playlist_entry_id = 81 })
		event({ event = "property-change", name = "media-title", data = tagged })
		event({ event = "file-loaded" })
		event({ event = "property-change", name = "media-title", data = "Tagged Song" })
		event({ event = "property-change", name = "metadata", data = { artist = "Artist A" } })
		vim.wait(220, function() return false end)
		check(
			#notes == 1 and notes[1]:find("Tagged Song - Artist A", 1, true) ~= nil,
			"Tagged local file was misannounced: " .. vim.inspect(notes)
		)
		event({ event = "end-file", reason = "eof" })

		local untagged = "/music/Untagged Track.mp3"
		notes = {}
		mpv.load_url(untagged)
		event({ event = "start-file", playlist_entry_id = 82 })
		event({ event = "property-change", name = "media-title", data = untagged })
		event({ event = "file-loaded" })
		-- mpv emits no metadata for the untagged file; the old tags stay in state.
		check(vim.wait(1000, function() return #notes > 0 end, 10), "Untagged fallback never announced")
		vim.wait(220, function() return false end)
		check(
			#notes == 1 and notes[1]:find("Untagged Track", 1, true) ~= nil
				and not notes[1]:find("Artist A", 1, true),
			"Untagged track reused the previous artist: " .. vim.inspect(notes)
		)
		check(state.current.artist == "", "Untagged track kept a stale artist: " .. tostring(state.current.artist))
		local entry = history.get()[1]
		check(entry and entry.url == untagged and entry.channel == "", "Untagged history kept the previous channel")
		event({ event = "end-file", reason = "eof" })
	end

	-- A cold-start get_property snapshot can still contain the raw pre-load
	-- filename and empty metadata; it must not be announced or mark metadata
	-- as settled. Observed updates still coalesce into the real track.
	do
		local history = require("yt-player.history")
		local url = "/music/snapshot.m4a"
		notes = {}
		state.current.playlist, state.current.playlist_pos = {}, 0
		state.current.artist_map, state.current.playlist_meta = {}, {}
		mpv.load_url(url)
		mpv.request_map[90001] = "media-title"
		mpv.request_map[90002] = "metadata"
		mpv._handle_ipc_message(vim.json.encode({ request_id = 90001, error = "success", data = url }))
		mpv._handle_ipc_message(vim.json.encode({ request_id = 90002, error = "success", data = {} }))
		vim.wait(50, function() return false end)
		check(#notes == 0, "get_property snapshot announced the raw filename: " .. vim.inspect(notes))
		event({ event = "property-change", name = "media-title", data = url })
		event({ event = "property-change", name = "media-title", data = "Snapshot Real" })
		event({ event = "property-change", name = "metadata", data = { artist = "Snap Artist" } })
		check(vim.wait(100, function() return #notes > 0 end, 10), "Observed title never finalized")
		vim.wait(550, function() return false end)
		check(
			#notes == 1 and notes[1]:find("Snapshot Real - Snap Artist", 1, true) ~= nil,
			"Raw startup title was announced: " .. vim.inspect(notes)
		)
		local entry = history.get()[1]
		check(entry and entry.title == "Snapshot Real" and entry.channel == "Snap Artist", "Snapshot history was wrong")
		event({ event = "end-file", reason = "eof" })
	end

	-- Metadata can carry the real title before media-title observes it, and a
	-- null media-title while loading must not replace the Loading placeholder.
	do
		notes = {}
		mpv.load_url("/music/late-title.m4a")
		event({ event = "property-change", name = "media-title", data = vim.NIL })
		check(state.current.title == "Loading...", "Null media-title clobbered the Loading placeholder")
		event({ event = "property-change", name = "media-title", data = "/music/late-title.m4a" })
		event({ event = "property-change", name = "metadata", data = { title = "Metadata Title", artist = "Meta Artist" } })
		event({ event = "property-change", name = "media-title", data = "Metadata Title" })
		check(vim.wait(100, function() return #notes > 0 end, 10), "Metadata title did not finalize")
		vim.wait(100, function() return false end)
		check(
			#notes == 1 and notes[1]:find("Metadata Title - Meta Artist", 1, true) ~= nil,
			"Metadata title was misannounced: " .. vim.inspect(notes)
		)
		event({ event = "end-file", reason = "eof" })
	end

	-- Exiting mpv unregisters this Neovim from the shared client registry.
	do
		local registry_path, socket_path = mpv.client_registry_path, mpv.ipc_socket_path
		local running_stub, connect = mpv.is_running, mpv._connect_ipc_with_retry
		local executable, jobstart = vim.fn.executable, vim.fn.jobstart
		local on_exit
		mpv.client_registry_path = root .. "/registry-test.json"
		mpv.ipc_socket_path = root .. "/registry-test.sock"
		mpv.mpv_job_id, mpv.is_external_client, mpv.ipc_pipe, mpv.ipc_connected = nil, false, nil, false
		mpv.shutting_down = false
		mpv.is_running = function() return mpv.mpv_job_id ~= nil or mpv.is_external_client end
		mpv._connect_ipc_with_retry = function() end
		vim.fn.executable = function() return 1 end
		vim.fn.jobstart = function(_, opts)
			on_exit = opts.on_exit
			return 9001
		end
		check(mpv.start() == true and on_exit ~= nil, "Could not start player for registry test")
		local clients = utils.read_json_file(mpv.client_registry_path, {})
		check(vim.tbl_contains(clients, vim.fn.getpid()), "Running player did not register its client")
		on_exit(9001, 0)
		clients = utils.read_json_file(mpv.client_registry_path, {})
		check(not vim.tbl_contains(clients, vim.fn.getpid()), "Exited mpv left its client registered")
		check(mpv.mpv_job_id == nil and not mpv.ipc_connected, "Exited mpv stayed connected")
		mpv.is_running, mpv._connect_ipc_with_retry = running_stub, connect
		mpv.client_registry_path, mpv.ipc_socket_path = registry_path, socket_path
		vim.fn.executable, vim.fn.jobstart = executable, jobstart
		mpv._cleanup_ipc()
		mpv.shutting_down = false
		mpv.ipc_connected = true -- restore the stub connection used by later tests
	end

	do
		local directory = vim.fn.stdpath("data")
		check(not utils.atomic_write_json(directory, {}), "Failed rename was reported as a successful save")
		check(#vim.fn.glob(directory .. ".tmp.*", false, true) == 0, "Failed save left temporary files")
		local write = utils.atomic_write_json
		utils.atomic_write_json = function() return false end
		require("yt-player.playlists").add_track("Test", { title = "Song", url = "test" })
		check(notes[#notes]:find("Could not save playlists", 1, true), "Playlist save failure went unreported")
		require("yt-player.history").clear()
		check(notes[#notes]:find("Could not clear history", 1, true), "History clear failure went unreported")
		utils.atomic_write_json = write
	end

	-- An unreadable playlists file is backed up rather than overwritten.
	do
		local path = vim.fn.stdpath("data") .. "/yt-player-playlists.json"
		local original = '{"Favs":[{"title":"A","url":"u1"}],}'
		local f = assert(io.open(path, "w"))
		f:write(original)
		f:close()
		vim.fn.getcompletion("YT playlists ", "cmdline")
		check(vim.fn.filereadable(path) == 1, "Completion moved a corrupt playlist file")
		require("yt-player.playlists").add_track("New", { title = "B", url = "u2" })
		local backups = vim.fn.glob(path .. ".corrupt-*", false, true)
		check(#backups == 1, "Corrupt playlists file was not backed up")
		local b = assert(io.open(backups[1]))
		check(b:read("*a") == original, "Backup does not hold the original data")
		b:close()
	end

	-- Playlist play/queue reports actual failures instead of claiming success.
	do
		local playlists = require("yt-player.playlists")
		local original_send = mpv.send_command
		playlists.add_track("QA Fail Playlist", { title = "One", url = "u-one" })
		playlists.add_track("QA Fail Playlist", { title = "Two", url = "u-two" })

		notes = {}
		mpv.send_command = function() return false end
		check(playlists.play_all("QA Fail Playlist") == false, "Play-all reported a failed start as success")
		check(notes[#notes] and notes[#notes]:find("Could not start playlist", 1, true), "Play-all start failure not reported")

		notes = {}
		local calls = 0
		mpv.send_command = function(cmd)
			calls = calls + 1
			return calls == 1
		end
		check(playlists.play_all("QA Fail Playlist") == true and calls == 2, "Play-all did not report partial success")
		check(notes[#notes] and notes[#notes]:find("1 of 2 tracks", 1, true), "Partial play-all was misreported: " .. vim.inspect(notes))

		notes = {}
		mpv.send_command = function() return false end
		check(playlists.queue_all("QA Fail Playlist") == false, "Queue-all reported a total failure as success")
		check(notes[#notes] and notes[#notes]:find("Could not queue playlist", 1, true), "Queue-all failure not reported")

		notes = {}
		local queue_calls = 0
		mpv.send_command = function()
			queue_calls = queue_calls + 1
			return queue_calls == 1
		end
		check(playlists.queue_all("QA Fail Playlist") == true, "Queue-all reported partial success as failure")
		check(notes[#notes] and notes[#notes]:find("Queued 1 of 2 tracks", 1, true), "Partial queue-all was misreported: " .. vim.inspect(notes))
		mpv.send_command = original_send
	end

	-- "Play next" keeps the given order, on both current and older mpv.
	do
		local function items(...)
			return vim.tbl_map(function(id) return { url = id, title = "Title " .. id, channel = "Channel " .. id } end, { ... })
		end
		local function next_up(...)
			sent = {}
			return yt.play_next(items(...))
		end
		state.set_connected(true)
		state.current.playlist = { { filename = "a" }, { filename = "b" }, { filename = "c" } }
		state.current.playlist_pos = 0

		event({ request_id = 1, error = "success", data = "ignored" })
		mpv.request_map[90010] = "mpv-version"
		event({ request_id = 90010, error = "success", data = "mpv v0.42.0" })
		check(next_up("x", "y") == 2 and vim.deep_equal(sent, {
			{ "loadfile", "y", "insert-next-play" }, { "loadfile", "x", "insert-next-play" },
		}), "Play next lost the track order: " .. vim.inspect(sent))
		check(state.current.playlist_meta.x == "Title x" and state.current.artist_map.y == "Channel y", "Play next lost metadata")

		-- insert-next needs mpv 0.38. Simulate the queue to check the final order.
		local function simulate()
			local queue = { "a", "b", "c" }
			for _, cmd in ipairs(sent) do
				if cmd[1] == "loadfile" then
					check(cmd[3] == "append-play", "Used an insert mode this mpv does not have")
					table.insert(queue, cmd[2])
				else
					local entry = table.remove(queue, cmd[2] + 1)
					table.insert(queue, cmd[3] + (cmd[2] < cmd[3] and 0 or 1), entry)
				end
			end
			return table.concat(queue)
		end
		mpv.version = "mpv 0.37.0"
		next_up("x", "y")
		check(simulate() == "axybc", "Older mpv got the wrong order: " .. simulate())
		state.current.playlist_pos = 2
		next_up("x", "y")
		check(simulate() == "abcxy", "Older mpv got the wrong order after the last track: " .. simulate())
		for version, expected in pairs({ ["mpv 0.38.0"] = true, ["mpv v1.0"] = true, ["mpv git-abc"] = true, ["mpv 0.36.0-12-gabc"] = false }) do
			mpv.version = version
			check(mpv.can_insert_next() == expected, "Wrong insert-next support for " .. version)
		end
		mpv.version = nil

		-- With nothing playing, the first track starts and the rest follow it.
		state.current.playlist_pos = -1
		next_up("x", "y")
		check(vim.deep_equal(sent, { { "loadfile", "x", "append-play" }, { "loadfile", "y", "append-play" } }),
			"Play next on an idle player started the wrong track: " .. vim.inspect(sent))

		state.current.playlist_pos = 0
		-- Both commands look a query up first, so the queue holds a real track.
		local search = require("yt-player.search")
		local real_search, lookup = search.search, nil
		search.search = function(query, count, offset, callback)
			lookup = { query = query, count = count, offset = offset, callback = callback }
		end
		for command, mode in pairs({ play_next = "insert-next-play", queue = "append-play" }) do
			local found = { url = "https://www.youtube.com/watch?v=" .. mode, title = "Found " .. mode, channel = "Ch", duration = 61 }
			sent, notes, lookup = {}, {}, nil
			vim.cmd("YT " .. command .. " lofi beats")
			check(lookup.query == "lofi beats" and lookup.count == 1 and lookup.offset == 0 and #sent == 0,
				":YT " .. command .. " did not look the track up first")
			lookup.callback({ found }, nil)
			check(vim.deep_equal(sent, { { "loadfile", found.url, mode } }) and notes[#notes]:find(found.title, 1, true),
				":YT " .. command .. " queued the wrong track: " .. vim.inspect(sent))
			check(state.current.playlist_meta[found.url] == found.title and state.track_duration({ filename = found.url }) == 61,
				":YT " .. command .. " lost the track's title or length")

			sent, notes, lookup = {}, {}, nil
			vim.cmd("YT " .. command .. " https://youtu.be/aaaaaaaaaaa")
			check(not lookup and vim.deep_equal(sent, { { "loadfile", "https://youtu.be/aaaaaaaaaaa", mode } }),
				":YT " .. command .. " searched for a URL")
			-- Local files still work; something that only looks like a path is a query.
			local file = vim.fn.stdpath("data") .. "/my song.mp3"
			vim.fn.writefile({}, file)
			vim.cmd("YT " .. command .. " " .. file)
			check(not lookup and sent[2][2] == file, ":YT " .. command .. " searched for a local file")
			vim.cmd("YT " .. command .. " /missing/file")
			check(#sent == 2 and lookup.query == "/missing/file", ":YT " .. command .. " queued a missing file")

			lookup.callback({}, "ERROR: offline\nmore detail")
			check(#sent == 2 and notes[#notes] == "YT Control: Nothing found for '/missing/file': ERROR: offline",
				"Failed lookup was misreported: " .. notes[#notes])
			vim.cmd("YT " .. command)
			check(#sent == 2 and notes[#notes]:find("Provide a URL", 1, true), ":YT " .. command .. " accepted no argument")
		end
		search.search = real_search

		local real_send = mpv.send_command
		mpv.send_command = function() return false end
		check(yt.play_next(items("x")) == 0, "Play next claimed a failed command worked")
		mpv.send_command = real_send
	end

	-- Saving the queue adds to playlists without overwriting what they hold.
	do
		local playlists, history = require("yt-player.playlists"), require("yt-player.history")
		local path = vim.fn.stdpath("data") .. "/yt-player-playlists.json"
		local function url(id) return "https://www.youtube.com/watch?v=" .. id end
		local titled, heard, unknown, playing = url("sssssssssss"), url("ttttttttttt"), url("uuuuuuuuuuu"), url("vvvvvvvvvvv")
		vim.fn.writefile({ '{"Late Night":{},"Mix":[],"mix":[]}' }, path)
		history.add({ url = heard, title = "Heard", duration = 99, channel = "Past" })
		state.current.playlist_meta = { [titled] = "Titled" }
		state.current.artist_map = { [titled] = "Artist" }
		state.current.playlist = {
			{ filename = titled }, { filename = heard }, { filename = unknown }, { filename = playing, title = "Playing" }, { filename = titled },
		}
		state.current.playlist_pos = 3
		event({ event = "property-change", name = "duration", data = 240 })

		notes = {}
		vim.cmd("YT queue_save late night")
		local lists = playlists.get_all()
		check(lists["late night"] == nil and #lists["Late Night"] == 4, "Queue was not saved to the matching playlist: " .. vim.inspect(lists))
		local saved = lists["Late Night"]
		check(saved[1].title == "Titled" and saved[1].channel == "Artist", "Saved queue lost metadata")
		check(saved[2].title == "Heard" and saved[2].duration == 99 and saved[2].channel == "Past", "Saved queue ignored history")
		-- A placeholder title would be stored for good; a URL is resolved when shown.
		check(saved[3].title == unknown and saved[3].duration == 0, "Saved a placeholder title: " .. saved[3].title)
		check(saved[4].title == "Playing" and saved[4].duration == 240, "Saved queue lost the current track's length")
		check(notes[#notes]:find("Saved 4 track(s) to 'Late Night' (1 already there)", 1, true), "Wrong summary: " .. notes[#notes])

		-- Saving again only adds what is new.
		saved[1].title = "Renamed by hand"
		utils.atomic_write_json(path, lists)
		vim.cmd("YT queue_save Late Night")
		check(notes[#notes]:find("already in 'Late Night'", 1, true), "Unchanged queue was reported as saved")
		table.insert(state.current.playlist, { filename = url("wwwwwwwwwww"), title = "New" })
		vim.cmd("YT queue_save Late Night")
		saved = playlists.get_all()["Late Night"]
		check(#saved == 5 and saved[5].title == "New" and saved[1].title == "Renamed by hand", "Saving again changed existing tracks")

		vim.cmd("YT queue_save MIX")
		check(notes[#notes]:find("Ambiguous", 1, true) and not playlists.get_all().MIX, "Guessed between two playlists")

		-- Without a name, pick or create a playlist. The queue may change meanwhile.
		local select, input = vim.ui.select, vim.ui.input
		vim.ui.select = function(choices, opts, callback)
			check(opts.prompt:find("6 tracks", 1, true) and choices[1] == "[Create New Playlist]", "Wrong save prompt")
			state.current.playlist = {}
			callback(choices[1])
		end
		vim.ui.input = function(_, callback) callback(" Fresh ") end
		vim.cmd("YT queue_save")
		check(vim.wait(200, function() return playlists.get_all().Fresh ~= nil end, 10), "Queue was not saved to a new playlist")
		check(#playlists.get_all().Fresh == 5, "Saved a queue that changed while choosing")
		vim.ui.select = function() error("Prompted for an empty queue") end
		vim.cmd("YT queue_save")
		check(notes[#notes]:find("queue is empty", 1, true), "Empty queue was not reported")
		vim.ui.select, vim.ui.input = select, input

		state.current.playlist = { { filename = titled } }
		local write = utils.atomic_write_json
		utils.atomic_write_json = function() return false end
		check(playlists.save_queue("Broken") == false and notes[#notes]:find("Could not save", 1, true), "Failed save went unreported")
		utils.atomic_write_json = write
		mpv.ipc_connected = false
		vim.cmd("YT queue_save Early")
		check(notes[#notes]:find("Still connecting", 1, true) and not playlists.get_all().Early, "Saved before the queue was known")
		mpv.ipc_connected = true
		vim.fn.delete(path)
		state.set_connected(false)
	end

	-- Every way of queueing a track keeps its length for the queue and playlists.
	do
		local playlists = require("yt-player.playlists")
		local function known(url) return state.track_duration({ filename = url }) end
		state.set_connected(true)
		state.current.playlist, state.current.playlist_pos = { { filename = "a" } }, 0
		yt.queue({ url = "u-queue", duration = 11 }, true)
		yt.play_next({ { url = "u-next", duration = 12 } })
		yt.load("u-load", { url = "u-load", duration = 13 })
		check(known("u-queue") == 11 and known("u-next") == 12 and known("u-load") == 13, "Queueing a track lost its length")
		check(known("u-other") == 0 and state.track_duration({ url = "u-queue", duration = 5 }) == 5, "Wrong length lookup")
		-- A later update without a length must not erase it.
		yt.queue({ url = "u-queue", title = "Named", duration = 0 }, true)
		check(known("u-queue") == 11, "An unknown length replaced a known one")
		yt.queue({ url = "u-raw", title = "https://youtu.be/xxxxxxxxxxx" }, true)
		yt.queue({ url = "u-raw", title = "Unknown" }, true)
		check(state.current.playlist_meta["u-raw"] == nil, "Remembered a placeholder as the title")

		local ytdlp = require("yt-player.ytdlp")
		local tracks, executable = ytdlp.tracks, vim.fn.executable
		vim.fn.executable = function() return 1 end
		ytdlp.tracks = function(_, _, _, callback, on_batch)
			on_batch({ { url = "u-import", title = "Imported", channel = "", duration = 14 } })
			callback({}, nil)
		end
		require("yt-player.search").fetch_playlist("https://www.youtube.com/playlist?list=x")
		ytdlp.tracks, vim.fn.executable = tracks, executable
		check(known("u-import") == 14, "Playlist import lost track lengths")

		-- An unplayed track is saved with its length, and it survives a restart.
		state.current.playlist = { { filename = "u-next" }, { filename = "u-import" } }
		check(playlists.save_queue("Lengths"), "Could not save the queue")
		local saved = playlists.get_all().Lengths
		check(saved[1].duration == 12 and saved[2].duration == 14, "Saved queue lost lengths: " .. vim.inspect(saved))
		require("yt-player.session").save()
		state.current.duration_map = {}
		require("yt-player.session").restore()
		check(known("u-import") == 14, "Resumed session lost track lengths")
		playlists.remove_something("Lengths")
		state.set_connected(false)
	end

	-- The queue is saved while it plays, without losing the one `:YT resume` is
	-- meant to bring back or the place in a track that can't be loaded.
	do
		local uv = vim.uv or vim.loop
		local session = require("yt-player.session")
		local path = vim.fn.stdpath("data") .. "/yt-player-session.json"
		local previous = vim.fn.stdpath("data") .. "/yt-player-session-previous.json"
		local player_id, player = mpv.player_id, "player 1"

		-- A new player gets a new socket file, even at the same path.
		local socket = mpv.ipc_socket_path
		mpv.ipc_socket_path = root .. "/identity"
		check(mpv.player_id() == nil, "Identified a player that isn't there")
		vim.fn.writefile({}, mpv.ipc_socket_path)
		uv.fs_utime(mpv.ipc_socket_path, 1000, 1000)
		local first = mpv.player_id()
		check(first and first == mpv.player_id(), "The same player changed its identity")
		uv.fs_utime(mpv.ipc_socket_path, 2000, 2000)
		check(mpv.player_id() ~= first, "A new player looks like the last one")
		mpv.ipc_socket_path = socket
		mpv.player_id = function() return player end

		local function saved(file) return utils.read_json_file(file or path, {}) end
		local function urls(data)
			return table.concat(vim.tbl_map(function(item) return item.filename end, data.playlist or {}), " ")
		end
		local function play(list, pos, position)
			state.current.playlist = vim.tbl_map(function(url) return { filename = url } end, list)
			state.current.playlist_pos, state.current.position = pos, position
		end
		local function resumed()
			sent = {}
			session.restore()
			local loaded = {}
			for _, command in ipairs(sent) do
				if command[1] == "loadfile" then table.insert(loaded, command[2]) end
			end
			return table.concat(loaded, " ")
		end
		local function settle() -- the resumed track has loaded
			event({ request_id = last_request, error = "success", data = { playlist_entry_id = 70 } })
			event({ event = "start-file", playlist_entry_id = 70 })
			event({ event = "file-loaded" })
		end
		os.remove(path)
		state.set_connected(true)
		mpv.load_url("https://youtu.be/ddddddddddd") -- no failures or seeks left from before
		state.current.playlist_meta = { a = "Title A", gone = "Left the queue" }
		state.current.artist_map, state.current.duration_map = {}, { a = 10 }

		session._check()
		check(vim.fn.filereadable(path) == 0, "Saved without a connection to watch")
		session.watch()
		play({ "a", "b" }, 1, 42)
		session._check()
		check(urls(saved()) == "a b" and saved().playlist_pos == 1 and saved().position == 42, "A new queue was not saved")
		check(saved().playlist_meta.a == "Title A" and saved().playlist_meta.gone == nil, "Kept titles of tracks that left the queue")

		-- The position alone is saved less often, and once for all Neovims.
		state.current.position = 50
		session._check()
		check(saved().position == 42, "Saved the position on every check")
		uv.fs_utime(path, os.time() - 31, os.time() - 31)
		session._check()
		check(saved().position == 50, "Position was not saved after a while")
		uv.fs_utime(path, os.time() - 31, os.time() - 31)
		session._check()
		check(os.time() - uv.fs_stat(path).mtime.sec > 20, "Saved again while paused")
		state.current.speed = 1.5
		session._check()
		check(saved().speed == 1.5, "A changed setting was not saved")
		state.current.speed = 1

		-- Another Neovim knows other titles.
		state.current.playlist_meta, state.current.duration_map = { b = "Title B" }, {}
		play({ "a", "b", "c" }, 1, 60)
		session._check()
		check(saved().playlist_meta.a == "Title A" and saved().playlist_meta.b == "Title B" and saved().duration_map.a == 10,
			"Saving dropped what another Neovim knew: " .. vim.inspect(saved()))

		-- Stopping empties the queue, but it can still be resumed.
		play({}, -1, 0)
		session._check()
		check(urls(saved()) == "a b c", "Stopping lost the queue")
		check(yt.remove(1) == false, "Removed a track from an empty queue")
		state.current.playlist = { { filename = "other" } }
		yt.remove(1)
		local watch, restarted = session.watch, false
		session.watch = function() restarted = true; watch() end
		check(resumed() == "a b c", "Could not resume the queue after stopping")
		session.watch = watch
		check(restarted, "The next check could save a queue that is still being loaded")
		check(yt.undo_remove() == nil, "Undo added a track to a resumed queue")
		settle()

		-- Playing something in a new player keeps the last queue for `:YT resume`.
		player = "player 2"
		play({ "x" }, 0, 5)
		session._check()
		check(urls(saved()) == "x" and urls(saved(previous)) == "a b c", "A new player overwrote the last queue")
		play({ "x", "y" }, 0, 6)
		session._check()
		check(urls(saved(previous)) == "a b c", "The last queue was only kept once")
		state.current.position = 7
		check(resumed() == "a b c", "Did not resume the queue from before")
		check(vim.tbl_contains(vim.tbl_map(function(command) return command[2] end, sent), "a"), "Nothing was loaded")
		settle()
		check(vim.deep_equal(sent[#sent], { "seek", 60, "absolute" }), "Resumed at the wrong position")
		play({ "a", "b", "c" }, 1, 61)
		session._check()
		check(resumed() == "x y" and saved().position == 7, "Resuming again did not switch back")
		settle()
		check(urls(saved(previous)) == "a b c" and saved(previous).position == 61, "Switching back lost the other queue")
		play({ "x", "y" }, 0, 8)
		session._check()

		-- Before the first save of a new player, the file still holds the last queue.
		player = "player 3"
		play({ "z" }, 0, 1)
		check(resumed() == "x y" and urls(saved(previous)) == "z", "Resumed the wrong queue in a new player")
		settle()
		-- Just attached: what plays isn't known yet, but the file belongs to it.
		state.current.connected = false
		play({}, 0, 0)
		check(resumed() == "z", "Restarted the queue that is already playing")
		state.set_connected(true)
		settle()

		-- Offline, every track fails. That must not overwrite the saved place.
		player = "player 4"
		os.remove(previous)
		utils.atomic_write_json(path, { player = "player 3", playlist = { { filename = "a" }, { filename = "b" } }, playlist_pos = 1, position = 99 })
		local function unchanged(when)
			session._check()
			session.save()
			check(saved().position == 99 and saved().player == "player 3", "Lost the saved place " .. when)
		end
		play({}, -1, 0)
		check(resumed() == "a b", "Did not resume")
		play({ "a", "b" }, 1, 0)
		unchanged("before mpv answered")
		event({ request_id = last_request, error = "success", data = { playlist_entry_id = 81 } })
		event({ event = "start-file", playlist_entry_id = 81 })
		unchanged("while the track loads")
		event({ event = "end-file", reason = "error", playlist_entry_id = 81, file_error = "loading failed" })
		event({ event = "start-file", playlist_entry_id = 80 })
		play({ "a", "b" }, 0, 0)
		unchanged("after the track failed")
		check(resumed() == "a b" and saved().position == 99, "Resuming while tracks fail went to another queue")
		event({ request_id = last_request, error = "success", data = { playlist_entry_id = 82 } })
		event({ event = "start-file", playlist_entry_id = 82 })
		event({ event = "end-file", reason = "error", playlist_entry_id = 82, file_error = "loading failed" })
		event({ event = "property-change", name = "idle-active", data = true })
		unchanged("after every track failed")
		-- Once a track loads, saving goes on.
		event({ event = "start-file", playlist_entry_id = 83 })
		event({ event = "file-loaded" })
		play({ "a", "b" }, 0, 3)
		session._check()
		check(saved().position == 3 and saved().player == "player 4", "Saving did not go on after a failure")
		-- The connection dropped: go back to this queue, not to the one before it.
		utils.atomic_write_json(previous, { playlist = { { filename = "older" } } })
		event({ event = "end-file", reason = "error", playlist_entry_id = 83, file_error = "loading failed" })
		event({ event = "start-file", playlist_entry_id = 84 })
		play({ "a", "b" }, 1, 0)
		check(resumed() == "a b" and saved().position == 3, "Resuming after a dropped connection went to another queue")
		settle()
		-- A resumed track that is not the current one must not hold up saving.
		mpv.load_with_seek("late", "append", 10)
		event({ request_id = last_request, error = "success", data = { playlist_entry_id = 99 } })
		check(mpv.is_settled(), "A track further down the queue blocks saving")

		-- A queue that has played to its end starts over; a stopped one doesn't.
		play({ "a", "b" }, 1, 200)
		session.save()
		event({ event = "end-file", reason = "stop" })
		event({ event = "property-change", name = "idle-active", data = true })
		check(saved().position == 200, "Stopping reset the position")
		event({ event = "start-file", playlist_entry_id = 84 })
		event({ event = "file-loaded" })
		play({ "a", "b" }, 1, 200)
		event({ event = "end-file", reason = "eof" })
		event({ event = "property-change", name = "idle-active", data = true })
		check(urls(saved()) == "a b" and saved().playlist_pos == 0 and saved().position == 0, "A finished queue would resume at its end")
		event({ event = "property-change", name = "idle-active", data = false })

		-- A session that is gone or unreadable falls back to the one before.
		os.remove(path)
		os.remove(previous)
		play({}, -1, 0)
		notes = {}
		check(resumed() == "" and notes[#notes]:find("No saved session", 1, true), "Resumed without a session")
		utils.atomic_write_json(previous, { playlist = { { filename = "older" } } })
		vim.fn.writefile({ "not json" }, path)
		check(resumed() == "older", "Did not fall back to the previous session")
		session.unwatch()
		play({ "after" }, 0, 1)
		os.remove(path)
		session._check()
		check(vim.fn.filereadable(path) == 0, "Kept saving after the player was gone")
		os.remove(previous)
		mpv.player_id = player_id
		state.current.playlist_meta, state.current.artist_map, state.current.duration_map = {}, {}, {}
		state.set_connected(false)
	end

	-- dd on the queue can be undone.
	do
		state.set_connected(true)
		mpv.load_url("https://youtu.be/ddddddddddd")
		local function queue()
			return table.concat(vim.tbl_map(function(item) return item.filename end, state.current.playlist), " ")
		end
		local function set_queue(pos)
			state.current.playlist = { { filename = "a", id = 1 }, { filename = "b", id = 2, title = "Title B" }, { filename = "c", id = 3 }, { filename = "d", id = 4 } }
			state.current.playlist_pos, state.current.position = pos, 33
			sent = {}
		end
		set_queue(2)
		local before = state.current.playlist
		-- Faster than mpv can report the new queue.
		check(yt.remove(2) and yt.remove(2), "Could not remove tracks")
		check(vim.deep_equal(sent, { { "playlist-remove", 1 }, { "playlist-remove", 1 } }), "Removed the wrong tracks")
		check(queue() == "a d" and state.current.playlist_pos == 1 and #before == 4, "Queue is stale after removing: " .. queue())
		sent, notes = {}, {}
		check(yt.undo_remove() == 2 and yt.undo_remove() == 2, "Undo returned the wrong place")
		check(vim.deep_equal(sent, { { "loadfile", "c", "append" }, { "playlist-move", 2, 1 }, { "loadfile", "b", "append" }, { "playlist-move", 3, 1 } }),
			"Undo sent the wrong commands: " .. vim.inspect(sent))
		check(queue() == "a b c d" and state.current.playlist_pos == 3, "Undo left a stale queue: " .. queue())
		check(utils.resolve_title({ filename = "b" }) == "Title B", "Restored track lost its title")
		sent = {}
		check(yt.undo_remove() == nil and #sent == 0 and notes[#notes]:find("Nothing to undo", 1, true), "Undid more than was removed")

		-- The last track needs no moving, and a shorter queue takes it at its end.
		set_queue(0)
		yt.remove(4)
		sent = {}
		check(yt.undo_remove() == 4 and #sent == 1, "Undo moved the last track")
		yt.remove(4)
		state.current.playlist = { { filename = "a" } }
		check(yt.undo_remove() == 2 and queue() == "a d", "Undo left a gap")

		-- Another track plays on. Without one, the removed track continues.
		set_queue(1)
		yt.remove(2)
		check(state.current.playlist_pos == 1, "The next track is not the current one")
		sent = {}
		yt.undo_remove()
		check(sent[1][3] == "append" and state.current.playlist_pos == 2, "Undo interrupted another track")
		set_queue(3)
		yt.remove(4)
		check(state.current.playlist_pos == -1, "A removed last track still counts as playing")
		sent = {}
		yt.undo_remove()
		check(vim.deep_equal(sent, { { "loadfile", "d", "append-play" } }), "Undo did not continue the track: " .. vim.inspect(sent))
		event({ request_id = last_request, error = "success", data = { playlist_entry_id = 90 } })
		event({ event = "start-file", playlist_entry_id = 90 })
		event({ event = "file-loaded" })
		check(vim.deep_equal(sent[#sent], { "seek", 33, "absolute" }), "Undo lost the position")
		set_queue(0)
		yt.remove(3)
		state.current.playlist_pos = -1
		sent = {}
		yt.undo_remove()
		check(sent[1][3] == "append", "Undo started a track that was not playing")

		-- A track from another queue has no place to go back to.
		set_queue(0)
		yt.remove(3)
		mpv.load_url("https://youtu.be/eeeeeeeeeee")
		check(yt.undo_remove() == nil, "Undo added a track to another queue")
		set_queue(0)
		yt.remove(3)
		mpv._cleanup_ipc()
		mpv.ipc_connected = true
		check(yt.undo_remove() == nil, "Undo added a track to another player's queue")
		set_queue(0)
		local real_send = mpv.send_command
		mpv.send_command = function() return false end
		check(yt.remove(3) == false and #state.current.playlist == 4, "A track mpv kept is gone from the queue")
		mpv.send_command = real_send
		check(not yt.remove(9) and yt.undo_remove() == nil, "Undid something that did not happen")
		state.set_connected(false)
	end

	-- Playlist tracks can be moved, and removals undone, with real keys and files.
	do
		local playlists, hub = require("yt-player.playlists"), require("yt-player.ui.hub")
		local path = vim.fn.stdpath("data") .. "/yt-player-playlists.json"
		local function track(name) return { title = "Song " .. name, url = "u-" .. name, duration = 60, channel = "Artist", added_at = 5 } end
		local function write(lists) utils.atomic_write_json(path, lists) end
		local function order(name)
			local list = (utils.read_json_file(path, {}))[name]
			return list and table.concat(vim.tbl_map(function(item) return item.url:sub(3) end, list), " ")
		end
		local function press(keys)
			vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "mx", false)
		end
		local select_ui, input_ui = vim.ui.select, vim.ui.input
		vim.ui.select = function(_, _, callback) callback("Delete playlist") end
		vim.o.columns, vim.o.lines = 120, 36
		repeat until not playlists.undo_remove() -- removed by earlier checks
		write({ Alpha = { track("a"), track("b"), track("c"), track("d") }, Beta = { track("x"), track("y") }, Gamma = {} })
		hub.open_playlists("Alpha")
		hub.update_timer:stop()

		press("J")
		check(order("Alpha") == "a b c d" and hub.selected_pl_idx == 1, "J in the playlist pane moved something")
		press("lJJ")
		check(order("Alpha") == "b c a d" and hub.selected_pl_track_idx == 3, "J did not move the track down: " .. order("Alpha"))
		press("JJJ")
		check(order("Alpha") == "b c d a" and hub.selected_pl_track_idx == 4, "J moved a track past the end")
		press("K")
		check(order("Alpha") == "b c a d" and hub.selected_pl_track_idx == 3, "K did not move the track up")
		check(vim.deep_equal(playlists.get_all().Alpha[3], track("a")), "A moved track lost its details")
		hub.filters.tracks = "song"
		notes = {}
		press("K")
		check(order("Alpha") == "b c a d" and notes[#notes]:find("Clear the filter", 1, true), "Moved a track in a filtered playlist")
		hub.filters.tracks = nil
		-- Another Neovim changed the playlist since it was drawn.
		check(not playlists.move_track("Alpha", 1, 1, "u-a") and not playlists.move_track("Missing", 1, 1, "u-a")
			and order("Alpha") == "b c a d", "Moved a track that is no longer there")

		press("gg")
		press("dddd")
		check(order("Alpha") == "a d", "dd removed the wrong tracks: " .. order("Alpha"))
		press("Gu")
		check(order("Alpha") == "c a d" and hub.selected_pl_track_idx == 1, "u did not restore the track removed last")
		press("u")
		check(order("Alpha") == "b c a d" and vim.deep_equal(playlists.get_all().Alpha[1], track("b")), "u did not restore the first track")
		notes = {}
		press("u")
		check(order("Alpha") == "b c a d" and notes[#notes]:find("Nothing to undo", 1, true), "u restored too much")

		-- A deleted playlist comes back with its tracks, and is selected.
		press("Gh")
		hub.filters.tracks = "song a"
		press("dd")
		check(order("Alpha") == nil and hub.selected_playlist() == "Beta", "Playlist was not deleted")
		check(hub.selected_pl_track_idx == 1 and not hub.filters.tracks, "The next playlist inherited the deleted one's place and filter")
		check(notes[#notes]:find("Press u to undo", 1, true), "Deleting does not mention undo")
		press("Glu")
		check(order("Alpha") == "b c a d" and hub.selected_playlist() == "Alpha" and hub.playlist_col == 1, "Playlist did not come back")
		check(vim.deep_equal(playlists.get_all().Alpha[3], track("a")), "A restored playlist lost details")

		-- A filter that would hide the restored track gives way; others stay.
		press("lggdd")
		hub.filters.tracks = "song"
		press("u")
		check(hub.filters.tracks == "song" and hub.selected_pl_track_idx == 1, "Undo cleared a filter for no reason")
		press("ggdd")
		hub.filters.tracks = "song d"
		press("u")
		check(not hub.filters.tracks and hub.selected_pl_track_idx == 1 and hub.playlist_col == 2, "The restored track is hidden")

		-- Undo follows a playlist to its new name.
		press("ggdd")
		vim.ui.input = function(_, callback) callback("Zulu") end
		press("r")
		press("u")
		check(order("Zulu") == "b c a d" and order("Alpha") == nil and hub.selected_playlist() == "Zulu", "Undo missed the new name")

		-- Nothing is lost if the name is taken or saving fails.
		playlists.remove_something("Beta")
		write({ Beta = { track("new") }, Zulu = { track("a") } })
		notes = {}
		check(playlists.undo_remove() == nil and order("Beta") == "new" and notes[#notes]:find("Rename 'Beta'", 1, true), "Undo replaced another playlist")
		write({ Zulu = { track("a") } })
		local real_write = utils.atomic_write_json
		utils.atomic_write_json = function() return false end
		check(playlists.undo_remove() == nil, "Reported an undo that was not saved")
		check(not playlists.remove_something("Zulu"), "Reported a removal that was not saved")
		utils.atomic_write_json = real_write
		check(playlists.undo_remove() == "Beta" and order("Beta") == "x y" and order("Zulu") == "a", "Could not try the undo again")

		-- Older files can hold a track twice; one added again meanwhile is left alone.
		write({ Twice = { track("a"), track("b"), track("a"), track("c") } })
		playlists.remove_something("Twice", "u-a")
		check(order("Twice") == "b c", "Did not remove both")
		local name, index = playlists.undo_remove()
		check(order("Twice") == "a b a c" and name == "Twice" and index == 1, "Did not restore both: " .. order("Twice"))
		playlists.remove_something("Twice", "u-b")
		playlists.add_track("Twice", { url = "u-b", title = "Again" })
		name, index = playlists.undo_remove()
		check(order("Twice") == "a a c b" and index == 4, "Undo added a track twice: " .. order("Twice"))
		playlists.remove_something("Twice", "u-c")
		write({})
		check(playlists.undo_remove() == "Twice" and order("Twice") == "c", "Lost a track whose playlist is gone")

		vim.ui.select, vim.ui.input = select_ui, input_ui
		hub.close()
		vim.fn.delete(path)
	end

	-- Long tracks continue where they were left.
	do
		local positions, session = require("yt-player.positions"), require("yt-player.session")
		local path = vim.fn.stdpath("data") .. "/yt-player-positions.json"
		local function place(id) return (utils.read_json_file(path, {})[id] or {}).position end
		local function video(id) return "https://www.youtube.com/watch?v=" .. id end
		local function property(name, data) event({ event = "property-change", name = name, data = data }) end
		local mix, talk = video("mmmmmmmmmmm"), video("ttttttttttt")
		local id, deferred = 300, nil
		local function queue(url)
			property("playlist", { { filename = url, id = id, current = true } })
			property("playlist-pos", 0)
		end
		-- mpv opens a track; `late` holds what it reports only after that.
		local function open(url, duration, late)
			id = id + 1
			sent, notes, deferred = {}, {}, nil
			if not late then queue(url) end
			event({ event = "start-file", playlist_entry_id = id })
			event({ event = "file-loaded" })
			property("duration", duration)
			if late then late() end
		end
		local function stop(reason) event({ event = "end-file", reason = reason or "stop", playlist_entry_id = id }) end
		local function starts()
			return vim.tbl_filter(function(command)
				return command[2] == "file-local-options/start" or command[1] == "seek"
			end, sent)
		end
		local radio, defer_fn = state.current.radio_enabled, vim.defer_fn
		vim.defer_fn = function(callback, delay) deferred = { callback = callback, delay = delay } end
		state.current.radio_enabled = false
		mpv.load_url(mix)
		state.set_connected(true)

		open(mix, 7200)
		property("time-pos", 0.1)
		check(#starts() == 0 and not deferred, "A new track did not start at the beginning")
		property("time-pos", 4230.7)
		stop()
		check(place("mmmmmmmmmmm") == 4230, "The place in a long track was not kept: " .. vim.inspect(utils.read_json_file(path, {})))

		-- Any link to the video leads there. mpv starts at that point by itself.
		open("https://youtu.be/mmmmmmmmmmm", 7200)
		check(vim.deep_equal(starts(), { { "set_property", "file-local-options/start", "4230" } }), "Did not continue: " .. vim.inspect(sent))
		check(not deferred, "Announced before it plays")
		property("time-pos", 4230.1)
		property("time-pos", 4231)
		-- The track's title is announced up to 550 ms after loading. Don't get lost before it.
		check(#starts() == 1 and #notes == 0 and deferred and deferred.delay > 600, "The title replaces the message about continuing")
		local announce = deferred.callback
		deferred = nil
		property("time-pos", 4231.5)
		announce()
		check(not deferred and #notes == 1 and notes[1]:find("Continuing at 1:10:30", 1, true), "Continuing was not announced once: " .. vim.inspect(notes))
		stop()
		announce()
		check(#notes == 1, "Announced a track that is over")
		-- ... or is told to, if it was faster than this Neovim.
		open(mix, 7200)
		property("time-pos", 0.2)
		property("time-pos", 0.3)
		check(#starts() == 2 and vim.deep_equal(starts()[2], { "seek", 4231, "absolute" }), "Did not seek once: " .. vim.inspect(starts()))
		stop()
		check(place("mmmmmmmmmmm") == 4231, "Leaving at once lost the place")
		open(mix, 7200, function() queue(mix) end)
		check(#starts() == 0, "Set the start of a track that is already open")
		property("time-pos", 0.2)
		check(#starts() == 1 and starts()[1][1] == "seek", "A track mpv reported late did not continue")
		stop()
		-- The length can arrive after the first position.
		open(mix, nil)
		property("time-pos", 0.2)
		check(#starts() == 1, "Sought before knowing the length")
		property("duration", 7200)
		property("time-pos", 0.4)
		check(#starts() == 2, "Forgot to seek once the length was known")
		stop()
		-- What mpv still reports about the track before says nothing about this one.
		id = id + 1
		sent, deferred = {}, nil
		queue(mix)
		event({ event = "start-file", playlist_entry_id = id })
		property("time-pos", 6000)
		check(#starts() == 1 and not deferred, "Mistook the last track's position for this one's")
		event({ event = "file-loaded" })
		property("duration", 7200)
		stop()
		check(place("mmmmmmmmmmm") == 4231, "Saved the last track's position for this one")
		-- A live stream can't go back there.
		open(mix, 11)
		property("time-pos", 8)
		check(#starts() == 1 and not deferred, "Tried to continue a live stream")
		stop()
		check(place("mmmmmmmmmmm") == 4231, "A live stream changed the place")

		-- Links to a moment say themselves where to start.
		for _, link in ipairs({ mix .. "&t=60s", "https://youtu.be/mmmmmmmmmmm?t=60", mix .. "#t=60", mix .. "&start=60" }) do
			check(positions.get(link) == nil, "Ignored the moment in " .. link)
		end
		check(positions.get(mix .. "&list=PLx") == 4231, "Another parameter hid the place")

		-- Playing something else here resets what is shown before mpv reports the end.
		open(mix, 7200)
		property("time-pos", 5000)
		mpv.load_url(talk)
		check(state.current.position == 0, "Test needs a reset position")
		property("playlist", { { filename = talk, id = id + 1, current = true } })
		stop()
		check(place("mmmmmmmmmmm") == 5000 and place("ttttttttttt") == nil, "The place went to the wrong track")

		-- Nothing to keep right after the start; nothing left at the end.
		open(mix, 7200)
		property("time-pos", 20)
		stop()
		check(place("mmmmmmmmmmm") == 5000, "Starting over for a moment lost the place")
		open(mix, 7200)
		property("time-pos", 3000)
		stop("eof")
		check(place("mmmmmmmmmmm") == 3000, "A dropped connection counts as finished")
		open(mix, 7200)
		property("time-pos", 7199)
		stop("eof")
		check(place("mmmmmmmmmmm") == nil, "A finished track would continue at its end")
		open(mix, 7200)
		check(#starts() == 0, "A finished track did not start over")
		stop()

		-- Only long tracks, by default from 20 minutes.
		open(talk, 1199)
		property("time-pos", 600)
		stop()
		check(place("ttttttttttt") == nil, "Kept the place in a short track")
		open(talk, 1200)
		property("time-pos", 600)
		stop()
		check(place("ttttttttttt") == 600, "Forgot the place in a 20 minute track")
		yt.config.remember_position = 30
		check(positions.get(talk) == nil, "Continued a track that is too short now")
		for _, off in ipairs({ false, 0 }) do
			yt.config.remember_position = off
			open(talk, 1200)
			property("time-pos", 700)
			stop()
			check(#starts() == 0 and place("ttttttttttt") == 600, "Turning it off has no effect")
		end
		yt.config.remember_position = true
		check(positions.get(talk) == 600, "true does not mean the default")
		yt.config.remember_position = 20

		-- `:YT resume` seeks itself.
		sent = {}
		mpv.load_with_seek(talk, "replace", 900)
		id = id + 1
		event({ request_id = last_request, error = "success", data = { playlist_entry_id = id } })
		queue(talk)
		event({ event = "start-file", playlist_entry_id = id })
		event({ event = "file-loaded" })
		property("duration", 1200)
		property("time-pos", 0.1)
		check(vim.deep_equal(starts(), { { "seek", 900, "absolute" } }), "Two places compete: " .. vim.inspect(starts()))
		stop()

		-- Saved along with the session, so a crash costs little. That includes a
		-- Neovim that connected in the middle of the track.
		property("playlist", { { filename = "before", id = 1 }, { filename = mix, id = 2, current = true, playing = true } })
		property("playlist-pos", 1)
		state.current.duration = 7200
		property("playlist", { { filename = "before", id = 1 }, { filename = mix, id = 2, current = true, playing = true } })
		check(#starts() == 1, "Connecting moved the playing track")
		stop()
		property("playlist", { { filename = mix, id = 2, current = true, playing = true } })
		property("time-pos", 2000)
		state.current.playlist_pos = 0
		session.watch()
		session._check()
		check(place("mmmmmmmmmmm") == 2000, "The place is only saved at the end")
		session.unwatch()
		property("time-pos", 2100)
		mpv._cleanup_ipc()
		check(place("mmmmmmmmmmm") == 2100, "Lost the place when mpv went away")
		mpv.ipc_connected = true
		property("time-pos", 2200)
		stop()
		check(place("mmmmmmmmmmm") == 2100, "Saved the place in a track that is gone")

		-- mpv versions without entry IDs.
		sent = {}
		property("playlist", { { filename = mix, current = true } })
		property("playlist-pos", 0)
		event({ event = "start-file" })
		event({ event = "file-loaded" })
		property("duration", 7200)
		property("time-pos", 0.1)
		check(vim.deep_equal(starts(), { { "seek", 2100, "absolute" } }), "Older mpv did not continue: " .. vim.inspect(starts()))
		event({ event = "end-file", reason = "stop" })

		-- The list doesn't grow for good; the oldest go first.
		local many = {}
		for index = 1, 205 do many["old" .. index] = { position = 100, duration = 7200, at = index } end
		utils.atomic_write_json(path, many)
		open(mix, 7200)
		property("time-pos", 2300)
		stop()
		check(vim.tbl_count(utils.read_json_file(path, {})) == 200 and place("mmmmmmmmmmm") == 2300 and place("old205") and not place("old6") and place("old7"),
			"Dropped the wrong places")
		vim.cmd("YT history clear")
		check(vim.fn.filereadable(path) == 0 and positions.get(mix) == nil, "Clearing the history kept the places")
		check(pcall(vim.cmd, "YT history clear"), "Clearing twice failed")
		os.remove(vim.fn.stdpath("data") .. "/yt-player-session.json")
		state.current.radio_enabled, vim.defer_fn = radio, defer_fn
		state.set_connected(false)
	end

	-- Even volume is a filter in mpv, so every Neovim sees and controls the same.
	do
		local jobstart = vim.fn.jobstart
		local command, finish
		local function fresh() -- what mpv supports is only looked up once
			package.loaded["yt-player.even_volume"] = nil
			command, finish, sent, notes = nil, nil, {}, {}
			vim.fn.jobstart = function(cmd, opts)
				check(not command, "Looked up mpv's filters twice")
				command = cmd
				finish = function(lines) opts.on_stdout(0, lines); opts.on_exit(0, 0) end
				return 77
			end
			return require("yt-player.even_volume")
		end
		local function filters(list) event({ event = "property-change", name = "af", data = list }) end
		state.set_connected(true)
		check(state.current.even_volume == false, "Even volume is on by default")

		fresh()
		vim.cmd("YT even_volume")
		check(command[1] == "mpv" and #sent == 0, "Sent a filter mpv may not have: " .. vim.inspect(sent))
		filters({}) -- mpv's current list, from before
		finish({ "  loudnorm   EBU R128 loudness normalization", "" })
		check(#sent == 1 and sent[1][1] == "af" and sent[1][2] == "add" and sent[1][3]:find("^@yt_player_volume:lavfi=%[loudnorm="), "Filter was not added: " .. vim.inspect(sent))
		check(state.current.even_volume and notes[#notes]:find("Even volume: ON", 1, true), "Turning it on is not shown")
		filters({ { name = "lavfi", label = "yt_player_volume", enabled = true } })
		check(state.current.even_volume, "Did not recognize its own filter")
		sent = {}
		vim.cmd("YT even_volume")
		check(vim.deep_equal(sent, { { "af", "remove", "@yt_player_volume" } }) and not state.current.even_volume, "Could not turn it off")
		vim.cmd("YT even_volume on")
		check(#sent == 2 and state.current.even_volume, "Could not turn it on again")

		-- Another Neovim, or the user's own filters.
		filters({ { name = "lavfi", label = "mine", enabled = true }, { name = "scaletempo2", enabled = true } })
		check(not state.current.even_volume, "Missed that another Neovim turned it off")
		filters({ { name = "lavfi", label = "yt_player_volume", enabled = true } })
		check(state.current.even_volume, "Missed that another Neovim turned it on")
		filters(nil)
		check(not state.current.even_volume, "No filters still count as on")

		-- mpv would accept a filter it doesn't have, and then play nothing.
		fresh()
		vim.cmd("YT even_volume on")
		finish({ "  dynaudnorm   Dynamic Audio Normalizer", "" })
		check(#sent == 0 and not state.current.even_volume and #notes == 1 and notes[1]:find("can't even out", 1, true), "Broke an mpv without the filter")
		-- Changed again before the lookup was done.
		fresh()
		vim.cmd("YT even_volume on")
		vim.cmd("YT even_volume off")
		finish({ "loudnorm" })
		check(vim.deep_equal(sent, { { "af", "remove", "@yt_player_volume" } }) and not state.current.even_volume, "An outdated request won: " .. vim.inspect(sent))

		vim.fn.jobstart = function() return -1 end
		package.loaded["yt-player.even_volume"] = nil
		vim.cmd("YT even_volume on")
		check(not state.current.even_volume and notes[#notes]:find("can't even out", 1, true), "Missing mpv was not reported")
		package.loaded["yt-player.even_volume"] = nil
		vim.fn.jobstart = jobstart
		state.set_connected(false)
	end

	-- The next track is looked up early by a script inside mpv.
	do
		local uv = vim.uv or vim.loop
		local prefetch = require("yt-player.prefetch")
		local dir = vim.fn.stdpath("cache") .. "/nvim-yt-player/prefetch"
		local function write(name, text)
			local file = assert(io.open(dir .. "/" .. name, "w"))
			file:write(text)
			file:close()
		end
		local function read(name)
			local file = io.open(dir .. "/" .. name, "r")
			local content = file and file:read("*a")
			if file then file:close() end
			return content
		end
		local function mode(path) return bit.band(uv.fs_stat(path).mode, 511) end
		local function video(id) return "https://www.youtube.com/watch?v=" .. id end

		local script = prefetch.install()
		check(script == dir .. "/prefetch.lua" and mode(dir) == 448 and mode(dir .. "/yt-dlp") == 448, "Lookups are not private, or the helper can't run")
		write("result", "old")
		write("arguments", "old")
		write("yt-dlp", "outdated")
		check(prefetch.install() == script and not read("result") and not read("arguments") and read("yt-dlp") ~= "outdated",
			"An earlier mpv's files are still in use")

		-- What mpv runs instead of yt-dlp.
		local bin = vim.fn.tempname()
		vim.fn.mkdir(bin, "p")
		vim.fn.writefile({ "#!/bin/sh", 'printf "ran:"; printf "[%s]" "$@"; exit 3' }, bin .. "/yt-dlp")
		uv.fs_chmod(bin .. "/yt-dlp", 448)
		local function helper(url)
			local output = vim.fn.system({ "env", "PATH=" .. bin .. ":" .. vim.env.PATH, dir .. "/yt-dlp", "-J", "--format", "best audio", "--", url })
			return output, vim.v.shell_error
		end
		local output, code = helper(video("a"))
		check(output == "ran:[-J][--format][best audio][--][" .. video("a") .. "]" and code == 3, "The helper hides yt-dlp: " .. output)
		check(read("arguments") == "-J\n--format\nbest audio\n--\n" .. video("a") .. "\n", "Did not note mpv's options")
		write("result", video("b") .. '\n{"title":\n"B"}\n')
		output, code = helper(video("b"))
		check(output == '{"title":\n"B"}\n' and code == 0, "The helper lost the result: " .. output)
		check(helper(video("a")):find("ran:", 1, true) and helper(video("bb")):find("ran:", 1, true), "Used the result of another track")
		os.remove(dir .. "/result")
		os.remove(dir .. "/arguments")

		-- Stand-in for mpv's side of the script.
		local mp, now
		local function start(options, files)
			now = 1000
			mp = { props = { ["options/script-opts"] = options or {}, ["loop-playlist"] = "no", ["playlist-pos"] = 0 }, ran = {}, jobs = {}, hooks = {}, events = {}, timers = {} }
			local function get(name, default)
				local value = mp.props[name]
				if value == nil then return default end
				return value
			end
			mp.api = {
				get_property_native = get, get_property_number = get, get_property = get,
				find_config_file = function(name) return (files or {})[name] end,
				commandv = function(...) table.insert(mp.ran, table.concat({ ... }, " ")) end,
				command_native_async = function(command, callback)
					table.insert(mp.jobs, { args = command.args, done = callback, command = command })
					return #mp.jobs
				end,
				abort_async_command = function(job) mp.jobs[job].aborted = true end,
				add_periodic_timer = function(seconds, callback)
					local timer = { seconds = seconds, tick = callback, on = true }
					function timer:kill() self.on = false end
					function timer:resume() self.on = true end
					table.insert(mp.timers, timer)
					return timer
				end,
				add_hook = function(name, priority, callback)
					check(priority < 10, "Runs after mpv's own hook")
					mp.hooks[name] = callback
				end,
				register_event = function(name, callback) mp.events[name] = callback end,
			}
			local chunk = assert(loadfile(script))
			setfenv(chunk, setmetatable({
				require = function() return mp.api end,
				os = setmetatable({ time = function() return now end }, { __index = os }),
			}, { __index = _G }))
			chunk()
		end
		local function queue(...)
			local urls = { ... }
			for index = 0, 9 do mp.props["playlist/" .. index .. "/filename"] = urls[index + 1] end
			mp.props["playlist-count"] = #urls
		end
		local function wait(seconds)
			for _ = 1, seconds do
				now = now + 1
				for _, timer in ipairs(mp.timers) do if timer.on and timer.seconds == 1 then timer.tick() end end
			end
		end
		local function load(url)
			local hook = { held = false, released = 0 }
			function hook:defer() self.held = true end
			function hook:cont() self.released = self.released + 1 end
			mp.props["stream-open-filename"], mp.props["time-pos"] = url, nil
			mp.hooks.on_load(hook)
			return hook
		end
		local function plays() mp.props["time-pos"], mp.props["audio-params/samplerate"] = 0, 48000; mp.events["playback-restart"]() end
		local function finish(job, text, status) job.done(true, { status = status or 0, stdout = text or "{}" }) end

		-- A yt-dlp chosen in mpv's configuration stays in charge.
		local conf = vim.fn.tempname()
		for _, case in ipairs({
			{ { ["ytdl_hook-ytdl_path"] = "/my/yt-dlp" } }, { {}, { ["yt-dlp"] = "/my/yt-dlp" } }, { {}, { ["script-opts/ytdl_hook.conf"] = conf } },
		}) do
			vim.fn.writefile({ "exclude=x", "ytdl_path = /my/yt-dlp" }, conf)
			start(case[1], case[2])
			check(#mp.ran == 0 and #mp.timers == 0 and not mp.hooks.on_load, "Replaced the user's own yt-dlp")
		end
		vim.fn.writefile({ "# ytdl_path=", "ytdl_path=", "exclude=x" }, conf)
		start({ other = "1" }, { ["script-opts/ytdl_hook.conf"] = conf })
		check(vim.deep_equal(mp.ran, { "change-list script-opts append ytdl_hook-ytdl_path=" .. dir .. "/yt-dlp:yt-dlp" }), "mpv doesn't use the helper: " .. vim.inspect(mp.ran))

		-- Once the queue has settled, and only while something plays.
		local a, b, c = video("a"), video("b"), video("c")
		queue(a, b, c)
		plays()
		wait(10)
		check(#mp.jobs == 0, "Looked up without knowing mpv's options")
		write("arguments", "-J\n--format\nbest audio\n--\n" .. a .. "\n")
		load(a)
		wait(20)
		check(#mp.jobs == 0, "Competes with a track that is loading")
		plays()
		mp.props.pause = true
		wait(10)
		check(#mp.jobs == 0, "Looked up while paused")
		mp.props.pause = false
		wait(1)
		check(#mp.jobs == 1 and vim.deep_equal(mp.jobs[1].args, { "yt-dlp", "-J", "--format", "best audio", "--", b }), "Wrong lookup: " .. vim.inspect(mp.jobs))
		check(mp.jobs[1].command.playback_only == false, "The lookup ends with the current track")
		wait(20)
		check(#mp.jobs == 1, "Looked the same track up twice")
		queue(a, c, b)
		wait(1)
		check(mp.jobs[1].aborted, "Kept looking for a track that isn't next any more")
		finish(mp.jobs[1], "{late}")
		wait(3)
		check(#mp.jobs == 1, "Did not wait for the queue to settle")
		wait(2)
		check(#mp.jobs == 2 and mp.jobs[2].args[6] == c, "Did not look up the new next track")
		finish(mp.jobs[2], '{"c":1}')
		wait(20)
		check(#mp.jobs == 2 and read("result") == c .. '\n{"c":1}', "Did not keep the result")
		check(load(c).held == false and read("result"), "Threw a fresh result away")
		plays()

		-- Due before the lookup is done: wait for it, unless the user moves on.
		mp.props["playlist-pos"] = 1
		wait(6)
		check(#mp.jobs == 3 and mp.jobs[3].args[6] == b, "Did not look ahead again")
		local hook = load(b)
		check(hook.held and hook.released == 0, "Started a second lookup for the same track")
		finish(mp.jobs[3])
		check(hook.released == 1 and read("result"):find(b, 1, true), "mpv keeps waiting for a finished lookup")
		plays()
		mp.props["playlist-pos"] = 0
		wait(6)
		hook = load(c)
		local patience = mp.timers[1]
		check(hook.held and patience.on and patience.seconds <= 0.2, "Doesn't notice the user moving on")
		patience.tick()
		check(hook.released == 0, "Did not wait")
		mp.props["playback-abort"] = true
		patience.tick()
		check(hook.released == 1 and not patience.on, "mpv is stuck until the lookup ends")
		finish(mp.jobs[4])
		check(hook.released == 1, "Continued twice")
		mp.props["playback-abort"] = false
		check(load(a).held == false, "Held up a track that isn't being looked up")

		-- Only the lookup of the very track counts.
		start()
		queue(a, b, c)
		plays()
		wait(6)
		check(load(c).held == false, "Waited for the lookup of another track")
		plays()
		queue(a, c, b)
		wait(6)
		hook = load(c)
		finish(mp.jobs[1])
		check(#mp.jobs == 2 and hook.held and hook.released == 0, "Went on after the lookup of another track")
		finish(mp.jobs[2])
		check(hook.released == 1, "Did not go on after the right lookup")

		-- Failures are mpv's to report. Don't repeat them all the time.
		for _, bad in ipairs({ { "", 1 }, { "null", 0 }, { "{}", 1 } }) do
			start()
			queue(a, b)
			plays()
			wait(6)
			os.remove(dir .. "/result")
			hook = load(b)
			finish(mp.jobs[1], bad[1], bad[2])
			check(hook.released == 1 and not read("result"), "Kept a failed lookup: " .. bad[1])
			plays()
			wait(60)
			check(#mp.jobs == 1, "Keeps repeating a failed lookup")
		end

		-- Links expire. Replace an old one shortly before it is needed.
		start()
		queue(a, b)
		plays()
		mp.props["playtime-remaining"] = 5000
		wait(6)
		finish(mp.jobs[1])
		wait(3500)
		check(load(b) and read("result"), "Threw away a link that still works")
		plays()
		wait(200)
		check(#mp.jobs == 1, "Refreshed a link nobody needs yet")
		mp.props["playtime-remaining"] = 100
		wait(1)
		check(#mp.jobs == 2, "Did not refresh an old link before the end")
		finish(mp.jobs[2], "", 1)
		wait(60)
		check(#mp.jobs == 2 and not read("result"), "Kept an old link, or keeps trying")
		start()
		queue(a, b)
		plays()
		wait(6)
		finish(mp.jobs[1])
		now = now + 3600
		check(not load(b).held and not read("result"), "Played an outdated link")

		-- The link stopped working, as after changing networks: look again, once.
		local again = "playlist-play-index current"
		local function broken(event, playing, current)
			start()
			queue(a, b)
			plays()
			wait(6)
			finish(mp.jobs[1])
			load(b)
			mp.props["playlist-playing-pos"], mp.props["playlist-current-pos"] = playing, current
			mp.props["audio-params/samplerate"] = nil
			mp.events["playback-restart"]() -- mpv says so even though nothing plays
			mp.ran = {}
			mp.hooks[event]()
			return vim.deep_equal(mp.ran, { again }) and not read("result")
		end
		check(broken("on_load_fail", 1, 1), "Gave up on a track whose link stopped working")
		load(b)
		mp.hooks.on_load_fail()
		check(#mp.ran == 1, "Loads a broken track forever")
		check(broken("on_unload", 1, 1), "Gave up on a track whose stream could not be opened")
		check(not broken("on_unload", 1, 2) and #mp.ran == 0, "Went back to a track the user skipped")
		check(not broken("on_unload", -1, 0) and #mp.ran == 0, "Went back to a track the user removed")
		check(not broken("on_unload") and #mp.ran == 0, "Confused by an mpv without these properties")
		load(b)
		plays()
		mp.props["playlist-playing-pos"], mp.props["playlist-current-pos"] = 1, 1
		mp.hooks.on_unload()
		check(#mp.ran == 0, "Repeated a track that has played")

		-- Which track is next, and whether mpv needs yt-dlp for it.
		for _, case in ipairs({
			{ { a, "ytdl://ytsearch1:some song" }, "ytsearch1:some song" }, { { a, "https://youtu.be/b" }, "https://youtu.be/b" },
			{ { a, "https://music.youtube.com/watch?v=b" }, "https://music.youtube.com/watch?v=b" },
			{ { a, "/music/song.mp3" } }, { { a, "https://example.com/youtube.com/x.mp3" } }, { { a } }, { { b }, b, "inf" }, { { "ytdl://" .. b, a }, b, "inf", 1 },
		}) do
			start()
			queue(unpack(case[1]))
			mp.props["loop-playlist"], mp.props["playlist-pos"] = case[3] or "no", case[4] or 0
			plays()
			wait(10)
			check((mp.jobs[1] or { args = {} }).args[6] == case[2], "Wrong next track for " .. vim.inspect(case))
		end
		start()
		queue(a, b)
		mp.props["playlist-pos"] = -1
		plays()
		wait(10)
		check(#mp.jobs == 0, "Looked up a track for an empty player")

		write("result", "x")
		mp.events.shutdown()
		check(not read("result") and not read("arguments"), "Left links behind")

		-- mpv loads the script unless it is turned off.
		local jobstart, executable, connect = vim.fn.jobstart, vim.fn.executable, mpv._connect_ipc_with_retry
		local jobstop, args = vim.fn.jobstop
		vim.fn.jobstart = function(command) args = command; return 9010 end
		vim.fn.executable = function() return 1 end
		vim.fn.jobstop = function() end
		mpv._connect_ipc_with_retry = function() end
		local job, external, pipe, connected = mpv.mpv_job_id, mpv.is_external_client, mpv.ipc_pipe, mpv.ipc_connected
		local is_running = mpv.is_running
		mpv.is_running = function() return mpv.mpv_job_id ~= nil end
		for _, enabled in ipairs({ true, false }) do
			mpv.mpv_job_id, mpv.is_external_client, mpv.ipc_pipe, mpv.ipc_connected = nil, false, nil, false
			yt.config.prefetch = enabled
			check(mpv.start(), "Test needs mpv to start")
			check(vim.tbl_contains(args, "--script=" .. script) == enabled, "prefetch = " .. tostring(enabled) .. " is ignored")
		end
		check(yt.config.prefetch == false, "Test needs prefetching off")
		yt.config.prefetch = true
		write("result", "x")
		mpv.shutdown()
		check(not read("result"), "Stopping mpv left links behind")
		mpv.shutting_down, mpv.is_running = false, is_running
		mpv.mpv_job_id, mpv.is_external_client, mpv.ipc_pipe, mpv.ipc_connected = job, external, pipe, connected
		vim.fn.jobstart, vim.fn.executable, vim.fn.jobstop, mpv._connect_ipc_with_retry = jobstart, executable, jobstop, connect
		vim.fn.delete(bin, "rf")
		os.remove(conf)
	end

	-- A track's channel comes with search results, from mpv, or from yt-dlp.
	do
		local search, ytdlp = require("yt-player.search"), require("yt-player.ytdlp")
		local run, jobstart, executable = ytdlp.run, vim.fn.jobstart, vim.fn.executable
		local source, first, last, lines, failure, asked
		vim.fn.executable = function() return 1 end
		ytdlp.run = function(args, on_line, done)
			source, first, last = args[#args], nil, nil
			for index, arg in ipairs(args) do
				if arg == "--playlist-start" then first = args[index + 1] elseif arg == "--playlist-end" then last = args[index + 1] end
			end
			for _, line in ipairs(lines or {}) do on_line(line) end
			done(failure)
		end
		local reply
		vim.fn.jobstart = function(command, opts)
			asked = command
			opts.on_stdout(0, reply)
			opts.on_exit(0, reply and 0 or 1)
			return 78
		end
		local function find(item)
			local found
			asked = nil
			search.find_channel(item, function(channel) found = channel or false end)
			return found
		end
		local home = "https://www.youtube.com/channel/UCsearch"
		lines = { '{"url":"https://youtu.be/sssssssssss","title":"T","channel":"Search","channel_url":"' .. home .. '"}' }
		local result
		search.search("q", 1, 0, function(items) result = items[1] end)
		check(result.channel_url == home, "Search results lost their channel")
		check(vim.deep_equal(find(result), { name = "Search", url = home }) and not asked, "Looked up a channel that came with the result")
		state.current.channel_map = {}
		state.remember(result)
		check(vim.deep_equal(find({ filename = result.url }), { name = "Search", url = home }) and not asked, "Forgot the channel of a queued result")

		reply = { "https://www.youtube.com/channel/UClookup Some Artist - Topic", "" }
		local plain = { filename = "https://www.youtube.com/watch?v=lllllllllll" }
		check(vim.deep_equal(find(plain), { name = "Some Artist - Topic", url = "https://www.youtube.com/channel/UClookup" }), "Did not find the channel")
		check(asked[#asked] == plain.filename and vim.tbl_contains(asked, "--ignore-config"), "Wrong lookup: " .. vim.inspect(asked))
		check(find(plain) and not asked, "Looked the same channel up twice")
		reply = { "NA NA", "" }
		check(find({ url = "https://youtu.be/nnnnnnnnnnn" }) == false, "Invented a channel")
		reply = nil
		check(find({ url = "https://youtu.be/nnnnnnnnnnn" }) == false, "A failed lookup went unnoticed")
		check(find({ url = "/music/song.mp3" }) == false and not asked, "Looked up a local file")

		-- mpv's tags name the channel of what is playing.
		state.set_connected(true)
		local url = "https://www.youtube.com/watch?v=ppppppppppp"
		event({ event = "property-change", name = "playlist", data = { { filename = url, id = 1, current = true } } })
		event({ event = "property-change", name = "playlist-pos", data = 0 })
		event({ event = "property-change", name = "metadata", data = { uploader = "Player", channel_url = home } })
		check(vim.deep_equal(find({ filename = url }), { name = "Player", url = home }) and not asked, "Ignored the channel mpv knows")
		event({ event = "property-change", name = "metadata", data = { title = "x" } })
		check(vim.deep_equal(find({ filename = url }), { name = "Player", url = home }), "Tags without a channel erased it")
		state.set_connected(false)

		-- Topic channels list nothing themselves.
		lines = { '{"url":"1","title":"One"}', '{"url":"2","title":"Two","channel":"Guest","channel_url":"g"}' }
		local videos, err
		search.channel_videos({ name = "Search", url = home }, 10, 20, function(items, message) videos, err = items, message end)
		check(source == home .. "/videos" and first == "21" and last == "30" and not err, "Listed the wrong videos: " .. source)
		check(videos[1].channel == "Search" and videos[1].channel_url == home and videos[2].channel == "Guest" and videos[2].channel_url == "g",
			"Videos don't say whose they are: " .. vim.inspect(videos))
		lines = {}
		search.channel_videos({ name = "Artist - Topic", url = home }, 10, 0, function() end)
		check(source == 'ytsearchall:"Artist - Topic"', "Topic channel would be empty: " .. source)
		failure = "offline"
		search.channel_videos({ url = home }, 10, 0, function(_, message) err = message end)
		check(source == home .. "/videos" and err == "offline", "Lost the error, or needs a name")
		ytdlp.run, vim.fn.jobstart, vim.fn.executable = run, jobstart, executable

		-- `:YT channel` is about the current track.
		local hub, shown = require("yt-player.ui.hub"), nil
		local show_channel, is_running = hub.show_channel, mpv.is_running
		hub.show_channel = function(item) shown = item end
		mpv.is_running = function() return true end
		notes = {}
		state.current.playlist, state.current.playlist_pos = { { filename = "a" }, { filename = "b" } }, 1
		vim.cmd("YT channel")
		check(shown and shown.filename == "b", ":YT channel shows the wrong track's channel")
		shown, state.current.playlist, state.current.playlist_pos = nil, {}, -1
		vim.cmd("YT channel")
		check(not shown and notes[#notes]:find("Nothing is playing", 1, true), ":YT channel without a track is silent")
		hub.show_channel, mpv.is_running = show_channel, is_running
	end

	-- The Hub redraws several times a second. It must not read files again unless
	-- they changed, even with a queue full of tracks that have no title yet.
	do
		local playlists, history = require("yt-player.playlists"), require("yt-player.history")
		local hub, ytdlp = require("yt-player.ui.hub"), require("yt-player.ytdlp")
		local path = vim.fn.stdpath("data") .. "/yt-player-playlists.json"
		local function id(prefix, index) return string.format("%s%08d", prefix, index) end
		local function url(video) return "https://www.youtube.com/watch?v=" .. video end
		local real_run, real_read, executable = ytdlp.run, utils.read_json_file, vim.fn.executable
		local reads, lookups = 0, 0
		ytdlp.run = function() lookups = lookups + 1 end -- lookups stay in flight
		vim.fn.executable = function() return 1 end
		utils.read_json_file = function(...)
			reads = reads + 1
			return real_read(...)
		end
		local cover_art = yt.config.ui.cover_art
		yt.config.ui.cover_art = false

		utils.atomic_write_json(path, { Saved = { { title = "Saved", url = url(id("sav", 1)) } } })
		state.current.playlist, state.current.playlist_pos = {}, 0
		for index = 1, 100 do state.current.playlist[index] = { filename = url(id("new", index)) } end
		for tab = 1, 5 do
			hub.open(tab)
			hub.update_timer:stop()
			vim.cmd("stopinsert")
			hub.refresh()
			reads = 0
			for _ = 1, 5 do hub.refresh() end
			check(reads == 0, string.format("Tab %d read files %d times in 5 redraws", tab, reads))
		end
		check(lookups > 0 and lookups <= 3, "Title lookups were not bounded: " .. lookups)
		hub.close()

		-- Saved titles are found through any link to the video, and a file changed
		-- by another Neovim is noticed.
		check(utils.resolve_title({ filename = "https://youtu.be/" .. id("sav", 1) }) == "Saved", "Did not find a title in playlists")
		check(utils.known_title({ filename = url(id("ext", 1)) }) == nil, "Invented a title")
		utils.atomic_write_json(path, { Saved = { { title = "Added elsewhere", url = url(id("ext", 1)) } } })
		check(utils.known_title({ filename = url(id("ext", 1)) }) == "Added elsewhere", "Missed a change made by another Neovim")
		history.add({ title = "Just played", url = url(id("his", 1)) })
		check(utils.known_title({ filename = "https://youtu.be/" .. id("his", 1) }) == "Just played", "Missed a new history title")
		check(history.get()[1].title == "Just played", "History is stale after playing a track")

		-- Unsaved edits must never show up as if they had been saved.
		local write = utils.atomic_write_json
		utils.atomic_write_json = function() return false end
		playlists.add_track("Saved", { title = "Lost", url = "lost" })
		playlists.add_tracks("Other", { { title = "Lost", url = "lost" } })
		playlists.remove_something("Saved")
		history.update_duration(url(id("his", 1)), 50)
		utils.atomic_write_json = write
		local lists = playlists.get_all()
		check(#lists.Saved == 1 and lists.Other == nil and history.get()[1].duration == 0, "A failed save changed the loaded data")
		vim.fn.delete(path)
		check(next(playlists.get_all()) == nil, "Deleted playlists are still listed")

		yt.config.ui.cover_art = cover_art
		ytdlp.run, utils.read_json_file, vim.fn.executable = real_run, real_read, executable
		state.current.playlist = {}
	end

	-- An outdated cached SponsorBlock script is replaced with one that compiles.
	do
		local path = vim.fn.stdpath("cache") .. "/yt_sponsorblock.lua"
		local f = assert(io.open(path, "w"))
		f:write("-- outdated copy")
		f:close()
		check(mpv._ensure_sponsorblock_script() == path, "SponsorBlock script path changed")
		local s = assert(io.open(path))
		local content = s:read("*a")
		s:close()
		check(content ~= "-- outdated copy", "Outdated SponsorBlock script was not replaced")
		check(loadstring(content) ~= nil, "SponsorBlock script does not compile")
	end

	-- Radio only queues recommendations for the track still playing.
	do
		local fetches = {}
		local real_fetch = radio.get_related_tracks
		local search = require("yt-player.search")
		local real_search, searches = search.search, {}
		search.search = function(query, count, offset, callback)
			local job = { query = query, callback = callback }
			function job:is_closing() return false end
			function job:kill() self.killed = true end
			table.insert(searches, job)
			return job
		end
		radio.get_related_tracks = function(video_id, limit, callback)
			table.insert(fetches, { id = video_id, limit = limit, callback = callback })
			return nil
		end
		local function play(id)
			state.current.playlist = { { filename = "https://www.youtube.com/watch?v=" .. id } }
			state.current.playlist_pos = 0
		end
		local related = { { title = "R", url = "https://www.youtube.com/watch?v=rrrrrrrrrrr", channel = "" } }
		state.current.radio_enabled, state.current.radio_fetching = true, false
		radio.failed_video_ids = {}

		play("aaaaaaaaaaa")
		radio.check_and_trigger()
		check(#fetches == 1 and fetches[1].id == "aaaaaaaaaaa", "Radio did not fetch for the last track")

		-- The user plays another track before the recommendations arrive.
		play("bbbbbbbbbbb")
		sent = {}
		fetches[1].callback(related, nil)
		check(#sent == 0, "Queued recommendations for a track that is no longer playing")
		check(#fetches == 2 and fetches[2].id == "bbbbbbbbbbb", "Radio did not refetch for the new track")

		fetches[2].callback(related, nil)
		check(#sent == 1 and sent[1][3] == "append-play", "Radio did not queue recommendations: " .. vim.inspect(sent))

		-- Turning radio off mid-fetch drops the late result.
		play("ddddddddddd")
		radio.check_and_trigger()
		radio.toggle()
		sent = {}
		fetches[3].callback(related, nil)
		check(#sent == 0, "Queued recommendations after radio was turned off")

		-- A failed request for an old track must not leave the new one without radio.
		local old_limit = yt.config.radio.limit
		yt.config.radio.limit = 2
		vim.cmd("YT radio on")
		state.update({ playlist = { { filename = "https://youtu.be/eeeeeeeeeee" } }, playlist_pos = 0 })
		fetches[4].callback({}, "failed")
		check(#fetches == 5 and fetches[5].id == "eeeeeeeeeee", "Stale failure stalled radio on the next track")

		-- Skip alternate links to the current track, history and repeats within a Mix.
		require("yt-player.history").add({ url = "https://youtu.be/hhhhhhhhhhh" })
		local mix = {}
		for _, id in ipairs({ "eeeeeeeeeee", "hhhhhhhhhhh", "iiiiiiiiiii", "iiiiiiiiiii", "jjjjjjjjjjj", "kkkkkkkkkkk" }) do
			table.insert(mix, { url = "https://www.youtube.com/watch?v=" .. id })
		end
		fetches[5].callback(vim.list_slice(mix, 1, fetches[5].limit), nil)
		check(
			#sent == 2 and sent[1][2] == mix[3].url and sent[2][2] == mix[5].url,
			"Radio did not queue two distinct new recommendations: " .. vim.inspect(sent)
		)
		check(#searches == 0, "A usable Mix or a stale request triggered search")

		-- A missing Mix can return just the playing video, even with playlist-start=2.
		local clip = { url = "https://youtu.be/Id6oS3L-D9A", title = "The Ten Commandments", channel = "Movieclips" }
		play("Id6oS3L-D9A")
		sent = {}
		radio.check_and_trigger()
		fetches[#fetches].callback({ clip }, nil)
		check(#searches == 1 and searches[1].query == clip.title .. " Movieclips", "Wrong fallback query")
		check(state.current.radio_fetching and radio.active_handle == searches[1], "Lost active search job")
		local other = { url = "https://youtu.be/ooooooooooo", channel = "Other" }
		local next_clip = { url = "https://youtu.be/nnnnnnnnnnn", title = "Next clip", channel = "Movieclips", duration = 77 }
		searches[1].callback({ clip, mix[2], other, next_clip, next_clip, mix[6] }, nil)
		check(#sent == 2 and sent[1][2] == next_clip.url and sent[2][2] == other.url,
			"Search ignored duplicate filtering, original channel or radio limit: " .. vim.inspect(sent))
		check(state.track_duration({ filename = next_clip.url }) == 77, "Radio lost the track's length")
		check(state.current.playlist_meta[next_clip.url] == next_clip.title and not state.current.radio_fetching,
			"Search did not finish queuing metadata")

		-- The Hub knows the title even if mpv is still loading and the Mix fails.
		yt.load(clip.url, clip)
		state.current.playlist = { { filename = clip.url } }
		sent = {}
		radio.check_and_trigger()
		fetches[#fetches].callback({}, "Mix unavailable")
		check(#searches == 2 and searches[2].query == clip.title .. " Movieclips", "Lost Hub title during load")
		searches[2].callback({ clip, mix[2] }, nil)
		local before = #fetches
		radio.check_and_trigger()
		check(#searches == 2 and #fetches == before and not state.current.radio_fetching,
			"Empty fallback did not respect cooldown")

		-- Expired failures for other tracks must not accumulate during long sessions.
		local clock, now = os.time, os.time()
		os.time = function() return now end
		for i = 1, 100 do
			play(string.format("%011d", i))
			radio.check_and_trigger()
			fetches[#fetches].callback({}, nil)
		end
		check(#fetches == before + 100, "Distinct failures blocked a new track")
		now = now + radio.cooldown_seconds - 1
		play("zzzzzzzzzzz")
		radio.check_and_trigger()
		fetches[#fetches].callback({}, nil)
		now = now + 1
		radio.check_and_trigger()
		check(#fetches == before + 101 and vim.tbl_count(radio.failed_video_ids) == 1
			and radio.failed_video_ids.zzzzzzzzzzz, "Cooldown pruning lost an active failure or retained expired IDs")
		play("00000000001")
		radio.check_and_trigger()
		check(#fetches == before + 102, "Expired cooldown blocked a retry")
		fetches[#fetches].callback({}, nil)
		os.time = clock

		play("fffffffffff")
		state.current.playlist[1].title = "Title only"
		radio.check_and_trigger()
		fetches[#fetches].callback({}, nil)
		check(#searches == 3 and searches[3].query == "Title only", "Empty Mix did not use the playlist title")
		play("ggggggggggg")
		searches[3].callback(related, nil)
		check(#sent == 0 and fetches[#fetches].id == "ggggggggggg", "Stale search queued for a different video")
		state.current.playlist[1].title = "Another title"
		fetches[#fetches].callback({ mix[2] }, nil)
		check(#searches == 4, "History-only Mix did not trigger search")
		vim.cmd("YT radio off")
		searches[4].callback(related, nil)
		check(searches[4].killed and #sent == 0 and not state.current.radio_fetching, "Search survived radio off")

		-- Radio on/off is one setting for every Neovim sharing the player.
		local function radio_event(value)
			event({ event = "property-change", name = "user-data/yt-player/radio", data = value })
		end
		shared, notes = {}, {}
		state.current.playlist = {}
		vim.cmd("YT radio on")
		check(#shared == 1 and shared[1].name == "radio" and shared[1].value == true, "Radio change was not shared")
		radio_event(true)
		check(#shared == 1 and #notes == 1, "Echo of our own change was handled as a new one")
		play("mmmmmmmmmmm")
		radio.check_and_trigger()
		check(state.current.radio_fetching, "Radio did not start fetching")
		radio_event(false)
		check(not state.current.radio_enabled and not state.current.radio_fetching, "Ignored radio off from another instance")
		check(#shared == 1, "Following another instance published the setting again")
		sent = {}
		fetches[#fetches].callback(related, nil)
		check(#sent == 0, "Queued tracks after another instance turned radio off")
		-- The first instance to connect publishes its own setting.
		radio_event(nil)
		check(#shared == 2 and shared[2].value == false, "Did not publish the initial radio setting")

		-- Only one instance fetches for a given track.
		local claim_path = vim.fn.stdpath("cache") .. "/nvim-yt-player/radio-claim.json"
		local function claim(pid, key, age)
			utils.atomic_write_json(claim_path, { pid = pid, key = key, time = os.time() - (age or 0) })
		end
		local function attempts(id)
			play(id)
			state.current.playlist[1].id = 7
			state.current.radio_enabled, state.current.radio_fetching = true, false
			radio.failed_video_ids = {}
			local count = #fetches
			radio.check_and_trigger()
			return #fetches - count
		end
		local other_pid = vim.fn.jobpid(vim.fn.jobstart({ "sleep", "30" }))
		claim(other_pid, "ppppppppppp:7")
		check(attempts("ppppppppppp") == 0 and not state.current.radio_fetching, "Fetched for a track another instance claimed")
		check(attempts("qqqqqqqqqqq") == 1, "A claim on one track blocked another")
		check(utils.read_json_file(claim_path, {}).pid == vim.fn.getpid(), "Fetching did not claim the track")
		radio.cancel()
		check(vim.fn.filereadable(claim_path) == 0, "Cancelled fetch kept its claim")
		claim(other_pid, "ppppppppppp:7", radio.cooldown_seconds)
		check(attempts("ppppppppppp") == 1, "An expired claim blocked radio")
		radio.cancel()
		claim(other_pid, "ppppppppppp:7")
		vim.fn.system({ "kill", tostring(other_pid) })
		vim.wait(1000, function() return (vim.uv or vim.loop).kill(other_pid, 0) ~= 0 end, 10)
		check(attempts("ppppppppppp") == 1, "A claim outlived the instance that made it")
		radio.cancel()

		state.current.radio_enabled = false
		search.search = real_search
		yt.config.radio.limit = old_limit
		radio.get_related_tracks = real_fetch
	end

	-- Player windows: no undo history, tabpage-aware, never orphaned.
	do
		local api = vim.api
		local hub = require("yt-player.ui.hub")
		local window = require("yt-player.ui.window")
		hub.open(1)
		check(vim.bo[hub.buf_id].undolevels == -1, "Hub buffer keeps undo history for every redraw")
		vim.cmd("tabnew")
		hub.toggle()
		check(window.is_visible(hub.win_id), "Toggling from another tabpage did not show the hub")
		local file = vim.fn.tempname()
		vim.fn.writefile({ "x" }, file)
		local hub_win = hub.win_id
		pcall(vim.cmd, "edit! " .. vim.fn.fnameescape(file))
		vim.wait(20, function()
			return not api.nvim_win_is_valid(hub_win)
		end)
		check(not api.nvim_win_is_valid(hub_win), "Hub float lingered after its buffer was replaced")
		vim.cmd("silent! %bwipeout! | silent! tabonly!")
	end

	-- Chapters of the current track.
	do
		local chapters = require("yt-player.chapters")
		local list = { { title = "Opening", time = 0 }, { title = "Second", time = 20 }, { title = "", time = 50 } }
		local now = (vim.uv or vim.loop).now
		local clock = 100000
		local loop = vim.uv or vim.loop
		loop.now = function() return clock end
		local function at(position, press)
			clock = clock + 5000 -- well after the last jump
			state.current.position = position
			sent, notes = {}, {}
			press()
			return sent[1] and sent[1][3] or nil
		end
		event({ event = "property-change", name = "chapter-list", data = list })
		check(chapters.current() == 1 or state.current.position > 20, "Chapters were not read from mpv")
		state.current.position = 21
		check(chapters.current() == 2 and chapters.label() == "2/3 Second", "Wrong chapter: " .. tostring(chapters.label()))
		state.current.position = 60
		check(chapters.title() == "Chapter 3", "Untitled chapter has no name")

		local function step(delta) return function() chapters.step(delta) end end
		check(at(21, step(1)) == 2 and vim.deep_equal(sent[1], { "set_property", "chapter", 2 }), "Next chapter is wrong")
		check(at(22, step(-1)) == 0, "Previous chapter is wrong")
		check(at(30, step(-1)) == 1, "Previous did not return to the start of the chapter first")
		check(at(2, step(-1)) == 0, "Previous on the first chapter did not restart it")
		-- mpv's own command would skip the rest of the queue's current track here.
		check(at(60, step(1)) == nil and notes[1]:find("last chapter", 1, true), "Next on the last chapter left the track")
		-- Quick presses arrive before mpv reports the new position.
		at(5, function() chapters.step(1); chapters.step(1); chapters.step(1) end)
		check(#sent == 2 and sent[2][3] == 2 and #notes == 1, "Quick presses counted from the old position: " .. vim.inspect(sent))
		at(55, function() chapters.step(-1); chapters.step(-1) end)
		check(#sent == 2 and sent[1][3] == 1 and sent[2][3] == 0, "Quick presses back are wrong: " .. vim.inspect(sent))

		local function run_command(args) return function() require("yt-player.commands").execute({ args = args }) end end
		check(at(5, run_command("chapter 3")) == 2 and at(5, run_command("chapter next")) == 1, ":YT chapter went to the wrong one")
		check(at(5, run_command("chapter 4")) == nil and notes[1]:find("1 to 3", 1, true), "A missing chapter was accepted")
		check(at(5, run_command("chapter 0")) == nil and at(5, run_command("chapter soon")) == nil and #notes == 1, "Bad chapter input was accepted")
		local select, options, choose = vim.ui.select, nil, nil
		vim.ui.select = function(items, _, callback) options, choose = items, callback end
		at(21, run_command("chapter"))
		check(#options == 3 and options[2]:find("▶ 0:20  Second", 1, true) and not options[1]:find("▶", 1, true), "Wrong chapter list: " .. vim.inspect(options))
		choose(options[3], 3)
		check(sent[1][3] == 2, "Chose the wrong chapter")
		sent = {}
		choose(nil, nil)
		event({ event = "property-change", name = "chapter-list", data = vim.deepcopy(list) })
		choose(options[3], 3)
		check(#sent == 0, "Jumped in a different track than the list was for")
		vim.ui.select = select

		local status = require("yt-player.status")
		local status_config = status.config
		status.setup({ enabled = true, format = "{title}: {chapter}" })
		state.current.connected, state.current.title, state.current.position = true, "Mix", 21
		check(status.get_statusline() == "Mix: Second", "Statusline lacks the chapter: " .. status.get_statusline())

		-- One chapter is the whole track; mpv sends none for the next one.
		event({ event = "property-change", name = "chapter-list", data = { { title = "All", time = 0 } } })
		check(#chapters.list() == 0 and not chapters.label(), "A single chapter was offered")
		event({ event = "property-change", name = "chapter-list" })
		check(at(5, step(1)) == nil and notes[1]:find("no chapters", 1, true), "A track without chapters did not say so")
		check(#state.current.chapters == 0 and status.get_statusline() == "Mix: ", "Chapters of the last track stayed")
		status.setup(status_config)
		state.current.title = nil
		loop.now = now
		sent, notes = {}, {}
	end

	-- The palette follows a theme change but leaves user overrides alone.
	do
		local api = vim.api
		api.nvim_set_hl(0, "YtPlayerArtist", { fg = 0x123456 })
		api.nvim_set_hl(0, "Normal", { bg = 0x000000 })
		api.nvim_exec_autocmds("ColorScheme", {})
		api.nvim_set_hl(0, "Normal", { bg = 0xffffff })
		local before = api.nvim_get_hl(0, { name = "YtPlayerAccent" }).fg
		api.nvim_exec_autocmds("ColorScheme", {})
		check(api.nvim_get_hl(0, { name = "YtPlayerAccent" }).fg ~= before, "Palette ignored the colorscheme change")
		check(api.nvim_get_hl(0, { name = "YtPlayerArtist" }).fg == 0x123456, "Theme refresh clobbered a user highlight")

		-- ui.theme overrides the guess from the background, also after a refresh.
		local theme = require("yt-player.ui.theme")
		local function accent() return api.nvim_get_hl(0, { name = "YtPlayerAccent" }).fg end
		local light, dark = 0x26795b, 0x8ee3b5
		theme.setup({ theme = "auto" })
		check(accent() == light, "Light background did not pick the light palette")
		theme.setup({ theme = "dark" })
		check(accent() == dark, 'theme = "dark" was ignored')
		api.nvim_exec_autocmds("ColorScheme", {})
		check(accent() == dark, 'theme = "dark" was lost on a colorscheme change')
		api.nvim_set_hl(0, "Normal", { bg = 0x000000 })
		theme.setup({ theme = "light" })
		check(accent() == light, 'theme = "light" was ignored')
		notes = {}
		theme.setup({ theme = "solarized" })
		check(accent() == dark and #notes == 1 and notes[1]:find("solarized", 1, true), "Unknown theme was accepted silently")
		theme.setup({})
		check(#notes == 1, "A missing theme was reported as unknown")

		-- The player shows Normal's background, never NormalFloat's. Without one,
		-- 'background' decides, and it must not outrank a real color.
		local original_background = vim.o.background
		for _, case in ipairs({
			{ normal = "#101010", float = "#ffffff", background = "light", expected = dark },
			{ normal = "#fafafa", float = "#000000", background = "dark", expected = light },
			{ normal = "NONE", float = "#ffffff", background = "dark", expected = dark },
			{ normal = "NONE", float = "#000000", background = "light", expected = light },
		}) do
			vim.o.background = case.background
			vim.cmd("highlight Normal guibg=" .. case.normal)
			vim.cmd("highlight NormalFloat guibg=" .. case.float)
			api.nvim_exec_autocmds("ColorScheme", {})
			check(accent() == case.expected, "Wrong automatic palette for " .. vim.inspect(case))
		end

		-- Once drawn, a focused player window has its own Normal. The palette must
		-- still follow the editor's, also through a link.
		vim.o.background = "dark"
		local float = require("yt-player.ui.window").open_float({ width = 20, height = 5 })
		vim.cmd("redraw!")
		api.nvim_set_hl(0, "Normal", { bg = 0xffffff })
		api.nvim_exec_autocmds("ColorScheme", {})
		check(accent() == light, "A focused player window hid the editor background")
		api.nvim_set_hl(0, "YtSpecError", { fg = 0x654321 })
		api.nvim_set_hl(0, "DiagnosticError", { link = "YtSpecError" })
		api.nvim_exec_autocmds("ColorScheme", {})
		check(api.nvim_get_hl(0, { name = "YtPlayerError" }).fg == 0x654321, "Ignored a linked theme color")
		api.nvim_win_close(float.win, true)
		vim.o.background = original_background
	end

	check(utils.format_speed(1.25) == "1.25x" and utils.format_speed(2) == "2x", "Speed formatting drops digits")
	check(
		not state.is_track_title("jNQXAC9IVRw")
			and not state.is_track_title("   ")
			and state.is_track_title("Me at the zoo"),
		"Raw video ID/blank title treated as a track title"
	)
	check(not utils.safe_truncate("a\0b\nc", 20):match("%c"), "Control character survived truncation")
	check(not utils.resolve_title({ title = "a\0b\27c", url = "u" }):match("%c"), "Control character survived title resolution")

	-- Seek time parsing rejects malformed or out-of-range fields.
	do
		sent, notes = {}, {}
		vim.cmd("YT seek 1:30")
		check(#sent == 1 and vim.deep_equal(sent[1], { "seek", 90, "absolute" }), "MM:SS seek parsed wrongly")
		vim.cmd("YT seek 1:02:03")
		check(#sent == 2 and vim.deep_equal(sent[2], { "seek", 3723, "absolute" }), "HH:MM:SS seek parsed wrongly")
		for _, bad in ipairs({ "1::30", ":30", "1:60", "1:2:60", "-5", "1:", "1.2.3" }) do
			local before = #sent
			vim.cmd("YT seek " .. bad)
			check(#sent == before, "Accepted invalid seek time: " .. bad)
		end
		check(notes[#notes]:find("Invalid seconds or MM:SS", 1, true) ~= nil, "Invalid seek did not notify")
	end

	-- Sleep timer: parses durations, fires once, and cancels cleanly.
	do
		local sleep = require("yt-player.sleep")
		local parse = {
			{ "30", 1800 },
			{ "45m", 2700 },
			{ "1h", 3600 },
			{ "1h30m", 5400 },
			{ "90s", 90 },
			{ "1.5m", 90 },
			{ "2h3m4s", 7384 },
		}
		for _, pair in ipairs(parse) do
			check(sleep.parse_duration(pair[1]) == pair[2], "Wrong duration for " .. pair[1])
		end
		for _, bad in ipairs({ "", "0", "abc", "30x", "1h30", "1.", "30s5", "1h 30m", "inf", "nan" }) do
			check(sleep.parse_duration(bad) == nil, "Accepted invalid duration: " .. bad)
		end
		check(sleep.remaining() == nil and sleep.status_text() == nil, "Timer reported state before starting")

		sent = {}
		check(sleep.start(0.15), "Could not start sleep timer")
		check(sleep.remaining() ~= nil and sleep.status_text():find("^SLEEP "), "Active timer has no status")
		check(vim.wait(1000, function() return #sent > 0 end, 10), "Sleep timer never fired")
		check(vim.deep_equal(sent[#sent], { "set_property", "pause", true }), "Sleep timer did not pause playback")
		check(sleep.remaining() == nil, "Timer state survived firing")
		local count = #sent
		vim.wait(200, function() return false end)
		check(#sent == count, "Sleep timer fired more than once")

		-- Cancelling prevents the pending pause.
		check(sleep.start(0.15), "Could not restart sleep timer")
		check(sleep.cancel() == true, "Cancel reported no active timer")
		check(sleep.cancel() == false, "Cancel reported a timer after it stopped")
		vim.wait(300, function() return false end)
		check(#sent == count and sleep.remaining() == nil, "Cancelled sleep timer still fired")

		-- The configured action selects stop instead of pause.
		local previous = yt.config.sleep.action
		yt.config.sleep.action = "stop"
		sleep.start(0.1)
		check(vim.wait(1000, function() return #sent > count end, 10), "Stop action timer never fired")
		check(vim.deep_equal(sent[#sent], { "stop" }), "Sleep timer did not honour sleep.action = stop")
		yt.config.sleep.action = previous
		sleep.stop()

		-- The timer is shared, so it survives the Neovim that set it.
		local function wall_ms()
			local seconds, micros = (vim.uv or vim.loop).gettimeofday()
			return seconds * 1000 + math.floor(micros / 1000)
		end
		local function sleep_event(value)
			event({ event = "property-change", name = "user-data/yt-player/sleep", data = value })
		end
		shared, notes = {}, {}
		sleep.start(600)
		local published = shared[1].value
		check(shared[1].name == "sleep" and published.action == "pause"
			and math.abs(published.deadline - wall_ms() - 600000) < 2000, "Timer was not shared: " .. vim.inspect(shared))
		local generation = sleep.generation
		sleep_event(published)
		check(sleep.generation == generation, "Echo of our own timer restarted it")
		sleep.cancel()
		check(#shared == 2 and shared[2].value == false, "Cancel was not shared")

		-- Another instance's timer runs here too, with the action chosen there.
		sent, shared, notes = {}, {}, {}
		sleep_event({ deadline = wall_ms() + 600000, action = "pause", pid = 1 })
		check(math.abs(sleep.remaining() - 600) <= 2 and #notes == 0, "Did not follow another instance's timer")
		sleep_event(false)
		check(sleep.remaining() == nil, "Timer survived being cancelled in another instance")
		sleep_event({ deadline = wall_ms() + 100, action = "stop", pid = 1 })
		check(vim.wait(1500, function() return #sent > 0 end, 10), "Another instance's timer never fired here")
		check(vim.deep_equal(sent, { { "stop" } }) and shared[#shared].value == false, "Shared timer fired wrongly")

		-- Whoever fires first clears the timer; an overdue one must not pause again.
		sent = {}
		sleep_event({ deadline = wall_ms() + 60, action = "pause", pid = 1 })
		-- Clear it only after our own timer has expired, as after a Ctrl-Z resume.
		check(vim.wait(1000, function() return sleep.timer and not sleep.timer:is_active() end, 5),
			"Overdue timer acted without checking for other instances")
		vim.wait(50, function() return false end) -- the message takes a moment to be read
		sleep_event(false)
		sleep_event({ deadline = wall_ms() - 5000, action = "pause", pid = 1 })
		vim.wait(400, function() return false end)
		check(#sent == 0 and sleep.remaining() == nil, "An already handled timer paused playback again")

		-- When the player goes away, keep our timer but drop a borrowed one.
		sleep_event({ deadline = wall_ms() + 600000, action = "pause", pid = 1 })
		sleep.on_disconnect()
		check(sleep.remaining() == nil, "Kept another instance's timer without its player")
		sleep.start(600)
		sleep.on_disconnect()
		shared = {}
		sleep_event(nil)
		check(sleep.remaining() ~= nil and #shared == 1 and shared[1].name == "sleep", "Own timer was not shared with a new player")
		sleep.stop()
	end

	-- Health check reports without throwing and names missing requirements.
	do
		local health = require("yt-player.health")
		local original_executable = vim.fn.executable
		vim.fn.executable = function(name)
			if name == "yt-dlp" then return 0 end
			return original_executable(name)
		end
		local messages = {}
		local real_health = vim.health
		vim.health = {
			start = function() end,
			ok = function(msg) messages[#messages + 1] = msg end,
			warn = function(msg) messages[#messages + 1] = msg end,
			error = function(msg) messages[#messages + 1] = msg end,
		}
		local ok_health, health_err = pcall(health.check)
		vim.health = real_health
		vim.fn.executable = original_executable
		check(ok_health, "Health check threw: " .. tostring(health_err))
		local text = table.concat(messages, "\n")
		check(text:find("yt-dlp is not installed", 1, true) ~= nil, "Health check missed a missing requirement")

		-- An outdated yt-dlp or a missing JavaScript runtime breaks YouTube playback.
		local real_system, header = vim.fn.system, ""
		vim.fn.executable = function() return 1 end
		vim.fn.system = function(command)
			return command[2] == "-v" and header or real_system({ "echo", "1.0" })
		end
		local function verbose(age_days, runtime, prefix)
			return "[debug] Command-line config: ['-v']\n[debug] yt-dlp version " .. (prefix or "stable@")
				.. os.date("%Y.%m.%d", os.time() - age_days * 86400) .. " from yt-dlp/yt-dlp (pip)\n"
				.. (runtime and "[debug] JS runtimes: " .. runtime .. "\n" or "") .. "Usage: yt-dlp [OPTIONS] URL\n"
		end
		local function report(output)
			header = output
			local warnings, oks = {}, {}
			vim.health = {
				start = function() end,
				ok = function(msg) table.insert(oks, msg) end,
				warn = function(msg) table.insert(warnings, msg) end,
				error = function() end,
			}
			health.check()
			vim.health = real_health
			return table.concat(warnings, "\n"), table.concat(oks, "\n")
		end
		local warnings, oks = report(verbose(5, "deno-2.9.9"))
		check(not warnings:find("yt%-dlp") and oks:find("JavaScript runtime: deno-2.9.9", 1, true), "Healthy yt-dlp was not reported: " .. warnings)
		warnings = report(verbose(200, "none"))
		check(warnings:find("yt%-dlp is %d+ days old") and warnings:find("no JavaScript runtime", 1, true), "Missed an outdated yt-dlp or missing runtime: " .. warnings)
		-- Builds without a channel name, from before yt-dlp used a runtime.
		warnings, oks = report(verbose(200, nil, ""))
		check(warnings:find("days old", 1, true) and not (warnings .. oks):find("JavaScript", 1, true), "Misjudged a yt-dlp without runtime support")
		warnings, oks = report("unexpected output")
		check(not (warnings .. oks):find("days old", 1, true) and not (warnings .. oks):find("JavaScript", 1, true), "Judged unknown yt-dlp output")
		vim.fn.system, vim.fn.executable = real_system, original_executable
	end

	vim.fn.delete(root, "rf")
	print(string.format("Core regression checks passed (%d assertions)", checks))
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
	io.stderr:write(err .. "\n")
	vim.cmd("cquit 1")
else
	vim.cmd("qa!")
end
