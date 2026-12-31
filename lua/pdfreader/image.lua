local api = require("snacks.image")

local Image = {}
Image.__index = Image
Image.DEFAULT_SCALE = 60

-- Only previously placed images may need to be resent. Fresh images are
-- transmitted by Snacks when their identification completes.
local images = setmetatable({}, { __mode = "v" })

local function dimensions(buffer, scale, reserved_rows)
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == buffer and vim.api.nvim_win_get_config(win).relative == "" then
      return math.max(1, vim.api.nvim_win_get_width(win)),
        math.max(1, vim.api.nvim_win_get_height(win) - (reserved_rows or 0) + (scale or 0))
    end
  end
  return math.max(1, vim.o.columns), math.max(1, Image.DEFAULT_SCALE + (scale or 0))
end

function Image.new(src, opts)
  return setmetatable({ src = src, mode = (opts or {}).mode or 0 }, Image)
end

function Image:display(buffer, scale, on_shown, reserved_rows)
  api.setup()
  local native = images[self.src]
  if native and not next(native.placements) then
    native.sent = false
  end

  local width, height = dimensions(buffer, scale, reserved_rows)
  local updated = false
  local placement = api.placement.new(buffer, self.src, {
    pos = { 1, 0 },
    conceal = true,
    width = width,
    height = height,
    on_update = function(p)
      if updated then return end
      updated = true
      if on_shown then on_shown(p) end
    end,
  })
  images[self.src] = placement.img
  return placement
end

function Image.resize(placement, buffer, scale, reserved_rows)
  if not placement or placement.closed then return end
  local width, height = dimensions(buffer, scale, reserved_rows)
  if placement.opts.width == width and placement.opts.height == height then return end
  placement.opts.width, placement.opts.height = width, height
  placement:update()
end

function Image:remove(buffer)
  api.placement.clean(buffer)
end

return Image
