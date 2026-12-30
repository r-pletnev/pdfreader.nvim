local utils = require("pdfreader.utils")
local Image = require("pdfreader.image")
local ImagePage = require("pdfreader.pages.image")
local TextPage = require("pdfreader.pages.text")
local Bookmark = require("pdfreader.bookmarks")
local tocParser = require("pdfreader.toc")
local Renderer = require("pdfreader.renderer")

local Book = {}
Book.__index = Book

local active_books = setmetatable({}, { __mode = "k" })

local function viewer_window(buffer)
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == buffer and vim.api.nvim_win_get_config(win).relative == "" then
      return win
    end
  end
end

local function clear_buffer(buffer)
  if not vim.api.nvim_buf_is_valid(buffer) then return end
  vim.bo[buffer].modifiable = true
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "" })
  vim.bo[buffer].modifiable = false
  vim.bo[buffer].modified = false
end

function Book.get_covers_dir()
  return vim.fn.stdpath("data") .. "/pdfreader/covers/books"
end

function Book.get_book_filepath_from_buf_var(buffer)
  local ok, filepath = pcall(vim.api.nvim_buf_get_var, buffer, "book")
  return ok and filepath or nil
end

function Book.new(filepath)
  return setmetatable({
    id = utils.generate_random_string(),
    filepath = filepath,
    filename = vim.fn.fnamemodify(filepath, ":t:r"),
    current_page_number = 1,
    pages = {},
    bookmarks = {},
  }, Book)
end

function Book:dump()
  local result = {}
  for name, value in pairs(self) do
    if name:sub(1, 1) ~= "_" then
      result[name] = name == "pages" and {} or value
    end
  end
  return result
end

function Book:get_input_filepath(page_number)
  return string.format("%s[%d]", self.filepath, math.max(0, page_number - 1))
end

function Book:get_output_filepath_cover()
  local dir = string.format("%s/%s", self.get_covers_dir(), self.id)
  vim.fn.mkdir(dir, "p")
  return dir .. "/cover.png"
end

function Book:_render_cover()
  if self._cover_pending then return end
  local target = self:get_output_filepath_cover()
  if self.cover == target and vim.uv.fs_stat(target) then return end

  local generation = (self._cover_generation or 0) + 1
  self._cover_generation, self._cover_pending = generation, true
  local temporary = target .. "." .. utils.generate_random_string() .. ".png"

  utils.convert_pdf_to_png_async(self:get_input_filepath(1), temporary, { mode = utils.VIEW_MODES.normal }, function(success)
    if self._cover_generation ~= generation then vim.fn.delete(temporary); return end

    self._cover_pending = false
    if success and vim.uv.fs_stat(temporary) then
      if vim.uv.fs_rename(temporary, target) then self.cover = target end
    else
      vim.fn.delete(temporary)
    end
  end)
end

function Book:get_page(page_number, opts)
  local k = opts.mode .. ":" .. page_number

  if opts.mode == utils.VIEW_MODES.text then
    if not self.pages[k] then self.pages[k] = TextPage:new(self.filepath, page_number, opts) end
    return self.pages[k]
  end

  local path = self._renderer and self._renderer:get_cached(page_number, opts.mode)
  if not path then self.pages[k] = nil; return nil end

  if not self.pages[k] or self.pages[k].image.src ~= path then
    self.pages[k] = ImagePage:from_dump(path, page_number, opts)
  end

  return self.pages[k]
end

function Book:get_current_page(opts)
  return self:get_page(self.current_page_number, opts)
end

function Book:get_next_page(opts)
  self.current_page_number = math.min(self.number_of_pages or 1, self.current_page_number + 1)
  return self:get_current_page(opts)
end

function Book:get_prev_page(opts)
  self.current_page_number = math.max(1, self.current_page_number - 1)
  return self:get_current_page(opts)
end

function Book:display_cover(buffer)
  if self.cover and vim.uv.fs_stat(self.cover) then Image.new(self.cover):display(buffer) end
end

function Book:_ensure_runtime()
  active_books[self] = true
  self._views = self._views or {}
  if not self._renderer or self._renderer.disposed then
    self._renderer = Renderer.new(self.filepath)
    return true
  end
  return false
end

function Book:_close_footer(view, parent)
  local footer = view.footers and view.footers[parent]
  if not footer then return end

  view.footers[parent] = nil
  if vim.api.nvim_win_is_valid(footer.win) then pcall(vim.api.nvim_win_close, footer.win, true) end
end

