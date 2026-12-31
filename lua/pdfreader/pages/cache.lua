local uv = vim.uv or vim.loop
local prefix = vim.fn.tempname()

local M = {}

---@param filepath string
---@return string?
function M.version(filepath)
	local stat = uv.fs_stat(filepath)
	if not stat or stat.type ~= "file" then
		return nil
	end
	return vim.fn.sha256(vim.json.encode({
		filepath,
		stat.dev,
		stat.ino,
		stat.size,
		stat.mtime.sec,
		stat.mtime.nsec,
		stat.ctime.sec,
		stat.ctime.nsec,
	}))
end

---@param version string
---@param page_number integer
---@param mode mode
---@return string
function M.path(version, page_number, mode)
	return string.format("%s-%s-%d-%d", prefix, version, page_number, mode or 0)
end

---@param path string
---@param convert fun(output: string): boolean
---@return boolean
function M.ensure(path, convert)
	if vim.fn.getfsize(path) > 0 then
		return true
	end
	local tmp = vim.fn.tempname() .. "." .. vim.fn.fnamemodify(path, ":e")
	local success = convert(tmp)
	if not success or vim.fn.getfsize(tmp) <= 0 then
		if success then
			vim.notify("PDFReader: converter produced no page data", vim.log.levels.ERROR)
		end
		vim.fn.delete(tmp)
		return false
	end
	local ok, err = uv.fs_rename(tmp, path)
	if not ok then
		vim.fn.delete(tmp)
		vim.notify("PDFReader: " .. tostring(err), vim.log.levels.ERROR)
		return false
	end
	return true
end

return M
