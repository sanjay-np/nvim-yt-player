---@mod yt-player.ui.hub Unified keyboard-driven music hub
local M = {}

local uv = vim.uv or vim.loop
local utils = require("yt-player.utils")
local state_mod = require("yt-player.state")
local theme = require("yt-player.ui.theme")
local window = require("yt-player.ui.window")
local views = require("yt-player.ui.views")
local artwork = require("yt-player.ui.artwork")
local filter = require("yt-player.ui.filter")
local visualizer = require("yt-player.ui.components.visualizer")

M.win_id = nil
M.buf_id = nil
M.update_timer = nil
M.active_tab = 1 -- 1: Deck, 2: Search, 3: Queue, 4: Playlists, 5: History

-- Embedded Search Prompt Window & Buffer (Tab 2)
M.search_prompt_win = nil
M.search_prompt_buf = nil
M.search_query = ""
M.search_channel = nil -- { name, url } while the Search tab lists a channel's videos
M.search_results = {}
M.search_loading = false
M.search_loading_more = false
M.search_has_more = true
M.search_offset = 0 -- results requested so far
M.search_error = nil
M.search_selected_idx = 1
M.spinner_idx = 1
M.search_generation = 0
M.selection = { [1] = 1, [3] = 1, [5] = 1 }
M.item_rows = { {}, {} }
M.row_indices = { {}, {} }

-- Playlists state (Tab 4)
M.playlist_names = {}
M.selected_pl_idx = 1
M.selected_pl_track_idx = 1
M.playlist_col = 1 -- 1: left (playlists list), 2: right (tracks in playlist)

-- Filter text per list, see list_key(). A filtered list only hides rows: rows and
-- selections keep an item's real index, so every action works on the right item.
M.filters = {}
M.filter_prompt = nil
local is_closing = false

local TABS = {
	{ id = 1, name = "Deck", icon_key = "music" },
	{ id = 2, name = "Search", icon_key = "search" },
	{ id = 3, name = "Queue", icon_key = "queue" },
	{ id = 4, name = "Playlists", icon_key = "playlist" },
	{ id = 5, name = "History", icon_key = "history" },
}

--- Stop the in-flight yt-dlp search, if any. Only signal it: the spawn exit
--- callback closes the handle and pipes.
function M.stop_search_job()
	local handle = M.search_handle
	M.search_handle = nil
	if type(handle) == "number" then
		pcall(vim.fn.jobstop, handle)
	elseif handle then
		pcall(function()
			if not handle:is_closing() then
				handle:kill(15)
			end
		end)
	end
end

