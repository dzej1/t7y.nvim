-- Credentials for a source: which secret applies, how to fetch it, and how to hand it to curl / logcli.
local config = require("t7y.config")

local A = {}

local SECRETS = {} -- token_cmd output, cached per command for the nvim session

-- which credential a source uses: { kind = "token"|"token_cmd"|"none", value = ... }
-- A source's own token / token_cmd wins over the global ones; at each level `token` wins over `token_cmd`.
function A.resolve(src)
  local o = config.options
  if src.token ~= nil then
    return { kind = "token", value = src.token }
  elseif src.token_cmd ~= nil then
    return { kind = "token_cmd", value = src.token_cmd }
  elseif o.token ~= nil then
    return { kind = "token", value = o.token }
  elseif o.token_cmd ~= nil then
    return { kind = "token_cmd", value = o.token_cmd }
  end
  return { kind = "none" }
end

-- the current environment without any LOKI_* variables, so credentials or settings exported in the
-- shell never reach a source they weren't meant for (pass with clear_env = true)
function A.clean_env()
  local env = {}
  for k, v in pairs(vim.fn.environ()) do
    if not k:upper():match("^LOKI_") then
      env[k] = v
    end
  end
  return env
end

-- { header = "Authorization: ..." | nil, env = full environment for logcli }
function A.credentials(src, secret)
  local a = { env = A.clean_env() }
  a.env.LOKI_ADDR = src.url
  if secret and secret ~= "" then
    if src.username then
      a.header = "Authorization: Basic " .. vim.base64.encode(src.username .. ":" .. secret)
      a.env.LOKI_USERNAME, a.env.LOKI_PASSWORD = src.username, secret
    else
      a.header = "Authorization: Bearer " .. secret
      a.env.LOKI_BEARER_TOKEN = secret
    end
  end
  return a
end

-- calls cb(credentials) (maybe asynchronously, after running token_cmd) or on_err(message)
function A.with_auth(src, cb, on_err)
  local r = A.resolve(src)
  local done = function(secret)
    cb(A.credentials(src, secret))
  end
  if r.kind == "none" then
    return done(nil)
  end
  if r.kind == "token" then
    local token = r.value
    if type(token) == "function" then
      local ok, v = pcall(token, src)
      if not ok then
        return on_err("token function failed for source " .. src.name .. ":\n" .. tostring(v))
      end
      token = v
    end
    if type(token) ~= "string" then
      return on_err("token for source " .. src.name .. " must be a string, got " .. type(token))
    end
    return done(token)
  end
  local cmd = r.value
  if type(cmd) ~= "table" or type(cmd[1]) ~= "string" then
    return on_err("token_cmd must be a list such as { 'pass', 'show', 'loki' }, got " .. vim.inspect(cmd))
  end
  local key = vim.inspect(cmd)
  if SECRETS[key] then
    return done(SECRETS[key])
  end
  local ok, err = pcall(vim.system, cmd, { text = true }, function(res)
    vim.schedule(function()
      local secret = vim.trim(res.stdout or "")
      if res.code ~= 0 or secret == "" then
        return on_err("could not get the token for source " .. src.name .. ":\n" .. (res.stderr or ""))
      end
      SECRETS[key] = secret
      done(secret)
    end)
  end)
  if not ok then
    on_err("could not run token_cmd for source " .. src.name .. ":\n" .. tostring(err))
  end
end

return A