function Book:show_statusline(bufnr, opts)
  local view = self._views and self._views[bufnr]
  if not view or not self.number_of_pages then return end
  view.footers = view.footers or {}

  local label = string.format("Title: %s | Page: %d/%d | View Mode: %s",
    self.filename, self.current_page_number, self.number_of_pages,
    opts.mode == 0 and "standard" or opts.mode == 1 and "dark" or "text")

  local visible = {}

  for _, parent in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(parent) == bufnr and vim.api.nvim_win_get_config(parent).relative == "" then
      visible[parent] = true
      local width = math.max(1, vim.api.nvim_win_get_width(parent))
      local height = math.max(1, vim.api.nvim_win_get_height(parent))
      local footer = view.footers[parent]

      if footer and not vim.api.nvim_win_is_valid(footer.win) then
        view.footers[parent] = nil
        footer = nil
      end

      if not footer then
        local buf = vim.api.nvim_create_buf(false, true)
        vim.bo[buf].bufhidden = "wipe"
        footer = { buf = buf }

        footer.win = vim.api.nvim_open_win(buf, false, {
          relative = "win", win = parent, row = height - 1, col = 0,
          width = width, height = 1, style = "minimal", border = "none",
          focusable = false, mouse = false, zindex = 60, noautocmd = true,
        })

        vim.wo[footer.win].winhighlight = "Normal:StatusLine,NormalNC:StatusLine"
        vim.wo[footer.win].wrap = false
        view.footers[parent] = footer
      elseif footer.width ~= width or footer.height ~= height then
        vim.api.nvim_win_set_config(footer.win, {
          relative = "win", win = parent, row = height - 1, col = 0, width = width, height = 1,
        })
      end

      footer.width, footer.height = width, height

      if footer.label ~= label then
        vim.bo[footer.buf].modifiable = true
        vim.api.nvim_buf_set_lines(footer.buf, 0, -1, false, { label })
        vim.bo[footer.buf].modifiable = false
        vim.bo[footer.buf].modified = false
        footer.label = label
      end
    end
  end

  for parent in pairs(view.footers) do
    if not visible[parent] then self:_close_footer(view, parent) end
  end
end

function Book:resize_view(bufnr)
  local view = self._views and self._views[bufnr]
  if not view or view.mode == utils.VIEW_MODES.text then return end

  if view.placement and not view.placement.closed then
    Image.resize(view.placement, bufnr, self.scale, 1)
  end

  if view.pending and not view.pending.closed then
    Image.resize(view.pending, bufnr, self.scale, 1)
  end
end

