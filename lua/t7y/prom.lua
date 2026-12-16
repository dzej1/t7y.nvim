-- Prometheus HTTP API client (via curl). Rendering lives in t7y.chart.
local P = {}

-- GET <url>/api/v1/<endpoint> (Mimir/Cortex/Scaleway: put the /prometheus prefix into url).
-- The auth header goes via stdin (`-H @-`) so the secret never shows up in `ps`; `-q` (first) skips
-- ~/.curlrc. cb(data) or cb(nil, err) on the main loop. Returns the job.
function P.request(curl, url, auth_header, endpoint, params, cb)
  local args = { curl, "-q", "-sS", "-G", "-m", "60", "-H", "@-", "-w", "\n%{http_code}" }
  local keys = vim.tbl_keys(params)
  table.sort(keys)
  for _, k in ipairs(keys) do
    table.insert(args, "--data-urlencode")
    table.insert(args, k .. "=" .. tostring(params[k]))
  end
  table.insert(args, (url:gsub("/+$", "")) .. "/api/v1/" .. endpoint)
  return vim.system(args, { text = true, stdin = (auth_header or "X-T7y: 1") .. "\n" }, function(r)
    vim.schedule(function()
      if r.code ~= 0 then
        return cb(nil, vim.trim(r.stderr or "curl failed"))
      end
      local body, status = (r.stdout or ""):match("^(.*)\n(%d+)$")
      body = body or r.stdout or ""
      local ok, d = pcall(vim.json.decode, body)
      if not ok or type(d) ~= "table" then
        return cb(nil, string.format("HTTP %s, unexpected response: %s", status or "?", body:sub(1, 300)))
      end
      if d.status ~= "success" then
        return cb(nil, (d.errorType and (d.errorType .. ": ") or "") .. tostring(d.error or "query failed"))
      end
      cb(d.data)
    end)
  end)
end

return P
