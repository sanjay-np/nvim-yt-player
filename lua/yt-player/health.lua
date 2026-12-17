---@mod yt-player.health `:checkhealth yt-player` diagnostics
local M = {}

local function has(tool)
	return vim.fn.executable(tool) == 1
end

local function first_line(command)
	local ok, output = pcall(vim.fn.system, command)
	if not ok or vim.v.shell_error ~= 0 or type(output) ~= "string" then
		return nil
	end
	local line = output:match("[^\n]+")
	return line and vim.trim(line) or nil
end

--- Report through vim.health on 0.10+, falling back to the older report functions.
local function reporter()
	if type(vim.health) == "table" and type(vim.health.start) == "function" then
		return {
			start = vim.health.start,
			ok = vim.health.ok,
			warn = vim.health.warn,
			error = vim.health.error,
		}
	end
	return {
		start = function(name)
			vim.call("health#report_start", name)
		end,
		ok = function(msg)
			vim.call("health#report_ok", msg)
		end,
		warn = function(msg)
			vim.call("health#report_warn", msg)
		end,
		error = function(msg)
			vim.call("health#report_error", msg)
		end,
	}
end

function M.check()
	local r = reporter()

	r.start("yt-player")

	if vim.fn.has("nvim-0.9") == 1 then
		r.ok("Neovim 0.9+")
	else
		r.error("Neovim 0.9+ is required")
	end

	for _, tool in ipairs({ "mpv", "yt-dlp" }) do
		if has(tool) then
			r.ok(tool .. " found: " .. (first_line({ tool, "--version" }) or "version unknown"))
		else
			r.error(tool .. " is not installed or not in PATH (required for playback)")
		end
	end

	if has("curl") then
		r.ok("curl found (SponsorBlock and direct thumbnail downloads)")
	else
		r.warn("curl not found (SponsorBlock is unavailable; thumbnails fall back to yt-dlp)")
	end

	if has("ffmpeg") then
		r.ok("ffmpeg found (cover art rendering)")
	else
		r.warn("ffmpeg not found (cover art falls back to the vinyl deck or stays off)")
	end

	if vim.o.termguicolors then
		r.ok("termguicolors is enabled")
	else
		r.warn("termguicolors is disabled (cover art needs true color)")
	end

	if vim.env.TMUX then
		r.ok("Running inside tmux (graphics passthrough is handled for Kitty)")
	end

	local ok_cover, cover = pcall(require, "yt-player.ui.components.cover")
	if ok_cover and cover.available() then
		r.ok("True-color cover rendering is available")
	else
		r.warn("True-color cover rendering is unavailable (needs termguicolors + ffmpeg)")
	end

	local ok_image, image = pcall(require, "image")
	if ok_image and type(image) == "table" then
		r.ok("image.nvim is installed as an optional renderer")
	end

	r.start("yt-player: player")

	local ok_mpv, mpv = pcall(require, "yt-player.mpv")
	local ok_yt, yt = pcall(require, "yt-player")
	local config = (ok_yt and yt.config) or {}
	if ok_mpv and mpv.is_running() then
		r.ok("mpv is running" .. (mpv.is_external_client and " (attached to another Neovim instance)" or ""))
		if mpv.ipc_connected then
			r.ok("IPC socket is connected: " .. mpv.ipc_socket_path)
		else
			r.warn("mpv is running but IPC is not connected yet: " .. mpv.ipc_socket_path)
		end
	else
		r.ok("mpv is not running (it starts on first playback)")
	end

	local client = config.youtube and config.youtube.player_client
	if type(client) == "string" and client ~= "" then
		r.ok("youtube.player_client = " .. client)
	else
		r.ok("youtube.player_client is empty (yt-dlp chooses clients)")
	end

	if config.sponsorblock then
		if has("curl") then
			r.ok("SponsorBlock is enabled")
		else
			r.warn("SponsorBlock is enabled but curl is missing")
		end
	end

	r.start("yt-player: data")

	local data = vim.fn.stdpath("data")
	for _, name in ipairs({ "yt-player-history.json", "yt-player-playlists.json", "yt-player-session.json" }) do
		local path = data .. "/" .. name
		if vim.fn.filereadable(path) == 1 then
			r.ok("Found " .. path)
		end
	end
end

return M
