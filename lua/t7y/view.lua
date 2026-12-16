-- The view shell shared by :Logs and :Metrics: tab + layout, query buffer, history, saved queries,
-- source picking, the common half of running a query, and jobs/timers. What a run does and how results
-- look is up to the backend (t7y.logs / t7y.metrics).
--
-- Backend contract (see backend.new(view)):
--   tool()                         -> path, option name     external tool the backend needs
--   buffers()                      create extra buffers (called on open)
--   attach()                       open extra windows next to view.S.rwin (called on open)
--   start(id)                      a run begins: reset per-run state, show "loading"
--   run(id, src, q, opts, auth)    do the run; results only if view.current(id)
--   status(extra)                  draw the results winbar
--   redraw()                       re-draw after the tab was reopened
--   detail()                       K on a result row
--   on_stop()                      jobs were stopped
--   hints                          extra key hints for the query winbar
--   defaults                       extra option defaults (e.g. { limit = 1000 })
--   keymaps(map)                   extra result-buffer keymaps
local api = vim.api
local auth = require("t7y.auth")
local config = require("t7y.config")
local query = require("t7y.query")
local ui = require("t7y.ui")
local util = require("t7y.util")

local View = {}

-- reuse the current tab when it only shows an empty buffer or a dashboard
local function can_reuse_tab()
  if #api.nvim_tabpage_list_wins(0) ~= 1 then
    return false
  end
  local cur = api.nvim_get_current_buf()
  local ft = vim.bo[cur].filetype
  local empty = api.nvim_buf_get_name(cur) == ""
    and not vim.bo[cur].modified
    and api.nvim_buf_line_count(cur) == 1
    and api.nvim_buf_get_lines(cur, 0, 1, false)[1] == ""
  return empty or ft == "snacks_dashboard" or ft == "dashboard"
end

local function missing(tool, option)
  if vim.fn.executable(tool) == 1 then
    return nil
  end
  return string.format(
    "%s not found.\nInstall it or set the `%s` option to its full path — see :checkhealth t7y",
    tool,
    option
  )
end

