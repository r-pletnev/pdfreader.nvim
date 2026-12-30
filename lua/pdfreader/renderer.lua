local utils = require("pdfreader.utils")

local Renderer = {}
Renderer.__index = Renderer

local MAX_JOBS = 4
local MAX_PAGES = 96
local MAX_BYTES = 512 * 1024 * 1024
local PRELOAD_ALL_UP_TO = 40
local PREFETCH_AHEAD = 24
local PREFETCH_BEHIND = 16

local function key(page, mode)
  return mode .. ":" .. page
end

local function revision(path)
  local stat = vim.uv.fs_stat(path)
  if not stat then return nil end
  return table.concat({ stat.dev or 0, stat.ino or 0, stat.size or 0, (stat.mtime or {}).sec or 0, (stat.mtime or {}).nsec or 0 }, ":")
end

function Renderer.new(filepath)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  return setmetatable({
    filepath = filepath,
    dir = dir,
    revision = revision(filepath),
    generation = 0,
    cache = {},
    pending = {},
    queue = {},
    running = 0,
    pinned = {},
    wanted = {},
    focus_page = 1,
    focus_mode = utils.VIEW_MODES.normal,
    tick = 0,
    serial = 0,
    disposed = false,
  }, Renderer)
end

function Renderer:_touch(entry)
  self.tick = self.tick + 1
  entry.used = self.tick
end

function Renderer:get_cached(page, mode)
  local k = key(page, mode)
  local entry = self.cache[k]
  if entry and vim.uv.fs_stat(entry.path) then
    self:_touch(entry)
    return entry.path
  end
  if entry then self.cache[k] = nil end
end

-- Explicit redraws regenerate only the requested page. An in-flight
-- conversion can still be reused, since it has not produced a cached page yet.
function Renderer:invalidate(page, mode)
  local k = key(page, mode)
  local entry = self.cache[k]
  if entry then
    self.cache[k] = nil
    vim.fn.delete(entry.path)
  end
end

function Renderer:pin(buffer, page, mode)
  self.pinned[buffer] = page and key(page, mode) or nil
  self:_evict()
end

function Renderer:_evict()
  local count, bytes, protected = 0, 0, {}
  for _, k in pairs(self.pinned) do protected[k] = true end
  protected[key(self.focus_page, self.focus_mode)] = true

  for _, entry in pairs(self.cache) do
    count, bytes = count + 1, bytes + entry.size
  end

  while count > MAX_PAGES or bytes > MAX_BYTES do
    local worst_key, worst, farthest = nil, nil, -1

    for k, entry in pairs(self.cache) do
      if not protected[k] then
        local distance = math.abs(entry.page - self.focus_page)
        if entry.mode ~= self.focus_mode then distance = distance + MAX_PAGES end

        if distance > farthest or (distance == farthest and (not worst or entry.used < worst.used)) then
          farthest, worst_key, worst = distance, k, entry
        end
      end
    end

    if not worst then break end
    self.cache[worst_key] = nil
    vim.fn.delete(worst.path)
    count, bytes = count - 1, bytes - worst.size
  end
end

function Renderer:refresh()
  if self.disposed then return false end
  local current = revision(self.filepath)
  if current == self.revision then return false end

  self.revision = current
  self.generation = self.generation + 1
  for _, entry in pairs(self.cache) do vim.fn.delete(entry.path) end
  self.cache, self.pending, self.queue, self.wanted, self.pinned = {}, {}, {}, {}, {}
  return true
end