function Book:display_page(bufnr, page_number, opts, force)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  self.read_at = os.date("%Y-%m-%d %H:%M:%S")
  local opened = self:_ensure_runtime()
  local changed = self._renderer:refresh()
  local previous_count = self.number_of_pages

  -- Persisted page counts may be stale even when a new renderer sees no change.
  if opened or changed or force or not self.number_of_pages then
    self.number_of_pages = utils.get_pdf_page_count(self.filepath)
  end

  if changed or (previous_count and previous_count ~= self.number_of_pages) then
    self.pages = {}
    self._cover_generation = (self._cover_generation or 0) + 1
    self._cover_pending, self.cover = false, nil
  end

  if not self.number_of_pages or self.number_of_pages < 1 then
    vim.notify("PDFReader: PDF has no readable pages", vim.log.levels.ERROR)
    return
  end

  local target = math.max(1, math.min(page_number or self.current_page_number, self.number_of_pages))
  self.current_page_number = target
  local mode = opts.mode
  local generation = self._renderer.generation
  local view = self._views[bufnr]

  if not view then
    view = { token = 0 }
    self._views[bufnr] = view
  end

  self:show_statusline(bufnr, opts)

  if not force and not changed and view.generation == generation and view.target == target and view.mode == mode then
    self:resize_view(bufnr)
    if view.loading or view.shown == target then return end
  end

  view.token = view.token + 1
  view.target, view.mode, view.loading, view.generation = target, mode, true, generation

  if view.pending and not view.pending.closed then view.pending:close() end
  view.pending = nil

  if force and not changed then
    self.pages[mode .. ":" .. target] = nil
    self._renderer:invalidate(target, mode)
  end

  local token = view.token

  local function current()
    return vim.api.nvim_buf_is_valid(bufnr) and self._views and self._views[bufnr] == view and view.token == token
      and self._renderer and self._renderer.generation == generation
  end

  if mode == utils.VIEW_MODES.text then
    if view.placement and not view.placement.closed then view.placement:close() end
    view.placement = nil
    self._renderer:pin(bufnr)

    local page = self:get_page(target, opts)
    if page and current() then page:render(bufnr, self.scale) end
    view.shown, view.loading = target, false
    vim.bo[bufnr].modified = false
    return
  end

  local first_display = not view.placement
  if first_display then clear_buffer(bufnr) end

  local order = self._renderer:focus(target, mode, self.number_of_pages)
  local prefetch_started = false

  local function prefetch()
    if prefetch_started or not current() then return end
    prefetch_started = true

    for _, nearby in ipairs(order) do
      if nearby ~= target then self._renderer:request(nearby, mode, false) end
    end
  end

  self._renderer:request(target, mode, true, function(path)
    if not current() then return end
    if not path then view.loading = false; return end

    self._renderer:when_ready(target, mode, function(ready, err)
      if not current() then return end

      if not ready then
        view.loading = false
        vim.notify("PDFReader: page " .. target .. ": " .. tostring(err), vim.log.levels.WARN)
        return
      end

      local page = self:get_page(target, opts)
      if not page then view.loading = false; return end

      local previous = view.placement
      local succeeded = false

      local ok, placement = pcall(function()
        return page:render(bufnr, self.scale, function(shown)
          if not current() then
            if shown and not shown.closed then shown:close() end
            return
          end

          if succeeded then return end
          succeeded = true

          view.pending, view.placement = nil, shown
          view.shown, view.loading = target, false
          self._renderer:pin(bufnr, target, mode)
          vim.bo[bufnr].modified = false

          if previous and previous ~= shown and not previous.closed then previous:close() end
          self:show_statusline(bufnr, opts)
          if first_display then prefetch() end

          if not self.cover and not self._cover_pending then
            vim.defer_fn(function()
              if current() then self:_render_cover() end
            end, 500)
          end
        end, 1)
      end)

      if not ok then
        view.loading = false
        vim.notify("PDFReader: " .. tostring(placement), vim.log.levels.ERROR)
        return
      end

      local entry = self._renderer.cache[mode .. ":" .. target]
      if entry and placement then entry.snacks = placement.img end
      if not succeeded then view.pending = placement end

      local attempts = 0

      local function ensure_display()
        if not current() or not view.loading then return end
        if not placement or placement.closed then view.loading = false; return end
        if placement:ready() then placement:update() end

        attempts = attempts + 1
        if attempts == 20 then
          view.loading = false
          view.pending = nil
          if not placement.closed then placement:close() end
          vim.notify("PDFReader: page " .. target .. " could not be placed; retry with n/p or :PDFReader redrawPage", vim.log.levels.WARN)
          return
        end

        vim.defer_fn(ensure_display, 100)
      end

      vim.defer_fn(ensure_display, 100)
    end)
  end)

  if not first_display then prefetch() end
end

function Book:release_buffer(buffer)
  if not self._views or not self._views[buffer] then return end
  local view = self._views[buffer]
  view.token = view.token + 1

  if view.pending and not view.pending.closed then view.pending:close() end
  if view.placement and not view.placement.closed then view.placement:close() end
  for parent in pairs(view.footers or {}) do self:_close_footer(view, parent) end

  self._views[buffer] = nil
  if self._renderer then self._renderer:pin(buffer) end

  if not next(self._views) then
    if self._renderer then self._renderer:dispose() end
    self._renderer, self._views, self.pages = nil, nil, {}
    active_books[self] = nil
  end
end

function Book:dispose()
  if self._views then
    local buffers = vim.tbl_keys(self._views)
    for _, buffer in ipairs(buffers) do self:release_buffer(buffer) end
  elseif self._renderer then
    self._renderer:dispose()
    self._renderer = nil
  end

  active_books[self] = nil
end

function Book:zoom_in(step)
  self.scale = (self.scale or 0) + step
end

function Book:zoom_out(step)
  self.scale = (self.scale or 0) - step
end

function Book:zoom_reset()
  self.scale = nil
end

function Book:add_bookmark(page_number, comment, config)
  self.bookmarks[tostring(page_number)] = Bookmark.new(page_number, comment, self.filepath, self.id, self.number_of_pages, config)
end

function Book:delete_bookmark(page_number)
  self.bookmarks[tostring(page_number)] = nil
end

function Book:get_bookmark(page_number)
  return self.bookmarks[tostring(page_number)]
end

function Book:get_bookmarks(buffer)
  local items = {}
  for _, bookmark in pairs(self.bookmarks) do
    table.insert(items, bookmark:to_ql_format(buffer, self.filepath))
  end
  return items
end

