local State = require("pdfreader.state")
local commands = require("pdfreader.commands")

local M = {}
local group = vim.api.nvim_create_augroup("pdfreader.nvim", { clear = true })

-- Calculate the actual zoom limits using the same sizing function as Snacks.
local function zoom_limits(book, buffer)
  local view = book._views and book._views[buffer]
  if not view or view.loading or not view.placement or view.placement.closed then return end

  local win = vim.fn.bufwinid(buffer)
  if win == -1 then return end

  local img = view.placement.img
  if not img or not img.file or not vim.uv.fs_stat(img.file) then return end

  local width = vim.api.nvim_win_get_width(win)
  local height = math.max(1, vim.api.nvim_win_get_height(win) - 1)
  local util = require("snacks.image.util")

  local function fit(rows)
    return util.fit(img.file, { width = width, height = rows }, { info = img.info })
  end

  local ok, maximum = pcall(fit, 1000000)
  if not ok then return end

  -- Find the smallest image height that reaches Snacks' maximum visible size.
  local low, high = 1, 1000000

  while low < high do
    local middle = math.floor((low + high) / 2)
    local success, size = pcall(fit, middle)
    if not success then return end

    if size.width == maximum.width and size.height == maximum.height then
      high = middle
    else
      low = middle + 1
    end
  end

  return 1 - height, math.max(0, low - height)
end

function M.setup(opts)
  if vim.fn.has("nvim-0.11") ~= 1 then
    vim.notify("PDFReader requires Neovim 0.11 or newer", vim.log.levels.ERROR)
    return
  end

  local state = State.new(opts or State.default_options)
  state:load()

  vim.api.nvim_create_autocmd("BufEnter", {
    pattern = "*.pdf",
    group = group,
    callback = function(event)
      state:validate()
      local buffer = event.buf

      vim.bo[buffer].buftype = "nofile"
      vim.bo[buffer].swapfile = false
      vim.bo[buffer].modifiable = false
      vim.bo[buffer].modified = false

      local book = state:get_book_from_buffer_var(buffer)
      if book then book:display_page(buffer, nil, state.opts) end

      local function move(delta)
        local current = state:get_book_from_buffer_var(buffer)
        if not current or not current.number_of_pages then return end

        local target = math.max(1, math.min(current.number_of_pages, current.current_page_number + delta * vim.v.count1))
        if target ~= current.current_page_number then state:get_page_by_number(buffer, target) end
      end

      vim.keymap.set("n", "n", function() move(1) end, { buffer = buffer, desc = "Next PDF page (accepts count)" })
      vim.keymap.set("n", "p", function() move(-1) end, { buffer = buffer, desc = "Previous PDF page (accepts count)" })

      vim.keymap.set("n", "G", function()
        local current = state:get_book_from_buffer_var(buffer)
        if not current or not current.number_of_pages then return end

        vim.ui.input({ prompt = "PDF page (1-" .. current.number_of_pages .. "): " }, function(input)
          if not input or input == "" then return end

          local number = tonumber(input)
          if not number or number % 1 ~= 0 or number < 1 or number > current.number_of_pages then
            vim.notify("PDFReader: invalid page number", vim.log.levels.WARN)
            return
          end

          state:get_page_by_number(buffer, number)
        end)
      end, { buffer = buffer, desc = "Go to PDF page" })

      local function zoom(action)
        local current = state:get_book_from_buffer_var(buffer)
        if not current then return end

        if action == "reset" then
          current:zoom_reset()
          current:resize_view(buffer)
          return
        end

        local minimum, maximum = zoom_limits(current, buffer)
        if not minimum then return end

        -- Normalize any offset that exceeds the current window's limits.
        local previous = current.scale or 0
        local scale = math.max(minimum, math.min(previous, maximum))

        if action == "in" then
          scale = math.min(maximum, scale + 5)
        else
          scale = math.max(minimum, scale - 5)
        end

        if scale == previous then return end

        current.scale = scale == 0 and nil or scale
        current:resize_view(buffer)
      end

      vim.keymap.set("n", "z", function() zoom("in") end, { buffer = buffer, desc = "Zoom in" })
      vim.keymap.set("n", "q", function() zoom("out") end, { buffer = buffer, desc = "Zoom out" })
      vim.keymap.set("n", "e", function() zoom("reset") end, { buffer = buffer, desc = "Fit PDF page" })
    end,
  })

  vim.api.nvim_create_user_command("PDFReader", commands.get_root_cmd(state), {
    nargs = "+",
    desc = "PDFReader commands",
    complete = commands.get_root_cmd_completion_function(),
    bang = false,
  })
end

return M