function Renderer:focus(page, mode, count)
  local wanted, order = {}, {}

  local function add(p)
    if p < 1 or p > count then return end
    local k = key(p, mode)
    if wanted[k] then return end
    wanted[k] = true
    order[#order + 1] = p
  end

  add(page)
  local ahead, behind
  if count <= PRELOAD_ALL_UP_TO then
    ahead, behind = count, count
  else
    ahead, behind = PREFETCH_AHEAD, PREFETCH_BEHIND
  end

  for distance = 1, math.max(ahead, behind) do
    if distance <= ahead then add(page + distance) end
    if distance <= behind then add(page - distance) end
  end

  self.focus_page, self.focus_mode, self.wanted = page, mode, wanted

  for i = #self.queue, 1, -1 do
    local job = self.queue[i]
    if not wanted[job.key] then
      table.remove(self.queue, i)
      if self.pending[job.key] == job then self.pending[job.key] = nil end
    end
  end

  self:_evict()
  return order
end

function Renderer:_warm(k, entry)
  if entry.preparation or entry.preparation_error or entry.warming then return end
  entry.warming = true

  vim.schedule(function()
    entry.warming = false
    if self.disposed or self.cache[k] ~= entry then return end

    -- Prepare Snacks' identification metadata without creating a terminal
    -- image. Image.new() would upload every prefetched page to the terminal.
    local ok, err = pcall(function()
      Snacks.image.setup()
      entry.preparation = Snacks.image.convert.convert({ src = entry.path })
      entry.preparation:run()
    end)

    if not ok then entry.preparation_error = tostring(err) end
  end)
end

function Renderer:when_ready(page, mode, callback)
  local k = key(page, mode)
  local entry = self.cache[k]
  if not entry then return callback(false, "page not cached") end
  self:_warm(k, entry)

  local attempts = 0
  local function check()
    if self.disposed or self.cache[k] ~= entry then return callback(false, "image cache changed") end

    if entry.preparation_error then return callback(false, entry.preparation_error) end
    local preparation = entry.preparation
    if preparation and preparation:done() then
      if preparation:error() then return callback(false, preparation:error()) end
      return callback(true)
    end

    attempts = attempts + 1
    if attempts >= 200 then return callback(false, "image identification timed out") end
    vim.defer_fn(check, 25)
  end

  check()
end

function Renderer:_pump()
  if self.disposed then return end

  while self.running < MAX_JOBS and #self.queue > 0 do
    local job = table.remove(self.queue, 1)

    if job.generation == self.generation and self.pending[job.key] == job then
      job.started = true
      self.running = self.running + 1
      self.serial = self.serial + 1

      local output = self.dir .. "/" .. self.generation .. "-" .. job.key:gsub(":", "-") .. "-" .. self.serial .. ".png"
      local input = string.format("%s[%d]", self.filepath, job.page - 1)

      utils.convert_pdf_to_png_async(input, output, { mode = job.mode }, function(ok, err)
        self.running = self.running - 1
        if self.pending[job.key] == job then self.pending[job.key] = nil end

        local stat = ok and vim.uv.fs_stat(output)
        local valid = not self.disposed and job.generation == self.generation and stat and stat.size > 0

        if valid and (self.wanted[job.key] or #job.callbacks > 0) then
          local previous = self.cache[job.key]
          if previous then vim.fn.delete(previous.path) end

          local entry = { path = output, size = stat.size, page = job.page, mode = job.mode }
          self:_touch(entry)
          self.cache[job.key] = entry
          self:_warm(job.key, entry)

          for _, cb in ipairs(job.callbacks) do
            local success, msg = pcall(cb, output)
            if not success then vim.notify("PDFReader: " .. tostring(msg), vim.log.levels.ERROR) end
          end

          self:_evict()
        else
          vim.fn.delete(output)

          if not valid and not self.disposed and job.generation == self.generation then
            for _, cb in ipairs(job.callbacks) do
              local success, msg = pcall(cb, nil, err)
              if not success then vim.notify("PDFReader: " .. tostring(msg), vim.log.levels.ERROR) end
            end

            if #job.callbacks > 0 then
              vim.notify("PDFReader: page " .. job.page .. " failed to render: " .. tostring(err or "unknown error"), vim.log.levels.ERROR)
            end
          end
        end

        self:_pump()
      end)
    end
  end
end

function Renderer:request(page, mode, priority, callback)
  if self.disposed then return end
  local cached = self:get_cached(page, mode)
  if cached then
    if callback then callback(cached) end
    return
  end

  local k = key(page, mode)
  local job = self.pending[k]

  if job then
    if callback then job.callbacks[#job.callbacks + 1] = callback end

    if priority and not job.started then
      for i, queued in ipairs(self.queue) do
        if queued == job then table.remove(self.queue, i); break end
      end
      table.insert(self.queue, 1, job)
    end
  else
    job = { key = k, page = page, mode = mode, generation = self.generation, callbacks = {}, started = false }
    if callback then job.callbacks[1] = callback end
    self.pending[k] = job
    table.insert(self.queue, priority and 1 or #self.queue + 1, job)
  end

  self:_pump()
end

function Renderer:dispose()
  if self.disposed then return end
  self.disposed = true
  self.generation = self.generation + 1
  self.pending, self.queue, self.cache, self.pinned, self.wanted = {}, {}, {}, {}, {}
  vim.fn.delete(self.dir, "rf")
end

return Renderer
