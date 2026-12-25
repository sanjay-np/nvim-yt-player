---@mod yt-player.even_volume Play quiet and loud tracks equally loud
local M = {}

local state_mod = require("yt-player.state")

local LABEL = "@yt_player_volume"
-- To the level YouTube itself aims for. The high LRA leaves quiet and loud parts
-- of a song apart; the filter works at 192 kHz, hence the resampling.
local FILTER = LABEL .. ":lavfi=[loudnorm=I=-14:TP=-1.5:LRA=20,aresample=48000]"

-- The setting on its way to mpv, which reports the old one until it arrives.
local wanted
local available

--- mpv accepts a filter it doesn't have while nothing plays, and then plays
--- nothing at all. So look at its list first.
---@param callback fun(available: boolean)
local function check_available(callback)
	if available ~= nil then return callback(available) end
	local ok, job = pcall(vim.fn.jobstart, { "mpv", "--no-config", "--af=help" }, {
		stdout_buffered = true,
		on_stdout = function(_, lines)
			available = table.concat(lines, "\n"):find("loudnorm", 1, true) ~= nil
		end,
		on_exit = function() callback(available == true) end,
	})
	if not ok or job <= 0 then callback(false) end
end

--- Turn it on or off in the player, and so for every Neovim sharing it.
---@param enabled boolean
---@param on_done fun()|nil
function M.apply(enabled, on_done)
	local mpv = require("yt-player.mpv")
	wanted, state_mod.current.even_volume = enabled, enabled
	local function send(ok)
		if wanted ~= enabled then return end -- changed again meanwhile
		wanted = nil
		if not ok then
			state_mod.current.even_volume = false
			vim.notify("YT Control: This mpv can't even out the volume (it has no loudnorm filter)", vim.log.levels.WARN)
			return
		end
		if mpv.is_running() then
			mpv.send_command(enabled and { "af", "add", FILTER } or { "af", "remove", LABEL })
		end
		if on_done then on_done() end
	end
	if enabled then check_available(send) else send(true) end
end

---@param enabled boolean
function M.set(enabled)
	require("yt-player.mpv").attach_if_running()
	M.apply(enabled, function()
		vim.notify("YT Control: Even volume: " .. (enabled and "ON" or "OFF"), vim.log.levels.INFO)
	end)
end

function M.toggle()
	M.set(not state_mod.current.even_volume)
end

--- Follow the player's filters: another Neovim may have changed them.
---@param filters table|nil
function M.on_filters(filters)
	if wanted ~= nil then return end
	local enabled = false
	for _, item in ipairs(filters or {}) do
		if "@" .. (item.label or "") == LABEL then enabled = item.enabled ~= false end
	end
	state_mod.current.even_volume = enabled
end

return M
