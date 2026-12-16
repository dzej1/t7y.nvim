-- The query buffer format: `#` lines hold `key=value` options, every other line is the query.
local util = require("t7y.util")

local Q = {}

local function dur(v)
  return util.parse_dur(v) and v or nil, "a duration such as 15m, 6h, 2d or 1h30m"
end

local function num(v)
  return tonumber(v), "a number"
end

local function int(v)
  local n = tonumber(v)
  return (n and n >= 1 and n == math.floor(n)) and n or nil, "a whole number ≥ 1"
end

local function bool(v)
  if v == "on" or v == "true" or v == "1" then
    return true
  elseif v == "off" or v == "false" or v == "0" then
    return false
  end
  return nil, "on or off"
end

local function any(v)
  return v
end

local function one_of(...)
  local set, list = {}, { ... }
  for _, x in ipairs(list) do
    set[x] = true
  end
  return function(v)
    return set[v] and v or nil, table.concat(list, " or ")
  end
end

-- every option a query can set; `views` limits where it means something
Q.OPTIONS = {
  { name = "since", parse = dur },
  { name = "from", parse = any },
  { name = "to", parse = any },
  { name = "source", parse = any },
  { name = "live", parse = bool },
  { name = "limit", parse = int, views = { logs = true } },
  { name = "type", parse = one_of("range", "instant"), views = { metrics = true } },
  { name = "unit", parse = any, views = { metrics = true } },
  { name = "legend", parse = any, views = { metrics = true } },
  { name = "sort", parse = one_of("asc", "desc"), views = { metrics = true } },
  { name = "min", parse = num, views = { metrics = true } },
  { name = "max", parse = num, views = { metrics = true } },
  { name = "height", parse = int, views = { metrics = true } },
  { name = "step", parse = dur, views = { metrics = true } },
  { name = "refresh", parse = dur, views = { metrics = true } },
}

local BY_NAME = {}
for _, o in ipairs(Q.OPTIONS) do
  BY_NAME[o.name] = o
end

function Q.option_names()
  local names = {}
  for _, o in ipairs(Q.OPTIONS) do
    table.insert(names, o.name)
  end
  return names
end

-- lines -> query text, opts, err. Options keep their string form except numbers and booleans,
-- which are converted. `defaults` fills in what the query doesn't set.
function Q.parse(lines, kind, defaults)
  local opts = vim.deepcopy(defaults or {})
  local q = {}
  for _, l in ipairs(lines) do
    if l:match("^%s*#") then
      for k, v in l:gmatch("([%w_]+)=(%S+)") do
        local o = BY_NAME[k]
        if not o then
          return nil, nil, "unknown option " .. k .. "= — known: " .. table.concat(Q.option_names(), ", ")
        end
        if o.views and not o.views[kind] then
          return nil, nil, k .. "= doesn't apply to the " .. kind .. " view"
        end
        local val, expected = o.parse(v)
        if val == nil then
          return nil, nil, string.format("bad %s=%s — expected %s", k, v, expected)
        end
        opts[k] = val
      end
    else
      table.insert(q, l)
    end
  end
  return vim.trim(table.concat(q, "\n")), opts
end

-- set key=value in the first `#` line (adds one when missing); returns the new lines
function Q.set_opt(lines, key, value)
  lines = vim.deepcopy(lines)
  for i, l in ipairs(lines) do
    if l:match("^%s*#") then
      local new, n = l:gsub("%f[%w_]" .. vim.pesc(key) .. "=%S+", function()
        return key .. "=" .. value
      end, 1)
      lines[i] = n > 0 and new or (l .. " " .. key .. "=" .. value)
      return lines
    end
  end
  table.insert(lines, 1, "# " .. key .. "=" .. value)
  return lines
end

-- the time range a query asks for: from, to (unix seconds) or nil, err
function Q.time_range(opts, now)
  if opts.from then
    local from, to = util.parse_time(opts.from), opts.to and util.parse_time(opts.to) or now
    if not from or not to then
      return nil, nil, "bad from=/to= — use e.g. from=2026-12-16T08:00 to=2026-12-16T10:00 (local time) or RFC3339"
    end
    return from, to
  end
  local d = util.parse_dur(opts.since)
  if not d then
    return nil, nil, "bad since=" .. tostring(opts.since) .. " — use e.g. 15m, 6h, 2d, 1h30m"
  end
  return now - d, now
end

-- query buffer syntax (LogQL and PromQL share almost all of it)
function Q.syntax(buf)
  local option_re = table.concat(Q.option_names(), "\\|")
  vim.api.nvim_buf_call(buf, function()
    vim.cmd([[
      syntax clear
      syntax keyword t7yKeyword json logfmt line_format label_format drop keep unwrap pattern regexp decolorize unpack by without offset
      syntax keyword t7yFunc count_over_time rate irate increase delta deriv bytes_over_time bytes_rate sum avg min max count topk bottomk sort sort_desc quantile_over_time avg_over_time max_over_time min_over_time sum_over_time last_over_time histogram_quantile label_replace label_join time abs ceil floor round clamp_min clamp_max absent predict_linear
      syntax keyword t7yKeyword on ignoring group_left group_right and or unless bool
      syntax match t7yOp /|[=~]\?\|!=\|!\~\|=\~\|==\|>=\|<=\|[=<>]/
      syntax region t7yString start=/"/ skip=/\\"/ end=/"/
      syntax region t7yString start=/`/ end=/`/
      syntax match t7yLabel /\<[a-zA-Z_][a-zA-Z0-9_]*\ze\s*\(=\|!=\|=\~\|!\~\|>\|<\)/
      syntax match t7yDuration /\[\d\+[smhdw]\]/
      syntax match t7yComment /#.*$/
      syntax match t7yVar /\$\w\+/
      hi def link t7yVar PreProc
      hi def link t7yKeyword Keyword
      hi def link t7yFunc Function
      hi def link t7yOp Operator
      hi def link t7yString String
      hi def link t7yLabel Identifier
      hi def link t7yDuration Number
      hi def link t7yComment Comment
      hi def link t7yOption Special
    ]])
    vim.cmd([[syntax match t7yOption /\<\(]] .. option_re .. [[\)=\S\+/ contained containedin=t7yComment]])
  end)
end

return Q
