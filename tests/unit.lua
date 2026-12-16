-- Unit tests for the pure modules; no network, no external tools.
--
--   nvim -l tests/unit.lua
--   TZ=Europe/Prague nvim -l tests/unit.lua   (a zone with DST)
--
-- Exits 0 when every check passes, 1 otherwise.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)

local failures, count = 0, 0
local function eq(name, got, want)
  count = count + 1
  if not vim.deep_equal(got, want) then
    failures = failures + 1
    io.stdout:write(
      "  FAIL " .. name .. "\n    want " .. vim.inspect(want) .. "\n    got  " .. vim.inspect(got) .. "\n"
    )
  end
end

local function run(name, fn)
  local ok, err = xpcall(fn, debug.traceback)
  if not ok then
    failures = failures + 1
    io.stdout:write("  FAIL " .. name .. ": " .. tostring(err) .. "\n")
  end
end

local util = require("t7y.util")
local query = require("t7y.query")
local config = require("t7y.config")
local auth = require("t7y.auth")
local entry = require("t7y.entry")
local volume = require("t7y.volume")
local chart = require("t7y.chart")
local metrics = require("t7y.metrics")

run("util.parse_time", function()
  -- explicit zones must not depend on the machine's zone or on DST (summer and winter dates)
  eq("Z summer", util.parse_time("2026-07-01T12:00:00Z"), 1782907200)
  eq("Z winter", util.parse_time("2026-12-16T08:00:00Z"), 1797408000)
  eq("+02:00 summer", util.parse_time("2026-07-01T14:00:00+02:00"), 1782907200)
  eq("-0500", util.parse_time("2026-07-01T07:00:00-0500"), 1782907200)
  eq("fraction", util.parse_time("2026-07-01T12:00:00.123456789Z"), 1782907200)
  eq("leap day", util.parse_time("2024-02-29T00:00:00Z"), 1709164800)
  eq("before epoch", util.parse_time("1969-12-31T23:00:00Z"), -3600)
  -- no zone = local time, as os.time reads it
  local loc = os.time({ year = 2026, month = 7, day = 1, hour = 12, min = 0, sec = 0 })
  eq("local summer", util.parse_time("2026-07-01 12:00"), loc)
  eq("date only", util.parse_time("2026-07-01"), os.time({ year = 2026, month = 7, day = 1, hour = 0 }))
  eq("garbage", util.parse_time("2026-07-01T12:00:00 nonsense"), nil)
  eq("nil", util.parse_time(nil), nil)
end)

run("util durations", function()
  eq("1h30m", util.parse_dur("1h30m"), 5400)
  eq("bad unit", util.parse_dur("5x"), nil)
  eq("junk", util.parse_dur("5m!"), nil)
  eq("zero", util.parse_dur("0s"), nil)
  eq("fmt 90m", util.fmt_dur(5400), "1h30m")
  eq("fmt 2d", util.fmt_dur(2 * 86400), "2d")
  eq("count", util.fmt_count(1500), "1.5K")
  eq("count M", util.fmt_count(2000000), "2M")
end)

run("util levels + names", function()
  eq("err", util.norm_level("ERROR"), "error")
  eq("pino 50", util.norm_level(50), "error")
  eq("pino 30", util.norm_level(30), "info")
  eq("other", util.norm_level({}), "unknown")
  eq("safe filename", util.safe_filename(' a:b/c*d? "e" '), "a-b-c-d---e-")
end)

run("query.parse", function()
  local q, opts, err = query.parse({ "# since=2h limit=50 live=on", '{app="x"}', "  | json" }, "logs", { source = "s" })
  eq("err", err, nil)
  eq("query", q, '{app="x"}\n  | json')
  eq("opts", opts, { since = "2h", limit = 50, live = true, source = "s" })
  _, _, err = query.parse({ "# limt=5", "up" }, "logs", {})
  eq("typo is an error", err ~= nil and err:find("unknown option limt") ~= nil, true)
  _, _, err = query.parse({ "# limit=5", "up" }, "metrics", {})
  eq("wrong view", err ~= nil and err:find("doesn't apply") ~= nil, true)
  _, _, err = query.parse({ "# since=soon", "up" }, "metrics", {})
  eq("bad value", err ~= nil and err:find("bad since=soon") ~= nil, true)
  _, opts = query.parse({ "# type=instant height=8 min=-1.5", "up" }, "metrics", {})
  eq("metrics opts", opts, { type = "instant", height = 8, min = -1.5 })
end)

