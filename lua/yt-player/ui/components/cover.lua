---@mod yt-player.ui.components.cover Render artwork in true-color terminal cells
local M = {}
local uv = vim.uv or vim.loop

function M.available()
	return vim.o.termguicolors and vim.fn.executable("ffmpeg") == 1 and vim.fn.strdisplaywidth("▀▄") == 2
end

local function read_image(path, args, callback)
	local output, chunks = uv.new_pipe(false), {}
	local process, code, drained
	local function finish()
		if code == nil or not drained then return end
		local pixels = table.concat(chunks)
		vim.schedule(function()
			callback(code == 0 and pixels or nil)
		end)
	end
	process = uv.spawn("ffmpeg", {
		args = vim.list_extend({ "-v", "error", "-nostdin", "-i", path, "-frames:v", "1" }, args),
		stdio = { nil, output, nil },
	}, function(exit_code)
		process:close()
		code = exit_code
		finish()
	end)
	if not process then
		output:close()
		return
	end
	output:read_start(function(err, data)
		if data and not err then
			table.insert(chunks, data)
		else
			output:close()
			drained = true
			finish()
		end
	end)
	return process
end

function M.decode(path, width, height, callback)
	local size = string.format("%d:%d", width, height * 2)
	local filter = "format=rgba,scale=" .. size .. ":force_original_aspect_ratio=decrease"
		.. ",pad=" .. size .. ":(ow-iw)/2:(oh-ih)/2:color=black@0"
	return read_image(path, { "-vf", filter, "-pix_fmt", "rgba", "-f", "rawvideo", "pipe:1" }, function(pixels)
		callback(pixels and #pixels == width * height * 8 and pixels or nil)
	end)
end

function M.png(path, callback)
	return read_image(path, {
		"-vf", "scale=512:512:force_original_aspect_ratio=decrease",
		"-c:v", "png", "-f", "image2pipe", "pipe:1",
	}, callback)
end

local function color_at(pixels, offset)
	local red, green, blue, alpha = pixels:byte(offset, offset + 3)
	if alpha >= 128 then return red * 65536 + green * 256 + blue end
end

function M.frame(pixels, width, height, prefix)
	local frame = {}
	for row = 1, height do
		local cells, marks, byte = {}, {}, 0
		for column = 1, width do
			local offset = ((row - 1) * 2 * width + column - 1) * 4 + 1
			local top = color_at(pixels, offset)
			local bottom = color_at(pixels, offset + width * 4)
			local glyph = top and "▀" or (bottom and "▄" or " ")
			if top or bottom then
				local group = string.format("%s%d_%d", prefix, row, column)
				vim.api.nvim_set_hl(0, group, { fg = top or bottom, bg = top and bottom or nil })
				marks[#marks + 1] = { group = group, first = byte, last = byte + #glyph }
			end
			cells[column] = glyph
			byte = byte + #glyph
		end
		frame[row] = { text = table.concat(cells), marks = marks }
	end
	return frame
end

return M
