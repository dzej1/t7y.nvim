-- Minimal config for the demo recording: `nvim -u demo/init.lua +Logs`
-- Needs the mock backend: `python3 demo/mock_server.py`
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)

vim.o.termguicolors = true
vim.o.laststatus = 3
vim.o.statusline = " "
vim.o.showtabline = 0
vim.o.ruler = false
vim.o.shortmess = vim.o.shortmess .. "I"
vim.o.fillchars = "eob: "
vim.cmd.colorscheme("habamax")
for _, g in ipairs({ "Normal", "NormalNC", "EndOfBuffer", "SignColumn", "StatusLine", "StatusLineNC", "WinSeparator" }) do
  vim.api.nvim_set_hl(
    0,
    g,
    vim.tbl_extend("force", vim.api.nvim_get_hl(0, { name = g, link = false }), { bg = "NONE" })
  )
end

-- show the keys being pressed (for the recording)
dofile(root .. "/demo/keycast.lua")

local url = "http://127.0.0.1:" .. (os.getenv("T7Y_DEMO_PORT") or "3999")
require("t7y").setup({
  sources = {
    prod = { type = "loki", url = url },
    prometheus = { type = "prom", url = url },
  },
  saved_dir = root .. "/demo/queries",
  state_dir = vim.fn.tempname(), -- keep the demo out of your real query history
  views = {
    logs = { query = { "# since=3h limit=1000", '{env="prod"} | json' } },
    metrics = {
      query = {
        "# since=3h unit=percent legend={{host}} height=12",
        'avg by (host) (rate(node_cpu_seconds_total{mode!="idle"}[$__rate_interval])) * 100',
      },
    },
  },
})
