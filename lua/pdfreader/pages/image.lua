local Page = require("pdfreader.pages.base")
local utils = require("pdfreader.utils")
local Image = require("pdfreader.image")

local ImagePage = setmetatable({}, { __index = Page })
ImagePage.__index = ImagePage

function ImagePage:new(filepath, page_number, opts)
  local source = utils.convert_pdf_to_png(
    self.get_input_filepath(filepath, page_number),
    self.get_output_filepath(),
    opts
  )
  return self:from_dump(source, page_number, opts)
end

function ImagePage:from_dump(src, page_number, opts)
  return setmetatable({
    image = Image.new(src, opts),
    color_mode = opts.mode,
    page_number = page_number,
  }, ImagePage)
end

function ImagePage.get_input_filepath(filepath, page_number)
  return string.format("%s[%d]", filepath, math.max(0, page_number - 1))
end

function ImagePage.get_output_filepath()
  return vim.fn.tempname() .. ".png"
end

function ImagePage:render(buffer, scale, on_shown, reserved_rows)
  return self.image:display(buffer, scale, on_shown, reserved_rows)
end

function ImagePage:remove(buffer)
  self.image:remove(buffer)
end

return ImagePage
