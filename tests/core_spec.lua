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
		mpv.mpv_job_id = nil
		yt.config.youtube.player_client = "android,tv_simply"
		check(mpv.start() and vim.tbl_contains(args, prefix .. "android,tv_simply"), "Lost configured playback clients")
		yt.config.youtube.player_client = ""
		mpv.mpv_job_id = nil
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

	-- Stub the transport for everything below.
	local sent = {}
	local last_request
	mpv.is_running = function()
		return true
	end
	mpv.ipc_connected = true
	mpv.send_command = function(command, request)
		if request then last_request = request end
		table.insert(sent, command)
		return true
	end

	local function event(msg)
		mpv._handle_ipc_message(vim.json.encode(msg))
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
		local next_clip = { url = "https://youtu.be/nnnnnnnnnnn", title = "Next clip", channel = "Movieclips" }
		searches[1].callback({ clip, mix[2], other, next_clip, next_clip, mix[6] }, nil)
		check(#sent == 2 and sent[1][2] == next_clip.url and sent[2][2] == other.url,
			"Search ignored duplicate filtering, original channel or radio limit: " .. vim.inspect(sent))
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

	-- The palette follows a theme change but leaves user overrides alone.
	do
		local api = vim.api
		api.nvim_set_hl(0, "YtPlayerArtist", { fg = 0x123456 })
		api.nvim_set_hl(0, "NormalFloat", { bg = 0xffffff })
		local before = api.nvim_get_hl(0, { name = "YtPlayerAccent" }).fg
		api.nvim_exec_autocmds("ColorScheme", {})
		check(api.nvim_get_hl(0, { name = "YtPlayerAccent" }).fg ~= before, "Palette ignored the colorscheme change")
		check(api.nvim_get_hl(0, { name = "YtPlayerArtist" }).fg == 0x123456, "Theme refresh clobbered a user highlight")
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
