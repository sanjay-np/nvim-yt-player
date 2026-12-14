---@mod yt-player.ui.artwork Cover images for the Hub and mini player
local M = {}
local uv = vim.uv or vim.loop
local utils = require("yt-player.utils")
local cover = require("yt-player.ui.components.cover")
local kitty = require("yt-player.ui.components.kitty")

-- Downloads are shared by video ID. Placements and highlight groups belong
-- to one view so Search can preview a different track while the mini plays.
local sources = {}
local View = {}
View.__index = View
M.hub = setmetatable({ group = "YtPlayerCover" }, View)
M.mini = setmetatable({ group = "YtPlayerMiniCover" }, View)

local function video_id_from_url(url)
	if type(url) ~= "string" then return end

	local direct_id = url:match("^ytdl://([%w_%-]+)$")
	if direct_id and #direct_id == 11 then return direct_id end
	url = url:gsub("^ytdl://", "")
	local host = (url:match("^https?://([^/:?#]+)") or ""):lower()
	if host ~= "youtu.be" and host ~= "youtube.com" and not host:match("%.youtube%.com$") then return end
	local id = utils.extract_video_id(url) or url:match("/live/([%w_%-]+)")
	if id and #id == 11 then return id end
end

function M.video_id(state)
	if not state.connected or state.title == "Loading..." then return end
	local item = state.playlist and state.playlist[(state.playlist_pos or -1) + 1]
	return video_id_from_url(item and (item.filename or item.url))
end

function M.search_id(result)
	if not result then return end
	local id = result.id
	if type(id) == "string" and #id == 11 and id:match("^[%w_%-]+$") then return id end
	return video_id_from_url(result.url)
end

local function is_image_file(path)
	local file = io.open(path, "rb")
	if not file then return false end
	local header = file:read(12) or ""
	file:close()
	return header:sub(1, 3) == "\255\216\255" or header:sub(1, 8) == "\137PNG\r\n\26\n"
		or (header:sub(1, 4) == "RIFF" and header:sub(9, 12) == "WEBP")
end

local function download(source, thumbnail)
	local cache_path = source.cache_path
	local direct = type(thumbnail) == "string" and thumbnail:match("^https://i%.ytimg%.com/")
		and not thumbnail:find("[%s%c]") and vim.fn.executable("curl") == 1
	if not direct and vim.fn.executable("yt-dlp") == 0 then return end
	if not pcall(utils.ensure_dir, cache_path) then return end

	-- Download in a unique directory and publish the complete file atomically.
	local temporary = uv.fs_mkdtemp(cache_path .. ".XXXXXX")
	if not temporary then return end
	local command = direct and {
		"curl", "--disable", "--fail", "--silent", "--connect-timeout", "4", "--max-time", "10",
		"--max-filesize", "4194304", "--output", "cover.jpg", "--", thumbnail,
	} or {
		"yt-dlp", "--ignore-config", "--no-playlist", "--skip-download", "--ignore-no-formats-error",
		"--write-thumbnail", "--socket-timeout", "8", "--retries", "1", "--extractor-retries", "1",
		"--output", "thumbnail:cover.%(ext)s", "--", "https://www.youtube.com/watch?v=" .. source.id,
	}
	local ok, job = pcall(vim.fn.jobstart, command, {
		cwd = temporary,
		on_exit = function(_, code)
			source.job = nil
			local files = code == 0 and uv.fs_scandir(temporary)
			if files then
				for name, kind in uv.fs_scandir_next, files do
					if kind == "file" and name:match("^cover%.%w+$") then
						local file = temporary .. "/" .. name
						local stat = uv.fs_stat(file)
						if stat and stat.size > 0 and (not direct or is_image_file(file)) and uv.fs_rename(file, cache_path) then
							source.path = cache_path
							break
						end
					end
				end
			end
			vim.fn.delete(temporary, "rf")
			if direct and not source.path and sources[source.id] == source then download(source) end
		end,
	})
	if ok and job > 0 then
		source.job = job
		source.temporary = temporary
	else
		vim.fn.delete(temporary, "rf")
		if direct then download(source) end
	end
