-- :checkhealth t7y
local M = {}

local function tool(name, path, required, hint)
  if vim.fn.executable(path) == 1 then
    local v = vim.system({ path, "--version" }, { text = true }):wait()
    local line = vim.split(vim.trim((v.stdout or "") .. (v.stderr or "")), "\n")[1] or ""
    vim.health.ok(string.format("%s: %s %s", name, vim.fn.exepath(path), line ~= "" and ("(" .. line .. ")") or ""))
  elseif required then
    vim.health.error(name .. " not found: `" .. path .. "`", hint)
  else
    vim.health.warn(name .. " not found: `" .. path .. "` (optional)", hint)
  end
end

function M.check()
  local config = require("t7y.config")
  local auth = require("t7y.auth")
  local cfg = config.options

  vim.health.start("t7y: Neovim")
  if vim.fn.has("nvim-0.10") == 1 then
    vim.health.ok("Neovim " .. tostring(vim.version()))
  else
    vim.health.error("Neovim 0.10 or newer is required")
  end

  local has = { loki = false, prom = false }
  for _, s in pairs(cfg.sources) do
    if s.type then
      has[s.type] = true
    end
  end

  vim.health.start("t7y: tools")
  tool("logcli", cfg.logcli, has.loki, {
    "Needed for Loki sources. macOS: brew install logcli.",
    "Linux / Windows: download logcli-<os>-<arch>.zip from https://github.com/grafana/loki/releases.",
    'Not on PATH? Set `logcli = "/full/path/to/logcli"`.',
  })
  tool("curl", cfg.curl, has.prom, {
    "Needed for Prometheus sources. Preinstalled on macOS, Windows 10+ and most Linux distributions.",
  })
  tool("jq", cfg.jq, false, {
    "Pretty-prints JSON in the detail popup (K). Install: brew/apt/dnf/pacman install jq, or winget install jqlang.jq.",
  })

  vim.health.start("t7y: sources")
  local names = vim.tbl_keys(cfg.sources)
  table.sort(names)
  if #names == 0 then
    vim.health.warn(
      "No sources configured",
      { "Add some: require('t7y').setup({ sources = { … } }) — see the README" }
    )
  end
  for _, n in ipairs(names) do
    local s = cfg.sources[n]
    local err = config.validate_source(n, s)
    if err then
      vim.health.error(err)
    else
      local r = auth.resolve(s)
      local how = r.kind == "none" and "no auth" or (r.kind .. (s.username and " · basic auth" or ""))
      vim.health.ok(string.format("%s (%s) %s · %s", n, s.type, s.url, how))
      local cmd = r.kind == "token_cmd" and r.value
      if type(cmd) == "table" and type(cmd[1]) == "string" and vim.fn.executable(cmd[1]) ~= 1 then
        vim.health.error(n .. ": token_cmd program not found: " .. cmd[1])
      elseif r.kind == "token_cmd" and type(cmd) ~= "table" then
        vim.health.error(n .. ": the global token_cmd must be a list such as { 'pass', 'show', 'loki' }")
      end
    end
  end

  vim.health.start("t7y: display")
  vim.health.info(
    "Charts use Braille characters (U+2800–U+28FF) and volume bars use block elements. "
      .. "If they show as boxes or question marks, use a font that has them "
      .. "(JetBrains Mono has both)."
  )
end

return M
