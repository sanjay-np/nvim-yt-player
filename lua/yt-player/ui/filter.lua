---@mod yt-player.ui.filter Narrow down a list while typing
local M = {}

local uv = vim.uv or vim.loop
local utils = require("yt-player.utils")
local state_mod = require("yt-player.state")

--- What an item can be found by. Unlike the views, this never starts a lookup.
local function searchable(item, state)
	if type(item) == "string" then return item end
	local url = item.filename or item.url or ""
	local title = utils.known_title(item, state) or (not utils.extract_video_id(url) and url or "")
	return title .. " " .. (item.channel or (state.artist_map or {})[url] or "")
end

-- One redraw asks for the same result several times.
local results = setmetatable({}, { __mode = "k" })

--- Indices of the items whose title or artist contains every word of `query`.
---@param items table
---@param query string
---@return number[]|nil  nil when the query has no words
function M.match(items, query)
	local words = vim.split(vim.fn.tolower(query), "%s+", { trimempty = true })
	if #words == 0 then return nil end
	local cached = results[items]
	if cached and cached.query == query and cached.at == uv.now() and cached.count == #items then
		return cached.indices
	end
	local state, indices = state_mod.get_current(), {}
	for index, item in ipairs(items) do
		local text, found = vim.fn.tolower(searchable(item, state)), true
		for _, word in ipairs(words) do
			if not text:find(word, 1, true) then
				found = false
				break
			end
		end
		if found then indices[#indices + 1] = index end
	end
	results[items] = { query = query, at = uv.now(), count = #items, indices = indices }
	return indices
end

--- Open a one-line input inside `win`.
---@param win number
---@param slot table  { row, col, width } in the window
---@param text string
---@param on_change fun(text: string)
---@param on_close fun(keep: boolean, refocus: boolean)
---@return table prompt  { win, buf, place(slot), close(keep, refocus) }
function M.open(win, slot, text, on_change, on_close)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].swapfile = false
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { text })

	local function config(at)
		return { relative = "win", win = win, row = at.row, col = at.col, width = at.width, height = 1 }
	end
	local prompt = { buf = buf }
	prompt.win = vim.api.nvim_open_win(buf, true, vim.tbl_extend("force", config(slot), { style = "minimal", zindex = 60 }))
	vim.wo[prompt.win].winhighlight = "Normal:YtPlayerAccent,NormalNC:YtPlayerAccent,NormalFloat:YtPlayerAccent"
	vim.wo[prompt.win].wrap = false

	function prompt.place(at)
		if vim.api.nvim_win_is_valid(prompt.win) then
			pcall(vim.api.nvim_win_set_config, prompt.win, config(at))
		end
	end

	local closed = false
	function prompt.close(keep, refocus)
		if closed then return end
		closed = true
		if vim.api.nvim_get_current_win() == prompt.win then vim.cmd("stopinsert") end
		if vim.api.nvim_win_is_valid(prompt.win) then
			pcall(vim.api.nvim_win_close, prompt.win, true)
		end
		on_close(keep, refocus)
	end

	vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
		buffer = buf,
		callback = function()
			on_change(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or "")
		end,
	})
	-- Leaving with the mouse or a window command keeps the filter.
	vim.api.nvim_create_autocmd("WinLeave", {
		buffer = buf,
		callback = function()
			vim.schedule(function() prompt.close(true, false) end)
		end,
	})
	local o = { buffer = buf, silent = true, nowait = true }
	for _, key in ipairs({ "<CR>", "<Down>", "<C-j>", "<Tab>" }) do
		vim.keymap.set({ "n", "i" }, key, function() prompt.close(true, true) end, o)
	end
	for _, key in ipairs({ "<Esc>", "<C-c>" }) do
		vim.keymap.set({ "n", "i" }, key, function() prompt.close(false, true) end, o)
	end
	vim.cmd("startinsert!")
	return prompt
end

return M