-- kind: "logs" | "metrics"; new_backend: function(view) -> backend; switch(kind) opens the other view
function View.new(kind, new_backend, switch)
  local V = { kind = kind }
  local other = kind == "logs" and "metrics" or "logs"
  local S = { jobs = {}, timers = {}, run_id = 0 }
  V.S = S

  local function VC()
    return config.options.views[kind]
  end

  local B = new_backend(V)

  -- ─── jobs and timers ──────────────────────────────────────────────────────

  function V.current(id)
    return id == S.run_id and ui.buf_ok(S.rbuf)
  end

  -- run fn after ms unless the run was superseded or stopped meanwhile
  function V.after(id, ms, fn)
    local t = vim.uv.new_timer()
    S.timers[t] = true
    t:start(ms, 0, function()
      vim.schedule(function()
        if S.timers[t] then
          S.timers[t] = nil
          t:close()
          if id == S.run_id then
            fn()
          end
        end
      end)
    end)
  end

  function V.stop()
    for _, j in pairs(S.jobs) do
      pcall(function()
        j:kill(15)
      end)
    end
    S.jobs = {}
    for t in pairs(S.timers) do
      t:stop()
      t:close()
    end
    S.timers = {}
    B.on_stop()
  end

  -- stops everything and makes callbacks of the current run no-ops
  local function invalidate()
    V.stop()
    S.run_id = S.run_id + 1
  end

  -- ─── results pane messages ────────────────────────────────────────────────

  function V.placeholder(text, hl)
    if ui.buf_ok(S.rbuf) then
      ui.message(S.rbuf, text, hl)
      S.placeholder = true
    end
  end

  function V.error(msg)
    msg = vim.trim(tostring(msg or "unknown error"))
    V.placeholder(msg ~= "" and msg or "unknown error", "DiagnosticError")
    B.status("error")
  end

  -- ─── query buffer ─────────────────────────────────────────────────────────

  -- query window height = its lines (3..14) + 1 row for the winbar
  local function query_height()
    return math.max(3, math.min(api.nvim_buf_line_count(S.qbuf), 14)) + 1
  end

  local function fit_query()
    if ui.win_ok(S.qwin) and ui.buf_ok(S.qbuf) then
      api.nvim_win_set_height(S.qwin, query_height())
    end
  end

  local function query_lines()
    return api.nvim_buf_get_lines(S.qbuf, 0, -1, false)
  end

  local function set_query_lines(lines)
    api.nvim_buf_set_lines(S.qbuf, 0, -1, false, lines)
  end

  local function defaults()
    return vim.tbl_extend(
      "force",
      { since = "1h", live = false, source = config.default_source(kind) },
      B.defaults or {}
    )
  end

  -- -> q, opts, lines | nil, nil, nil, err
  local function read_query()
    local lines = query_lines()
    local q, opts, err = query.parse(lines, kind, defaults())
    return q, opts, lines, err
  end

  local function set_opt(key, value)
    set_query_lines(query.set_opt(query_lines(), key, value))
  end

  -- ─── history ──────────────────────────────────────────────────────────────

  local function hist_file()
    return config.options.state_dir .. "/history-" .. kind .. ".json"
  end

  local function save_history(lines)
    local text = table.concat(lines, "\n")
    local out = { { t = os.time(), text = text } }
    for _, h in ipairs(util.read_json(hist_file()) or {}) do
      if h.text ~= text and #out < config.options.history_size then
        table.insert(out, h)
      end
    end
    util.write_json(hist_file(), out)
  end

  function V.history()
    local hist = util.read_json(hist_file()) or {}
    if #hist == 0 then
      return vim.notify("t7y: no history yet", vim.log.levels.INFO)
    end
    vim.ui.select(hist, {
      prompt = "Query history",
      format_item = function(h)
        local body = {}
        for _, l in ipairs(vim.split(h.text, "\n")) do
          table.insert(body, vim.trim(l))
        end
        return os.date("%m-%d %H:%M", h.t) .. "  " .. table.concat(body, " ")
      end,
    }, function(h)
      if h and ui.buf_ok(S.qbuf) then
        set_query_lines(vim.split(h.text, "\n"))
        V.run()
      end
    end)
  end

  -- ─── running ──────────────────────────────────────────────────────────────

  function V.run()
    if not ui.buf_ok(S.qbuf) then
      return
    end
    local q, opts, lines, err = read_query()
    if err then
      return V.error(err)
    end
    if q == "" then
      return
    end
    local from, to, terr = query.time_range(opts, os.time())
    if terr then
      return V.error(terr)
    end
    local src = config.options.sources[opts.source]
    if not src then
      return V.error(
        "unknown source="
          .. tostring(opts.source)
          .. " — configured for this view: "
          .. table.concat(config.sources_for(kind), ", ")
      )
    end
    if src.type ~= config.SOURCE_TYPE[kind] then
      return V.error(
        "source=" .. opts.source .. " is " .. src.type .. ", this is the " .. kind .. " view — \\t switches views"
      )
    end
    local tool_err = missing(B.tool())
    if tool_err then
      return V.error(tool_err)
    end
    save_history(lines)
    invalidate()
    local id = S.run_id
    S.query, S.opts, S.from, S.to = q, opts, from, to
    S.has_run = true
    vim.bo[S.qbuf].modified = false
    V.placeholder("loading…")
    B.start(id)
    auth.with_auth(src, function(a)
      if id == S.run_id then
        B.run(id, src, q, opts, a)
      end
    end, function(msg)
      if id == S.run_id then
        V.error(msg)
      end
    end)
  end

  -- ─── query actions ────────────────────────────────────────────────────────

  -- pick the data source from the configured ones and write it into the `#` line
  function V.pick_source()
    vim.ui.select(config.sources_for(kind), {
      prompt = "Data source",
      format_item = function(n)
        return n .. "  (" .. config.options.sources[n].type .. ")"
      end,
    }, function(n)
      if n then
        set_opt("source", n)
      end
    end)
  end

  function V.toggle_live()
    local _, opts, _, err = read_query()
    if err then
      return V.error(err)
    end
    set_opt("live", opts.live and "off" or "on")
    V.run()
  end

  -- append a pipeline stage (`  | ...`) after the last non-empty query line and rerun
  function V.append_stage(stage)
    local lines = query_lines()
    local last = #lines
    while last > 0 and vim.trim(lines[last]) == "" do
      last = last - 1
    end
    api.nvim_buf_set_lines(S.qbuf, last, last, false, { stage })
    V.run()
  end

  -- ─── saved queries ────────────────────────────────────────────────────────

  local function saved_dir()
    return config.options.saved_dir .. "/" .. kind
  end

  local function set_qbar()
    if not ui.win_ok(S.qwin) then
      return
    end
    local name = S.saved_name and ("%#Special#" .. ui.winbar_escape(S.saved_name) .. "%*  ") or ""
    vim.wo[S.qwin].winbar = " %#Title#"
      .. VC().lang
      .. "%*  "
      .. name
      .. "%#Comment#⏎ run · \\w save · \\o open · \\h history · \\t "
      .. other
      .. " · \\l live · \\s source"
      .. (B.hints or "")
      .. " · K detail · ⇥ · q%*"
  end

  local function load_saved(path)
    if not ui.buf_ok(S.qbuf) then
      return
    end
    set_query_lines(vim.fn.readfile(path))
    S.saved_name = vim.fn.fnamemodify(path, ":t:r")
    set_qbar()
    V.run()
  end

  function V.save()
    local lang, ext = VC().lang, VC().ext
    vim.ui.input({ prompt = "Save " .. lang .. " query as: ", default = S.saved_name or "" }, function(name)
      name = util.safe_filename(name)
      if name == "" then
        return
      end
      vim.fn.mkdir(saved_dir(), "p")
      local path = saved_dir() .. "/" .. name .. "." .. ext
      vim.fn.writefile(query_lines(), path)
      S.saved_name = name
      set_qbar()
      vim.notify("saved " .. vim.fn.fnamemodify(path, ":~"))
    end)
  end

  function V.open_saved()
    local lang, ext = VC().lang, VC().ext
    local files = vim.fn.glob(saved_dir() .. "/*." .. ext, false, true)
    if #files == 0 then
      return vim.notify("no saved " .. lang .. " queries yet — \\w saves the current one")
    end
    local items = {}
    for _, f in ipairs(files) do
      table.insert(items, { text = vim.fn.fnamemodify(f, ":t:r"), file = f })
    end
    local ok_snacks = pcall(function()
      Snacks.picker.pick({
        title = "Saved " .. lang .. " queries",
        items = items,
        format = "text",
        preview = "file",
        confirm = function(picker, item)
          picker:close()
          if item then
            load_saved(item.file)
          end
        end,
      })
    end)
    if not ok_snacks then
      vim.ui.select(items, {
        prompt = "Saved " .. lang .. " queries",
        format_item = function(i)
          return i.text
        end,
      }, function(i)
        if i then
          load_saved(i.file)
        end
      end)
    end
  end

  -- ─── layout ───────────────────────────────────────────────────────────────

  function V.close()
    invalidate()
    if #api.nvim_list_tabpages() == 1 then
      vim.cmd("confirm qall")
    elseif S.tab and api.nvim_tabpage_is_valid(S.tab) then
      api.nvim_set_current_tabpage(S.tab)
      vim.cmd("tabclose")
    end
    S.tab = nil
  end

  function V.map(buf, lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, silent = true, desc = desc })
  end

  local function setup_buffers()
    local qnew, rnew
    S.qbuf, qnew = ui.mkbuf("t7y://" .. kind .. "/query", "acwrite")
    S.rbuf, rnew = ui.mkbuf("t7y://" .. kind .. "/results", "nofile")
    B.buffers()

    if qnew then
      local last = util.read_json(hist_file())
      set_query_lines(last and last[1] and vim.split(last[1].text, "\n") or VC().query)
      vim.bo[S.qbuf].modified = false
      vim.bo[S.qbuf].filetype = VC().ext
      query.syntax(S.qbuf)
      -- keep the query window as tall as the query (also for edits made by \f, history, saved queries)
      api.nvim_buf_attach(S.qbuf, false, {
        on_lines = function()
          vim.schedule(fit_query)
        end,
      })
      -- :w runs the query
      api.nvim_create_autocmd("BufWriteCmd", { buffer = S.qbuf, callback = V.run })
      V.map(S.qbuf, "<CR>", V.run, "Run query")
      V.map(S.qbuf, "<Tab>", function()
        if ui.win_ok(S.rwin) then
          api.nvim_set_current_win(S.rwin)
        end
      end, "Go to results")
    end
    if rnew then
      vim.bo[S.rbuf].filetype = "t7y"
      V.map(S.rbuf, "K", B.detail, "Details of the row")
      V.map(S.rbuf, "<CR>", B.detail, "Details of the row")
      V.map(S.rbuf, "q", V.close, "Close " .. kind)
      V.map(S.rbuf, "<Tab>", function()
        if ui.win_ok(S.qwin) then
          api.nvim_set_current_win(S.qwin)
        end
      end, "Go to query")
      B.keymaps(function(lhs, rhs, desc)
        V.map(S.rbuf, lhs, rhs, desc)
      end)
    end
    if qnew or rnew then
      for _, b in ipairs({ S.qbuf, S.rbuf }) do
        V.map(b, "<localleader>l", V.toggle_live, "Toggle live")
        V.map(b, "<localleader>h", V.history, "Query history")
        V.map(b, "<localleader>s", V.pick_source, "Pick data source")
        V.map(b, "<localleader>w", V.save, "Save query")
        V.map(b, "<localleader>o", V.open_saved, "Open saved query")
        V.map(b, "<localleader>t", function()
          switch(other)
        end, "Switch to " .. other)
      end
    end
  end

  function V.open()
    if S.tab and api.nvim_tabpage_is_valid(S.tab) then
      api.nvim_set_current_tabpage(S.tab)
      if ui.win_ok(S.qwin) then
        api.nvim_set_current_win(S.qwin)
      end
      return
    end
    setup_buffers()

    if not can_reuse_tab() then
      vim.cmd("tabnew")
    end
    S.tab = api.nvim_get_current_tabpage()
    local scratch = api.nvim_get_current_buf()

    S.rwin = api.nvim_get_current_win()
    api.nvim_win_set_buf(S.rwin, S.rbuf)
    if
      scratch ~= S.rbuf
      and ui.buf_ok(scratch)
      and api.nvim_buf_get_name(scratch) == ""
      and not vim.bo[scratch].modified
    then
      pcall(api.nvim_buf_delete, scratch, {})
    end
    ui.quiet(S.rwin)
    vim.wo[S.rwin].cursorline = true
    vim.wo[S.rwin].winfixheight = false

    local above = B.attach() or S.rwin
    S.qwin = api.nvim_open_win(S.qbuf, true, { split = "above", win = above, height = query_height() })
    ui.quiet(S.qwin)
    vim.wo[S.qwin].winfixheight = false
    set_qbar()

    -- a live run was stopped when the tab closed: start it again; otherwise just redraw
    if S.has_run and not (S.opts and S.opts.live) then
      B.redraw()
    else
      V.run()
    end
  end

  function V.on_tab_closed()
    if S.tab and not api.nvim_tabpage_is_valid(S.tab) then
      invalidate()
      S.tab = nil
    end
  end

  V.detail = B.detail

  return V
end

return View
