-- Logs backend (Loki via logcli): log lines, volume histogram, live tail, detail popup, field filters.
local api = vim.api
local config = require("t7y.config")
local entry = require("t7y.entry")
local logcli = require("t7y.logcli")
local ui = require("t7y.ui")
local util = require("t7y.util")
local volume = require("t7y.volume")

local Logs = {}

-- entries kept during a live tail; older ones are dropped from the buffer and from memory
local MAX_ENTRIES = 20000

function Logs.new(view)
  local S = view.S
  -- per-run state
  local function fresh(raw, multiday)
    return { entries = {}, seen = {}, by_id = {}, next_id = 0, raw = raw, multiday = multiday }
  end
  local R = fresh(false, false)
  local B = { hints = " · \\f/\\F filter · \\r raw", defaults = { limit = 1000 } }

  local function VC()
    return config.options.views.logs
  end

  function B.tool()
    return config.options.logcli, "logcli"
  end

  -- ─── entries + results buffer ─────────────────────────────────────────────

  local function add_entry(raw)
    local key = entry.key(raw)
    if R.seen[key] then
      return nil
    end
    R.seen[key] = true
    local e = entry.parse(raw)
    R.next_id = R.next_id + 1
    e.id, e.key = R.next_id, key
    table.insert(R.entries, e)
    R.by_id[e.id] = e
    return e
  end

  local function render(list)
    local lines, hls = {}, {}
    for i, e in ipairs(list) do
      local line, segs = entry.format(e, { raw = R.raw, multiday = R.multiday, prefix_label = VC().prefix_label })
      e.segs = segs
      lines[i] = line
      for _, s in ipairs(segs) do
        if s[3] then
          table.insert(hls, { i - 1, s[1], s[2], s[3] })
        end
      end
    end
    return lines, hls
  end

  local function tag_rows(list, start)
    for i, e in ipairs(list) do
      api.nvim_buf_set_extmark(S.rbuf, ui.NS_ID, start + i - 1, 0, { id = e.id })
    end
  end

  local function put_entries(list, replace)
    local lines, hls = render(list)
    local start = 0
    if replace or S.placeholder then
      ui.replace(S.rbuf, lines, hls)
      S.placeholder = false
    else
      start = ui.append(S.rbuf, lines, hls)
    end
    tag_rows(list, start)
  end

  -- drop the oldest entries beyond MAX_ENTRIES (live tail)
  local function trim()
    local extra = #R.entries - MAX_ENTRIES
    if extra <= 0 then
      return
    end
    for i = 1, extra do
      local e = R.entries[i]
      R.by_id[e.id], R.seen[e.key] = nil, nil
    end
    R.entries = vim.list_slice(R.entries, extra + 1)
    vim.bo[S.rbuf].modifiable = true
    api.nvim_buf_set_lines(S.rbuf, 0, extra, false, {})
    vim.bo[S.rbuf].modified = false
  end

  local function entry_at_cursor()
    if not ui.buf_ok(S.rbuf) then
      return nil
    end
    local row = api.nvim_win_get_cursor(0)[1] - 1
    local marks = api.nvim_buf_get_extmarks(S.rbuf, ui.NS_ID, { row, 0 }, { row, -1 }, {})
    return marks[1] and R.by_id[marks[1][1]] or nil
  end

  local function scroll_to_end()
    if ui.win_ok(S.rwin) then
      api.nvim_win_set_cursor(S.rwin, { api.nvim_buf_line_count(S.rbuf), 0 })
    end
  end

  function B.status(extra)
    if not ui.win_ok(S.rwin) then
      return
    end
    local parts = {}
    local n = #R.entries
    if S.from and S.opts then
      local first, last = R.entries[1], R.entries[n]
      if n > 0 and first.t and last.t then
        table.insert(
          parts,
          string.format(
            "%d lines · %s → %s (%s of %s)",
            n,
            entry.timestr(first, R.multiday),
            entry.timestr(last, R.multiday),
            util.fmt_dur(last.t - first.t),
            util.fmt_dur(S.to - S.from)
          )
        )
      else
        table.insert(parts, n .. " lines")
      end
    end
    if R.raw then
      table.insert(parts, "raw")
    end
    if extra then
      table.insert(parts, extra)
    end
    local bar = " %#Title#Logs%* " .. ui.winbar_escape(table.concat(parts, "  ·  "))
    if R.tailing then
      bar = bar .. "  %#DiagnosticError#● LIVE%*"
    end
    vim.wo[S.rwin].winbar = bar
  end

  -- ─── volume pane ──────────────────────────────────────────────────────────

  local function draw_volume()
    if not ui.buf_ok(S.vbuf) then
      return
    end
    local first, last = R.entries[1], R.entries[#R.entries]
    local lines, hls = volume.render(R.volume, first and { first.t, last.t })
    ui.replace(S.vbuf, lines, hls)
    vim.bo[S.vbuf].modifiable = false
  end

  local function run_volume(id, env, q, from, to)
    local width = ui.win_ok(S.vwin) and api.nvim_win_get_width(S.vwin) or 100
    local step = volume.step(from, to, width)
    R.volume = { loading = true }
    draw_volume()
    S.jobs.volume = logcli.query(
      volume.query(q, step),
      {
        "--from=" .. util.rfc(from),
        "--to=" .. util.rfc(to),
        "--step=" .. step .. "s",
        "-o",
        "raw",
      },
      env,
      function(out, err)
        if id ~= S.run_id then
          return
        end
        local ok, series = pcall(vim.json.decode, out or "")
        if err then
          R.volume = { err = util.oneline(err):sub(1, 200) }
        elseif not ok or type(series) ~= "table" then
          R.volume = { err = "unexpected output" }
        else
          R.volume = volume.bucket(series, from, to, step)
        end
        draw_volume()
      end
    )
  end

  function B.buffers()
    local new
    S.vbuf, new = ui.mkbuf("t7y://logs/volume", "nofile")
    if new then
      view.map(S.vbuf, "q", view.close, "Close logs")
    end
  end

  function B.attach()
    S.vwin = api.nvim_open_win(S.vbuf, false, { split = "above", win = S.rwin, height = 3 })
    ui.quiet(S.vwin)
    vim.wo[S.vwin].winbar = ""
    return S.vwin
  end

  -- ─── running ──────────────────────────────────────────────────────────────

  local function append_raw(raws)
    local new = {}
    for _, raw in ipairs(raws) do
      local e = add_entry(raw)
      if e then
        table.insert(new, e)
      end
    end
    if #new == 0 or not ui.buf_ok(S.rbuf) then
      return
    end
    -- follow the tail only when the cursor is already on the last line
    local follow = S.placeholder
      or (ui.win_ok(S.rwin) and api.nvim_win_get_cursor(S.rwin)[1] >= api.nvim_buf_line_count(S.rbuf))
    put_entries(new, false)
    trim()
    if follow then
      scroll_to_end()
    end
    B.status()
  end

  local function start_tail(id, env)
    if id ~= S.run_id then
      return
    end
    local newest = R.entries[#R.entries]
    local since = newest and newest.t and math.max(1, os.time() - newest.t + 1) or 5
    R.tailing = true
    B.status()
    S.jobs.tail = logcli.tail(
      S.query,
      { "--since=" .. since .. "s", "--limit=1000", "-o", "jsonl" },
      env,
      function(lines)
        if id == S.run_id then
          append_raw(util.decode_lines(lines))
        end
      end,
      function(err)
        if id ~= S.run_id then
          return
        end
        -- the websocket dropped: reconnect
        B.status("reconnecting… " .. util.oneline(err):sub(1, 80))
        view.after(id, 2000, function()
          start_tail(id, env)
        end)
      end
    )
  end

  function B.start()
    R = fresh(R.raw, (S.to - S.from) > 86400)
    B.status("loading…")
  end

  function B.run(id, _, q, opts, auth)
    local t0 = vim.uv.hrtime()
    local from, to = S.from, S.to
    run_volume(id, auth.env, q, from, to)
    S.jobs.logs = logcli.query(
      q,
      {
        "--from=" .. util.rfc(from),
        "--to=" .. util.rfc(to),
        "--limit=" .. opts.limit,
        "--batch=" .. math.max(1, math.min(opts.limit, 5000)),
        "-o",
        "jsonl",
      },
      auth.env,
      function(out, err)
        if not view.current(id) then
          return
        end
        if err then
          return view.error(err)
        end
        -- logcli returns newest first; show oldest → newest like a log file
        local raws = util.decode_lines(vim.split(out, "\n"))
        local list = {}
        for i = #raws, 1, -1 do
          local e = add_entry(raws[i])
          if e then
            table.insert(list, e)
          end
        end
        if #list == 0 then
          view.placeholder("no logs in this range")
        else
          put_entries(list, true)
          scroll_to_end()
        end
        B.status(string.format("%.1fs", (vim.uv.hrtime() - t0) / 1e9))
        draw_volume()
        if opts.live then
          start_tail(id, auth.env)
        end
      end
    )
  end

  function B.on_stop()
    R.tailing = false
  end

  function B.redraw()
    draw_volume()
    B.status()
  end

  -- ─── actions on result lines ──────────────────────────────────────────────

  function B.detail()
    local e = entry_at_cursor()
    if not e then
      return
    end
    local lines
    if e.json then
      local jq = config.options.jq
      local r = vim.fn.executable(jq) == 1 and vim.system({ jq, "." }, { stdin = e.json, text = true }):wait()
        or { code = 1 }
      lines = r.code == 0 and vim.split(vim.trim(r.stdout), "\n") or { e.json }
      -- multi-line strings (stack traces) are unreadable escaped; show them expanded
      for k, v in pairs(e.obj) do
        if type(v) == "string" and v:find("\n") then
          table.insert(lines, "")
          table.insert(lines, "// ── " .. k .. " ──")
          for _, l in ipairs(vim.split(v, "\r?\n")) do
            table.insert(lines, "// " .. l)
          end
        end
      end
    else
      lines = vim.split(e.line, "\n")
    end
    local labels = vim.tbl_keys(e.labels)
    table.sort(labels)
    if #labels > 0 then
      table.insert(lines, "")
      table.insert(lines, "// ── labels ──")
      for _, k in ipairs(labels) do
        if not (e.obj and e.obj[k] ~= nil) then
          table.insert(lines, "// " .. k .. " = " .. util.oneline(tostring(e.labels[k])))
        end
      end
    end
    table.insert(lines, 1, "// " .. (e.ts or "") .. (e.prefix ~= "" and ("  " .. util.oneline(e.prefix)) or ""))
    ui.float(lines, "log line", { filetype = "jsonc", width = 140 })
  end

  -- add `| key="value"` (or !=) for the field under the cursor and rerun
  local function filter(negate)
    local e = entry_at_cursor()
    if not e or not e.segs then
      return
    end
    local key, value = entry.field_at(e, e.segs, api.nvim_win_get_cursor(0)[2], VC().prefix_label)
    if not key then
      return vim.notify("t7y: " .. value)
    end
    view.append_stage(entry.filter_expr(key, value, negate))
  end

  local function toggle_raw()
    R.raw = not R.raw
    if #R.entries > 0 then
      local row = ui.win_ok(S.rwin) and api.nvim_win_get_cursor(S.rwin)[1] or 1
      put_entries(R.entries, true)
      if ui.win_ok(S.rwin) then
        api.nvim_win_set_cursor(S.rwin, { math.min(row, api.nvim_buf_line_count(S.rbuf)), 0 })
      end
    end
    B.status()
  end

  function B.keymaps(map)
    map("<localleader>r", toggle_raw, "Toggle raw lines")
    map("<localleader>f", function()
      filter(false)
    end, "Filter: field = value under cursor")
    map("<localleader>F", function()
      filter(true)
    end, "Filter: field != value under cursor")
  end

  return B
end

return Logs
