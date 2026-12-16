-- Configuration: defaults, setup() merging and source validation.
local C = {}

local defaults = {
  -- name = { type = "loki"|"prom", url = "...", token = "..."|function, token_cmd = {...}, username = "..." }
  -- `# source=<name>` in a query picks one; the logs view takes loki sources, the metrics view prom ones.
  sources = {},
  -- default credentials for every source without its own `token` / `token_cmd`:
  --   token     = string, or function(source) -> string
  --   token_cmd = command (list) printing the secret on stdout; run once per nvim session
  -- The secret is sent as `Authorization: Bearer`, or as basic auth when the source has `username`.
  token = nil,
  token_cmd = nil,
  -- assumed scrape interval in seconds, used for $__rate_interval
  scrape_interval = 60,
  -- chart height in rows (override per query with `height=`)
  chart_height = 14,
  -- external tools: names on PATH or full paths (e.g. "C:/tools/logcli.exe")
  logcli = "logcli",
  curl = "curl",
  jq = "jq", -- optional, pretty-prints the detail popup
  views = {
    logs = {
      source = nil, -- default source; nil = the first loki source by name
      lang = "LogQL",
      ext = "logql",
      query = { "# since=1h limit=1000 live=off", '{job=~".+"}' },
      -- label that holds the text before the JSON of a line (`prefix {...}`); \f on the prefix filters on it
      prefix_label = nil,
    },
    metrics = {
      source = nil, -- nil = the first prom source by name
      lang = "PromQL",
      ext = "promql",
      query = { "# since=1h", "up" },
    },
  },
  -- saved queries: <saved_dir>/<view>/<name>.logql|promql (plain files)
  saved_dir = vim.fn.stdpath("config") .. "/t7y-queries",
  history_size = 200,
  -- query history: <state_dir>/history-<view>.json
  state_dir = vim.fn.stdpath("state") .. "/t7y",
}

-- the view each source type belongs to
C.SOURCE_TYPE = { logs = "loki", metrics = "prom" }

C.options = vim.deepcopy(defaults)

-- every call starts from the defaults; lists (queries, commands) and `sources` are replaced, never merged
-- index by index
function C.setup(opts)
  opts = opts or {}
  local o = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts)
  for kind, v in pairs(opts.views or {}) do
    if v.query and o.views[kind] then
      o.views[kind].query = v.query
    end
  end
  o.sources = vim.deepcopy(opts.sources or {})
  for name, src in pairs(o.sources) do
    src.name = name
  end
  C.options = o
  return o
end

-- nil when the source is usable, else what is wrong with it
function C.validate_source(name, src)
  if type(src) ~= "table" then
    return name .. ": must be a table"
  end
  if src.type ~= "loki" and src.type ~= "prom" then
    return name .. ': type must be "loki" or "prom", got ' .. tostring(src.type)
  end
  if type(src.url) ~= "string" or not src.url:match("^https?://") then
    return name .. ": url must start with http:// or https://"
  end
  local cmd = src.token_cmd
  if cmd ~= nil and (type(cmd) ~= "table" or type(cmd[1]) ~= "string") then
    return name .. ": token_cmd must be a list such as { 'pass', 'show', 'loki' }"
  end
end

-- names of the sources a view can query, sorted
function C.sources_for(kind)
  local names = {}
  for n, s in pairs(C.options.sources) do
    if s.type == C.SOURCE_TYPE[kind] then
      table.insert(names, n)
    end
  end
  table.sort(names)
  return names
end

function C.default_source(kind)
  return C.options.views[kind].source or C.sources_for(kind)[1]
end

return C
