-- The only place logcli is run. `env` comes from auth.credentials (LOKI_ADDR + credentials, nothing else
-- LOKI_* from the user's shell).
local config = require("t7y.config")

local L = {}

-- logcli prefixes its messages with its own timestamp; the server message is the useful part
function L.clean_err(stderr)
  local msg = vim.trim(tostring(stderr or ""))
  msg = msg:gsub("%d%d%d%d/%d%d/%d%d %d%d:%d%d:%d%d ", "")
  return msg ~= "" and msg or "logcli failed"
end

local function argv(query, args)
  return vim.list_extend({ config.options.logcli, "query", query }, vim.list_extend(vim.deepcopy(args), { "-q" }))
end

-- one-shot query; cb(stdout, nil) or cb(nil, err) on the main loop. Returns the job.
function L.query(query, args, env, cb)
  return vim.system(argv(query, args), { text = true, env = env, clear_env = true }, function(r)
    vim.schedule(function()
      if r.code ~= 0 then
        return cb(nil, L.clean_err(r.stderr))
      end
      cb(r.stdout or "")
    end)
  end)
end

-- `--tail`: on_lines(list of complete stdout lines) as they arrive, on_exit(err) when the stream ends
-- other than by being killed. Both on the main loop. Returns the job.
function L.tail(query, args, env, on_lines, on_exit)
  local partial, stderr = "", {}
  return vim.system(argv(query, vim.list_extend({ "--tail" }, args)), {
    text = true,
    env = env,
    clear_env = true,
    stdout = function(_, data)
      if not data then
        return
      end
      partial = partial .. data
      local lines = {}
      for l in partial:gmatch("([^\n]*)\n") do
        table.insert(lines, l)
      end
      partial = partial:match("[^\n]*$")
      if #lines > 0 then
        vim.schedule(function()
          on_lines(lines)
        end)
      end
    end,
    stderr = function(_, data)
      if data then
        table.insert(stderr, data)
      end
    end,
  }, function(r)
    if r.signal == 15 then
      return
    end
    vim.schedule(function()
      on_exit(L.clean_err(table.concat(stderr)))
    end)
  end)
end

return L
