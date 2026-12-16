-- Small window/buffer helpers shared by the views.
local api = vim.api
local util = require("t7y.util")

local UI = {}

UI.NS_HL = api.nvim_create_namespace("t7y_hl") -- highlights
UI.NS_ID = api.nvim_create_namespace("t7y_id") -- result row -> entry id

function UI.win_ok(w)
  return w and api.nvim_win_is_valid(w)
end

function UI.buf_ok(b)
  return b and api.nvim_buf_is_valid(b)
end

function UI.winbar_escape(s)
  return (s:gsub("%%", "%%%%"))
end

-- nvim_buf_set_lines rejects items containing newlines (label values, log text can have them)
local function flat(lines)
  local out = {}
  for i, l in ipairs(lines) do
    out[i] = l:find("\n", 1, true) and util.oneline(l) or l
  end
  return out
end

-- one buffer line per text line
function UI.split_lines(lines)
  local out = {}
  for _, l in ipairs(lines) do
    vim.list_extend(out, vim.split(l, "\r?\n"))
  end
  return out
end

-- replace a buffer's content and highlights; hls = { {row, col, end_col, hl_group}, ... }
function UI.replace(buf, lines, hls)
  api.nvim_buf_clear_namespace(buf, UI.NS_HL, 0, -1)
  api.nvim_buf_clear_namespace(buf, UI.NS_ID, 0, -1)
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, flat(lines))
  UI.highlight(buf, 0, hls or {})
  vim.bo[buf].modified = false
end

-- append lines; returns the first new row
function UI.append(buf, lines, hls)
  vim.bo[buf].modifiable = true
  local start = api.nvim_buf_line_count(buf)
  api.nvim_buf_set_lines(buf, start, start, false, flat(lines))
  UI.highlight(buf, start, hls or {})
  vim.bo[buf].modified = false
  return start
end

function UI.highlight(buf, row0, hls)
  for _, h in ipairs(hls) do
    pcall(api.nvim_buf_set_extmark, buf, UI.NS_HL, row0 + h[1], h[2], { end_col = h[3], hl_group = h[4] })
  end
end

-- every line of `text` in one highlight group
function UI.message(buf, text, hl)
  local lines = vim.split(text, "\n")
  local hls = {}
  for i, l in ipairs(lines) do
    table.insert(hls, { i - 1, 0, #l, hl or "Comment" })
  end
  UI.replace(buf, lines, hls)
end

-- a window without line numbers, signs or folds
function UI.quiet(w)
  local o = vim.wo[w]
  o.number, o.relativenumber, o.signcolumn, o.foldcolumn = false, false, "no", "0"
  o.cursorline, o.list, o.wrap, o.spell = false, false, false, false
  o.statuscolumn = ""
  o.winfixheight = true
end

-- a named scratch buffer (reused when it still exists); returns buf, created
function UI.mkbuf(name, buftype)
  local b = vim.fn.bufnr(name)
  if b ~= -1 and UI.buf_ok(b) then
    return b, false
  end
  -- unlisted: they are UI panes, not files, so the bufferline / :ls / pickers skip them
  b = api.nvim_create_buf(false, false)
  api.nvim_buf_set_name(b, name)
  vim.bo[b].buftype = buftype
  vim.bo[b].bufhidden = "hide"
  vim.bo[b].swapfile = false
  return b, true
end

-- centered popup closed by q / <Esc> / K
function UI.float(lines, title, opts)
  opts = opts or {}
  lines = UI.split_lines(lines)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].bufhidden = "wipe"
  if opts.filetype then
    vim.bo[buf].filetype = opts.filetype
  end
  local widest = 0
  for _, l in ipairs(lines) do
    widest = math.max(widest, vim.fn.strdisplaywidth(l))
  end
  local width = math.min(vim.o.columns - 8, opts.width or math.max(40, widest + 2))
  local height = math.max(1, math.min(#lines, vim.o.lines - 8))
  local win = api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.floor((vim.o.columns - width) / 2),
    width = width,
    height = height,
    border = "rounded",
    title = " " .. title .. " ",
    title_pos = "center",
  })
  vim.wo[win].wrap = true
  for _, k in ipairs({ "q", "<Esc>", "K" }) do
    vim.keymap.set("n", k, "<cmd>close<cr>", { buffer = buf, nowait = true })
  end
  return win, buf
end

return UI
