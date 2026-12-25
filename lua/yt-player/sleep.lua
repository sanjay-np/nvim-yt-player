---@mod yt-player.sleep Sleep timer that pauses playback after a delay
local M = {}

local uv = vim.uv or vim.loop

M.timer = nil
M.deadline = nil -- uv.now() timestamp (ms) when the timer ends
M.generation = 0
M.action = nil -- "pause" or "stop", as configured where the timer was set
M.adopted = false -- true when another Neovim set this timer

-- The timer is shared through mpv, so it still fires if the Neovim that set it
-- exits first. uv.now() means nothing to other processes; share wall-clock time.
local shared_deadline = nil

local function wall_ms()
	local seconds, micros = uv.gettimeofday()
	return seconds * 1000 + math.floor(micros / 1000)
end

local function notify(msg, level)
	require("yt-player.notify").notify(msg, level or "info")
end

--- Parse a sleep duration into seconds.
--- Accepts minutes alone ("30") or suffixed parts: "90s", "30m", "1h", "1h30m".
---@param input string|nil
---@return number|nil seconds
function M.parse_duration(input)
	if type(input) ~= "string" then
		return nil
	end
	local rest = vim.trim(input):lower()
	if rest == "" then
		return nil
	end
	-- A bare number means minutes and must be the whole input.
	if rest:match("^%d+%.?%d*$") then
		if rest:sub(-1) == "." then
			return nil
		end
		local minutes = tonumber(rest)
		local seconds = minutes and minutes * 60
		if not seconds or seconds <= 0 or seconds == math.huge then
			return nil
		end
		return seconds
	end
	local total = 0
	while #rest > 0 do
		-- Every part after a bare number must carry an explicit unit.
		local value, unit, tail = rest:match("^(%d+%.?%d*)([smh])(.*)$")
		if not value or value:sub(-1) == "." then
			return nil
		end
		local number = tonumber(value)
		if not number then
			return nil
		end
		local mult = unit == "h" and 3600 or (unit == "m" and 60 or 1)
		total = total + number * mult
		rest = tail
	end
	if total <= 0 or total == math.huge then
		return nil
	end
	return total
end

--- Stop the timer without notifying (used on shutdown and before restarting).
function M.stop()
	M.generation = M.generation + 1
	if M.timer then
		local timer = M.timer
		M.timer = nil
		pcall(function()
			timer:stop()
			timer:close()
		end)
	end
	M.deadline, M.action, M.adopted, shared_deadline = nil, nil, false, nil
end

--- Cancel an active timer in every instance, notifying only when one was running.
---@return boolean cancelled
function M.cancel()
	local active = M.deadline ~= nil
	M.stop()
	if active then
		require("yt-player.mpv").share("sleep", false)
		notify("Sleep timer cancelled")
	end
	return active
end

--- Seconds left on the active timer, or nil when none is set.
---@return number|nil
function M.remaining()
	if not M.deadline then
		return nil
	end
	local ms = M.deadline - uv.now()
	if ms <= 0 then
		return 0
	end
	return math.ceil(ms / 1000)
end

--- Short label for the Hub and player UI, or nil when no timer is set.
---@return string|nil
function M.status_text()
	local left = M.remaining()
	if not left then
		return nil
	end
	return "SLEEP " .. require("yt-player.utils").format_time(left)
end

local function finish(action)
	local mpv = require("yt-player.mpv")
	if not mpv.is_running() or not mpv.ipc_connected then
		notify("Sleep timer ended")
		return
	end
	if action == "stop" then
		mpv.send_command({ "stop" })
		notify("Sleep timer: playback stopped")
	else
		mpv.send_command({ "set_property", "pause", true })
		notify("Sleep timer: playback paused")
	end
end

--- The first instance to finish clears the shared timer for the others. Wait
--- briefly before acting: a Neovim resumed from Ctrl-Z runs its overdue timers
--- before reading that message, and would pause playback again.
local function fire(generation)
	vim.defer_fn(function()
		if generation ~= M.generation then return end
		local action = M.action
		M.stop()
		require("yt-player.mpv").share("sleep", false)
		finish(action)
	end, 200)
end

local function arm(ms, action, adopted)
	M.stop()
	local generation = M.generation
	M.deadline, M.action, M.adopted = uv.now() + ms, action, adopted
	-- Poll at most once a second; short timers tick at their own length so
	-- tests and :YT sleep 1s finish promptly.
	local interval = math.max(50, math.min(1000, ms))
	local timer = uv.new_timer()
	M.timer = timer
	timer:start(
		interval,
		interval,
		vim.schedule_wrap(function()
			if generation ~= M.generation or not M.deadline then
				return
			end
			if M.deadline - uv.now() > 0 then
				return
			end
			timer:stop()
			fire(generation)
		end)
	)
end

local function publish()
	shared_deadline = wall_ms() + (M.deadline - uv.now())
	require("yt-player.mpv").share("sleep", {
		deadline = shared_deadline,
		action = M.action,
		pid = vim.fn.getpid(),
	})
end

--- Follow the timer shared through mpv.
---@param value table|boolean|nil  false once cleared, nil if never set
function M.on_shared(value)
	if type(value) == "table" then
		local deadline = tonumber(value.deadline)
		if not deadline or deadline == shared_deadline then return end
		local left = math.floor(deadline - wall_ms())
		-- Never act on an old timer that expired before we attached.
		if left <= 0 then return end
		arm(left, value.action, value.pid ~= vim.fn.getpid())
		shared_deadline = deadline
	elseif value == false then
		M.stop()
	elseif M.deadline and not M.adopted then
		publish() -- set before the player started
	end
end

--- The player is gone: forget another instance's timer, but keep our own.
function M.on_disconnect()
	if M.adopted then M.stop() end
	shared_deadline = nil
end

--- Start (or restart) a sleep timer that pauses or stops playback after `seconds`.
---@param seconds number
---@return boolean started
function M.start(seconds)
	if type(seconds) ~= "number" or seconds <= 0 then
		return false
	end
	local config = (require("yt-player").config or {}).sleep or {}
	arm(math.floor(seconds * 1000), config.action or "pause", false)
	publish()
	notify("Sleep timer set for " .. require("yt-player.utils").format_time(seconds))
	return true
end

return M
