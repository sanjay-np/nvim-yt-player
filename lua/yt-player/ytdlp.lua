---@mod yt-player.ytdlp Streaming yt-dlp output for search, imports and radio
local M = {}
local uv = vim.uv or vim.loop

-- Process exit and pipe EOF may arrive in either order. Wait for both pipes
-- before reporting completion, including a final line with no trailing newline.
function M.run(args, on_line, done)
	local stdout, stderr = uv.new_pipe(false), uv.new_pipe(false)
	local handle, exit_code
	local open_pipes, errors = 2, {}
	local function finish()
		if exit_code == nil or open_pipes > 0 then return end
		local err
		if exit_code ~= 0 then
			err = vim.trim(table.concat(errors))
			if err == "" then err = "yt-dlp exited with code " .. exit_code end
		end
		vim.schedule(function() done(err) end)
	end

	handle = uv.spawn("yt-dlp", { args = args, stdio = { nil, stdout, stderr } }, function(code)
		handle:close()
		exit_code = code
		finish()
	end)
	if not handle then
		stdout:close()
		stderr:close()
		done("Failed to spawn yt-dlp")
		return
	end

	local partial = ""
	stdout:read_start(function(_, chunk)
		if chunk then
			local data = partial .. chunk
			local start = 1
			while true do
				local stop = data:find("\n", start, true)
				if not stop then break end
				on_line(data:sub(start, stop - 1))
				start = stop + 1
			end
			partial = data:sub(start)
		else
			if partial ~= "" then on_line(partial) end
			stdout:close()
			open_pipes = open_pipes - 1
			finish()
		end
	end)
	stderr:read_start(function(_, chunk)
		if chunk then
			errors[#errors + 1] = chunk
		else
			stderr:close()
			open_pipes = open_pipes - 1
			finish()
		end
	end)
	return handle
end

--- Browser to take YouTube cookies from, if configured. YouTube may ban accounts
--- used with yt-dlp, so only requests that can need a login should use it.
---@return string|nil
function M.cookies_browser()
	local browser = (require("yt-player").config.youtube or {}).cookies_from_browser
	if type(browser) == "string" and browser ~= "" then return browser end
end

local function text(value)
	if type(value) == "string" and value ~= "" then return value end
end

local function parse_track(line)
	local ok, item = pcall(vim.json.decode, line)
	if not ok or type(item) ~= "table" then return end
	local url = text(item.webpage_url) or text(item.url)
	if not url then return end
	local thumbnails = type(item.thumbnails) == "table" and item.thumbnails or {}
	local best = thumbnails[#thumbnails]
	return {
		url = url,
		title = text(item.title) or "Unknown",
		channel = text(item.channel) or text(item.uploader) or "",
		channel_url = text(item.channel_url),
		duration = tonumber(item.duration) or 0,
		id = text(item.id) or "",
		upload_date = text(item.upload_date) or text(item.release_date),
		thumbnail = text(item.thumbnail) or (type(best) == "table" and text(best.url) or nil),
	}
end

--- Collect a page of tracks, or stream batches to on_batch for long imports.
--- Only imports use the configured login: a playlist can be private.
function M.tracks(url, offset, count, callback, on_batch)
	if vim.fn.executable("yt-dlp") == 0 then
		callback({}, "yt-dlp is not installed or not in PATH")
		return
	end
	local args = { "--flat-playlist", "--dump-json", "--no-warnings", "--no-download" }
	if count then
		vim.list_extend(args, { "--playlist-start", tostring(offset + 1), "--playlist-end", tostring(offset + count) })
	end
	local browser = on_batch and M.cookies_browser()
	if browser then
		vim.list_extend(args, { "--cookies-from-browser", browser })
	end
	vim.list_extend(args, { "--", url })
	local results, scheduled = {}, false
	local function flush()
		local batch = results
		results, scheduled = {}, false
		on_batch(batch)
	end
	return M.run(args, function(line)
		local track = parse_track(line)
		if not track then return end
		results[#results + 1] = track
		if on_batch and not scheduled then
			scheduled = true
			vim.schedule(flush)
		end
	end, function(err)
		callback(results, err)
	end)
end

return M
