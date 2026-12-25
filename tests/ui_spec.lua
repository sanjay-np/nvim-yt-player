-- Run from the project root:
-- nvim --headless -u NONE -i NONE -n -c 'set rtp+=.' -c 'lua dofile("tests/ui_spec.lua")'
-- Fixture data and IPC stubs keep these checks offline and out of user libraries.
local function run()
	local api = vim.api
	local theme = require("yt-player.ui.theme")
	local state = require("yt-player.state").current
	local hub = require("yt-player.ui.hub")
	local player = require("yt-player.player")
	local search = require("yt-player.search")
	local playlists = require("yt-player.playlists")
	local history = require("yt-player.history")
	local yt = require("yt-player")
	local commands, requests, loaded, queued, saved = {}, {}, {}, {}, {}
	local tracks, library = {}, {}
	for index = 1, 100 do
		tracks[index] = {
			title = string.format("夜に聴く音楽 · Track %03d — café / long title with extra detail", index),
			channel = "A very long channel name · 音楽 " .. index,
			url = "https://www.youtube.com/watch?v=fixture" .. index,
			filename = "https://www.youtube.com/watch?v=fixture" .. index,
			duration = index * 12, timestamp = os.time() - index * 3600,
		}
		library[string.format("Playlist %03d · お気に入り", index)] = vim.deepcopy(tracks)
	end
	playlists.get_all = function() return library end
	history.get = function() return tracks end
	history.add = function() end
	playlists.prompt_save = function(item) table.insert(saved, item) end
	yt.command = function(command) table.insert(commands, command); return true end
	require("yt-player.mpv").send_command = yt.command
	yt.load = function(url) table.insert(loaded, url) end
	yt.queue = function(item) table.insert(queued, item) end
	local up_next, queue_saves = {}, 0
	yt.play_next = function(items) table.insert(up_next, items); return #items end
	playlists.prompt_save_queue = function() queue_saves = queue_saves + 1 end
	search.search = function(query, count, offset, callback)
		table.insert(requests, { query = query, count = count, offset = offset, callback = callback })
	end
	vim.notify = function() end
	theme.setup({ nerd_fonts = false })
	state.title, state.artist = tracks[1].title, tracks[1].channel
	state.playing, state.duration, state.position = true, 300, 123
	state.playlist, state.playlist_pos = tracks, 0

	local checks = 0
	local function check(condition, message)
		checks = checks + 1
		assert(condition, message)
	end
	local function key(buffer, lhs)
		for _, map in ipairs(api.nvim_buf_get_keymap(buffer, "n")) do
			if map.lhs == lhs or map.lhs == lhs:gsub("<Space>", " ") then
				check(type(map.callback) == "function", "Missing callback: " .. lhs)
				map.callback()
				return
			end
		end
		error("Missing mapping: " .. lhs)
	end
	local function size(columns, lines)
		vim.o.columns, vim.o.lines = columns, lines
		api.nvim_exec_autocmds("VimResized", {})
	end
	local function check_repeat(buffer)
		local function press(file, queue, expected)
			state.loop_file, state.loop_playlist = file, queue
			local first = #commands + 1
			key(buffer, "R")
			check(vim.deep_equal(vim.list_slice(commands, first), expected), "Wrong repeat transition from " .. file .. "/" .. queue)
		end
		press("no", "no", { { "set_property", "loop-file", "inf" } })
		press("inf", "no", { { "set_property", "loop-file", "no" }, { "set_property", "loop-playlist", "inf" } })
		press("no", "inf", { { "set_property", "loop-playlist", "no" } })
		state.loop_file, state.loop_playlist = false, false
	end
	local function fits(win, buf, bounded)
		local width, height = api.nvim_win_get_width(win), api.nvim_win_get_height(win)
		local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
		for row, line in ipairs(lines) do
			check(vim.fn.strdisplaywidth(line) <= width, string.format("Row %d overflows %d columns: %s", row, width, line))
		end
		if bounded then check(#lines <= height, string.format("View overflows: %d rows in %d", #lines, height)) end
		return lines
	end
	-- The transport ends the view, except on Neovim 0.9: without window footers,
	-- the key hints follow it.
	local function transport_line(lines)
		return lines[#lines - (vim.fn.has("nvim-0.10") == 1 and 0 or 1)] or ""
	end
	local function selection_visible(column, index)
		local row = hub.item_rows[column][index]
		check(row ~= nil, "Selected item is outside viewport: " .. index)
		check(api.nvim_win_get_cursor(hub.win_id)[1] == row, "Cursor and selection disagree")
		check(hub.row_indices[column][row] == index, "Row maps to the wrong action")
	end

	-- Every populated view adapts and keeps the last item actionable.
	for _, dimensions in ipairs({ { 160, 48 }, { 120, 36 }, { 100, 28 }, { 80, 24 }, { 80, 21 }, { 60, 20 }, { 40, 18 }, { 40, 14 } }) do
		size(dimensions[1], dimensions[2])
		hub.open(1)
		hub.search_results = tracks
		for tab = 1, 5 do
			hub.open(tab)
			vim.cmd("stopinsert")
			api.nvim_set_current_win(hub.win_id)
			key(hub.buf_id, "G")
			fits(hub.win_id, hub.buf_id, true)
			selection_visible(1, 100)
			if dimensions[1] >= 60 and dimensions[2] >= 21 then
				local last_line = transport_line(api.nvim_buf_get_lines(hub.buf_id, 0, -1, false))
				check(last_line:find("[Space]", 1, true) ~= nil, "Transport disappeared on tab " .. tab)
			end
			if tab == 4 then
				key(hub.buf_id, "l")
				key(hub.buf_id, "G")
				fits(hub.win_id, hub.buf_id, true)
				selection_visible(2, 100)
				key(hub.buf_id, "h")
			end
		end
		hub.close()
		player.open_float()
		fits(player.float.win_id, player.float.buf_id, true)
		player.close_float()
	end

	-- Paused and disabled visualizers stay still, while playback remains visible.
	size(160, 48)
	hub.open(1)
	local visualizer = require("yt-player.ui.components.visualizer")
	for _ = 1, 4 do
		if visualizer.current_style == "none" then break end
		key(hub.buf_id, "v")
	end
	local stopped = api.nvim_buf_get_lines(hub.buf_id, 0, -1, false)
	check(table.concat(stopped):find("VISUALIZER OFF", 1, true) ~= nil, "Visualizer off state is missing")
	vim.wait(300, function() return false end)
	check(vim.deep_equal(stopped, api.nvim_buf_get_lines(hub.buf_id, 0, -1, false)), "Visualizer kept animating when disabled")
	key(hub.buf_id, "v")
	state.playing = false
	hub.refresh()
	local paused = api.nvim_buf_get_lines(hub.buf_id, 0, -1, false)
	check(table.concat(paused):find("PAUSED", 1, true) ~= nil, "Paused deck lost its status")
	vim.wait(300, function() return false end)
	check(vim.deep_equal(paused, api.nvim_buf_get_lines(hub.buf_id, 0, -1, false)), "Paused deck kept animating")
	state.playing = true
	hub.close()

	-- Playing an item, deleting it, and saving it use its data index after scrolling.
	size(120, 36)
	hub.open(1)
	hub.select(83)
	key(hub.buf_id, "<CR>")
	check(vim.deep_equal(commands[#commands], { "playlist-play-index", 82 }), "Deck played the wrong item")
	key(hub.buf_id, "dd")
	check(vim.deep_equal(commands[#commands], { "playlist-remove", 82 }), "Deck removed the wrong item")
	state.playlist = tracks
	key(hub.buf_id, "s")
	check(saved[#saved].url == tracks[83].url, "Saved the wrong queue track")
	key(hub.buf_id, "p")
	check(vim.deep_equal(commands[#commands], { "cycle", "pause" }), "p must toggle playback")
	hub.open(3)
	hub.select(50)
	key(hub.buf_id, "J")
	check(vim.deep_equal(commands[#commands], { "playlist-move", 49, 51 }), "Move down has wrong mpv indices")
	check(hub.selection[3] == 51, "Moved track lost selection")
	key(hub.buf_id, "K")
	check(vim.deep_equal(commands[#commands], { "playlist-move", 50, 49 }), "Move up has wrong mpv indices")
	hub.refresh()
	local clicked_row = hub.item_rows[1][51]
	api.nvim_win_set_cursor(hub.win_id, { clicked_row, 0 })
	api.nvim_exec_autocmds("CursorMoved", { buffer = hub.buf_id })
	check(hub.selection[3] == 51, "Moving the cursor did not update the selected data item")

	-- u brings back what dd removed, on the tab it was removed from.
	yt.forget_removed() -- by the checks above
	for _, tab in ipairs({ 1, 3 }) do
		hub.open(tab)
		hub.select(60)
		key(hub.buf_id, "dd")
		key(hub.buf_id, "dd")
		check(#state.playlist == 98 and state.playlist[60] == tracks[62], "Removed tracks are still listed")
		check(hub.selection[tab] == 60 and hub.item_rows[1][60], "Removing a track lost the selection")
		hub.select(5)
		local count = #commands
		hub.open(5)
		key(hub.buf_id, "u")
		hub.open(2)
		key(hub.buf_id, "u")
		check(#commands == count, "u changed the queue from another tab")
		hub.open(tab)
		key(hub.buf_id, "u")
		check(vim.deep_equal({ commands[#commands - 1], commands[#commands] },
			{ { "loadfile", tracks[61].filename, "append" }, { "playlist-move", 98, 59 } }), "u sent the wrong commands")
		check(hub.selection[tab] == 60 and hub.item_rows[1][60], "The restored track is not selected")
		-- A filter must not hide it.
		hub.filters[tab] = "track 005"
		key(hub.buf_id, "u")
		check(not hub.filters[tab] and hub.selection[tab] == 60, "A filter hides the restored track")
		check(#state.playlist == 100 and state.playlist[60].filename == tracks[60].filename, "Queue order differs after undoing")
		count = #commands
		key(hub.buf_id, "u")
		check(#commands == count, "u restored more than was removed")
		state.playlist = tracks
	end
	size(80, 24)
	check(table.concat(api.nvim_buf_get_lines(hub.buf_id, 0, -1, false), "\n"):find("dd Remove  u Undo.-W Save"), "Queue hints are cut off")
	size(120, 36)

	-- mpv's queue entries carry no length or channel; show and save what we know.
	local bare = "https://www.youtube.com/watch?v=barebarebar"
	state.playlist = { { filename = bare } }
	yt.state = require("yt-player.state")
	yt.state.remember({ url = bare, title = "Bare entry", channel = "Known channel", duration = 754 })
	hub.refresh()
	local shown = table.concat(api.nvim_buf_get_lines(hub.buf_id, 0, -1, false), "\n")
	check(shown:find("Bare entry.-Known channel.-12:34") ~= nil and shown:find("1 TRACKS · 12:34", 1, true) ~= nil,
		"Queue does not show the track's length")
	for _, lhs in ipairs({ "s", "a" }) do
		key(hub.buf_id, lhs)
		local item = saved[#saved]
		check(item.url == bare and item.title == "Bare entry" and item.duration == 754 and item.channel == "Known channel",
			lhs .. " saved an incomplete queue track: " .. vim.inspect(item))
	end
	state.playlist = tracks

	-- P moves the selection right after the current track and keeps it selected.
	state.playlist_pos = 9
	hub.select(50)
	key(hub.buf_id, "P")
	check(vim.deep_equal(commands[#commands], { "playlist-move", 49, 10 }) and hub.selection[3] == 11, "P moved a later track wrongly")
	hub.select(3)
	key(hub.buf_id, "P")
	check(vim.deep_equal(commands[#commands], { "playlist-move", 2, 10 }) and hub.selection[3] == 10, "P moved an earlier track wrongly")
	local sent = #commands
	hub.select(10)
	key(hub.buf_id, "P")
	hub.select(11)
	key(hub.buf_id, "P")
	check(#commands == sent, "P moved the current track or the one already next")
	state.playlist_pos = -1
	key(hub.buf_id, "P")
	check(vim.deep_equal(commands[#commands], { "playlist-play-index", 10 }), "P did nothing while the player was idle")
	state.playlist_pos = 0
	key(hub.buf_id, "W")
	check(queue_saves == 1, "W did not save the queue")
	hub.open(4)
	hub.select(8) -- playlist N holds the first N tracks
	key(hub.buf_id, "P")
	check(#up_next[1] == 8 and up_next[1][8].url == tracks[8].url, "P did not queue the whole playlist")
	hub.playlist_col = 2
	hub.select(7)
	key(hub.buf_id, "P")
	check(#up_next[2] == 1 and up_next[2][1].url == tracks[7].url, "P queued the wrong playlist track")
	hub.playlist_col = 1
	key(hub.buf_id, "W")
	check(queue_saves == 1, "W saved the queue from another tab")
	hub.open(5)
	hub.select(100)
	key(hub.buf_id, "P")
	check(up_next[3][1].url == tracks[100].url, "P queued the wrong history item")

	key(hub.buf_id, "<CR>")
	check(loaded[#loaded] == tracks[100].url, "History cannot replay its final item")
	key(hub.buf_id, "a")
	check(queued[#queued].url == tracks[100].url, "History queued the wrong item")

	-- Resizing an open hub updates both layout and the embedded input.
	hub.open(2)
	size(60, 20)
	fits(hub.win_id, hub.buf_id, true)
	check(api.nvim_win_get_width(hub.search_prompt_win) <= api.nvim_win_get_width(hub.win_id) - 4, "Search prompt overflowed after resize")
	size(120, 36)
	fits(hub.win_id, hub.buf_id, true)

	-- Playlist management preserves existing names and follows the edited item.
	local played, appended = #loaded, #queued
	hub.open_playlists("Playlist 083 · お気に入り")
	selection_visible(1, 83)
	check(#loaded == played and #queued == appended, "Selecting a playlist changed playback")
	hub.playlist_col = 1
	hub.select(1)
	local utils = require("yt-player.utils")
	local original_input, original_write = vim.ui.input, utils.atomic_write_json
	local writes = 0
	utils.atomic_write_json = function() return false end
	vim.ui.input = function(_, callback) callback("Unsaved") end
	key(hub.buf_id, "N")
	key(hub.buf_id, "r")
	check(library.Unsaved == nil and library[hub.playlist_names[1]] ~= nil, "A failed save changed the loaded playlists")
	utils.atomic_write_json = function(_, lists) writes = writes + 1; library = lists; return true end
	local first_name, second_name = hub.playlist_names[1], hub.playlist_names[2]
	vim.ui.input = function(_, callback) callback(second_name) end
	key(hub.buf_id, "r")
	check(writes == 0 and library[first_name] ~= nil, "Rename overwrote an existing playlist")
	key(hub.buf_id, "N")
	check(writes == 0, "Creating an existing playlist should not write")
	vim.ui.input = function(_, callback) callback("A new playlist") end
	key(hub.buf_id, "N")
	check(writes == 1 and hub.playlist_names[hub.selected_pl_idx] == "A new playlist", "New playlist is not selected")
	vim.ui.input = function(_, callback) callback("Z renamed playlist") end
	key(hub.buf_id, "r")
	check(writes == 2 and hub.playlist_names[hub.selected_pl_idx] == "Z renamed playlist", "Renamed playlist lost selection")
	hub.playlist_col = 2
	hub.select(1)
	vim.ui.input = function(_, callback) callback("Renamed from track pane") end
	key(hub.buf_id, "r")
	check(writes == 3 and hub.playlist_names[hub.selected_pl_idx] == "Renamed from track pane", "Renaming from the track pane failed")
	hub.playlist_col = 1
	hub.select(1)
	vim.ui.input, utils.atomic_write_json = original_input, original_write
	local original_select = vim.ui.select
	local removed = false
	playlists.remove_something = function() removed = true end
	vim.ui.select = function(_, _, callback) callback("Cancel") end
	key(hub.buf_id, "dd")
	check(not removed, "Cancel still deleted a playlist")
	vim.ui.select = function(_, _, callback) callback("Delete playlist") end
	key(hub.buf_id, "dd")
	check(removed, "Confirmed playlist deletion did not run")
	vim.ui.select = original_select

	-- A live timer refresh uses the same layout without stealing search focus.
	hub.open(2)
	local focused_prompt = hub.search_prompt_win
	local prompt_row = api.nvim_win_get_config(focused_prompt).row
	if type(prompt_row) == "table" then prompt_row = prompt_row[false] end -- Neovim 0.9
	check(prompt_row == hub.header_height, "Search field overlaps the new application header")
	vim.wait(300, function() return false end)
	check(api.nvim_get_current_win() == focused_prompt, "Live refresh stole search input focus")

	-- Input drafts survive refreshes and tab switches; closing the hub resets tab and clears search.
	hub.open(2)
	api.nvim_buf_set_lines(hub.search_prompt_buf, 0, -1, false, { "unfinished query" })
	hub.refresh()
	check(api.nvim_buf_get_lines(hub.search_prompt_buf, 0, 1, false)[1] == "unfinished query", "Refresh erased input")
	hub.switch_tab(3)
	hub.switch_tab(2)
	check(api.nvim_buf_get_lines(hub.search_prompt_buf, 0, 1, false)[1] == "unfinished query", "Tab switch erased input")
	local prompt_buf = hub.search_prompt_buf
	hub.close()
	check(not api.nvim_buf_is_valid(prompt_buf), "Search buffer leaked after close")
	hub.open()
	check(hub.active_tab == 1, "Reopening hub did not default to Deck tab")
	hub.switch_tab(2)
	check(api.nvim_buf_get_lines(hub.search_prompt_buf, 0, 1, false)[1] == "", "Search input was not cleared after close")
	check(#hub.search_results == 0, "Search results were not cleared after close")

	-- The embedded search prompt follows the configured border style.
	do
		local old_border = yt.config.ui.border
		local default_border = api.nvim_win_get_config(hub.search_prompt_win).border
		yt.config.ui.border = "double"
		hub.close()
		hub.open(2)
		local double_border = api.nvim_win_get_config(hub.search_prompt_win).border
		check(
			not vim.deep_equal(default_border, double_border) and double_border[1] == "╔",
			"Search prompt ignored ui.border"
		)
		yt.config.ui.border = old_border
		hub.close()
	end

	-- Failed playlist and history actions report the failure.
	do
		local original_notify, original_load, original_queue = vim.notify, yt.load, yt.queue
		local notices = {}
		vim.notify = function(msg)
			notices[#notices + 1] = msg
		end
		yt.load = function() return false end
		yt.queue = function() return false end
		hub.open(5)
		hub.select(1)
		key(hub.buf_id, "<CR>")
		check(notices[#notices] and notices[#notices]:find("Could not play", 1, true), "Failed history load was silent")
		key(hub.buf_id, "a")
		check(notices[#notices] and notices[#notices]:find("Could not queue", 1, true), "Failed history queue was silent")
		hub.open(4)
		hub.playlist_col = 2
		hub.select(1)
		key(hub.buf_id, "<CR>")
		check(notices[#notices] and notices[#notices]:find("Could not play", 1, true), "Failed playlist load was silent")
		key(hub.buf_id, "a")
		check(notices[#notices] and notices[#notices]:find("Could not queue", 1, true), "Failed playlist queue was silent")
		vim.notify, yt.load, yt.queue = original_notify, original_load, original_queue
		hub.close()
	end

	-- An active sleep timer is visible in the persistent transport bar.
	do
		local sleep = require("yt-player.sleep")
		hub.open(1)
		local before = table.concat(api.nvim_buf_get_lines(hub.buf_id, 0, -1, false))
		check(before:find("SLEEP ", 1, true) == nil, "Sleep label shown without a timer")
		sleep.start(600)
		hub.refresh()
		local lines = fits(hub.win_id, hub.buf_id, true)
		local last = transport_line(lines)
		check(last:find("SLEEP 10:00", 1, true) ~= nil, "Sleep countdown missing from transport: " .. last)
		sleep.stop()
		hub.refresh()
		check(table.concat(fits(hub.win_id, hub.buf_id, true)):find("SLEEP ", 1, true) == nil, "Sleep label lingered after stopping")
		hub.close()
	end

	-- A filter hides rows but keeps their real numbers, so actions hit the right item.
	do
		local mpv_commands
		local function press(...)
			commands = {}
			for _, lhs in ipairs({ ... }) do key(hub.buf_id, lhs) end
			mpv_commands = commands
		end
		local function type_filter(text)
			if not hub.filter_prompt then key(hub.buf_id, "f") end
			check(api.nvim_get_current_win() == hub.filter_prompt.win, "Filter input is not focused")
			api.nvim_buf_set_lines(hub.filter_prompt.buf, 0, -1, false, { text })
			api.nvim_exec_autocmds("TextChangedI", { buffer = hub.filter_prompt.buf })
		end
		local function shown(column)
			local indices = vim.tbl_keys(hub.item_rows[column or 1])
			table.sort(indices)
			return indices
		end
		local function screen() return table.concat(fits(hub.win_id, hub.buf_id, true), "\n") end

		size(120, 36)
		hub.open(3)
		hub.select(50)
		type_filter("CAFÉ track 01")
		check(vim.deep_equal(shown(), { 1, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19 }), "Wrong matches: " .. vim.inspect(shown()))
		check(hub.selection[3] == 1, "First match is not selected")
		check(screen():find("FILTER CAFÉ track 01", 1, true) and screen():find("1–11 of 11", 1, true), "Filter is not visible")
		type_filter("NAME · 音楽 42")
		check(vim.deep_equal(shown(), { 42 }), "Artists are not searched")
		type_filter("track 01")
		key(hub.filter_prompt.buf, "<CR>")
		check(not hub.filter_prompt and api.nvim_get_current_win() == hub.win_id, "Enter did not return to the list")
		press("j", "j")
		check(hub.selection[3] == 11, "Wrong track after moving down: " .. hub.selection[3])
		press("G")
		check(hub.selection[3] == 19, "G left the filtered list")
		press("j")
		check(hub.selection[3] == 19, "Moved past the last match")
		press("gg")
		check(hub.selection[3] == 1, "gg left the filtered list")
		press("<C-D>")
		check(hub.selection[3] == 19, "Page down left the filtered list")
		press("k")
		press("<CR>")
		check(vim.deep_equal(mpv_commands, { { "playlist-play-index", 17 } }), "Enter played the wrong track")
		press("dd")
		check(vim.deep_equal(mpv_commands, { { "playlist-remove", 17 } }), "dd removed the wrong track")
		press("P")
		check(vim.deep_equal(mpv_commands[1], { "playlist-move", 17, 1 }), "P moved the wrong track")
		hub.select(12)
		press("J", "K")
		check(#mpv_commands == 0, "Moved a track past hidden ones")

		-- Removing the selected match leaves the next one selected.
		state.playlist = vim.list_slice(tracks, 1, 11)
		vim.list_extend(state.playlist, vim.list_slice(tracks, 13, 100))
		hub.refresh()
		check(hub.selection[3] == 12 and state.playlist[12] == tracks[13], "Selection was lost after removing a match")
		state.playlist = tracks

		-- Nothing may happen to a track that is not on screen.
		type_filter("no such track")
		check(#shown() == 0 and screen():find("No matches.", 1, true) and screen():find("NO MATCHES", 1, true), "Empty result is not explained")
		key(hub.filter_prompt.buf, "<CR>")
		press("<CR>", "dd", "P", "a", "s", "j", "k", "G")
		check(#mpv_commands == 0, "A hidden track was changed: " .. vim.inspect(mpv_commands))
		press("<Esc>")
		check(hub.win_id and #shown() > 10 and not hub.filters[3], "Esc did not just clear the filter")

		-- Clearing keeps the match selected, to see it among its neighbours.
		type_filter("track 077")
		key(hub.filter_prompt.buf, "<Esc>")
		check(hub.selection[3] == 77 and hub.item_rows[1][76] and not hub.filter_prompt, "Clearing the filter lost the match")
		type_filter("  ")
		key(hub.filter_prompt.buf, "<CR>")
		check(not hub.filters[3], "An empty filter stayed on")

		-- Leaving the input another way keeps the filter; another tab has its own.
		type_filter("track 05")
		api.nvim_set_current_win(hub.win_id)
		vim.wait(200, function() return not hub.filter_prompt end)
		check(not hub.filter_prompt and hub.filters[3] == "track 05", "Leaving the input lost the filter")
		type_filter("track 05")
		hub.switch_tab(5)
		check(not hub.filter_prompt and #shown() > 10, "The filter followed to another tab")
		type_filter("track 09")
		key(hub.filter_prompt.buf, "<CR>")
		local before = #loaded
		press("G", "<CR>")
		check(#loaded == before + 1 and loaded[#loaded] == tracks[99].url, "Wrong history track played")
		hub.switch_tab(3)
		check(hub.filters[3] == "track 05" and shown()[2] == 50, "The queue's filter was lost")
		type_filter("track 05")
		hub.switch_tab(5)
		check(not hub.filter_prompt and hub.filters[5] == "track 09", "The input moved to another filtered tab")

		-- Both playlist panes, and the tracks belong to a visible playlist.
		hub.switch_tab(4)
		type_filter("playlist 02")
		check(vim.deep_equal(shown(), { 2, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29 }) and hub.selected_pl_idx == 2, "Wrong playlists: " .. vim.inspect(shown()))
		key(hub.filter_prompt.buf, "<CR>")
		press("j", "l")
		type_filter("track 002")
		check(vim.deep_equal(shown(2), { 2 }) and #shown(1) == 11, "Panes share a filter")
		check(screen():find("COLLECTION · “playlist 02”", 1, true), "The other pane's filter is not visible")
		key(hub.filter_prompt.buf, "<CR>")
		before = #loaded
		press("<CR>")
		check(#loaded == before + 1 and loaded[#loaded] == tracks[2].url, "Wrong playlist track played")
		press("h", "j")
		check(hub.selected_pl_idx == 21 and not hub.filters.tracks, "Another playlist kept the track filter")
		type_filter("nothing here")
		key(hub.filter_prompt.buf, "<CR>")
		local select_ui, input_ui, asked = vim.ui.select, vim.ui.input, false
		vim.ui.select, vim.ui.input = function() asked = true end, function() asked = true end
		before = #loaded
		press("dd", "r", "<CR>", "P", "l", "dd", "<CR>", "a", "h")
		check(not asked and #loaded == before, "A hidden playlist was changed")
		vim.ui.select, vim.ui.input = select_ui, input_ui
		hub.open_playlists("Playlist 050 · お気に入り")
		check(hub.selected_pl_idx == 50 and hub.item_rows[1][50], "A filter hid the playlist opened by name")

		-- The input stays on its line at every size.
		for _, dimensions in ipairs({ { 160, 48 }, { 100, 28 }, { 80, 21 }, { 60, 20 }, { 40, 18 }, { 40, 14 }, { 30, 14 } }) do
			size(dimensions[1], dimensions[2])
			for _, target in ipairs({ { 1 }, { 3 }, { 4 }, { 4, "l" }, { 5 } }) do
				hub.close()
				hub.open(target[1])
				if target[1] == 4 then
					key(hub.buf_id, "h")
					hub.select(50)
				end
				if target[2] then key(hub.buf_id, target[2]) end
				local where = string.format(" (tab %d, %dx%d)", target[1], dimensions[1], dimensions[2])
				type_filter(string.rep("track ", 30))
				local lines = fits(hub.win_id, hub.buf_id, true)
				local slot = hub.filter_slot
				check(lines[slot.row + 1]:find("FILTER track", 1, true), "Filter input is on the wrong line" .. where)
				check(vim.fn.strdisplaywidth(lines[slot.row + 1]:match("^(.-FILTER )")) == slot.col, "Filter input is misaligned" .. where)
				check(slot.col + slot.width <= api.nvim_win_get_width(hub.win_id) - 2, "Filter input overflows" .. where)
				check(#shown(target[2] and 2 or 1) > 0, "No matches shown" .. where)
				-- Neither a long filter nor the input itself hides the number of matches.
				local complete = "%d of %d+ "
				check(dimensions[1] < 60 or (lines[slot.row + 1] .. " "):find(complete), "Number of matches is cut off" .. where)
				type_filter("track")
				lines, slot = fits(hub.win_id, hub.buf_id, true), hub.filter_slot
				local line = lines[slot.row + 1] .. " "
				check(not line:find(complete) or vim.fn.strcharpart(line, slot.col + slot.width):find("%d%D+%d+ of %d+ "),
					"Filter input covers the number of matches" .. where)
				type_filter("no such track")
				fits(hub.win_id, hub.buf_id, true)
			end
		end
		size(120, 36)
		hub.open(2)
		check(not hub.filter_prompt, "Search results got a filter")
		key(hub.buf_id, "f")
		check(not hub.filter_prompt, "Search results got a filter")

		-- Closing with the input open leaves nothing behind.
		hub.open(3)
		type_filter("track 05")
		local prompt_win = hub.filter_prompt.win
		hub.close()
		check(not api.nvim_win_is_valid(prompt_win) and next(hub.filters) == nil and not hub.win_id, "Closing left the filter behind")
		commands = {}
	end

	-- Chapters show up in every player view and never break its layout.
	do
		state.chapters = {}
		for index = 1, 12 do
			state.chapters[index] = { time = (index - 1) * 25, title = "Kapitel " .. index .. " · とても長い章のタイトル with extra detail" }
		end
		state.position = 130
		for _, dimensions in ipairs({ { 160, 48 }, { 100, 28 }, { 80, 21 }, { 60, 20 }, { 40, 18 } }) do
			size(dimensions[1], dimensions[2])
			hub.open(1)
			local text = table.concat(fits(hub.win_id, hub.buf_id, true), "\n")
			if dimensions[1] >= 60 then check(text:find("6/12 Kap", 1, true), "Chapter is missing at " .. dimensions[1]) end
			hub.close()
		end
		size(120, 36)
		player.open_float()
		check(table.concat(fits(player.float.win_id, player.float.buf_id, true)):find("6/12", 1, true), "Mini player lacks the chapter")
		commands = {}
		key(player.float.buf_id, "]")
		check(vim.deep_equal(commands, { { "set_property", "chapter", 6 } }), "Mini player did not go to the next chapter")
		player.close_float()

		local bar = require("yt-player.ui.components.progress").bar
		local plain = bar(50, 100, 20, "slider")
		local marked = bar(50, 100, 20, "slider", { { time = 0 }, { time = 25 }, { time = 75 }, { time = 100 } })
		check(plain == string.rep("━", 10) .. "●" .. string.rep("─", 9), "Slider changed without chapters")
		check(marked == string.rep("━", 5) .. "╋" .. string.rep("━", 4) .. "●" .. string.rep("─", 4) .. "┼" .. string.rep("─", 4), "Chapter marks are off: " .. marked)
		check(bar(50, 100, 10, "slider", state.chapters) == bar(50, 100, 10, "slider"), "Crowded chapters were marked")
		check(bar(0, 100, 5, "slider") == "○────" and bar(100, 100, 5, "slider") == "━━━━●", "Slider ends changed")
		state.chapters, state.position = {}, 123
		commands = {}
	end

	-- Reopening via toggle (:YT) resets to Deck tab and clears search state
	hub.run_search("test song")
	requests[#requests].callback({ tracks[1], tracks[2] })
	vim.wait(20, function() return not hub.search_loading end)
	check(#hub.search_results == 2, "Search results not populated")
	hub.close()
	hub.toggle()
	check(hub.active_tab == 1, ":YT did not open Deck tab by default")
	check(hub.search_query == "", ":YT did not clear search query after close")
	check(#hub.search_results == 0, ":YT did not clear search results after close")
	hub.close()

	-- Out-of-order async responses and responses after close are ignored.
	hub.open(2)
	yt.config.search.limit = 3
	hub.run_search("older query")
	local older = requests[#requests]
	hub.run_search("newer query")
	local newer = requests[#requests]
	check(newer.count == 3, "Search ignored configured limit")
	newer.callback({ tracks[3], tracks[4], tracks[5] })
	vim.wait(20, function() return not hub.search_loading end)
	older.callback({ tracks[1] })
	vim.wait(20, function() return false end)
	check(hub.search_results[1] == tracks[3], "Stale search replaced newer results")
	hub.load_more_search()
	local more = requests[#requests]
	check(more.offset == 3, "Pagination offset is incorrect")
	more.callback({ tracks[6] })
	vim.wait(20, function() return not hub.search_loading_more end)
	check(#hub.search_results == 4 and not hub.search_has_more, "Pagination did not reach end")
	hub.run_search("no matches")
	requests[#requests].callback({})
	vim.wait(20, function() return not hub.search_loading end)
	local content = table.concat(fits(hub.win_id, hub.buf_id, true), "\n")
	check(content:find("No results", 1, true) ~= nil, "Missing no-results feedback")
	hub.run_search("offline")
	requests[#requests].callback({}, "Network unavailable\nTry again")
	vim.wait(20, function() return not hub.search_loading end)
	content = table.concat(fits(hub.win_id, hub.buf_id, true), "\n")
	check(content:find("Network unavailable", 1, true) ~= nil, "Missing search-error feedback")
	hub.run_search("close before response")
	local pending = requests[#requests]
	hub.close()
	pending.callback({ tracks[8] })
	vim.wait(20, function() return false end)
	check(#hub.search_results == 0, "Closed hub accepted a pending response")
	check(hub.update_timer == nil, "Hub timer leaked")

	-- C lists more from the channel of the selected track.
	do
		local find_channel, channel_videos, notify = search.find_channel, search.channel_videos, vim.notify
		local lookups, pages, notes = {}, {}, {}
		search.find_channel = function(item, callback)
			if item.channel_url then return callback({ name = item.channel, url = item.channel_url }) end
			table.insert(lookups, { item = item, callback = callback })
			return 4000 + #lookups
		end
		search.channel_videos = function(channel, count, offset, callback)
			table.insert(pages, { channel = channel, count = count, offset = offset, callback = callback })
		end
		vim.notify = function(message) table.insert(notes, message) end
		local function link(id) return { url = "https://www.youtube.com/watch?v=" .. id, title = "Video " .. id, channel = "Some Artist - Topic", duration = 60 } end
		local function settle(first)
			vim.wait(100, function() return not (first and hub.search_loading or hub.search_loading_more) end, 5)
			hub.refresh()
		end
		local function screen() return table.concat(fits(hub.win_id, hub.buf_id, true), "\n") end
		local artist = { name = "Some Artist - Topic", url = "https://www.youtube.com/channel/UCa" }
		yt.config.search.limit = 3
		size(120, 36)
		local queued_track = link("ccccccccccc")
		state.playlist, state.playlist_pos = { link("bbbbbbbbbbb"), queued_track }, 0
		state.playlist[1].filename, queued_track.filename = state.playlist[1].url, queued_track.url

		-- Straight from a search result, which knows its channel.
		hub.open(2)
		hub.run_search("my query")
		local result = link("aaaaaaaaaaa")
		result.channel_url = artist.url
		requests[#requests].callback({ result, link("ddddddddddd") })
		settle(true)
		vim.cmd("stopinsert")
		api.nvim_set_current_win(hub.win_id)
		key(hub.buf_id, "C")
		check(#lookups == 0 and vim.deep_equal(pages[1].channel, artist) and pages[1].count == 3 and pages[1].offset == 0, "Did not list the channel")
		check(#hub.search_results == 0 and screen():find("Loading videos from “Some Artist”…", 1, true), "Loading a channel is not shown: " .. screen())
		pages[1].callback({ link("1"), link("2"), link("3") })
		settle(true)
		local text = screen()
		check(text:find("3 videos from “Some Artist”", 1, true) and text:find("CHANNEL VIDEOS", 1, true) and text:find("Video 1", 1, true), "Videos are missing: " .. text)
		check(api.nvim_get_current_win() == hub.win_id, "C left the list")
		selection_visible(1, 1)
		key(hub.buf_id, "a")
		check(queued[#queued].title == "Video 1", "Could not queue a channel's video")

		-- More of them. YouTube repeats some when their order changes.
		key(hub.buf_id, "L")
		check(#pages == 2 and pages[2].offset == 3 and vim.deep_equal(pages[2].channel, artist), "L does not continue with the channel")
		check(screen():find("Loading more from “Some Artist”…", 1, true), "Loading more is not shown")
		pages[2].callback({ link("3"), link("4"), link("2") })
		settle()
		check(#hub.search_results == 4 and hub.search_results[4].title == "Video 4", "Listed a video twice")
		key(hub.buf_id, "L")
		check(pages[3].offset == 6, "Repeated videos hold up the list")
		pages[3].callback({ link("5") })
		settle()
		key(hub.buf_id, "L")
		check(#pages == 3 and notes[#notes]:find("No more results", 1, true), "The channel has no end")

		-- Searching again leaves the channel.
		check(hub.search_draft == "my query", "Lost the last search")
		hub.run_search("other")
		check(requests[#requests].query == "other" and not hub.search_channel, "Still lists the channel")
		requests[#requests].callback({ link("6"), link("7"), link("8") })
		settle(true)
		check(screen():find("3 results for “other”", 1, true), "Search looks like a channel")
		hub.load_more_search()
		check(requests[#requests].query == "other" and requests[#requests].offset == 3 and #pages == 3, "L continues with the wrong list")

		-- From the other tabs. Their tracks need a lookup first.
		library = { Mine = { link("ppppppppppp") } }
		tracks = { link("hhhhhhhhhhh") }
		for _, case in ipairs({ { 1, "bbbbbbbbbbb" }, { 3, "bbbbbbbbbbb" }, { 4, "ppppppppppp" }, { 5, "hhhhhhhhhhh" } }) do
			hub.open(case[1])
			if case[1] == 4 then
				hub.playlist_col = 1
				local said = #notes
				key(hub.buf_id, "C")
				check(hub.active_tab == 4 and #notes == said, "A playlist has no channel")
				key(hub.buf_id, "l")
			end
			hub.select(1)
			local before = #lookups
			key(hub.buf_id, "C")
			check(#lookups == before + 1 and lookups[#lookups].item.title == "Video " .. case[2], "C looked up the wrong track on tab " .. case[1])
			check(hub.active_tab == 2 and screen():find("Looking for the channel…", 1, true), "Looking for the channel is not shown")
		end
		local stale = lookups[#lookups - 1]
		local count = #pages
		stale.callback(artist)
		check(#pages == count, "An outdated lookup replaced the list")
		lookups[#lookups].callback(artist)
		check(#pages == count + 1 and screen():find("Loading videos from “Some Artist”…", 1, true), "Did not go on after finding the channel")
		pages[#pages].callback({})
		settle(true)
		check(screen():find("No videos found on this channel.", 1, true), "An empty channel looks like a search")
		hub.show_channel(link("eeeeeeeeeee"))
		lookups[#lookups].callback(nil)
		settle(true)
		check(screen():find("Could not find the channel of this track.", 1, true) and not hub.search_loading, "A failed lookup is not shown")
		hub.show_channel(result)
		pages[#pages].callback({}, "offline")
		settle(true)
		check(screen():find("offline", 1, true), "The error is not shown")

		local rest, before = state.playlist, #lookups
		state.playlist = {}
		hub.open(3)
		key(hub.buf_id, "C")
		check(#lookups == before and hub.active_tab == 3, "C needs a track")
		state.playlist = rest

		-- Nothing arrives after closing, or stays behind.
		local stopped, jobstop = {}, vim.fn.jobstop
		vim.fn.jobstop = function(job) table.insert(stopped, job) end
		hub.show_channel(link("eeeeeeeeeee"))
		local id = 4000 + #lookups
		hub.close()
		check(vim.tbl_contains(stopped, id), "Closing left the lookup running")
		vim.fn.jobstop = jobstop
		count = #pages
		lookups[#lookups].callback(artist)
		check(#pages == count and not hub.win_id, "A closed Hub went on loading")

		-- `:YT channel` opens it.
		hub.show_channel(result)
		check(hub.win_id and hub.active_tab == 2 and api.nvim_get_current_win() == hub.win_id and api.nvim_get_mode().mode == "n", "The Hub did not open on the list")
		check(pages[#pages].offset == 0, "Did not start with the newest videos")
		for _, dimensions in ipairs({ { 160, 48 }, { 100, 28 }, { 80, 24 }, { 60, 20 }, { 40, 14 } }) do
			size(dimensions[1], dimensions[2])
			pages[#pages].callback({ link("1") })
			settle(true)
			screen()
		end
		size(120, 36)
		hub.close()
		local shown = #lookups
		hub.show_channel({ filename = "/music/song.mp3" })
		check(#lookups == shown and not hub.win_id and notes[#notes]:find("not from a YouTube channel", 1, true), "Looked for a local file's channel")
		hub.toggle()
		check(not hub.search_channel, ":YT did not clear the channel")
		hub.close()
		search.find_channel, search.channel_videos, vim.notify = find_channel, channel_videos, notify
	end

	-- Empty views, help, and closing through Neovim's window commands are safe.
	state.title, state.playing, state.playlist = nil, false, {}
	tracks, library = {}, {}
	hub.reset_search()
	for tab = 1, 5 do
		hub.open(tab)
		fits(hub.win_id, hub.buf_id, true)
		key(hub.buf_id, "j")
		key(hub.buf_id, "<CR>")
		hub.close()
	end
	hub.open(2)
	hub.show_help()
	fits(hub.help.win, hub.help.buf, false)
	check(api.nvim_win_get_config(hub.help.win).zindex > api.nvim_win_get_config(hub.search_prompt_win).zindex, "Search covers help")
	hub.close()
	hub.open(1)
	check_repeat(hub.buf_id)
	api.nvim_win_close(hub.win_id, true)
	check(hub.win_id == nil and hub.update_timer == nil, "External window close leaked hub state")
	player.open_float()
	check_repeat(player.float.buf_id)
	key(player.float.buf_id, "<Space>")
	check(vim.deep_equal(commands[#commands], { "cycle", "pause" }), "Mini Space mapping is incorrect")
	state.position = 239
	check(vim.wait(500, function()
		return table.concat(api.nvim_buf_get_lines(player.float.buf_id, 0, -1, false)):find("3:59", 1, true) ~= nil
	end), "Mini timer did not refresh playback position")
	fits(player.float.win_id, player.float.buf_id, true)
	api.nvim_win_close(player.float.win_id, true)
	check(player.float.win_id == nil and player.float.update_timer == nil, "Mini cleanup failed")
	player.open_panel()
	check_repeat(player.panel.buf_id)
	fits(player.panel.win_id, player.panel.buf_id, false)
	api.nvim_win_close(player.panel.win_id, true)
	check(player.panel.win_id == nil and player.panel.update_timer == nil, "Sidebar cleanup failed")

	-- Even volume shows wherever the Deck has room for the volume, next to everything else.
	do
		local even_volume, toggled = require("yt-player.even_volume"), 0
		local toggle, volume, compact_seen = even_volume.toggle, state.volume, false
		even_volume.toggle = function() toggled = toggled + 1; state.even_volume = not state.even_volume end
		state.volume, state.even_volume = 100, false
		require("yt-player.sleep").start(600)
		-- The key hints take a row more on Neovim 0.9, see transport_line().
		local compact = vim.fn.has("nvim-0.10") == 1 and 21 or 22
		for _, dimensions in ipairs({ { 160, 48 }, { 120, 36 }, { 100, 28 }, { 100, 23 }, { 80, 24 }, { 80, compact }, { 60, 22 }, { 40, 22 } }) do
			size(dimensions[1], dimensions[2])
			for _, enabled in ipairs({ true, false }) do
				hub.open(1)
				state.even_volume = enabled
				hub.refresh()
				local text = table.concat(fits(hub.win_id, hub.buf_id, true), "\n")
				check((text:upper():find("VOL 100% EVEN", 1, true) ~= nil) == enabled,
					string.format("Even volume %s is wrong at %dx%d:\n%s", enabled, dimensions[1], dimensions[2], text))
				check(not text:find("▰...", 1, true), "The volume gauge is cut off")
				compact_seen = compact_seen or text:find("Vol 100% even", 1, true) ~= nil
				hub.close()
			end
		end
		check(compact_seen, "None of the sizes shows the compact view")
		require("yt-player.sleep").stop()
		size(120, 36)
		hub.open(1)
		key(hub.buf_id, "e")
		check(toggled == 1 and vim.wait(500, function()
			return table.concat(api.nvim_buf_get_lines(hub.buf_id, 0, -1, false)):find("EVEN", 1, true) ~= nil
		end), "e does not even out the volume in the Hub")
		key(hub.buf_id, "0")
		check(vim.deep_equal(commands[#commands], { "seek", 0, "absolute" }), "0 does not start the track over")
		hub.close()
		player.open_float()
		key(player.float.buf_id, "e")
		player.close_float()
		player.open_panel()
		key(player.panel.buf_id, "e")
		player.close_panel()
		check(toggled == 3, "e does not even out the volume in the players")
		even_volume.toggle, state.volume, state.even_volume = toggle, volume, false
	end
	size(20, 10)
	hub.open(2)
	fits(hub.win_id, hub.buf_id, true)
	check(hub.search_prompt_win == nil, "Tiny-terminal fallback should not create an input outside the hub")
	hub.close()

	-- Font auto mode is usable without a patched terminal font.
	vim.g.have_nerd_font = nil
	theme.setup({ nerd_fonts = "auto" })
	check(not theme.use_nerd_fonts, "Font auto mode should use portable icons by default")
	vim.g.have_nerd_font = true
	theme.setup({ nerd_fonts = "auto" })
	check(theme.use_nerd_fonts, "Font auto mode ignored have_nerd_font")
	size(120, 36)
	for tab = 1, 5 do
		hub.open(tab)
		fits(hub.win_id, hub.buf_id, true)
		hub.close()
	end

	-- Neovim 0.9 has no float footers; keep shortcuts visible in the body.
	local original_has = vim.fn.has
	vim.fn.has = function(feature) return feature == "nvim-0.10" and 0 or original_has(feature) end
	theme.setup({ nerd_fonts = false })
	size(80, 24)
	for tab = 1, 5 do
		hub.open(tab)
		local lines = fits(hub.win_id, hub.buf_id, true)
		check(lines[#lines]:find("? Help", 1, true) ~= nil, "Missing shortcuts without float-footer support")
		hub.close()
	end
	vim.fn.has = original_has

	-- Cover art shares the real hub layout while the downloader and renderer are stubbed.
	local original_stdpath, original_executable = vim.fn.stdpath, vim.fn.executable
	local original_jobstart, original_jobstop = vim.fn.jobstart, vim.fn.jobstop
	local original_image = package.loaded.image
	local original_tmux = vim.env.TMUX
	local cover = require("yt-player.ui.components.cover")
	local original_available, original_decode = cover.available, cover.decode
	local temporary_cache = vim.fn.tempname()
	local downloads, cancelled, placed, cleared = {}, {}, {}, 0
	local date_jobs = {}
	vim.env.TMUX = nil
	cover.available = function() return false end
	vim.fn.stdpath = function(kind) return kind == "cache" and temporary_cache or original_stdpath(kind) end
	vim.fn.executable = function(name) return (name == "yt-dlp" or name == "curl") and 1 or original_executable(name) end
	vim.fn.jobstart = function(args, opts)
		if vim.tbl_contains(args, "--print") then
			date_jobs[#date_jobs + 1] = { url = args[#args], opts = opts }
			return 1000 + #date_jobs
		end
		downloads[#downloads + 1] = { command = args[1], url = args[#args], opts = opts }
		return #downloads
	end
	vim.fn.jobstop = function(job) cancelled[job] = true end
	package.loaded.image = {
		from_file = function(path, slot)
			check(vim.fn.filereadable(path) == 1, "Placed artwork before it was cached")
			return {
				render = function(self)
					self.is_rendered = true
					table.insert(placed, slot)
				end,
				clear = function() cleared = cleared + 1 end,
			}
		end,
	}
	local function vinyl_visible()
		return table.concat(api.nvim_buf_get_lines(hub.buf_id, 0, -1, false)):find(".───────.", 1, true) ~= nil
	end
	local first_url = "https://www.youtube.com/watch?v=fixture0001"
	local second_url = "https://www.youtube.com/watch?v=fixture0002"
	state.connected, state.playlist_pos = true, 0
	state.playlist = {
		{ filename = "https://youtu.be/fixture0001", title = "First cover" },
		{ filename = "https://music.youtube.com/watch?v=fixture0002", title = "Second cover" },
	}
	check(yt.config.ui.cover_art, "Cover art is disabled by default")
	yt.config.ui.cover_art = false
	size(120, 38)
	-- Missing publication dates load only for the settled selection, even with artwork off.
	hub.open(2)
	hub.search_results = {
		{ title = "First", url = first_url },
		{ title = "Second", id = "fixture0002" },
		{ title = "Dated", id = "fixture0003", upload_date = "20240229" },
	}
	local function has_date(date)
		return table.concat(api.nvim_buf_get_lines(hub.buf_id, 0, -1, false)):find("PUBLISHED " .. date, 1, true)
	end
	hub.refresh()
	hub.select(2)
	check(#date_jobs == 0 and has_date("—"), "Search did not reserve a date row while browsing")
	check(vim.wait(1000, function() return #date_jobs > 0 end, 10), "Selected date lookup never started")
	check(#date_jobs == 1 and date_jobs[1].url == second_url, "Date lookup requested the wrong video")
	date_jobs[1].opts.on_stdout(1001, { "20260306", "" })
	date_jobs[1].opts.on_exit(1001, 0)
	hub.refresh()
	check(has_date("2026-03-06"), "Fetched publication date was not formatted")
	hub.select(1)
	check(vim.wait(1000, function() return #date_jobs == 2 end, 10), "Missing second date request")
	hub.select(3)
	check(cancelled[1002] and has_date("2024-02-29"), "Selection did not cancel the lookup and show the supplied date")
	date_jobs[2].opts.on_stdout(1002, { "20210101", "" })
	date_jobs[2].opts.on_exit(1002, 0)
	hub.select(2)
	check(has_date("2026-03-06") and not hub.search_results[1].upload_date, "A stale lookup replaced a cached date")
	hub.close()

	hub.open(1)
	check(#downloads == 0 and vinyl_visible(), "Cover art fetched before opt-in")
	player.open_float()
	check(#downloads == 0, "Mini ignored disabled artwork")
	yt.config.ui.cover_art = true
	hub.refresh()
	player.refresh_float()
	player.close_float()
	hub.refresh()
	check(#downloads == 1 and not cancelled[1] and downloads[1].url == first_url and vinyl_visible(),
		"Closing the mini cancelled or duplicated the Deck's download")
	state.playlist_pos = 1
	hub.refresh()
	check(cancelled[1] and downloads[2].url == second_url, "Track change kept the previous cover fetch")
	downloads[1].opts.on_exit(1, 0)
	check(#placed == 0, "Cancelled cover fetch placed an image")
	vim.fn.writefile({ "cover fixture" }, downloads[2].opts.cwd .. "/cover.jpg")
	downloads[2].opts.on_exit(2, 0)
	hub.refresh()
	hub.refresh()
	check(#placed == 1 and not vinyl_visible(), "Cached image did not replace the vinyl")
	local top = api.nvim_buf_get_lines(hub.buf_id, placed[1].y, placed[1].y + 1, false)[1]
	check(placed[1].x == 4 and top:sub(1, #"  │ ") == "  │ ", "Cover was placed outside the framed artwork slot")
	size(80, 24)
	check(#placed == 2 and placed[2].height < placed[1].height and cleared == 1, "Resize kept the old cover geometry")
	hub.switch_tab(3)
	check(cleared == 2, "Switching tabs left the cover visible")
	hub.switch_tab(1)
	check(#placed == 3 and #downloads == 2, "Returning to the Deck refetched a cached cover")
	state.playlist[2] = { filename = "https://example.org/stream?v=fixture0002", title = "Internet radio" }
	hub.refresh()
	check(cleared == 3 and #downloads == 2 and vinyl_visible(), "A non-YouTube track kept or fetched a cover")
	state.playlist_pos = 0
	hub.refresh()
	downloads[3].opts.on_exit(3, 1)
	hub.refresh()
	check(#downloads == 3 and vinyl_visible(), "A failed download was repeated on redraw or hid the vinyl")
	state.playlist[2].filename = second_url
	state.playlist_pos = 1
	hub.refresh()
	hub.close()
	check(#placed == 4 and cleared == 4, "Closing the Deck left the cover visible")

	-- tmux can draw the cached thumbnail with ordinary true-color cells.
	vim.env.TMUX = "/tmp/yt-player-test-tmux"
	cover.available = function() return true end
	local decodes = {}
	cover.decode = function(path, width, height, callback)
		check(vim.fn.filereadable(path) == 1, "Cell renderer did not reuse the thumbnail cache")
		table.insert(decodes, { width = width, height = height, done = callback })
	end
	hub.open(1)
	local decode = decodes[1]
	local rgb = string.char(16, 64, 128, 255)
	decode.done(rgb:rep(decode.width * decode.height * 2))
	hub.refresh()
	local content = table.concat(api.nvim_buf_get_lines(hub.buf_id, 0, -1, false))
	check(content:find("▀▀", 1, true) and not vinyl_visible(), "tmux kept the vinyl instead of rendering cover pixels")
	local pixel = api.nvim_get_hl(0, { name = "YtPlayerCover1_1" })
	check(pixel.fg == 0x104080 and pixel.bg == 0x104080, "Cover pixels lost their decoded color")
	check(#downloads == 3 and #placed == 4 and #decodes == 1, "tmux attempted native graphics or repeated cover work")
	player.open_float()
	local mini_decode = decodes[2]
	check(mini_decode and mini_decode.width == 17 and mini_decode.height == 5, "Mini did not decode the compact cover")
	mini_decode.done(string.char(34, 51, 68, 255):rep(17 * 5 * 2))
	player.refresh_float()
	local mini_rows = fits(player.float.win_id, player.float.buf_id, true)
	check(mini_rows[2]:find("  │ " .. ("▀"):rep(17), 1, true) == 1, "Mini artwork is outside the record slot")
	check(api.nvim_get_hl(0, { name = "YtPlayerMiniCover1_1" }).fg == 0x223344
		and api.nvim_get_hl(0, { name = "YtPlayerCover1_1" }).fg == 0x104080, "Mini changed the Deck's cover colors")
	hub.close()
	player.refresh_float()
	check(#decodes == 2 and #downloads == 3, "Closing the Deck invalidated the mini cover")
	size(40, 20)
	player.refresh_float()
	check(not table.concat(fits(player.float.win_id, player.float.buf_id, true)):find("▀", 1, true),
		"Mini artwork overlapped controls at narrow widths")
	player.close_float()

	if vim.base64 and api.nvim_ui_send then
		local kitty = require("yt-player.ui.components.kitty")
		local original_prepare, original_png, original_send = kitty.prepare, cover.png, api.nvim_ui_send
		local transfers, png_done = {}, nil
		kitty.prepare = function(callback) callback(true) end
		cover.png = function(_, callback)
			png_done = callback
			return { is_closing = function() return true end }
		end
		api.nvim_ui_send = function(bytes) transfers[#transfers + 1] = bytes end
		size(120, 38)
		hub.open(1)
		local png = "\137PNG\r\n\26\n\0\0\0\13IHDR\0\0\2\0\0\0\1\32" .. string.rep("fixture", 800)
		png_done(png)
		hub.refresh()
		local grid = table.concat(api.nvim_buf_get_lines(hub.buf_id, 0, -1, false))
		local _, anchors = grid:gsub(vim.fn.nr2char(0x10EEEE), "")
		check(anchors == 1, "Native cover did not use a single anchor cell")
		local image, anchor = transfers[1]:match("a=p,i=(%d+),p=1,P=(%d+),Q=1,c=19,q=2")
		check(image and anchor and image ~= anchor and transfers[1]:find("\27Ptmux;", 1, true), "PNG was not placed relative to its anchor through tmux")
		local payload = {}
		for chunk in transfers[1]:gmatch("_G[^;]+;([A-Za-z0-9+/=]+)") do payload[#payload + 1] = chunk end
		check(vim.base64.decode(table.remove(payload, 1)) == string.rep("\0", 4), "The native cover anchor was not transparent")
		check(#payload > 1 and vim.base64.decode(table.concat(payload)) == png, "Native PNG chunks were incomplete")
		hub.switch_tab(3)
		check(transfers[2] and transfers[2]:find("a=d,d=I,i=" .. image .. ",", 1, true)
			and transfers[2]:find("a=d,d=I,i=" .. anchor .. ",", 1, true), "Leaving the Deck did not free the native cover and anchor")
		hub.close()

		size(150, 44)
		hub.open(2)
		hub.search_results = { { title = "Native search cover", url = second_url } }
		hub.refresh()
		png_done(png)
		hub.refresh()
		local marks = api.nvim_buf_get_extmarks(hub.buf_id, require("yt-player.ui.window").ns, 0, -1, { details = true })
		local artwork_rows, column = 0, nil
		for _, mark in ipairs(marks) do
			local info = mark[4]
			if info.virt_text and info.virt_text[1][2] == "YtPlayerCoverImage" then
				artwork_rows = artwork_rows + 1
				column = column or info.virt_text_win_col
				check(info.virt_text_pos == "win_col" and vim.fn.strdisplaywidth(info.virt_text[1][1]) == 1,
					"Native Search cover did not use one fixed-column anchor cell")
			end
		end
		check(artwork_rows == 1 and column > 60, "Native Search cover drew more than one row of placeholders")
		local search_anchor = api.nvim_get_hl(0, { name = "YtPlayerCoverImage" }).fg
		player.open_float()
		png_done(png)
		player.refresh_float()
		local mini_anchor = api.nvim_get_hl(0, { name = "YtPlayerMiniCoverImage" }).fg
		check(mini_anchor and mini_anchor ~= search_anchor and transfers[4]:find("P=" .. mini_anchor .. ",Q=1,c=17,", 1, true),
			"Native mini cover did not get its own placement")
		local mini = fits(player.float.win_id, player.float.buf_id, true)
		check(mini[2]:find("  │ " .. vim.fn.nr2char(0x10EEEE), 1, true) == 1, "Mini cover anchor is misplaced")
		state.playlist_pos = 0
		player.refresh_float()
		check(transfers[5]:find("d=I,i=" .. mini_anchor .. ",", 1, true) and downloads[#downloads].url == first_url,
			"Skipping tracks did not replace the mini cover")
		api.nvim_win_close(player.float.win_id, true)
		check(cancelled[#downloads] and #transfers == 5 and api.nvim_get_hl(0, { name = "YtPlayerCoverImage" }).fg == search_anchor,
			"Closing the mini left a download running or disrupted Search")
		state.playlist_pos = 1
		hub.close()
		kitty.prepare, cover.png, api.nvim_ui_send = original_prepare, original_png, original_send
	end

	-- Search previews follow the selection independently of playback and share the Deck cache.
	vim.env.TMUX = nil
	cover.available = function() return false end
	state.connected = false
	local download_count, placed_count = #downloads, #placed
	local thumbnail = "https://i.ytimg.com/vi/fixture0004/hq720.jpg"
	size(150, 44)
	hub.open(2)
	hub.search_results = {
		{ title = "Skip past me", id = "fixture0003", thumbnail = "https://i.ytimg.com/vi/fixture0003/hq720.jpg" },
		{ title = "New preview", id = "fixture0004", thumbnail = thumbnail, upload_date = "20260306" },
		{ title = "From the Deck cache", url = second_url },
	}
	hub.refresh()
	hub.select(2)
	check(#downloads == download_count, "Quick selection changes started artwork downloads immediately")
	check(vim.wait(750, function() return #downloads > download_count end, 10), "Settled search result did not request a preview")
	local request = downloads[download_count + 1]
	check(request.command == "curl" and request.url == thumbnail, "Search ignored the selected thumbnail URL")
	vim.fn.writefile({ "\255\216\255fixture" }, request.opts.cwd .. "/cover.jpg", "b")
	request.opts.on_exit(download_count + 1, 0)
	hub.refresh()
	local search_slot = placed[placed_count + 1]
	local search_rows = fits(hub.win_id, hub.buf_id, true)
	local search_lines = table.concat(search_rows)
	check(search_slot, "Search did not place the selected artwork")
	local art_row = search_slot.y + 1
	local title_column = vim.fn.strdisplaywidth(search_rows[art_row]:sub(1, hub.pane_columns[art_row]))
	local pane_width = vim.fn.strdisplaywidth(search_rows[art_row]) - title_column - vim.fn.strdisplaywidth(" │")
	check(search_slot.x == title_column and search_slot.width == pane_width and search_slot.height >= 12,
		"Search artwork did not align with and fill Track Details")
	local details_row, shortcuts_row
	for row, line in ipairs(search_rows) do
		if line:find("TRACK DETAILS", 1, true) then details_row = row end
		if line:find("[Enter] Play  [a] Queue  [s] Save", 1, true) then shortcuts_row = row end
	end
	check(details_row and shortcuts_row and art_row + search_slot.height < details_row and details_row < shortcuts_row,
		"Search preview does not place the cover, details, and shortcuts in order")
	check(search_lines:find("TRACK DETAILS", 1, true) and search_lines:find("New preview", 1, true), "Preview hid track details")
	check(has_date("2026-03-06"), "Preview hid the publication date")
	selection_visible(1, 2)
	hub.select(3)
	check(#placed == placed_count + 2 and #downloads == download_count + 1, "Search refetched the Deck's cached cover")
	size(80, 24)
	check(#placed == placed_count + 2 and not require("yt-player.ui.artwork").hub:display("fixture0002"), "Compact Search retained an image without Track Details")
	size(150, 44)
	hub.select(1)
	check(vim.wait(750, function() return #downloads > download_count + 1 end, 10), "New preview did not start")
	local pending = download_count + 2
	downloads[pending].opts.on_exit(pending, 22)
	local fallback = downloads[pending + 1]
	check(fallback.command == "yt-dlp" and fallback.url == "https://www.youtube.com/watch?v=fixture0003", "Failed CDN preview did not fall back to yt-dlp")
	hub.select(2)
	check(cancelled[pending + 1], "Changing search selection kept a stale download running")
	fallback.opts.on_exit(pending + 1, 0)
	check(#downloads == pending + 1, "A late preview response started another download")
	hub.close()

	vim.env.TMUX = original_tmux
	cover.available, cover.decode = original_available, original_decode
	vim.fn.stdpath, vim.fn.executable = original_stdpath, original_executable
	vim.fn.jobstart, vim.fn.jobstop = original_jobstart, original_jobstop
	package.loaded.image = original_image
	vim.fn.delete(temporary_cache, "rf")
	print(string.format("UI regression checks passed (%d assertions)", checks))
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
	io.stderr:write(err .. "\n")
	vim.cmd("cquit 1")
else
	vim.cmd("qa!")
end
