-- Text rendering of Prometheus results: Braille line charts, series tables, instant-value tables.
-- Pure: data in, { lines, highlights, rows } out.
local P = {}

-- ─── formatting ─────────────────────────────────────────────────────────────

local function trim_num(s)
  return (s:gsub("(%..-)0+$", "%1"):gsub("%.$", ""))
end

local function scaled(v, base, units)
  local i = 1
  while math.abs(v) >= base and i < #units do
    v = v / base
    i = i + 1
  end
  return trim_num(string.format("%.2f", v)) .. units[i]
end

function P.fmt(v, unit)
  if v == nil then
    return "-"
  end
  if v ~= v then
    return "NaN"
  end
  if v == math.huge then
    return "+Inf"
  elseif v == -math.huge then
    return "-Inf"
  end
  unit = unit or "none"
  if unit == "percent" then
    return trim_num(string.format("%.1f", v)) .. "%"
  elseif unit == "percentunit" then
    return trim_num(string.format("%.1f", v * 100)) .. "%"
  elseif unit == "bytes" then
    return scaled(v, 1024, { " B", " KiB", " MiB", " GiB", " TiB" })
  elseif unit == "binBps" or unit == "Bps" then
    return scaled(v, 1024, { " B/s", " KiB/s", " MiB/s", " GiB/s" })
  elseif unit == "s" then
    if math.abs(v) < 1 then
      return trim_num(string.format("%.1f", v * 1000)) .. " ms"
    end
    return trim_num(string.format("%.2f", v)) .. " s"
  end
  if math.abs(v) >= 1000 then
    return scaled(v, 1000, { "", "K", "M", "G", "T" })
  end
  if v == math.floor(v) then
    return tostring(math.floor(v))
  end
  return trim_num(string.format("%.3f", v))
end

-- Grafana-style legend: "{{instance}}" templates, else metric{labels}
function P.series_name(metric, legend)
  if legend and legend ~= "" and legend ~= "__auto" then
    return (legend:gsub("{{%s*([%w_]+)%s*}}", function(k)
      return metric[k] or ""
    end))
  end
  local keys = {}
  for k in pairs(metric) do
    if k ~= "__name__" then
      table.insert(keys, k)
    end
  end
  table.sort(keys)
  local parts = {}
  for _, k in ipairs(keys) do
    table.insert(parts, k .. '="' .. metric[k] .. '"')
  end
  local name = metric.__name__ or ""
  if #parts == 0 then
    return name ~= "" and name or "{}"
  end
  return name .. "{" .. table.concat(parts, ", ") .. "}"
end

local function pad(s, w, right)
  local n = vim.fn.strdisplaywidth(s)
  if n > w then
    return vim.fn.strcharpart(s, 0, math.max(0, w - 1)) .. "…"
  end
  return right and (string.rep(" ", w - n) .. s) or (s .. string.rep(" ", w - n))
end

local COLORS = {
  "DiagnosticOk",
  "DiagnosticWarn",
  "DiagnosticInfo",
  "DiagnosticError",
  "Special",
  "Function",
  "Constant",
  "Type",
}

-- ─── Braille canvas ─────────────────────────────────────────────────────────

-- W×H cells of 2×4 dots each; dots are addressed in dot coordinates (0,0 = top left)
local Canvas = {}
Canvas.__index = Canvas

local DOT = { { 0x01, 0x02, 0x04, 0x40 }, { 0x08, 0x10, 0x20, 0x80 } }

function P.canvas(W, H)
  local c = setmetatable({ W = W, H = H, WD = W * 2, HD = H * 4, bits = {}, owner = {} }, Canvas)
  for r = 1, H do
    c.bits[r], c.owner[r] = {}, {}
    for col = 1, W do
      c.bits[r][col] = 0
    end
  end
  return c
end

function Canvas:dot(x, y, hl)
  if x < 0 or x >= self.WD or y < 0 or y >= self.HD then
    return
  end
  local col, r = math.floor(x / 2) + 1, math.floor(y / 4) + 1
  self.bits[r][col] = bit.bor(self.bits[r][col], DOT[x % 2 + 1][y % 4 + 1])
  self.owner[r][col] = hl
end

-- Bresenham
function Canvas:line(x0, y0, x1, y1, hl)
  local dx, dy = math.abs(x1 - x0), -math.abs(y1 - y0)
  local sx, sy = x0 < x1 and 1 or -1, y0 < y1 and 1 or -1
  local err = dx + dy
  while true do
    self:dot(x0, y0, hl)
    if x0 == x1 and y0 == y1 then
      return
    end
    local e2 = 2 * err
    if e2 >= dy then
      err, x0 = err + dy, x0 + sx
    end
    if e2 <= dx then
      err, y0 = err + dx, y0 + sy
    end
  end
