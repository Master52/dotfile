local M = {}

local function open_fzf_bottom(cmd, on_select)
  -- Save the window you were working in so the file opens there
  local prev_win = vim.api.nvim_get_current_win()

  -- Open a 15-line horizontal split at the very bottom (like Emacs)
  vim.cmd("botright 15new")
  local fzf_win = vim.api.nvim_get_current_win()
  local fzf_buf = vim.api.nvim_get_current_buf()

  -- Keep the buffer clean and unlisted
  vim.bo[fzf_buf].buflisted = false
  vim.opt_local.number = false
  vim.opt_local.relativenumber = false
  vim.opt_local.signcolumn = "no"

  local tmp = vim.fn.tempname()

  vim.fn.termopen(cmd .. " > " .. tmp, {
    on_exit = function()
      -- Close the bottom fzf split
      if vim.api.nvim_win_is_valid(fzf_win) then
        vim.api.nvim_win_close(fzf_win, true)
      end
      -- Return focus to your previous code window
      if vim.api.nvim_win_is_valid(prev_win) then
        vim.api.nvim_set_current_win(prev_win)
      end

      -- Read selection and run action
      if vim.fn.filereadable(tmp) == 1 then
        local lines = vim.fn.readfile(tmp)
        vim.fn.delete(tmp)
        if lines[1] and lines[1] ~= "" then
          on_select(lines[1])
        end
      end
    end,
  })

  vim.cmd("startinsert")
end

-- Find files from bottom split (with right-side preview)
function M.find_files()
  local cmd = "fzf --layout=default --preview 'bat --color=always {} 2>/dev/null || cat {}' --preview-window=right:50%"
  open_fzf_bottom(cmd, function(file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
  end)
end

-- Switch open buffers from bottom split
function M.find_buffers()
  local bufs = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[b].buflisted then
      local name = vim.api.nvim_buf_get_name(b)
      local label = name ~= "" and vim.fn.fnamemodify(name, ":.") or "[No Name]"
      table.insert(bufs, b .. ": " .. label)
    end
  end

  local input = table.concat(bufs, "\n")
  local cmd = "printf " .. vim.fn.shellescape(input) .. " | fzf --layout=default"

  open_fzf_bottom(cmd, function(choice)
    local bufnr = choice:match("^(%d+):")
    if bufnr then
      vim.cmd("buffer " .. bufnr)
    end
  end)
end

function M.commands()
  local cmds = {}
  for name, def in pairs(vim.api.nvim_get_commands({})) do
    local desc = (def.definition or ""):gsub("\n", " ")
    table.insert(cmds, string.format("%-25s | %s", name, desc))
  end
  table.sort(cmds)

  local list_file = vim.fn.tempname()
  vim.fn.writefile(cmds, list_file)

  local cmd = string.format(
    "fzf --layout=default --prompt='M-x > ' < %s; rm -f %s",
    vim.fn.shellescape(list_file),
    vim.fn.shellescape(list_file)
  )

  open_fzf_bottom(cmd, function(choice)
    local command_name = choice:match("^(%S+)")
    if command_name then
      vim.cmd(command_name)
    end
  end)
end


function M.kill_ring()
  local entries = {}
  for i = 0, 9 do
    local reg = tostring(i)
    local content = vim.fn.getreg(reg):gsub("\n", " ↵ ")
    if content ~= "" then
      table.insert(entries, reg .. ": " .. content)
    end
  end

  local input = table.concat(entries, "\n")
  local cmd = "printf " .. vim.fn.shellescape(input) .. " | fzf --layout=default --prompt='Kill Ring > '"

  open_fzf_bottom(cmd, function(choice)
    local reg = choice:match("^(%d):")
    if reg then
      vim.cmd('normal! "' .. reg .. 'p')
    end
  end)
end



-- Setup function to register keymaps
function M.setup()
  vim.keymap.set("n", "<leader>ff", M.find_files, { desc = "FZF Find Files (Bottom)" })
  vim.keymap.set("n", "<leader>fb", M.find_buffers, { desc = "FZF Find Buffers (Bottom)" })
  vim.keymap.set("n", "<leader>:", M.commands, { desc = "M-x Command Palette" })
  vim.keymap.set("n", "<leader>y", M.kill_ring, { desc = "Fuzzy Kill Ring" })
end

return M


