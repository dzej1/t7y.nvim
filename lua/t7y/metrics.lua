-- Metrics backend (Prometheus via curl): Braille chart + series table, instant tables, auto-refresh.
local api = vim.api
local chart = require("t7y.chart")
local config = require("t7y.config")
local prom = require("t7y.prom")
local ui = require("t7y.ui")
local util = require("t7y.util")

local Metrics = {}

-- Grafana's $__rate_interval / $__interval / $__interval_ms / $__range
function Metrics.substitute_vars(q, step, range, scrape_interval)
  local rate = math.max(4 * scrape_interval, step + scrape_interval)
  q = q:gsub("%$__rate_interval", rate .. "s")
  q = q:gsub("%$__interval_ms", tostring(step * 1000))
  q = q:gsub("%$__interval", step .. "s")
  q = q:gsub("%$__range", range .. "s")
  return q
end

-- the first row (1-based) that shows a series, or nil
local function first_row(rows)
  local first
  for r in pairs(rows) do
    first = (not first or r < first) and r or first
  end
  return first
end

function Metrics.new(view)
  local S = view.S
  local R = { rows = {} } -- per-run state
  local B = {}

  function B.tool()
    return config.options.curl, "curl"
  end

  function B.status(extra)
    if not ui.win_ok(S.rwin) then
      return
    end
    R.status = extra
    local bar = " %#Title#Metrics%* " .. ui.winbar_escape(extra or "")
    if R.refresh_every then
      bar = bar .. "  %#DiagnosticError#● every " .. util.fmt_dur(R.refresh_every) .. "%*"
    end
    vim.wo[S.rwin].winbar = bar
  end

  function B.start()
    R = { rows = {}, refresh_every = S.opts.live and (util.parse_dur(S.opts.refresh) or 30) or nil }
    B.status("loading…")
  end

  local function fetch(id, src, q, opts, auth)
    local width = ui.win_ok(S.rwin) and api.nvim_win_get_width(S.rwin) or 120
    local instant = opts.type == "instant"
    -- `since` ranges slide forward on every refresh
    if not opts.from then
      local now = os.time()
      S.from, S.to = now - (S.to - S.from), now
    end
    local step = util.parse_dur(opts.step) or math.max(1, math.ceil((S.to - S.from) / math.max(40, (width - 12) * 2)))
    local expr = Metrics.substitute_vars(q, step, S.to - S.from, config.options.scrape_interval)
    local t0 = vim.uv.hrtime()
    local endpoint, params
    if instant then
      endpoint, params = "query", { query = expr, time = S.to }
    else
      endpoint, params = "query_range", { query = expr, start = S.from, ["end"] = S.to, step = step }
    end
    S.jobs.prom = prom.request(config.options.curl, src.url, auth.header, endpoint, params, function(data, err)
      if not view.current(id) then
        return
      end
      if not data then
        return view.error(err)
      end
      local o = {
        width = width,
        height = opts.height or config.options.chart_height,
        from = S.from,
        to = S.to,
        step = step,
        unit = opts.unit,
        legend = opts.legend,
        sort = opts.sort,
        min = opts.min,
        max = opts.max,
      }
      local render = instant and chart.render_instant or chart.render_range
      local lines, hls, rows = render(data, o)
      ui.replace(S.rbuf, lines, hls)
      S.placeholder = false
      R.rows = rows
      -- start on the first series row (once per run; auto-refresh keeps the cursor)
      if not R.cursor_set and ui.win_ok(S.rwin) then
        R.cursor_set = true
        local first = first_row(rows)
        if first then
          api.nvim_win_set_cursor(S.rwin, { first, 0 })
        end
      end
      B.status(
        string.format(
          "%s · %d series · %s · %.1fs",
          opts.source,
          data.result and #data.result or 0,
          instant and "instant" or (util.fmt_dur(S.to - S.from) .. " · step " .. util.fmt_dur(step)),
          (vim.uv.hrtime() - t0) / 1e9
        )
      )
      if R.refresh_every then
        view.after(id, R.refresh_every * 1000, function()
          fetch(id, src, q, opts, auth)
        end)
      end
    end)
  end

  B.run = fetch

  function B.on_stop()
    -- a stopped view isn't refreshing anymore; the next run decides again
    if R.refresh_every then
      R.refresh_every = nil
      B.status(R.status)
    end
  end

  function B.redraw()
    B.status(R.status)
  end

  function B.detail()
    local s = R.rows[api.nvim_win_get_cursor(0)[1]]
    if not s then
      return
    end
    local keys = vim.tbl_keys(s.metric)
    table.sort(keys)
    local lines = { s.name, "" }
    for _, k in ipairs(keys) do
      table.insert(lines, k .. " = " .. s.metric[k])
    end
    if s.stats and s.stats.n > 0 then
      table.insert(lines, "")
      for _, k in ipairs({ "last", "min", "max", "avg" }) do
        table.insert(lines, string.format("%-4s %s", k, chart.fmt(s.stats[k], S.opts and S.opts.unit)))
      end
    end
    ui.float(lines, "series")
  end

  function B.buffers() end

  function B.attach() end

  function B.keymaps() end

  return B
end

return Metrics
