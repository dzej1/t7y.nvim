-- Pure helpers: durations, timestamps, log levels, value formatting, JSON files.
local U = {}

U.LEVELS = {
  error = { tag = "ERR", hl = "DiagnosticError", rank = 4 },
  warn = { tag = "WRN", hl = "DiagnosticWarn", rank = 3 },
  info = { tag = "INF", hl = "DiagnosticInfo", rank = 2 },
  debug = { tag = "DBG", hl = "DiagnosticHint", rank = 1 },
  unknown = { tag = "---", hl = "Comment", rank = 0 },
}

-- pino / bunyan numeric levels
local NUMERIC_LEVELS = { [10] = "debug", [20] = "debug", [30] = "info", [40] = "warn", [50] = "error", [60] = "error" }

function U.norm_level(l)
  if type(l) == "number" then
    return NUMERIC_LEVELS[l] or "unknown"
  end
  l = type(l) == "string" and l:lower() or ""
  if l:match("^err") or l == "fatal" or l == "critical" or l == "crit" then
    return "error"
  elseif l:match("^warn") then
    return "warn"
  elseif l == "info" or l == "log" or l == "notice" then
    return "info"
  elseif l == "debug" or l == "verbose" or l == "trace" then
    return "debug"
  end
  return "unknown"
end

function U.oneline(s)
  return (tostring(s):gsub("\r?\n", " ↵ "))
end

function U.valstr(v)
  if type(v) == "table" then
    return vim.json.encode(v)
  elseif v == vim.NIL then
    return "null"
  end
  return tostring(v)
end

local UNITS = { s = 1, m = 60, h = 3600, d = 86400, w = 604800 }

-- "1h30m" -> 5400; nil for anything else
function U.parse_dur(s)
  if type(s) ~= "string" then
    return nil
  end
  local total = 0
  for n, u in s:gmatch("(%d+)(%a)") do
    if not UNITS[u] then
      return nil
    end
    total = total + tonumber(n) * UNITS[u]
  end
  if s:gsub("%d+%a", "") ~= "" then
    return nil
  end
  return total > 0 and total or nil
end

function U.fmt_dur(sec)
  sec = math.max(0, math.floor(sec))
  if sec < 60 then
    return sec .. "s"
  elseif sec < 3600 then
    return math.floor(sec / 60) .. "m"
  elseif sec < 86400 then
    local h, m = math.floor(sec / 3600), math.floor(sec % 3600 / 60)
    return m > 0 and (h .. "h" .. m .. "m") or (h .. "h")
  end
  local d, h = math.floor(sec / 86400), math.floor(sec % 86400 / 3600)
  return h > 0 and (d .. "d" .. h .. "h") or (d .. "d")
end

function U.fmt_count(n)
  if n >= 1e6 then
    return (string.format("%.2fM", n / 1e6):gsub("%.?0+M$", "M"))
  elseif n >= 1000 then
    return (string.format("%.2fK", n / 1000):gsub("%.?0+K$", "K"))
  end
  return tostring(n)
end

-- days since 1970-01-01 for a proleptic Gregorian date (H. Hinnant's days_from_civil)
function U.days_from_civil(y, m, d)
  y = m <= 2 and y - 1 or y
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local doy = math.floor((153 * (m > 2 and m - 3 or m + 9) + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
end

-- "2026-12-16T14:31:05.25+01:00", "2026-12-16T13:31:05Z", "2026-12-16 14:31" (local) -> unix seconds
function U.parse_time(s)
  if type(s) ~= "string" then
    return nil
  end
  local y, mo, d, h, mi, sec, rest = s:match("^(%d%d%d%d)-(%d%d)-(%d%d)[T ](%d%d):(%d%d):?(%d*)(.*)$")
  if not y then
    y, mo, d = s:match("^(%d%d%d%d)-(%d%d)-(%d%d)$")
    if not y then
      return nil
    end
    h, mi, sec, rest = 0, 0, "", ""
  end
  y, mo, d, h, mi, sec = tonumber(y), tonumber(mo), tonumber(d), tonumber(h), tonumber(mi), tonumber(sec) or 0
  rest = rest:gsub("^%.%d+", "")
  local off
  if rest == "Z" then
    off = 0
  else
    local sign, oh, om = rest:match("^([+-])(%d%d):?(%d%d)$")
    if sign then
      off = (tonumber(oh) * 3600 + tonumber(om) * 60) * (sign == "-" and -1 or 1)
    elseif rest ~= "" then
      return nil
    end
  end
  if off then
    -- explicit zone: pure arithmetic, independent of the machine's zone and DST
    return U.days_from_civil(y, mo, d) * 86400 + h * 3600 + mi * 60 + sec - off
  end
  -- no zone: local time; isdst = nil lets mktime pick DST for that date
  return os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = sec })
end

function U.rfc(t)
  return os.date("!%Y-%m-%dT%H:%M:%SZ", t)
end

function U.read_json(path)
  local f = io.open(path, "r")
  if not f then
    return nil
  end
  local s = f:read("*a")
  f:close()
  local ok, v = pcall(vim.json.decode, s)
  return ok and v or nil
end

function U.write_json(path, v)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  local f = io.open(path, "w")
  if f then
    f:write(vim.json.encode(v))
    f:close()
  end
end

-- one decoded table per JSON line; other lines are skipped
function U.decode_lines(lines)
  local out = {}
  for _, l in ipairs(lines) do
    local ok, v = pcall(vim.json.decode, l)
    if ok and type(v) == "table" then
      table.insert(out, v)
    end
  end
  return out
end

-- a file name that is valid on every OS
function U.safe_filename(name)
  name = vim.trim(name or ""):gsub('[/\\:*?"<>|]', "-"):gsub("%s+", "-")
  return name
end

return U