--- Load the first or next results of what the Search tab lists.
---@param append boolean|nil
local function load_results(append)
	M.search_generation = M.search_generation + 1
	local generation = M.search_generation
	M.search_error = nil
	if not append then
		M.search_results = {}
		M.search_selected_idx = 1
		M.search_has_more = true
		M.search_loading = true
		M.search_loading_more = false
	else
		M.search_loading_more = true
	end
	M.refresh()

	local offset = append and M.search_offset or 0
	local limit = math.max(1, tonumber(require("yt-player").config.search.limit) or 10)
	local search_mod = require("yt-player.search")
	-- The generation check drops a superseded search's results; also stop its
	-- yt-dlp so repeated searches don't leave processes running.
	M.stop_search_job()
	local function on_results(results, err)
		vim.schedule(function()
			if generation ~= M.search_generation then return end
			results = results or {}
			M.search_offset = offset + #results
			M.search_loading = false
			M.search_loading_more = false

			if err and err ~= "" and #results == 0 then
				M.search_error = err
				if append then
					M.search_has_more = false
				end
			else
				if append then
					if #results == 0 then
						M.search_has_more = false
					else
						-- YouTube may have reordered the results in the meantime.
						local listed = {}
						for _, item in ipairs(M.search_results) do listed[item.url] = true end
						for _, item in ipairs(results) do
							if not listed[item.url] then table.insert(M.search_results, item) end
						end
						if #results < limit then
							M.search_has_more = false
						end
					end
				else
					M.search_results = results
					M.search_has_more = (#results >= limit)
				end
			end
			M.refresh()
		end)
	end
	if M.search_channel then
		M.search_handle = search_mod.channel_videos(M.search_channel, limit, offset, on_results)
	else
		M.search_handle = search_mod.search(M.search_query, limit, offset, on_results)
	end
end

--- Execute a YouTube search within the Hub
---@param query string
function M.run_search(query)
	query = vim.trim(query or "")
	if query == "" then
		return
	end

	M.search_query, M.search_draft, M.search_channel = query, query, nil
	if M.search_prompt_buf and vim.api.nvim_buf_is_valid(M.search_prompt_buf) then
		vim.api.nvim_buf_set_lines(M.search_prompt_buf, 0, -1, false, { query })
	end
	load_results()
end

--- Load more search results (pagination) in the Hub search tab
function M.load_more_search()
	if M.active_tab ~= 2 then
		return
	end
	if M.search_loading or M.search_loading_more then
		return
	end
	if #M.search_results == 0 then
		return
	end
	if not M.search_has_more then
		vim.notify("YT Player: No more results available", vim.log.levels.INFO)
		return
	end
	load_results(true)
end

--- Reset search state (used when opening a fresh search)
function M.reset_search()
	M.search_generation = M.search_generation + 1
	M.search_draft = ""
	M.search_query, M.search_channel = "", nil
	M.search_results = {}
	M.search_error = nil
	M.search_selected_idx = 1
	M.search_has_more = true
	M.search_loading = false
	M.search_loading_more = false
end

--- Ensure the embedded search prompt window exists and is positioned correctly
---@param focus boolean|nil
function M.ensure_search_prompt(focus)
	if not M.win_id or not vim.api.nvim_win_is_valid(M.win_id) then
		return
	end

	local win_w = vim.api.nvim_win_get_width(M.win_id)
	if win_w < 24 or vim.api.nvim_win_get_height(M.win_id) < 8 then
		M.close_search_prompt()
		return
	end
	local p_w = math.max(1, win_w - 6)

	if M.search_prompt_win and vim.api.nvim_win_is_valid(M.search_prompt_win) then
		pcall(vim.api.nvim_win_set_config, M.search_prompt_win, {
			width = p_w,
			row = M.header_height or 2,
			col = 2,
			relative = "win",
			win = M.win_id,
			zindex = 60,
		})
		if focus then
			vim.api.nvim_set_current_win(M.search_prompt_win)
			vim.cmd("startinsert!")
		end
		return
	end

	if not M.search_prompt_buf or not vim.api.nvim_buf_is_valid(M.search_prompt_buf) then
		M.search_prompt_buf = vim.api.nvim_create_buf(false, true)
		vim.bo[M.search_prompt_buf].buftype = "nofile"
		vim.bo[M.search_prompt_buf].bufhidden = "wipe"
		vim.bo[M.search_prompt_buf].swapfile = false
	end

	vim.bo[M.search_prompt_buf].modifiable = true
	vim.api.nvim_buf_set_lines(M.search_prompt_buf, 0, -1, false, { M.search_draft or M.search_query or "" })

	local config = {
		relative = "win",
		win = M.win_id,
		row = M.header_height or 2,
		col = 2,
		width = p_w,
		height = 1,
		style = "minimal",
		border = (require("yt-player").config.ui or {}).border or "rounded",
		zindex = 60,
		title = string.format(" %s Search YouTube ", theme.icon("search")),
		title_pos = "left",
	}
	if vim.fn.has("nvim-0.10") == 1 then
		config.footer = utils.safe_truncate(" Enter Search · Tab Results · Esc Normal ", p_w)
		config.footer_pos = "right"
	end
	local p_win = vim.api.nvim_open_win(M.search_prompt_buf, focus == true, config)

	M.search_prompt_win = p_win
	vim.wo[p_win].winhighlight = "Normal:YtPlayerNormal,NormalNC:YtPlayerNormal,NormalFloat:YtPlayerNormal,FloatBorder:YtPlayerBorder,FloatTitle:YtPlayerTitle,FloatFooter:YtPlayerKeyHint"
	vim.wo[p_win].wrap = false
	vim.wo[p_win].number = false
	vim.wo[p_win].relativenumber = false
	vim.wo[p_win].signcolumn = "no"
	vim.wo[p_win].list = false

	local po = { buffer = M.search_prompt_buf, silent = true, noremap = true }
	vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
		buffer = M.search_prompt_buf,
		callback = function(event)
			M.search_draft = vim.api.nvim_buf_get_lines(event.buf, 0, 1, false)[1] or ""
		end,
	})

	local function submit_search()
		local lines = vim.api.nvim_buf_get_lines(M.search_prompt_buf, 0, 1, false)
		local q = vim.trim(lines[1] or "")
		if q ~= "" then
			M.run_search(q)
		end
		if M.win_id and vim.api.nvim_win_is_valid(M.win_id) then
			vim.cmd("stopinsert")
			vim.api.nvim_set_current_win(M.win_id)
			M.focus_selection()
		end
	end

	vim.keymap.set({ "n", "i" }, "<CR>", submit_search, po)

	local function jump_to_results()
		if M.win_id and vim.api.nvim_win_is_valid(M.win_id) then
			vim.cmd("stopinsert")
			vim.api.nvim_set_current_win(M.win_id)
			M.focus_selection()
		end
	end

	vim.keymap.set({ "n", "i" }, "<Down>", jump_to_results, po)
	vim.keymap.set({ "n", "i" }, "<C-j>", jump_to_results, po)
	vim.keymap.set({ "n", "i" }, "<Tab>", jump_to_results, po)
	vim.keymap.set("n", "j", jump_to_results, po)

	vim.keymap.set("n", "<Esc>", function()
		if M.win_id and vim.api.nvim_win_is_valid(M.win_id) then
			vim.api.nvim_set_current_win(M.win_id)
		end
	end, po)

	vim.keymap.set("n", "q", function()
		M.close()
	end, po)

	if focus then
		vim.cmd("startinsert!")
	end
end

--- Close the embedded search prompt window
function M.close_search_prompt()
	if M.search_prompt_buf and vim.api.nvim_buf_is_valid(M.search_prompt_buf) then
		M.search_draft = vim.api.nvim_buf_get_lines(M.search_prompt_buf, 0, 1, false)[1] or ""
	end
	if M.search_prompt_win and vim.api.nvim_win_is_valid(M.search_prompt_win) then
		pcall(vim.api.nvim_win_close, M.search_prompt_win, true)
	end
	M.search_prompt_win = nil
end

--- The list the cursor is in: its tab, or the active pane on the Playlists tab.
---@return number|string  1, 2, 3, 5, "names" or "tracks"
function M.list_key()
	if M.active_tab ~= 4 then return M.active_tab end
	return M.playlist_col == 2 and "tracks" or "names"
end

--- Real indices of the items a filter leaves, nil when the list isn't filtered.
function M.visible(key, items)
	local query = M.filters[key]
	return query and filter.match(items, query)
end

--- Name of the selected playlist, nil if the filter hides them all.
function M.selected_playlist()
	local visible = M.visible("names", M.playlist_names)
	if visible and not vim.tbl_contains(visible, M.selected_pl_idx) then return nil end
	return M.playlist_names[M.selected_pl_idx]
