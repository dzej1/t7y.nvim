-- The log volume histogram above the log lines: bucketing + 3-row text rendering.
local util = require("t7y.util")

local VOL = {}

local BLOCKS = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }

-- bucket width for `width` columns
function VOL.step(from, to, width)
  return math.max(1, math.ceil((to - from) / width))
end

-- the LogQL metric query counting lines per level per bucket
function VOL.query(q, step)
  return ("sum by (detected_level) (count_over_time(\n%s\n | drop __error__, __error_details__ [%ds]))"):format(q, step)
end

-- Loki matrix result -> { buckets = { {total, worst}, ... }, totals = {level -> n}, from, to, step }
function VOL.bucket(series, from, to, step)
  local n = math.ceil((to - from) / step)
  local buckets, totals = {}, {}
  for i = 1, n do
    buckets[i] = { total = 0, worst = "unknown" }
  end
  for _, s in ipairs(series) do
    local lvl = util.norm_level(s.metric and s.metric.detected_level)
    for _, v in ipairs(s.values or {}) do
      local c = tonumber(v[2]) or 0
      local i = math.max(1, math.min(n, math.ceil((tonumber(v[1]) - from) / step)))
      local b = buckets[i]
      b.total = b.total + c
      if c > 0 and util.LEVELS[lvl].rank > util.LEVELS[b.worst].rank then
        b.worst = lvl
      end
      totals[lvl] = (totals[lvl] or 0) + c
    end
  end
  return { buckets = buckets, totals = totals, from = from, to = to, step = step }
end

-- a row of single-cell glyphs -> line + highlights
local function row_of(cells, row)
  local parts, hls, col = {}, {}, 0
  for _, c in ipairs(cells) do
    table.insert(parts, c[1])
    if c[2] then
      table.insert(hls, { row, col, col + #c[1], c[2] })
    end
    col = col + #c[1]
  end
  return table.concat(parts), hls
end

-- vol (from VOL.bucket) -> lines, hls. `loaded` = {t0, t1} of the log lines shown, highlighted on the axis.
-- vol may also be { loading = true } or { err = "..." }.
function VOL.render(vol, loaded)
  if not vol or vol.err or vol.loading then
    local msg = not vol and "" or vol.loading and "  loading volume…" or ("  volume: " .. vol.err)
    return { "", "", msg }, {}
  end
  local n, b = #vol.buckets, vol.buckets
  local max = 0
  for _, x in ipairs(b) do
    max = math.max(max, x.total)
  end
  -- row 1: bars coloured by the worst level in the bucket
  local bars = {}
  for i, x in ipairs(b) do
    bars[i] = x.total > 0 and { BLOCKS[math.max(1, math.ceil(x.total / max * 8))], util.LEVELS[x.worst].hl } or { " " }
  end
  -- row 2: time axis; the part covered by the loaded lines is highlighted
  local c0, c1
  if loaded and loaded[1] and loaded[2] then
    c0 = math.max(1, math.min(n, math.ceil((loaded[1] - vol.from) / vol.step)))
    c1 = math.max(1, math.min(n, math.ceil((loaded[2] - vol.from) / vol.step)))
  end
  local axis = {}
  for i = 1, n do
    axis[i] = (c0 and i >= c0 and i <= c1) and { "━", "DiagnosticInfo" } or { "─" }
  end
  local fmt = (vol.to - vol.from) > 86400 and "%m-%d %H:%M" or "%H:%M"
  local l1, l2 = os.date(fmt, vol.from), os.date(fmt, vol.to)
  for i = 1, math.min(#l1, n) do
    axis[i] = { l1:sub(i, i), "Comment" }
  end
  for i = 1, #l2 do
    if n - #l2 + i >= 1 then
      axis[n - #l2 + i] = { l2:sub(i, i), "Comment" }
    end
  end
  -- row 3: legend
  local legend = {}
  for _, lvl in ipairs({ "error", "warn", "info", "debug", "unknown" }) do
    local c = vol.totals[lvl]
    if c then
      table.insert(legend, { "■", util.LEVELS[lvl].hl })
      table.insert(legend, { " " .. lvl .. " " .. util.fmt_count(c) .. "   " })
    end
  end
  table.insert(legend, { string.format("(bar = %s)", util.fmt_dur(vol.step)), "Comment" })

  local lines, hls = {}, {}
  for row, cells in ipairs({ bars, axis, legend }) do
    local line, h = row_of(cells, row - 1)
    lines[row] = line
    vim.list_extend(hls, h)
  end
  return lines, hls
end

return VOL
