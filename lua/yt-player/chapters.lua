---@mod yt-player.chapters Chapters of the current track
local M = {}

local uv = vim.uv or vim.loop
local state_mod = require("yt-player.state")
local utils = require("yt-player.utils")

-- mpv's own default for "previous": further into a chapter, go back to its start.
local RESTART_AFTER = 5

-- The last jump. mpv reports the new position a moment later; until then,
-- repeated key presses must count from here.
local jump

--- Chapters of the current track, empty unless there is something to choose from.
---@param state table|nil
---@return table[] chapters  list of { title: string|nil, time: number }
function M.list(state)
	local chapters = (state or state_mod.get_current()).chapters
	return type(chapters) == "table" and #chapters > 1 and chapters or {}
end

--- Index of the chapter playing now, nil before the first one.
---@param state table|nil
---@return number|nil
function M.current(state)
	state = state or state_mod.get_current()
	local index
	for i, chapter in ipairs(M.list(state)) do
		if (chapter.time or 0) > (state.position or 0) + 0.1 then break end
		index = i
	end
	return index
end

---@param state table|nil
---@param index number|nil  defaults to the current chapter
---@return string|nil
function M.title(state, index)
	index = index or M.current(state)
	local chapter = index and M.list(state)[index]
	if not chapter then return nil end
	local title = type(chapter.title) == "string" and vim.trim((chapter.title:gsub("%c", " "))) or ""
	return title ~= "" and title or "Chapter " .. index
end

--- Position and title for the player views, e.g. "3/12 Second Song".
---@param state table|nil
---@return string|nil
function M.label(state)
	local index = M.current(state)
	return index and string.format("%d/%d %s", index, #M.list(state), M.title(state, index)) or nil
end

local function warn(message)
	vim.notify("YT Control: " .. message, vim.log.levels.INFO)
end

--- Jump to a chapter by number.
---@param index number
---@return boolean ok
function M.go(index)
	local chapters = M.list()
	if #chapters == 0 then
		warn("This track has no chapters")
		return false
	elseif not chapters[index] then
		warn(string.format("Choose a chapter from 1 to %d", #chapters))
		return false
	end
	if not require("yt-player.mpv").send_command({ "set_property", "chapter", index - 1 }) then return false end
	jump = { chapters = chapters, index = index, at = uv.now() }
	return true
end

--- Go to the next or previous chapter. mpv's own command would leave the track
--- when used on the last one.
---@param delta number  1 or -1
---@return boolean ok
function M.step(delta)
	local state = state_mod.get_current()
	local chapters = M.list(state)
	local index = M.current(state) or 0
	if jump and jump.chapters == chapters and uv.now() - jump.at < 1000 then
		index = jump.index
	elseif delta < 0 and chapters[index] and (state.position or 0) - chapters[index].time > RESTART_AFTER then
		index = index + 1
	end
	local target = index + delta
	if #chapters > 0 and target > #chapters then
		warn("This is the last chapter")
		return false
	end
	return M.go(math.max(1, target))
end

--- Choose a chapter from a list.
function M.pick()
	local state = state_mod.get_current()
	local chapters = M.list(state)
	if #chapters == 0 then return warn("This track has no chapters") end
	local current, items = M.current(state), {}
	for index, chapter in ipairs(chapters) do
		items[index] = string.format("%s %s  %s", index == current and "▶" or " ",
			utils.format_time(chapter.time), M.title(state, index))
	end
	vim.ui.select(items, { prompt = "Chapters" }, function(_, index)
		if not index then return end
		if M.list() ~= chapters then return warn("The track has changed") end
		M.go(index)
	end)
end

--- Chapter keys shared by the Hub, the mini player and the sidebar.
---@param opts table  options for vim.keymap.set
---@param refresh function
function M.set_keymaps(opts, refresh)
	-- Global mappings such as `]d` would otherwise delay these keys.
	opts = vim.tbl_extend("force", opts, { nowait = true })
	for key, delta in pairs({ ["]"] = 1, ["["] = -1 }) do
		vim.keymap.set("n", key, function()
			if M.step(delta) then vim.defer_fn(refresh, 150) end
		end, opts)
	end
	vim.keymap.set("n", "c", M.pick, opts)
end

return M