end

--- Select a playlist; what was selected or filtered in the last one is void.
function M.set_playlist(index)
	if index == M.selected_pl_idx then return end
	M.selected_pl_idx, M.selected_pl_track_idx = index, 1
	M.filters.tracks = nil
end

local function list_items(key)
	if key == 1 or key == 3 then return state_mod.get_current().playlist or {} end
	if key == 2 then return M.search_results end
	if key == 5 then return require("yt-player.history").get() end
	if key == "names" then return M.playlist_names end
	local name = M.selected_playlist()
	return name and require("yt-player.playlists").get_all()[name] or {}
end

local function set_index(key, index)
	if key == 2 then M.search_selected_idx = index
	elseif key == "names" then M.set_playlist(index)
	elseif key == "tracks" then M.selected_pl_track_idx = index
	else M.selection[key] = index end
end

--- Get the selected item independently of the current viewport. There is none
--- while the filter hides it, so no action can hit a track nobody sees.
local function get_selected_index()
	local key = M.list_key()
	local index = M.selection[key]
	if key == 2 then index = M.search_selected_idx
	elseif key == "names" then index = M.selected_pl_idx
	elseif key == "tracks" then index = M.selected_pl_track_idx end
	local items = list_items(key)
	local visible = M.visible(key, items)
	local item = (not visible or vim.tbl_contains(visible, index)) and items[index] or nil
	return index, item, key == "tracks" and M.selected_playlist() or nil
end

local function item_count()
	return #list_items(M.list_key())
end

