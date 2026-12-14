---@mod yt-player.ui.components.kitty Native PNG artwork for Kitty and Ghostty
local M = {}
local uv = vim.uv or vim.loop

local serial = math.floor(uv.hrtime() % 0xFFFFFF)
local tmux_ready, tmux_callbacks
local version_checks = {}
local cell_aspect = 0.5
local placeholder = vim.fn.nr2char(0x10EEEE) .. vim.fn.nr2char(0x0305):rep(2)

local function terminal_family(name)
	if name == "ghostty" or name == "xterm-ghostty" then return "ghostty" end
	if name == "kitty" or name == "xterm-kitty" then return "kitty" end
end

local function supports_relative_placements(family, version)
	local major, minor = (version or ""):match("(%d+)%.(%d+)")
	if not major then return false end
	major, minor = tonumber(major), tonumber(minor)
	if family == "ghostty" then return major > 1 or (major == 1 and minor >= 4) end
	return major > 0 or minor >= 31
end

local function check_version(family, callback)
	if not family then
		callback(false)
	elseif vim.env.TERM_PROGRAM == family and vim.env.TERM_PROGRAM_VERSION then
		callback(supports_relative_placements(family, vim.env.TERM_PROGRAM_VERSION))
	else
		local check = version_checks[family]
		if check then
			if check.supported ~= nil then callback(check.supported)
			else table.insert(check.callbacks, callback) end
			return
		end
		local binary = family
		if family == "ghostty" and vim.env.GHOSTTY_BIN_DIR and vim.fn.executable(binary) == 0 then
			binary = vim.env.GHOSTTY_BIN_DIR .. "/ghostty"
		end
		if not vim.system or vim.fn.executable(binary) == 0 then
			callback(false)
			return
		end
		check = { callbacks = { callback } }
		version_checks[family] = check
		vim.system({ binary, "--version" }, { text = true, timeout = 1000 }, vim.schedule_wrap(function(result)
			check.supported = result.code == 0 and supports_relative_placements(family, result.stdout)
			for _, waiting in ipairs(check.callbacks) do waiting(check.supported) end
			check.callbacks = nil
		end))
	end
end

local function has_terminal_ui()
	for _, ui in ipairs(vim.api.nvim_list_uis()) do
		if ui.stdout_tty then return true end
	end
	return false
end

local function tmux_command(args, callback)
	return vim.system(vim.list_extend({ "tmux" }, args), { text = true, timeout = 500 }, callback)
end

local function restore_tmux(pane, previous)
	vim.api.nvim_create_autocmd("VimLeavePre", {
		once = true,
		callback = function()
			local restore = previous == "off" and ("set-option -p -t " .. pane .. " allow-passthrough off")
				or ("set-option -pu -t " .. pane .. " allow-passthrough")
			tmux_command({ "if-shell", "-Ft", pane, "#{==:#{allow-passthrough},on}", restore }):wait()
		end,
	})
end

