-- End-to-end smoke test against the mock backend (demo/mock_server.py), on any OS.
--
--   python3 demo/mock_server.py 3999 &
--   nvim --headless -u NONE -i NONE -c "luafile tests/smoke.lua"
--
-- Exits 0 when every check passes, 1 otherwise.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
vim.o.columns, vim.o.lines = 160, 50

local port = os.getenv("T7Y_TEST_PORT") or "3999"
local url = "http://127.0.0.1:" .. port
local tmp = vim.fn.tempname()

local failures = 0
local function check(name, ok, detail)
  io.stdout:write((ok and "  ok   " or "  FAIL ") .. name .. (ok and "" or ("  — " .. tostring(detail))) .. "\n")
  if not ok then
    failures = failures + 1
  end
end

-- any error must end the process with a failure, not leave a headless nvim running
local function main()
  local t7y = require("t7y")
  t7y.setup({
    sources = { loki = { type = "loki", url = url }, prom = { type = "prom", url = url } },
    saved_dir = tmp .. "/queries",
    state_dir = tmp .. "/state", -- never read or write the real query history
    views = {
      logs = { query = { "# since=3h limit=500", '{env="prod"} | json' } },
      metrics = { query = { "# since=3h unit=percent legend={{host}}", "avg by (host) (node_cpu_seconds_total)" } },
    },
  })

  local function lines(name)
    local b = vim.fn.bufnr(name)
    return b ~= -1 and vim.api.nvim_buf_get_lines(b, 0, -1, false) or {}
  end

  local function winbar(name)
    local w = vim.fn.bufwinid(vim.fn.bufnr(name))
    return w ~= -1 and vim.wo[w].winbar or ""
  end

  local function wait_for(name, pred)
    local ok = vim.wait(20000, pred, 100)
    if not ok then
      check(name .. " (timed out)", false, table.concat(lines("t7y://logs/results"), "\n"):sub(1, 300))
    end
    return ok
  end

  local function logs_done()
    local r = lines("t7y://logs/results")
    return winbar("t7y://logs/results"):find("%d+ lines") ~= nil and r[1] ~= nil and r[1] ~= "loading…"
  end

  local function set_query(kind, q)
    local b = vim.fn.bufnr("t7y://" .. kind .. "/query")
    vim.api.nvim_buf_set_lines(b, 0, -1, false, q)
  end

  -- ── logs ──────────────────────────────────────────────────────────────────────
  io.stdout:write("logs (logcli " .. vim.fn.exepath(t7y.config.logcli) .. ")\n")
  vim.cmd("Logs")
  if wait_for("logs load", logs_done) then
    local r = lines("t7y://logs/results")
    check("log lines rendered", #r > 10, #r)
    check("lines are formatted", r[1]:match("^%d%d:%d%d:%d%d%.%d%d%d %u%u%u ") ~= nil, r[1])
  end
  wait_for("volume bars", function()
    return (lines("t7y://logs/volume")[3] or ""):find("info") ~= nil
  end)

  set_query("logs", { "# since=3h limit=500", '{env="prod"} | json | level="error"' })
  t7y.view("logs").run()
  if wait_for("error filter", logs_done) then
    local r = lines("t7y://logs/results")
    local all_err = #r > 0
    for _, l in ipairs(r) do
      all_err = all_err and l:find(" ERR ", 1, true) ~= nil
    end
    check("label filter keeps only errors", all_err, r[1])
    -- detail popup
    vim.api.nvim_set_current_win(vim.fn.bufwinid(vim.fn.bufnr("t7y://logs/results")))
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    t7y.view("logs").detail()
    local float = vim.api.nvim_win_get_config(0).relative ~= ""
    local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    check("K opens the detail popup with the JSON", float and text:find('"level"') ~= nil, text:sub(1, 120))
    if float then
      vim.cmd("close")
    end
  end

  -- \f on the level column adds a label filter to the query
  local rwin = vim.fn.bufwinid(vim.fn.bufnr("t7y://logs/results"))
  vim.api.nvim_set_current_win(rwin)
  vim.api.nvim_win_set_cursor(0, { 1, 13 }) -- "HH:MM:SS.mmm ERR": column 13 is the level
  vim.cmd("normal \\f")
  local q = table.concat(lines("t7y://logs/query"), "\n")
  check("\\f appends a filter for the field under the cursor", q:find('| level="error"', 1, true) ~= nil, q)
  wait_for("filtered run", logs_done)

  -- \r shows the raw lines
  vim.api.nvim_set_current_win(rwin)
  vim.cmd("normal \\r")
  local r = lines("t7y://logs/results")
  check(
    "\\r shows raw JSON",
    (r[1] or ""):find('{"', 1, true) ~= nil and winbar("t7y://logs/results"):find("raw") ~= nil,
    r[1]
  )
  vim.cmd("normal \\r")

  -- option typos are reported, not ignored
  set_query("logs", { "# since=3h limt=5", '{env="prod"}' })
  t7y.view("logs").run()
  r = lines("t7y://logs/results")
  check("unknown option is an error", (r[1] or ""):find("unknown option limt") ~= nil, r[1])

  -- ── metrics ───────────────────────────────────────────────────────────────────
  io.stdout:write("metrics (curl " .. vim.fn.exepath(t7y.config.curl) .. ")\n")
  vim.cmd("Metrics")
  if wait_for("metrics load", function()
    return winbar("t7y://metrics/results"):find("series") ~= nil
  end) then
    local r = table.concat(lines("t7y://metrics/results"), "\n")
    check("chart has Braille dots", r:find("[\226][\160-\163]") ~= nil, r:sub(1, 200))
    check("legend lists the hosts", r:find("web%-1") ~= nil and r:find("db%-1") ~= nil, r:sub(-300))
  end

  set_query("metrics", { "# type=instant", "probe_success" })
  t7y.view("metrics").run()
  if wait_for("instant query", function()
    return winbar("t7y://metrics/results"):find("instant") ~= nil
  end) then
    local r = lines("t7y://metrics/results")
    check("instant table: header + 5 probes", #r == 6 and r[1]:find("url") ~= nil, #r .. " lines")
  end
  local mapped = vim.api.nvim_buf_call(vim.fn.bufnr("t7y://metrics/results"), function()
    return vim.fn.maparg("<localleader>r", "n")
  end)
  check("metrics view has no \\r mapping", mapped == "", mapped)

  -- closing the tab and reopening keeps the results and the status bar
  vim.cmd("tabclose")
  vim.cmd("Metrics")
  check(
    "reopened metrics keeps its status",
    winbar("t7y://metrics/results"):find("instant") ~= nil,
    winbar("t7y://metrics/results")
  )

  -- the query history went to state_dir, not to stdpath("state")
  check("history is written to state_dir", vim.fn.filereadable(tmp .. "/state/history-logs.json") == 1, tmp)

  -- ── saved queries ─────────────────────────────────────────────────────────────
  vim.ui.input = function(_, cb)
    cb("smoke test")
  end
  t7y.view("metrics").save()
  local saved = vim.fn.glob(tmp .. "/queries/metrics/*.promql", false, true)
  check(
    "\\w saves the query as a file",
    #saved == 1 and saved[1]:find("smoke%-test%.promql$") ~= nil,
    vim.inspect(saved)
  )
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  io.stdout:write("  FAIL error: " .. tostring(err) .. "\n")
  failures = failures + 1
end
io.stdout:write(failures == 0 and "all checks passed\n" or (failures .. " check(s) failed\n"))
vim.cmd(failures == 0 and "qa!" or "cquit 1")