--- Keep an index inside its list and, if filtered, on an item that is visible.
function M.snap(index, items, visible)
	for _, candidate in ipairs(visible or {}) do
		if candidate >= index then return candidate end
	end
	if visible and #visible > 0 then return visible[#visible] end
	return math.max(1, math.min(index, math.max(1, #items)))
end

--- Move the selection over the items that are visible.
local function step(delta)
	local index = get_selected_index() or 1
	local key = M.list_key()
	local visible = M.visible(key, list_items(key))
	if visible then
		local position = vim.fn.index(visible, index) + 1 + delta
		index = visible[math.max(1, math.min(position, #visible))] or index
	else
		index = index + delta
	end
	M.select(index)
end

function M.focus_selection()
	if not M.win_id or not vim.api.nvim_win_is_valid(M.win_id) then return end
	local index = get_selected_index()
	local column = M.active_tab == 4 and M.playlist_col or 1
	local row = M.item_rows[column][index]
	if not row then row = math.min(3, vim.api.nvim_buf_line_count(M.buf_id)) end
	local col = 0
	if column == 2 and vim.api.nvim_win_get_width(M.win_id) >= 80 then
		col = (M.pane_columns or {})[row] or 0
	end
	pcall(vim.api.nvim_win_set_cursor, M.win_id, { row, col })
end

function M.select(index)
	set_index(M.list_key(), math.max(1, math.min(index, math.max(1, item_count()))))
	M.refresh()
end

--- Select an item, dropping a filter that hides it.
local function reveal(key, index)
	set_index(key, index)
	local visible = M.visible(key, list_items(key))
	if visible and not vim.tbl_contains(visible, index) then M.filters[key] = nil end
end

local function close_filter_prompt()
	if M.filter_prompt then M.filter_prompt.close(true, false) end
end

--- Narrow down the current list while typing.
function M.edit_filter()
	local key = M.list_key()
	-- Search results come from YouTube; `/` refines those.
	if key == 2 or M.filter_prompt or #list_items(key) == 0 then return end
	M.filters[key] = M.filters[key] or ""
	M.refresh()
	if not M.filter_slot then
		M.filters[key] = nil
		return
	end
	M.filter_prompt = filter.open(M.win_id, M.filter_slot, M.filters[key], function(text)
		if M.filters[key] == text then return end
		M.filters[key] = text
		-- Keep the selected item while it matches, otherwise take the first match.
		local visible = M.visible(key, list_items(key))
		if visible and #visible > 0 and not vim.tbl_contains(visible, (get_selected_index())) then
			set_index(key, visible[1])
		end
		M.refresh()
	end, function(keep, refocus)
		M.filter_prompt = nil
		if not keep or vim.trim(M.filters[key] or "") == "" then M.filters[key] = nil end
		if is_closing or not M.win_id or not vim.api.nvim_win_is_valid(M.win_id) then return end
		if refocus then vim.api.nvim_set_current_win(M.win_id) end
		M.refresh()
	end)
	M.filter_prompt.key = key
	M.refresh()
end

function M.switch_tab(index)
	M.active_tab = index
	M.playlist_col = 1
	M.refresh()
	if index == 2 then M.ensure_search_prompt(true) end
end

--- List more videos from the channel of a track in the Search tab.
---@param item table { url|filename: string, channel_url?: string }
function M.show_channel(item)
	if not item.channel_url and not utils.extract_video_id(item.url or item.filename or "") then
		vim.notify("YT Player: This track is not from a YouTube channel", vim.log.levels.WARN)
		return
	end
	if not M.win_id or not vim.api.nvim_win_is_valid(M.win_id) or not window.is_visible(M.win_id) then M.open(1) end
	close_filter_prompt()
	M.stop_search_job()
	M.search_generation = M.search_generation + 1
	local generation = M.search_generation
	-- Shown while the channel is looked up; that is only needed for tracks that
	-- don't come from a search.
	M.search_channel, M.search_results, M.search_selected_idx = {}, {}, 1
	M.search_error, M.search_loading, M.search_loading_more = nil, true, false
	M.active_tab = 2
	vim.api.nvim_set_current_win(M.win_id)
	M.refresh()
	local job = require("yt-player.search").find_channel(item, function(channel)
		if generation ~= M.search_generation then return end
		M.search_handle = nil
		if channel then
			M.search_channel = channel
			load_results()
		else
			M.search_loading, M.search_error = false, "Could not find the channel of this track."
			M.refresh()
		end
	end)
	if job then M.search_handle = job end
end

local hints = {
	" [Space] Pause  [/] Search  [Enter] Play  [?] Help  [q] Close ",
	" [Enter] Play  [P] Next  [C] Channel  [L] More  [?] Help ",
	" [Enter] Play  [P] Next  [dd] Remove  [f] Filter  [?] Help ",
	" [Tab] Pane  [Enter] Play  [P] Next  [f] Filter  [?] Help ",
	" [Enter] Replay  [P] Next  [a] Queue  [f] Filter  [?] Help ",
}

local date_request
local function update_search_date(item)
	if date_request and date_request.item ~= item then
		local job = date_request.job
		date_request = nil
		if job then pcall(vim.fn.jobstop, job) end
	end
	if not item or item.upload_date then return end
	if not date_request then
		local id = artwork.search_id(item)
		if not id then return end
		date_request = { item = item, id = id, fetch_at = uv.now() + 350 }
	end
	-- Use the hub's refresh timer to debounce selection changes. A failed
	-- lookup stays idle until the user leaves this result.
	local request = date_request
	if request.fetch_at and uv.now() >= request.fetch_at then
		request.fetch_at = nil
		request.job = require("yt-player.search").fetch_upload_date(request.id, function(date)
			if date_request ~= request then return end
			request.job = nil
			item.upload_date = date
		end)
	end
end

--- Render one bounded viewport, keeping tabs and search input visible.
function M.refresh()
	if not M.win_id or not vim.api.nvim_win_is_valid(M.win_id) then return end
	local key = M.list_key()
	if M.filter_prompt and M.filter_prompt.key ~= key then close_filter_prompt() end
	local index = get_selected_index() or 1
	if M.active_tab ~= 4 then -- the view does this for both playlist panes
		local items = list_items(key)
		index = M.snap(index, items, M.visible(key, items))
		set_index(key, index)
	end
	local width = vim.api.nvim_win_get_width(M.win_id)
	local height = vim.api.nvim_win_get_height(M.win_id)
	local cover_id, preview
	local visible = not M.help and window.is_visible(M.win_id)
	if require("yt-player").config.ui.cover_art and visible then
		if M.active_tab == 1 then
			cover_id = artwork.video_id(state_mod.get_current())
		elseif M.active_tab == 2 then
			preview = M.search_results[index]
			cover_id = artwork.search_id(preview)
		end
	end
	local cover_visible, cover_frame = artwork.hub:display(cover_id)
	local cover = cover_id and { visible = cover_visible, frame = cover_frame } or nil
	local lines, highlights, rows, indices, art_slot, details_item = views.render(M, width, height, cover)
	update_search_date(visible and details_item or nil)
	M.item_rows, M.row_indices = rows, indices
	window.render(M.buf_id, lines, highlights)
	local footer = width >= 64 and hints[M.active_tab] or " [/] Search  [?] Help  [q] Close "
	if M.filter_prompt then footer = " [Enter] Done  [Esc] Clear filter "
	elseif M.filters[key] then footer = " [f] Edit filter  [Esc] Clear filter  [?] Help " end
	window.set_footer(M.win_id, footer)
	M.focus_selection()
	vim.api.nvim_win_call(M.win_id, function()
		vim.fn.winrestview({ topline = 1, leftcol = 0 })
	end)
	artwork.hub:update(cover_id, art_slot, M.win_id, M.buf_id, preview)
	if M.filter_prompt then
		if M.filter_slot then M.filter_prompt.place(M.filter_slot) else close_filter_prompt() end
	end
	if M.active_tab == 2 then M.ensure_search_prompt(false) else M.close_search_prompt() end
end

function M.show_help()
	if M.help then window.safe_close(M.help.win, M.help.buf); M.help = nil; return end
	artwork.hub:clear()
	local lines = {
		"  NAVIGATION",
		"  1–5 / Tab / Shift-Tab   Switch tabs / playlist panes",
		"  j/k / arrows            Select a track or playlist",
		"  Ctrl-d/u / PageDown/Up  Move a page",
		"  gg / G                  First / last item",
		"  f                       Filter this list (Esc clears)",
		"  / / i                   Focus YouTube search",
		"",
		"  PLAYBACK",
		"  Space / p               Toggle play / pause",
		"  n / b                   Next / previous track",
		"  h/l                     Seek 5s (playlist pane: switch pane)",
		"  [ / ] / c               Previous / next / all chapters",
		"  0                       Start the track over",
		"  +/- / m / e             Adjust volume / mute / even volume",
		"  < / >                   Adjust playback speed",
		"  r / R / v               Radio / cycle repeat / visualizer",
		"",
		"  SELECTION",
		"  Enter                   Play selected track / playlist",
		"  a                       Queue selection (Deck/Queue: save)",
		"  P                       Play selected track / playlist next",
		"  s                       Save selected track to a playlist",
		"  C                       More from this track's channel",
		"  W                       Save the whole queue as a playlist",
		"  dd                      Remove queue / playlist selection",
		"  u                       Undo removing",
		"  J/K / S                 Move queue or playlist track / shuffle",
		"  L                       Load more search results",
		"  N / r                   Create / rename a playlist",
		"",
		"  q / Esc                 Close this window",
	}
	M.help = window.open_float({ width = 66, height = #lines, title = " Player shortcuts ", enter = true, zindex = 70 })
	local help = M.help
	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = help.buf, once = true,
		callback = function()
			window.forget(help.win, help.buf)
			if M.help == help then M.help = nil end
		end,
	})
	for index, line in ipairs(lines) do lines[index] = utils.safe_truncate(line, vim.api.nvim_win_get_width(M.help.win)) end
	window.render(M.help.buf, lines)
	for _, key in ipairs({ "q", "<Esc>", "?" }) do
		vim.keymap.set("n", key, function()
			if M.help then window.safe_close(M.help.win, M.help.buf); M.help = nil end
		end, { buffer = M.help.buf, silent = true })
	end
end

local function save_playlists(lists, name)
	local path = vim.fn.stdpath("data") .. "/yt-player-playlists.json"
	if not utils.atomic_write_json(path, lists) then
		vim.notify("YT Player: Could not save playlists", vim.log.levels.ERROR)
		return false
	end
	local names = vim.tbl_keys(lists)
	table.sort(names)
	M.selected_pl_idx = math.max(1, vim.fn.index(names, name) + 1)
	M.selected_pl_track_idx = 1
	M.filters.names, M.filters.tracks = nil, nil -- show the new name
	M.refresh()
	return true
end

local function setup_hub_keymaps()
	local o = { buffer = M.buf_id, silent = true, noremap = true }

	vim.keymap.set("n", "q", M.close, o)
	vim.keymap.set("n", "<Esc>", function()
		local key = M.list_key()
		if not M.filters[key] then return M.close() end
		M.filters[key] = nil
		M.refresh()
	end, o)
	vim.keymap.set("n", "f", M.edit_filter, o)
	require("yt-player.chapters").set_keymaps(o, M.refresh)

	-- Navigation moves through data, never through headings or empty rows.
	for i = 1, 5 do
		vim.keymap.set("n", tostring(i), function() M.switch_tab(i) end, o)
	end
	local function move(delta)
		return function() step(delta) end
	end
	for _, key in ipairs({ "j", "<Down>" }) do vim.keymap.set("n", key, move(1), o) end
	for _, key in ipairs({ "k", "<Up>" }) do vim.keymap.set("n", key, move(-1), o) end
	for _, pair in ipairs({ { "<C-d>", 1 }, { "<PageDown>", 1 }, { "<C-u>", -1 }, { "<PageUp>", -1 } }) do
		vim.keymap.set("n", pair[1], function()
			local page = math.max(1, math.floor(vim.api.nvim_win_get_height(M.win_id) / 2))
			step(pair[2] * page)
		end, o)
	end
	vim.keymap.set("n", "gg", function() M.select(1) end, o)
	vim.keymap.set("n", "G", function() M.select(item_count()) end, o)
	vim.keymap.set("n", "<Tab>", function()
		if M.active_tab == 4 and M.playlist_col == 1 then M.playlist_col = 2; M.refresh()
		else M.switch_tab(M.active_tab % #TABS + 1) end
	end, o)
	vim.keymap.set("n", "<S-Tab>", function()
		if M.active_tab == 4 and M.playlist_col == 2 then M.playlist_col = 1; M.refresh()
		else M.switch_tab((M.active_tab - 2 + #TABS) % #TABS + 1) end
	end, o)
	vim.keymap.set("n", "?", M.show_help, o)
	local function playback(command)
		return function()
			require("yt-player").command(command)
			vim.defer_fn(M.refresh, 150)
		end
	end
	vim.keymap.set("n", "p", playback({ "cycle", "pause" }), o)
	vim.keymap.set("n", "m", playback({ "cycle", "mute" }), o)
	vim.keymap.set("n", "0", playback({ "seek", 0, "absolute" }), o)
	vim.keymap.set("n", "e", function()
		require("yt-player.even_volume").toggle()
		vim.defer_fn(M.refresh, 150)
	end, o)
	vim.keymap.set("n", ">", playback({ "add", "speed", 0.25 }), o)
	vim.keymap.set("n", "<", playback({ "add", "speed", -0.25 }), o)
	for _, pair in ipairs({ { "h", -5, 1 }, { "l", 5, 2 } }) do
		vim.keymap.set("n", pair[1], function()
			if M.active_tab == 4 then M.playlist_col = pair[3]; M.refresh()
			else playback({ "seek", pair[2], "relative" })() end
		end, o)
	end
	vim.keymap.set("n", "v", function() visualizer.cycle_style(); M.refresh() end, o)
	vim.keymap.set("n", "S", function()
		if M.active_tab == 1 or M.active_tab == 3 then playback({ "playlist-shuffle" })() end
	end, o)
	vim.keymap.set("n", "R", function()
		require("yt-player").cycle_repeat()
		vim.defer_fn(M.refresh, 150)
	end, o)
	vim.keymap.set("n", "s", function()
		local _, item = get_selected_index()
		if type(item) == "table" and (item.url or item.filename) then
			local playlists = require("yt-player.playlists")
			playlists.prompt_save(playlists.describe(item))
		end
	end, o)

	vim.keymap.set("n", "C", function()
		local _, item = get_selected_index()
		if type(item) == "table" then M.show_channel(item) end
	end, o)

	-- Essential Playback Controls
	vim.keymap.set("n", "<Space>", function()
		require("yt-player").command({ "cycle", "pause" })
		vim.defer_fn(M.refresh, 150)
	end, o)

	vim.keymap.set("n", "n", function()
		require("yt-player").command({ "playlist-next", "weak" })
		vim.defer_fn(M.refresh, 300)
	end, o)

	vim.keymap.set("n", "b", function()
		require("yt-player").command({ "playlist-prev", "weak" })
		vim.defer_fn(M.refresh, 300)
	end, o)

	vim.keymap.set("n", "+", function()
		require("yt-player").command({ "add", "volume", 5 })
		vim.defer_fn(M.refresh, 150)
	end, o)

	vim.keymap.set("n", "-", function()
		require("yt-player").command({ "add", "volume", -5 })
		vim.defer_fn(M.refresh, 150)
	end, o)

	-- Search Input trigger 'i' or '/': Focuses search prompt bar
	local function focus_search_prompt()
		if M.active_tab ~= 2 then
			M.active_tab = 2
			M.refresh()
		end
		M.ensure_search_prompt(true)
	end
	vim.keymap.set("n", "i", focus_search_prompt, o)
	vim.keymap.set("n", "/", focus_search_prompt, o)

	-- Action key '<CR>' (Contextual per tab)
	vim.keymap.set("n", "<CR>", function()
		if M.active_tab == 1 or M.active_tab == 3 then
			local idx, item = get_selected_index()
			if item then
				require("yt-player.mpv").send_command({ "playlist-play-index", idx - 1 })
				vim.defer_fn(M.refresh, 250)
			end
		elseif M.active_tab == 2 then
			local _, item = get_selected_index()
			if item and item.url then
				if require("yt-player").load(item.url, item) == false then return end
				local clean_t = utils.resolve_title(item)
				vim.notify(string.format("YT Player: Playing '%s'", utils.safe_truncate(clean_t, 40)), vim.log.levels.INFO)
				vim.defer_fn(M.refresh, 300)
			else
				M.ensure_search_prompt(true)
			end
		elseif M.active_tab == 4 then
			local _, item = get_selected_index()
			if M.playlist_col == 1 and item and type(item) == "string" then
				require("yt-player.playlists").play_all(item)
				vim.defer_fn(M.refresh, 350)
			elseif M.playlist_col == 2 and item and item.url then
				if require("yt-player").load(item.url, item) == false then
					vim.notify("YT Player: Could not play the selected track", vim.log.levels.ERROR)
					return
				end
				vim.defer_fn(M.refresh, 350)
			end
		elseif M.active_tab == 5 then
			local _, hist_item = get_selected_index()
			if hist_item and hist_item.url then
				if require("yt-player").load(hist_item.url, hist_item) == false then
					vim.notify("YT Player: Could not play the selected track", vim.log.levels.ERROR)
					return
				end
				vim.defer_fn(M.refresh, 350)
			end
		end
	end, o)

	-- Append / Save key 'a'
	local function append_selection()
		if M.active_tab == 1 or M.active_tab == 3 then
			local _, item = get_selected_index()
			if item then
				local playlists = require("yt-player.playlists")
				playlists.prompt_save(playlists.describe(item))
			end
		elseif M.active_tab == 2 then
			local _, item = get_selected_index()
			if item and item.url then
				if require("yt-player").queue(item, true) == false then return end
				local clean_t = utils.resolve_title(item)
				vim.notify(string.format("YT Player: Queued '%s'", utils.safe_truncate(clean_t, 35)), vim.log.levels.INFO)
				vim.defer_fn(M.refresh, 200)
			end
		elseif M.active_tab == 4 then
			local _, item = get_selected_index()
			if M.playlist_col == 1 and item and type(item) == "string" then
				require("yt-player.playlists").queue_all(item)
				vim.defer_fn(M.refresh, 250)
			elseif M.playlist_col == 2 and item and item.url then
				if require("yt-player").queue(item, true) == false then
					vim.notify("YT Player: Could not queue the selected track", vim.log.levels.ERROR)
					return
				end
				vim.defer_fn(M.refresh, 250)
			end
		elseif M.active_tab == 5 then
			local _, hist_item = get_selected_index()
			if hist_item and hist_item.url then
				if require("yt-player").queue(hist_item, true) == false then
					vim.notify("YT Player: Could not queue the selected track", vim.log.levels.ERROR)
					return
				end
				vim.defer_fn(M.refresh, 250)
			end
		end
	end
	for _, key in ipairs({ "a", "A", "<C-a>" }) do vim.keymap.set("n", key, append_selection, o) end

	-- Play the selection right after the current track
	vim.keymap.set("n", "P", function()
		local index, item = get_selected_index()
		if not item then return end
		local name = type(item) == "string" and item or utils.resolve_title(item)
		if M.active_tab == 1 or M.active_tab == 3 then
			local tab, current = M.active_tab, state_mod.get_current().playlist_pos or 0
			local command
			if current < 0 then
				command = { "playlist-play-index", index - 1 } -- nothing to come after
			elseif index - 1 == current then
				vim.notify("YT Player: This track is already playing", vim.log.levels.INFO)
				return
			elseif index - 1 ~= current + 1 then
				command = { "playlist-move", index - 1, current + 1 }
				-- Keep the moved track selected; it shifts the current one if it was above it.
				M.selection[tab] = index - 1 < current and current + 1 or current + 2
			end
			if command and not require("yt-player.mpv").send_command(command) then return end
		else
			local tracks = { item }
			if type(item) == "string" then
				tracks = require("yt-player.playlists").get_all()[item] or {}
				if #tracks == 0 then
					vim.notify("YT Player: Playlist is empty", vim.log.levels.WARN)
					return
				end
			end
			local queued = require("yt-player").play_next(tracks)
			if queued < #tracks then
				vim.notify(string.format("YT Player: Could only queue %d of %d tracks", queued, #tracks), vim.log.levels.ERROR)
				return
			end
		end
		vim.notify(string.format("YT Player: Playing next '%s'", utils.safe_truncate(name, 35)), vim.log.levels.INFO)
		vim.defer_fn(M.refresh, 200)
	end, o)

	vim.keymap.set("n", "W", function()
		if M.active_tab == 1 or M.active_tab == 3 then
			require("yt-player.playlists").prompt_save_queue()
		end
	end, o)

	-- Load more search results 'L' on Search tab
	vim.keymap.set("n", "L", function()
		if M.active_tab == 2 then
			M.load_more_search()
		end
	end, o)

	-- Remove only after a complete dd command.
	vim.keymap.set("n", "dd", function()
		if M.active_tab == 1 or M.active_tab == 3 then
			local idx, item = get_selected_index()
			if item then
				require("yt-player").remove(idx)
				M.refresh()
			end
		elseif M.active_tab == 4 then
			local _, item, parent_pl = get_selected_index()
			if M.playlist_col == 1 and item and type(item) == "string" then
				vim.ui.select({ "Cancel", "Delete playlist" }, { prompt = "Delete “" .. item .. "”?" }, function(choice)
					if choice == "Delete playlist" and require("yt-player.playlists").remove_something(item) then
						-- The next playlist takes its place in the list.
						M.selected_pl_track_idx, M.filters.tracks = 1, nil
						M.refresh()
						vim.cmd("redraw") -- below the question, the message would need an Enter
						vim.notify(string.format("YT Player: Deleted '%s'. Press u to undo", item), vim.log.levels.INFO)
					end
				end)
			elseif M.playlist_col == 2 and item and parent_pl then
				if require("yt-player.playlists").remove_something(parent_pl, item.url) then
					vim.notify("YT Player: Removed track from playlist. Press u to undo", vim.log.levels.INFO)
				end
				vim.defer_fn(M.refresh, 150)
			end
		end
	end, o)

	-- Undo what dd did on this tab.
	vim.keymap.set("n", "u", function()
		if M.active_tab == 1 or M.active_tab == 3 then
			local index = require("yt-player").undo_remove()
			if index then reveal(M.active_tab, index) end
		elseif M.active_tab == 4 then
			local name, index = require("yt-player.playlists").undo_remove()
			if not name then return end
			M.refresh() -- lists a restored playlist again
			reveal("names", vim.fn.index(M.playlist_names, name) + 1)
			M.playlist_col = index and 2 or 1
			if index then reveal("tracks", index)
			else M.selected_pl_track_idx, M.filters.tracks = 1, nil end
		end
		M.refresh()
	end, o)

	-- Keep the moved track selected, for the queue until mpv has updated it.
	for _, pair in ipairs({ { "J", 1 }, { "K", -1 } }) do
		vim.keymap.set("n", pair[1], function()
			local key = M.list_key()
			if key ~= 1 and key ~= 3 and key ~= "tracks" then return end
			if M.filters[key] then
				-- The neighbours a track would trade places with are hidden.
				vim.notify("YT Player: Clear the filter to move tracks", vim.log.levels.INFO)
				return
			end
			local index, item, playlist = get_selected_index()
			local target = index + pair[2]
			if not item or target < 1 or target > item_count() then return end
			if key == "tracks" then
				if require("yt-player.playlists").move_track(playlist, index, pair[2], item.url) then set_index(key, target) end
				M.refresh()
				return
			end
			require("yt-player.mpv").send_command({ "playlist-move", index - 1, pair[2] > 0 and index + 1 or index - 2 })
			set_index(key, target)
			vim.defer_fn(M.refresh, 150)
		end, o)
	end

	-- New playlist 'N' on Playlists tab
	vim.keymap.set("n", "N", function()
		if M.active_tab == 4 then
			vim.ui.input({ prompt = "New Playlist Name: " }, function(input)
				if input and vim.trim(input) ~= "" then
					local pl_mod = require("yt-player.playlists")
					local lists = vim.tbl_extend("force", {}, pl_mod.get_all())
					local name = vim.trim(input)
					if lists[name] then
						vim.notify("YT Player: A playlist with that name already exists", vim.log.levels.WARN)
						return
					end
					lists[name] = {}
					if save_playlists(lists, name) then
						vim.notify(string.format("YT Player: Created playlist '%s'", name), vim.log.levels.INFO)
					end
				end
			end)
		end
	end, o)

	-- Rename playlist 'r' on Playlists tab (works from either pane)
	vim.keymap.set("n", "r", function()
		if M.active_tab == 4 then
			local pl_name = M.selected_playlist()
			if pl_name and type(pl_name) == "string" then
				vim.ui.input({ prompt = "Rename playlist: ", default = pl_name }, function(input)
					if input and vim.trim(input) ~= "" and vim.trim(input) ~= pl_name then
						local pl_mod = require("yt-player.playlists")
						local lists = vim.tbl_extend("force", {}, pl_mod.get_all())
						if lists[vim.trim(input)] then
							vim.notify("YT Player: A playlist with that name already exists", vim.log.levels.WARN)
							return
						end
						lists[vim.trim(input)] = lists[pl_name]
						lists[pl_name] = nil
						if save_playlists(lists, vim.trim(input)) then
							pl_mod.renamed(pl_name, vim.trim(input))
							vim.notify(string.format("YT Player: Renamed to '%s'", vim.trim(input)), vim.log.levels.INFO)
						end
					end
				end)
			end
		else
			require("yt-player.radio").toggle()
			M.refresh()
		end
	end, o)
end

--- Open the UI Hub. Defaults to Deck tab (1) when opened fresh.
---@param tab_idx number|nil
---@param search_query string|nil
function M.open(tab_idx, search_query)
	-- The hub float lives in one tabpage. Opened from another tab, reopen it
	-- here instead of jumping back to (or toggling) the hidden one.
	if M.win_id and vim.api.nvim_win_is_valid(M.win_id) and not window.is_visible(M.win_id) then
		M.close()
	end
	-- Show the shared player if another Neovim started it after this one launched
	require("yt-player.mpv").attach_if_running()
	if tab_idx and tab_idx >= 1 and tab_idx <= #TABS then
		M.active_tab = tab_idx
	elseif not tab_idx and (not M.win_id or not vim.api.nvim_win_is_valid(M.win_id)) then
		M.active_tab = 1
	end
	local query = vim.trim(search_query or "")
	if query ~= "" then M.active_tab = 2 end
	if M.win_id and vim.api.nvim_win_is_valid(M.win_id) then
		vim.api.nvim_set_current_win(M.win_id)
		M.refresh()
		if query ~= "" then M.run_search(query)
		elseif M.active_tab == 2 then M.ensure_search_prompt(true) end
		return
	end
	local ui_config = require("yt-player").config.ui or {}
	if M.visualizer_config ~= ui_config.visualizer then
		visualizer.current_style = ui_config.visualizer or "wave"
		M.visualizer_config = ui_config.visualizer
	end
	local info = window.open_float({
		width = math.min(144, math.floor(vim.o.columns * 0.94)),
		height = math.min(44, math.floor(vim.o.lines * 0.92)),
		title = " " .. theme.icon("music") .. " YT PLAYER ",
		border = ui_config.border, cursorline = true,
	})
	M.win_id, M.buf_id = info.win, info.buf
	vim.bo[M.buf_id].filetype = "yt-player-ui"
	vim.wo[M.win_id].scrolloff = 0
	vim.wo[M.win_id].sidescrolloff = 0
	setup_hub_keymaps()
	M.refresh()
	if query ~= "" then M.run_search(query)
	elseif M.active_tab == 2 then M.ensure_search_prompt(true) end

	local group = vim.api.nvim_create_augroup("YTPlayerHub", { clear = true })
	vim.api.nvim_create_autocmd("CursorMoved", {
		group = group, buffer = M.buf_id,
		callback = function()
			if not M.win_id or not vim.api.nvim_win_is_valid(M.win_id) then return end
			local cursor = vim.api.nvim_win_get_cursor(M.win_id)
			local column = M.active_tab == 4 and M.playlist_col or 1
			if M.active_tab == 4 and vim.api.nvim_win_get_width(M.win_id) >= 80 then
				local finish = (M.pane_columns or {})[cursor[1]]
				if finish then column = cursor[2] >= finish and 2 or 1 end
				M.playlist_col = column
			end
			local index = M.row_indices[column][cursor[1]]
			if index and index ~= get_selected_index() then M.select(index) end
		end,
	})
	vim.api.nvim_create_autocmd("VimResized", {
		group = group,
		callback = function()
			if not M.win_id or not vim.api.nvim_win_is_valid(M.win_id) then return end
			window.resize(M.win_id, math.min(144, math.floor(vim.o.columns * 0.94)), math.min(44, math.floor(vim.o.lines * 0.92)))
			if M.help and vim.api.nvim_win_is_valid(M.help.win) then
				window.resize(M.help.win, 66, vim.api.nvim_buf_line_count(M.help.buf))
			end
			M.refresh()
		end,
	})
	vim.api.nvim_create_autocmd({ "TabLeave", "VimLeavePre", "ColorScheme" }, { group = group, callback = function() artwork.hub:clear() end })
	M.update_timer = uv.new_timer()
	M.update_timer:start(250, 250, vim.schedule_wrap(function()
		if M.win_id and vim.api.nvim_win_is_valid(M.win_id) then M.refresh() else M.close() end
	end))
	vim.api.nvim_create_autocmd("BufWipeout", {
		group = group, buffer = M.buf_id, once = true,
		callback = function() M.close(true) end,
	})
end

--- Open the manager and use the same sorted names as the rendered playlist pane.
function M.open_playlists(name)
	M.open(4)
	if not name or name == "" then return end

	-- Earlier words may differ in case after completion.
	local match, ambiguous = require("yt-player.playlists").find_name(name)
	if ambiguous then
		vim.notify("YT Control: Ambiguous playlist name '" .. name .. "'", vim.log.levels.WARN)
		return
	elseif not match then
		vim.notify("YT Control: Playlist not found '" .. name .. "'", vim.log.levels.WARN)
		return
	end
	M.playlist_col = 1
	M.selected_pl_track_idx = 1
	M.filters.names, M.filters.tracks = nil, nil
	M.select(vim.fn.index(M.playlist_names, match) + 1)
end

function M.close(wiping)
	if is_closing then return end
	is_closing = true
	artwork.hub:clear()
	update_search_date(nil)
	M.search_generation = M.search_generation + 1
	M.stop_search_job()
	M.search_loading, M.search_loading_more = false, false
	M.close_search_prompt()
	close_filter_prompt()
	M.filters = {}
	if M.search_prompt_buf and vim.api.nvim_buf_is_valid(M.search_prompt_buf) then
		pcall(vim.api.nvim_buf_delete, M.search_prompt_buf, { force = true })
	end
	M.search_prompt_buf = nil
	M.reset_search()
	M.active_tab = 1
	if M.help then window.safe_close(M.help.win, M.help.buf); M.help = nil end
	if M.update_timer then
		M.update_timer:stop()
		M.update_timer:close()
		M.update_timer = nil
	end
	local win, buf = M.win_id, M.buf_id
	M.win_id, M.buf_id = nil, nil
	if wiping then window.forget(win, buf) else window.safe_close(win, buf) end
	pcall(vim.api.nvim_del_augroup_by_name, "YTPlayerHub")
	is_closing = false
end

function M.toggle(tab_idx, search_query)
	if window.is_visible(M.win_id) and (not tab_idx or tab_idx == M.active_tab) and not search_query then
		M.close()
	else M.open(tab_idx, search_query) end
end

return M