end

local function braille(bits)
  return string.char(0xE2, 0xA0 + math.floor(bits / 64), 0x80 + bits % 64)
end

-- row r (1-based) -> text, highlights { {c0, c1, hl} } relative to the row's start
function Canvas:row(r)
  local parts, hls, col = {}, {}, 0
  for c = 1, self.W do
    local b = self.bits[r][c]
    local ch = b == 0 and " " or braille(b)
    table.insert(parts, ch)
    if b ~= 0 then
      table.insert(hls, { col, col + #ch, self.owner[r][c] })
    end
    col = col + #ch
  end
  return table.concat(parts), hls
end

-- ─── range query → chart + table ────────────────────────────────────────────

-- matrix result -> series { metric, name, pts = {{t, y}}, stats = {n, min, max, avg, last}, hl }, ymin, ymax
-- (NaN / ±Inf samples are dropped; ymin/ymax = nil when there is no finite sample)
function P.series(result, legend)
  local series = {}
  local ymin, ymax = math.huge, -math.huge
  for i, s in ipairs(result or {}) do
    local pts, stats = {}, { n = 0, sum = 0, min = math.huge, max = -math.huge }
    for _, v in ipairs(s.values or {}) do
      local t, y = tonumber(v[1]), tonumber(v[2])
      if y and y == y and y ~= math.huge and y ~= -math.huge then
        table.insert(pts, { t, y })
        stats.n, stats.sum = stats.n + 1, stats.sum + y
        stats.min, stats.max = math.min(stats.min, y), math.max(stats.max, y)
      end
    end
    if stats.n > 0 then
      ymin, ymax = math.min(ymin, stats.min), math.max(ymax, stats.max)
      stats.last = pts[#pts][2]
      stats.avg = stats.sum / stats.n
    end
    table.insert(series, {
      metric = s.metric or {},
      name = P.series_name(s.metric or {}, legend),
      pts = pts,
      stats = stats,
      hl = COLORS[(i - 1) % #COLORS + 1],
    })
  end
  if ymin == math.huge then
    return series, nil, nil
  end
  return series, ymin, ymax
end

-- appends lines/hls to `out` (out.lines, out.hls)
local function emit(out, line, hls)
  local row = #out.lines
  for _, h in ipairs(hls) do
    table.insert(out.hls, { row, h[1], h[2], h[3] })
  end
  table.insert(out.lines, line)
end

local AXIS_W = 10

local function plot(out, series, o, ymin, ymax)
  local W = math.max(20, o.width - AXIS_W - 1)
  local H = math.max(3, o.height)
  local cv = P.canvas(W, H)
  local span = math.max(1, o.to - o.from)
  local function to_xy(p)
    local x = math.floor((p[1] - o.from) / span * (cv.WD - 1) + 0.5)
    local fy = math.max(0, math.min(1, (p[2] - ymin) / (ymax - ymin)))
    return x, cv.HD - 1 - math.floor(fy * (cv.HD - 1) + 0.5)
  end
  for _, s in ipairs(series) do
    local prev
    for _, p in ipairs(s.pts) do
      local x, y = to_xy(p)
      -- gaps longer than a few steps stay gaps
      if prev and (p[1] - prev.t) <= 2.5 * o.step then
        cv:line(prev.x, prev.y, x, y, s.hl)
      else
        cv:dot(x, y, s.hl)
      end
      prev = { t = p[1], x = x, y = y }
    end
  end
  -- chart rows with a y axis
  for r = 1, H do
    local label = ""
    if r == 1 then
      label = P.fmt(ymax, o.unit)
    elseif r == H then
      label = P.fmt(ymin, o.unit)
    elseif r == math.floor((H + 1) / 2) then
      label = P.fmt(ymin + (ymax - ymin) * (H - r) / (H - 1), o.unit)
    end
    local prefix = label == "" and (string.rep(" ", AXIS_W) .. "│") or (pad(label, AXIS_W - 1, true) .. " ┤")
    local text, hls = cv:row(r)
    for _, h in ipairs(hls) do
      h[1], h[2] = h[1] + #prefix, h[2] + #prefix
    end
    table.insert(hls, 1, { 0, #prefix, "Comment" })
    emit(out, prefix .. text, hls)
  end
  -- x axis
  local fmt = span > 86400 and "%m-%d %H:%M" or "%H:%M"
  local base = string.rep(" ", AXIS_W) .. "└" .. string.rep("─", W)
  emit(out, base, { { 0, #base, "Comment" } })
  local t0, t1, tm = os.date(fmt, o.from), os.date(fmt, o.to), os.date(fmt, math.floor((o.from + o.to) / 2))
  local labels = string.rep(" ", AXIS_W + 1) .. t0
  local mid_at = AXIS_W + 1 + math.floor(W / 2) - math.floor(#tm / 2)
  labels = labels .. string.rep(" ", math.max(1, mid_at - #labels)) .. tm
  labels = labels .. string.rep(" ", math.max(1, AXIS_W + 1 + W - #t1 - #labels)) .. t1
  emit(out, labels, { { 0, #labels, "Comment" } })
  emit(out, "", {})
end

-- one row per series with last/min/max/avg; out.rows[row] = series for K
local function legend_table(out, series, o)
  local longest = 6
  for _, s in ipairs(series) do
    longest = math.max(longest, vim.fn.strdisplaywidth(s.name))
  end
  local name_w = math.max(10, math.min(longest + 2, o.width - 4 * 11 - 3))
  local function num(v, ok)
    return pad(ok and P.fmt(v, o.unit) or "-", 11, true)
  end
  local head = "  " .. pad("series", name_w)
  for _, h in ipairs({ "last", "min", "max", "avg" }) do
    head = head .. pad(h, 11, true)
  end
  emit(out, head, { { 0, #head, "Title" } })
  for _, s in ipairs(series) do
    local st = s.stats
    out.rows[#out.lines + 1] = s
    emit(
      out,
      "■ "
        .. pad(s.name, name_w)
        .. num(st.last, st.last ~= nil)
        .. num(st.min, st.n > 0)
        .. num(st.max, st.n > 0)
        .. num(st.avg, st.avg ~= nil),
      { { 0, #"■", s.hl } }
    )
  end
end

-- data: Prometheus "matrix" result; o = { width, height, from, to, step, unit, legend, min, max }
-- Returns lines, highlights { {row, c0, c1, hl} }, rows { row (1-based) -> series }
function P.render_range(data, o)
  local out = { lines = {}, hls = {}, rows = {} }
  local series, ymin, ymax = P.series(data.result, o.legend)
  if #series == 0 then
    return { "no data" }, { { 0, 0, 7, "Comment" } }, out.rows
  end
  ymin, ymax = o.min or ymin or 0, o.max or ymax or 1
  if ymin == ymax then
    ymin, ymax = ymin - 1, ymax + 1
  end
  plot(out, series, o, ymin, ymax)
  legend_table(out, series, o)
  return out.lines, out.hls, out.rows
end

-- ─── instant query → table (one column per label) ───────────────────────────

function P.render_instant(data, o)
  local lines, hls, rows = {}, {}, {}
  local result = data.result
  if data.resultType == "scalar" or data.resultType == "string" then
    return { "  " .. P.fmt(tonumber(result[2]), o.unit) }, {}, rows
  end
  if not result or #result == 0 then
    return { "no data" }, { { 0, 0, 7, "Comment" } }, rows
  end
  local keyset = {}
  for _, s in ipairs(result) do
    for k in pairs(s.metric or {}) do
      if k ~= "__name__" then
        keyset[k] = true
      end
    end
  end
  local keys = vim.tbl_keys(keyset)
  table.sort(keys)
  local cells, widths = {}, {}
  local header = vim.list_extend(vim.deepcopy(keys), { "value" })
  for i, h in ipairs(header) do
    widths[i] = #h
  end
  for _, s in ipairs(result) do
    local row = {}
    for i, k in ipairs(keys) do
      row[i] = (s.metric or {})[k] or ""
      widths[i] = math.max(widths[i], vim.fn.strdisplaywidth(row[i]))
    end
    local v = tonumber(s.value and s.value[2])
    row[#keys + 1] = P.fmt(v, o.unit)
    row.num = v
    widths[#keys + 1] = math.max(widths[#keys + 1], #row[#keys + 1])
    table.insert(cells, { row = row, series = s })
  end
  local asc = o.sort == "asc"
  table.sort(cells, function(a, b)
    local x, y = a.row.num or -math.huge, b.row.num or -math.huge
    if asc then
      return x < y
    end
    return x > y
  end)
  local function render(row, is_head)
    local parts = {}
    for i = 1, #header do
      table.insert(parts, pad(row[i], math.min(widths[i], 60), i == #header and not is_head))
    end
    return table.concat(parts, "  ")
  end
  local head = render(header, true)
  table.insert(hls, { 0, 0, #head, "Title" })
  table.insert(lines, head)
  for _, c in ipairs(cells) do
    rows[#lines + 1] = { metric = c.series.metric or {}, name = P.series_name(c.series.metric or {}) }
    table.insert(lines, render(c.row, false))
  end
  return lines, hls, rows
end

return P