function M.prepare(callback)
	if not vim.api.nvim_ui_send or not vim.base64 or not has_terminal_ui()
		or vim.fn.strdisplaywidth(placeholder) ~= 1 then
		callback(false)
		return
	end
	if not vim.env.TMUX then
		check_version(terminal_family(vim.env.TERM_PROGRAM) or terminal_family(vim.env.TERM), callback)
		return
	end
	local pane = vim.env.TMUX_PANE
	if not vim.system or not pane or not pane:match("^%%%d+$") or vim.fn.executable("tmux") == 0 then
		callback(false)
		return
	end
	if tmux_ready ~= nil then
		callback(tmux_ready)
		return
	end
	if tmux_callbacks then
		table.insert(tmux_callbacks, callback)
		return
	end
	tmux_callbacks = { callback }
	local function complete(ready)
		tmux_ready = ready
		local callbacks = tmux_callbacks
		tmux_callbacks = nil
		for _, waiting in ipairs(callbacks) do waiting(ready) end
	end
	tmux_command({
		"display-message", "-pt", pane, "#{client_termname}|#{allow-passthrough}|#{client_cell_width}|#{client_cell_height}", ";",
		"show-options", "-pqv", "-t", pane, "allow-passthrough",
	}, vim.schedule_wrap(function(result)
		local terminal, passthrough, cell_width, cell_height, previous =
			(result.stdout or ""):match("^([^|]*)|([^|]*)|([^|]*)|([^\n]*)\n([^\n]*)")
		if result.code ~= 0 then
			complete(false)
			return
		end
		cell_width, cell_height = tonumber(cell_width), tonumber(cell_height)
		if cell_width and cell_width > 0 and cell_height and cell_height > 0 then
			cell_aspect = cell_width / cell_height
		end
		check_version(terminal_family(terminal), function(supported)
			if not supported then
				complete(false)
			elseif passthrough == "on" or passthrough == "all" then
				complete(true)
			else
				restore_tmux(pane, previous)
				tmux_command({ "set-option", "-p", "-t", pane, "allow-passthrough", "on" }, vim.schedule_wrap(function(set)
					complete(set.code == 0)
				end))
			end
		end)
	end))
end

local function command(parameters, data)
	local escape = "\27_G" .. parameters .. (data and ";" .. data or "") .. "\27\\"
	if vim.env.TMUX then return "\27Ptmux;" .. escape:gsub("\27", "\27\27") .. "\27\\" end
	return escape
end

local function png_dimension(png, offset)
	local a, b, c, d = png:byte(offset, offset + 3)
	return ((a * 256 + b) * 256 + c) * 256 + d
end

function M.show(png, width, height, prefix)
	if #png < 24 or png:sub(1, 8) ~= "\137PNG\r\n\26\n" or width < 1 or height < 1 then return end
	local image_width, image_height = png_dimension(png, 17), png_dimension(png, 21)
	if image_width == 0 or image_height == 0 then return end
	-- Setting only the limiting dimension lets the terminal preserve the PNG's aspect ratio.
	local size = image_width / image_height >= width * cell_aspect / height and ("c=" .. width) or ("r=" .. height)
	serial = serial % 0xFFFFFF + 1
	local anchor = serial
	serial = serial % 0xFFFFFF + 1
	local image = serial
	local encoded = vim.base64.encode(png)
	-- A transparent 1×1 RGBA placement follows a single buffer cell through tmux.
	-- The cover itself is drawn once, relative to that cell.
	local packets = { command(string.format("a=T,U=1,f=32,s=1,v=1,i=%d,p=1,c=1,r=1,q=2", anchor), "AAAAAA==") }
	local first = string.format("a=t,f=100,i=%d,q=2,", image)
	for offset = 1, #encoded, 4096 do
		local more = offset + 4095 < #encoded and "m=1" or "m=0"
		packets[#packets + 1] = command((offset == 1 and first or "") .. more, encoded:sub(offset, offset + 4095))
	end
	packets[#packets + 1] = command(string.format("a=p,i=%d,p=1,P=%d,Q=1,%s,q=2", image, anchor, size))
	if not pcall(vim.api.nvim_ui_send, table.concat(packets)) then return end

	local group = prefix .. "Image"
	vim.api.nvim_set_hl(0, group, { fg = anchor, nocombine = true })
	local frame = { {
		text = placeholder .. string.rep(" ", width - 1),
		overlay = { placeholder, group },
		marks = { { group = group, first = 0, last = #placeholder } },
	} }
	local blank = { text = string.rep(" ", width), marks = {} }
	for row = 2, height do frame[row] = blank end
	return frame, { anchor = anchor, image = image }
end

function M.clear(placement)
	local image = command(string.format("a=d,d=I,i=%d,q=2", placement.image))
	local anchor = command(string.format("a=d,d=I,i=%d,q=2", placement.anchor))
	pcall(vim.api.nvim_ui_send, image .. anchor)
end

return M