run("query.set_opt", function()
  eq("replace", query.set_opt({ "# live=off since=1h", "q" }, "live", "on"), { "# live=on since=1h", "q" })
  eq("word boundary", query.set_opt({ "# olive=1 live=off" }, "live", "on"), { "# olive=1 live=on" })
  eq("percent in value", query.set_opt({ "# source=a" }, "source", "b%1"), { "# source=b%1" })
  eq("append", query.set_opt({ "# since=1h" }, "live", "on"), { "# since=1h live=on" })
  eq("new line", query.set_opt({ "up" }, "live", "on"), { "# live=on", "up" })
end)

run("query.time_range", function()
  local from, to = query.time_range({ since = "1h" }, 10000)
  eq("since", { from, to }, { 6400, 10000 })
  from, to = query.time_range({ from = "2026-07-01T12:00:00Z", to = "2026-07-01T13:00:00Z" }, 0)
  eq("from/to", { from, to }, { 1782907200, 1782910800 })
  local _, _, err = query.time_range({ from = "yesterday" }, 0)
  eq("bad from", err ~= nil, true)
end)

run("config", function()
  config.setup({ sources = { a = { type = "loki", url = "http://x" } }, views = { logs = { query = { "x" } } } })
  config.setup({ sources = { b = { type = "prom", url = "http://y" } } })
  eq("second setup replaces sources", vim.tbl_keys(config.options.sources), { "b" })
  eq("and resets views", config.options.views.logs.query, { "# since=1h limit=1000 live=off", '{job=~".+"}' })
  eq("name filled in", config.options.sources.b.name, "b")
  eq("sources_for", config.sources_for("metrics"), { "b" })
  eq("valid", config.validate_source("b", config.options.sources.b), nil)
  eq("no type", config.validate_source("n", { url = "http://x" }) ~= nil, true)
  eq("bad token_cmd", config.validate_source("n", { type = "loki", url = "http://x", token_cmd = "pass" }) ~= nil, true)
end)

run("auth", function()
  config.setup({ token = "global", token_cmd = { "echo", "g" } })
  eq("own token wins", auth.resolve({ token = "t", token_cmd = { "x" } }).kind, "token")
  eq("own token_cmd beats global token", auth.resolve({ token_cmd = { "x" } }).value, { "x" })
  eq("global token", auth.resolve({}).value, "global")
  config.setup({})
  eq("none", auth.resolve({}).kind, "none")

  vim.env.LOKI_BEARER_TOKEN, vim.env.LOKI_ORG_ID = "leak", "leak"
  local c = auth.credentials({ url = "http://x" }, nil)
  eq("no inherited LOKI_ vars", { c.env.LOKI_BEARER_TOKEN, c.env.LOKI_ORG_ID, c.header }, {})
  eq("LOKI_ADDR set", c.env.LOKI_ADDR, "http://x")
  eq("rest of env kept", c.env.PATH ~= nil, true)
  c = auth.credentials({ url = "http://x", username = "u" }, "p")
  eq("basic", c.header, "Authorization: Basic " .. vim.base64.encode("u:p"))
  eq("basic env", { c.env.LOKI_USERNAME, c.env.LOKI_PASSWORD, c.env.LOKI_BEARER_TOKEN }, { "u", "p" })

  local got
  auth.with_auth({ name = "s", token_cmd = { "t7y-no-such-program" } }, function() end, function(e)
    got = e
  end)
  eq("missing token_cmd program -> on_err", got ~= nil and got:find("could not run token_cmd") ~= nil, true)
  got = nil
  auth.with_auth({
    name = "s",
    token = function()
      error("boom")
    end,
  }, function() end, function(e)
    got = e
  end)
  eq("failing token function -> on_err", got ~= nil and got:find("boom") ~= nil, true)
end)

