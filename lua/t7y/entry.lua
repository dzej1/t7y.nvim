-- Log entries: a logcli jsonl record -> entry, and an entry -> display line with highlight segments.
local util = require("t7y.util")

local E = {}

-- identity used to drop duplicates (the tail overlaps the initial query); labels included so the same
-- line from two streams stays two lines
function E.key(raw)
  return (raw.timestamp or "") .. "\0" .. vim.inspect(raw.labels or {}) .. "\0" .. (raw.line or "")
end

-- { ts, t, line, labels, prefix, obj?, json?, level }; JSON after an optional text prefix is decoded
function E.parse(raw)
  local line = raw.line or ""
  local e = {
    ts = raw.timestamp,
    t = util.parse_time(raw.timestamp),
    line = line,
    labels = raw.labels or {},
    prefix = "",
  }
  local i = line:find("{", 1, true)
  if i then
    local ok, obj = pcall(vim.json.decode, line:sub(i))
    if ok and type(obj) == "table" then
      e.obj, e.json, e.prefix = obj, line:sub(i), vim.trim(line:sub(1, i - 1))
    end
  end
  e.level = util.norm_level(e.obj and e.obj.level or e.labels.level or e.labels.detected_level)
  return e
end

-- "14:31:05.250", or "12-16 14:31:05.250" when the range spans days
function E.timestr(e, multiday)
  local md, hms, frac = (e.ts or ""):match("^%d+%-(%d+%-%d+)T(%d+:%d+:%d+)%.?(%d*)")
  if not hms then
    return e.ts or "?"
  end
  local s = hms .. "." .. (frac .. "000"):sub(1, 3)
  return multiday and (md .. " " .. s) or s
end

local SHOWN_FIRST = { context = "Identifier", message = "Normal" }

-- -> line, segs; segs = { {col, end_col, hl_group|nil, filter_key|nil}, ... }
-- o = { raw = bool, multiday = bool, prefix_label = label name|nil }
function E.format(e, o)
  local buf, segs, col = {}, {}, 0
  local function push(s, segments)
    if col > 0 then
      table.insert(buf, " ")
      col = col + 1
    end
    table.insert(buf, s)
    for _, sg in ipairs(segments) do
      table.insert(segs, { col + sg[1], col + sg[2], sg[3], sg[4] })
    end
    col = col + #s
  end
  local function add(s, hl, key)
    s = util.oneline(s)
    if s ~= "" then
      push(s, { { 0, #s, hl, key } })
    end
  end
  local function add_kv(k, v)
    k, v = util.oneline(k), util.oneline(util.valstr(v))
    push(k .. "=" .. v, { { 0, #k + 1, "Comment", k }, { #k + 1, #k + 1 + #v, nil, k } })
  end

  local L = util.LEVELS[e.level]
  add(E.timestr(e, o.multiday), "Comment")
  add(L.tag, L.hl, e.obj and e.obj.level ~= nil and "level" or "detected_level")
  if o.raw or not e.obj then
    add(e.line, nil)
    return table.concat(buf), segs
  end
  if e.prefix ~= "" then
    local label = o.prefix_label and e.labels[o.prefix_label] ~= nil and o.prefix_label or nil
    add(e.prefix, "Special", label)
  end
  local obj = e.obj
  for _, k in ipairs({ "context", "message" }) do
    if obj[k] ~= nil then
      local hl = (k == "message" and e.level == "error") and "DiagnosticError" or SHOWN_FIRST[k]
      add(util.valstr(obj[k]), hl, k)
    end
  end
  local keys = {}
  for k in pairs(obj) do
    if k ~= "level" and not SHOWN_FIRST[k] and k ~= "timestamp" then
      table.insert(keys, k)
    end
  end
  table.sort(keys)
  for _, k in ipairs(keys) do
    add_kv(k, obj[k])
  end
  return table.concat(buf), segs
end

-- the filter key + value under byte column `col`, or nil, reason
function E.field_at(e, segs, col, prefix_label)
  local key
  for _, s in ipairs(segs) do
    if col >= s[1] and col < s[2] then
      key = s[4]
    end
  end
  if not key then
    return nil,
      "put the cursor on a field (context, message, key=value, level" .. (prefix_label and ", prefix" or "") .. ")"
  end
  local v
  if key == prefix_label or key == "detected_level" then
    v = e.labels[key]
  else
    v = e.obj and e.obj[key]
  end
  if v == nil or v == vim.NIL or type(v) == "table" then
    return nil, "can't filter on " .. key .. " (no value or nested object)"
  end
  if not key:match("^[%a_][%w_]*$") then
    return nil, key .. " isn't a valid LogQL label name"
  end
  return key, tostring(v)
end

-- `| key="value"` (or !=) as a LogQL label filter
function E.filter_expr(key, value, negate)
  local s = value:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t")
  return string.format('  | %s%s"%s"', key, negate and "!=" or "=", s)
end

return E