function Book:get_outlines(buffer)
  local toc = utils.parse_outlines_from_pdf(self.filepath, self.number_of_pages)

  if not toc then
    vim.notify("PDFReader: ToC not found in " .. self.filepath, vim.log.levels.WARN)
    return nil
  end

  local result = {}
  for _, entry in ipairs(tocParser.parse(toc)) do
    table.insert(result, entry:to_ql_format(buffer, self.filepath))
  end
  return result
end

function Book:to_ql_format(buffer)
  return {
    bufnr = buffer,
    module = "Book",
    user_data = {
      filename = self.filename,
      filepath = self.filepath,
      current_page_number = self.current_page_number,
      read_at = self.read_at,
    },
  }
end

function Book:save_to_buf_var(buffer)
  vim.api.nvim_buf_set_var(buffer, "book", self.filepath)
end

function Book.cache_stats(buffer)
  local stats = {}

  for book in pairs(active_books) do
    local renderer = book._renderer

    if renderer then
      local pages, pending, bytes, prepared, ready, sent = {}, {}, 0, 0, 0, 0

      for k, entry in pairs(renderer.cache) do
        pages[#pages + 1] = k
        bytes = bytes + entry.size

        if entry.preparation and not entry.preparation_error and entry.preparation:ready() then prepared = prepared + 1 end

        if entry.snacks then
          if entry.snacks:ready() then ready = ready + 1 end
          if entry.snacks.sent then sent = sent + 1 end
        end
      end

      for k in pairs(renderer.pending) do pending[#pending + 1] = k end
      table.sort(pages)
      table.sort(pending)

      stats[book.filepath] = {
        current_page = book.current_page_number,
        total_pages = book.number_of_pages,
        cached_pages = #pages,
        cache_size_mib = math.floor(bytes / 1048576 * 10) / 10,
        prepared_pages = prepared,
        snacks_ready = ready,
        snacks_sent = sent,
        running_jobs = renderer.running,
        queued_jobs = #renderer.queue,
        cached_keys = pages,
        pending_keys = pending,
      }

      local view = buffer and book._views and book._views[buffer]
      if view then
        local placement = view.placement
        local entry = renderer.cache[view.mode .. ":" .. view.target]
        local img = entry and entry.snacks
        local preparation = entry and entry.preparation
        stats[book.filepath].current_view = {
          target = view.target,
          shown = view.shown,
          mode = view.mode,
          loading = view.loading,
          cached = entry ~= nil,
          prepared = preparation and preparation:ready() or false,
          ready = img and img:ready() or false,
          sent = img and img.sent or false,
          image_id = img and img.id,
          placement_id = placement and placement.id,
          placement_closed = placement and placement.closed,
          pending = view.pending ~= nil,
        }
      end
    end
  end

  return stats
end

local group = vim.api.nvim_create_augroup("pdfreader.rendering", { clear = true })

vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
  group = group,
  callback = function(event)
    for book in pairs(active_books) do book:release_buffer(event.buf) end
  end,
})

vim.api.nvim_create_autocmd("WinClosed", {
  group = group,
  callback = function(event)
    local closed = tonumber(event.match)
    if not closed then return end

    for book in pairs(active_books) do
      for _, view in pairs(book._views or {}) do
        if view.footers and view.footers[closed] then book:_close_footer(view, closed) end
      end
    end
  end,
})

vim.api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
  group = group,
  callback = function()
    vim.schedule(function()
      for book in pairs(active_books) do
        for buffer, view in pairs(book._views or {}) do
          if vim.api.nvim_buf_is_valid(buffer) and viewer_window(buffer) then
            book:show_statusline(buffer, { mode = view.mode })
            book:resize_view(buffer)
          end
        end
      end
    end)
  end,
})

vim.api.nvim_create_autocmd("BufWinLeave", {
  group = group,
  callback = function(event)
    vim.schedule(function()
      for book in pairs(active_books) do
        local view = book._views and book._views[event.buf]
        if view and view.mode ~= nil then book:show_statusline(event.buf, { mode = view.mode }) end
      end
    end)
  end,
})

vim.api.nvim_create_autocmd("VimLeavePre", {
  group = group,
  callback = function()
    for book in pairs(active_books) do book:dispose() end
  end,
})

vim.api.nvim_create_user_command("PDFCacheStats", function()
  local stats = Book.cache_stats(vim.api.nvim_get_current_buf())
  vim.notify(vim.inspect(stats), vim.log.levels.INFO, { title = "PDFReader cache" })
end, { desc = "Inspect PDFReader cache and current view" })

return Book