run("entry", function()
  local raw = {
    timestamp = "2026-07-01T14:00:00.250+02:00",
    labels = { market = "cz" },
    line = 'cz {"level":"error","context":"Api","message":"failed","user.id":7,"stack":"a\\nb"}',
  }
  local e = entry.parse(raw)
  eq("time", e.t, 1782907200)
  eq("level", e.level, "error")
  eq("prefix", e.prefix, "cz")
  local line, segs = entry.format(e, { prefix_label = "market" })
  eq("line", line, "14:00:00.250 ERR cz Api failed stack=a ↵ b user.id=7")
  local col = line:find("cz", 1, true) - 1
  eq("prefix filters on the label", { entry.field_at(e, segs, col, "market") }, { "market", "cz" })
  local _, segs2 = entry.format(e, {})
  eq("no prefix_label: prefix not filterable", entry.field_at(e, segs2, col, nil), nil)
  col = line:find("user.id", 1, true) - 1
  eq("dotted key rejected", entry.field_at(e, segs, col, "market"), nil)
  eq("filter escapes", entry.filter_expr("k", 'a"b\\c\nd', true), '  | k!="a\\"b\\\\c\\nd"')
  eq("multiday", entry.timestr(e, true), "07-01 14:00:00.250")
  local r2 = vim.deepcopy(raw)
  r2.labels = { market = "sk" }
  eq("same line, other labels: different key", entry.key(raw) ~= entry.key(r2), true)
end)

run("volume", function()
  local v = volume.bucket({
    { metric = { detected_level = "info" }, values = { { 0 + 10, "4" }, { 100, "2" } } },
    { metric = { detected_level = "error" }, values = { { 100, "1" } } },
  }, 0, 100, 10)
  eq("buckets", #v.buckets, 10)
  eq("first", v.buckets[1], { total = 4, worst = "info" })
  eq("last worst", v.buckets[10], { total = 3, worst = "error" })
  eq("totals", v.totals, { info = 6, error = 1 })
  local lines = volume.render(v, { 0, 100 })
  eq("3 rows", #lines, 3)
  eq("legend", lines[3]:find("error 1") ~= nil and lines[3]:find("info 6") ~= nil, true)
  eq("loading", volume.render({ loading = true })[3], "  loading volume…")
end)

run("chart", function()
  eq("fmt bytes", chart.fmt(1536, "bytes"), "1.5 KiB")
  eq("fmt ms", chart.fmt(0.25, "s"), "250 ms")
  eq("legend template", chart.series_name({ host = "a" }, "{{host}}-x"), "a-x")
  local cv = chart.canvas(2, 1)
  cv:line(0, 0, 3, 3, "X")
  local text, hls = cv:row(1)
  eq("diagonal", text, "⠑⢄")
  eq("owner", hls[1][3], "X")
  local series, lo, hi = chart.series({ { metric = { a = "1" }, values = { { 0, "1" }, { 10, "NaN" }, { 20, "3" } } } })
  eq("NaN dropped", #series[1].pts, 2)
  eq("range", { lo, hi }, { 1, 3 })
  local lines, _, rows = chart.render_range(
    { result = { { metric = { host = "web" }, values = { { 0, "1" }, { 60, "2" } } } } },
    { width = 80, height = 4, from = 0, to = 60, step = 60 }
  )
  eq("chart + axis + legend", #lines, 4 + 2 + 1 + 2)
  eq("legend row maps to series", rows[#lines].name, '{host="web"}')
  lines = chart.render_instant({
    resultType = "vector",
    result = { { metric = { u = "a" }, value = { 0, "1" } }, { metric = { u = "b" }, value = { 0, "2" } } },
  }, {})
  eq("instant sorted desc", lines[2]:match("^b") ~= nil, true)
end)

run("metrics vars", function()
  eq(
    "interval_ms before interval",
    metrics.substitute_vars("$__interval_ms $__interval $__rate_interval $__range", 60, 3600, 15),
    "60000 60s 75s 3600s"
  )
end)

io.stdout:write(string.format("%d checks, %d failed (TZ=%s)\n", count, failures, os.getenv("TZ") or "system"))
os.exit(failures == 0 and 0 or 1)
