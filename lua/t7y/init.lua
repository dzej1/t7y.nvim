-- t7y.nvim: a Grafana-Explore-like Loki + Prometheus explorer inside nvim.
--
-- Two independent views, each in its own tab with its own query, history and saved queries:
--   :Logs     query buffer (LogQL)   /  volume histogram  /  log lines
--   :Metrics  query buffer (PromQL)  /  Braille chart + series table (or a table for type=instant)
-- The first `#` line of the query holds the options:  # since=1h limit=1000 live=off
-- (or from=2026-12-16T08:00 to=2026-12-16T10:00 instead of since).
--
-- Layout of the code:
--   config   defaults, setup() merging, source validation
--   view     the shared view shell (tab, query buffer, history, saved queries, running)
--   logs     logs backend   (logcli, entry, volume)
--   metrics  metrics backend (prom, chart)
--   auth, query, ui, util   shared helpers
local config = require("t7y.config")

local M = {}

M.config = config.options

local BACKENDS = {
  logs = function(view)
    return require("t7y.logs").new(view)
  end,
  metrics = function(view)
    return require("t7y.metrics").new(view)
  end,
}

local views = {}

function M.view(kind)
  if not views[kind] then
    views[kind] = require("t7y.view").new(kind, BACKENDS[kind], function(other)
      M.view(other).open()
    end)
  end
  return views[kind]
end

function M.setup(opts)
  M.config = config.setup(opts)
  for name, src in pairs(M.config.sources) do
    local err = config.validate_source(name, src)
    if err then
      vim.notify("t7y: source " .. err .. " — see :checkhealth t7y", vim.log.levels.WARN)
    end
  end
  vim.api.nvim_create_user_command("Logs", function()
    M.view("logs").open()
  end, { desc = "Loki log explorer" })
  vim.api.nvim_create_user_command("Metrics", function()
    M.view("metrics").open()
  end, { desc = "Prometheus metrics explorer" })
  local group = vim.api.nvim_create_augroup("t7y", { clear = true })
  vim.api.nvim_create_autocmd("TabClosed", {
    group = group,
    callback = function()
      for _, v in pairs(views) do
        v.on_tab_closed()
      end
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      for _, v in pairs(views) do
        v.stop()
      end
    end,
  })
end

return M
