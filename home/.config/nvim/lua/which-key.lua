local M = {}
local win_id, buf_id, timer

local function close()
	if timer then pcall(function() timer:stop() timer:close() end) timer = nil end
	if win_id and vim.api.nvim_win_is_valid(win_id) then vim.api.nvim_win_close(win_id, true) end
	win_id = nil
end

local function show()
	close()
	local lines = {}
	for _, m in ipairs(vim.api.nvim_get_keymap("n")) do
		local s = (m.lhs or ""):match("^ (.+)$") or (m.lhs or ""):match("^<Space>(.+)$")
		if s and s ~= "" then
			table.insert(lines, string.format(" %-6s -> %s", s, m.desc or "[Cmd]"))
		end
	end
	if #lines == 0 then return end
	table.sort(lines)

	buf_id = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf_id, 0, -1, false, lines)
	local h = math.min(#lines, 12)
	win_id = vim.api.nvim_open_win(buf_id, false, {
		relative = "editor", width = vim.o.columns - 2, height = h,
		row = vim.o.lines - h - 3, col = 0, style = "minimal", border = "rounded",
	})
	vim.cmd("redraw")
end

function M.setup(opts)
	local delay = (opts and opts.delay) or 250
	local ns = vim.api.nvim_create_namespace("fast_wk")
	local active = false

	vim.on_key(function(key)
		if vim.api.nvim_get_mode().mode ~= "n" then
			if active then active = false vim.schedule(close) end
			return
		end
		if not active and key == " " then
			active = true
			timer = vim.uv.new_timer()
			timer:start(delay, 0, vim.schedule_wrap(function() if active then show() end end))
		elseif active and key ~= "" then
			active = false
			vim.schedule(close)
		end
	end, ns)
end

return M