end

local function clear_render(request)
	if request.kitty_placement then
		kitty.clear(request.kitty_placement)
		request.kitty_placement = nil
	end
	if request.image then
		pcall(request.image.clear, request.image)
		request.image = nil
	end
	if request.decoder then
		if not request.decoder:is_closing() then pcall(request.decoder.kill, request.decoder, 15) end
		request.decoder = nil
	end
	request.frame = nil
end

function View:clear()
	local request = self.active
	self.active = nil
	if not request then return end
	clear_render(request)
	local source = request.source
	if not source then return end
	source.users = source.users - 1
	if source.users > 0 then return end
	sources[source.id] = nil
	if source.job then
		pcall(vim.fn.jobstop, source.job)
		vim.fn.delete(source.temporary, "rf")
	end
end

function View:display(id)
	local active = self.active
	if not active or active.id ~= id then return end
	if active.image and active.image.is_rendered then return true end
	return false, active.frame
end

function View:render_cells(request, slot)
	request.decoder = cover.decode(request.source.path, slot.width, slot.height, function(pixels)
		if self.active ~= request or request.placement ~= slot then return end
		request.decoder = nil
		if pixels then request.frame = cover.frame(pixels, slot.width, slot.height, self.group) end
	end)
end

function View:update(id, slot, win, buf, preview)
	if not id or not slot then
		self:clear()
		return
	end
	if not self.active or self.active.id ~= id then
		self:clear()
		local request = { id = id, has_cells = cover.available() }
		self.active = request
		if request.has_cells then
			request.probing = true
			kitty.prepare(function(ready)
				request.kitty = ready
				request.probing = false
			end)
		end
		if not vim.env.TMUX or not request.has_cells then
			local ok, renderer = pcall(require, "image")
			if ok and type(renderer) == "table" and type(renderer.from_file) == "function"
				and (not renderer.is_enabled or renderer.is_enabled()) then
				request.renderer = renderer
			end
		end
		if request.renderer or request.has_cells then
			local source = sources[id]
			if not source then
				local path = vim.fn.stdpath("cache") .. "/nvim-yt-player/artwork/" .. id
				source = { id = id, cache_path = path, users = 0 }
				sources[id] = source
				local cached = uv.fs_stat(path)
				if cached and cached.type == "file" and cached.size > 0 then
					source.path = path
				else
					source.fetch_at = uv.now() + (preview and 200 or 0)
				end
			end
			source.users = source.users + 1
			request.source = source
		end
	end
	local request = self.active
	local source = request.source
	if not source then return end
	if source.fetch_at and (not preview or uv.now() >= source.fetch_at) then
		source.fetch_at = nil
		download(source, preview and preview.thumbnail)
	end
	if not source.path or request.probing then return end

	-- image.nvim uses display columns for floating windows. Keep the same image
	-- through playback redraws, and replace it only when its placement changes.
	slot.window, slot.buffer = win, buf
	if vim.deep_equal(request.placement, slot) then return end
	clear_render(request)
	request.placement = slot
	if request.kitty then
		request.decoder = cover.png(source.path, function(png)
			if self.active ~= request or request.placement ~= slot then return end
			request.decoder = nil
			if png then request.frame, request.kitty_placement = kitty.show(png, slot.width, slot.height, self.group) end
			if not request.frame then self:render_cells(request, slot) end
		end)
		if request.decoder then return end
	end
	if request.renderer then
		local options = vim.tbl_extend("force", slot, { id = self.group .. id })
		local ok, image = pcall(request.renderer.from_file, source.path, options)
		if self.active ~= request then return end
		if ok and image then
			request.image = image
			if not pcall(image.render, image) then clear_render(request) end
		end
	end
	if request.has_cells and not (request.image and request.image.is_rendered) then
		self:render_cells(request, slot)
	end
end

return M
