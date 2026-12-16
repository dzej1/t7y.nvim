-- KeyCastr-style overlay for the demo recording: shows the keys you press in a floating
-- badge in the bottom-right corner. Typed text is grouped (`?timeout`), special keys get
-- symbols (⏎ ⇥ ⎋). Clears itself after a short pause.
local api = vim.api

local NAMES = {
  ["<CR>"] = "⏎",
  ["<Tab>"] = "⇥",
  ["<Esc>"] = "⎋",
  ["<BS>"] = "⌫",
  ["<Up>"] = "↑",
  ["<Down>"] = "↓",
  ["<Left>"] = "←",
  ["<Right>"] = "→",
}
-- keys keytrans() spells out that are really just characters
local CHARS = { ["<Space>"] = " ", ["<lt>"] = "<", ["<Bar>"] = "|", ["<Bslash>"] = "\\" }
local MAX_WIDTH = 46
local CLEAR_AFTER = 1600

api.nvim_set_hl(0, "KeycastNormal", { fg = "#1e1e2e", bg = "#f5c2e7", bold = true })
api.nvim_set_hl(0, "KeycastBorder", { fg = "#f5c2e7", bg = "NONE" })

local tokens = {} -- { text = "...", run = true|false, mode = "n"|"i"|"c"|... }
local buf = api.nvim_create_buf(false, true)
local win
local timer = vim.uv.new_timer()

local function close()
  tokens = {}
  if win and api.nvim_win_is_valid(win) then
    api.nvim_win_close(win, true)
  end
  win = nil
end

local function render()
  local parts = {}
  for _, t in ipairs(tokens) do
    table.insert(parts, t.text)
  end
  local text = table.concat(parts, "  ")
  -- keep the newest keys when it gets long
  while vim.fn.strdisplaywidth(text) > MAX_WIDTH do
    text = vim.fn.strcharpart(text, 1)
  end
  text = "  " .. text .. "  "
  api.nvim_buf_set_lines(buf, 0, -1, false, { text })
  local width = vim.fn.strdisplaywidth(text)
  local cfg = {
    relative = "editor",
    row = vim.o.lines - 5,
    col = vim.o.columns - width - 4,
    width = width,
    height = 1,
    style = "minimal",
    border = "rounded",
    focusable = false,
    zindex = 300,
    noautocmd = true,
  }
  if win and api.nvim_win_is_valid(win) then
    api.nvim_win_set_config(win, cfg)
  else
    win = api.nvim_open_win(buf, false, cfg)
    vim.wo[win].winhighlight =
      "Normal:KeycastNormal,FloatBorder:KeycastBorder,Search:KeycastNormal,CurSearch:KeycastNormal,IncSearch:KeycastNormal"
  end
end

vim.on_key(function(_, typed)
  if not typed or typed == "" then
    return
  end
  local key = vim.fn.keytrans(typed)
  -- the mode the key is typed in: normal-mode keys and inserted text become separate groups
  local mode = api.nvim_get_mode().mode:sub(1, 1)
  -- `:`, `/` and `?` open the command line: group them with what is typed after them
  if mode == "n" and (key == ":" or key == "/" or key == "?") then
    mode = "c"
  end
  vim.schedule(function()
    -- plain characters (a mapping like `\\t` arrives as one "<Bslash>t")
    local plain = key:gsub("<%a+>", function(name)
      return CHARS[name]
    end)
    local ch = not plain:find("<%a+>") and plain or nil
    local last = tokens[#tokens]
    if
      ch
      and last
      and last.run
      and last.mode == mode
      and not (mode == "c" and (ch == ":" or ch == "/" or ch == "?"))
    then
      last.text = last.text .. ch
    else
      table.insert(tokens, { text = ch or NAMES[key] or key, run = ch ~= nil, mode = mode })
    end
    while #tokens > 8 do
      table.remove(tokens, 1)
    end
    render()
    timer:stop()
    timer:start(CLEAR_AFTER, 0, vim.schedule_wrap(close))
  end)
end)
