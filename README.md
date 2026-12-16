# t7y.nvim

[![CI](https://github.com/dzej1/t7y.nvim/actions/workflows/ci.yml/badge.svg)](https://github.com/dzej1/t7y.nvim/actions/workflows/ci.yml)

Query Loki logs and Prometheus metrics from Neovim, in the style of Grafana Explore. Queries
and results are ordinary buffers, so motions, search and yank work on them.

![t7y.nvim demo](demo/t7y.gif)

*t7y* is a numeronym for **t**elemetr**y** (t + 7 letters + y), like a11y for accessibility.

## Features

- Logs view: a LogQL query, a volume histogram coloured by level, and JSON log lines shown as
  `time LEVEL context message key=value…`
- Live tail over Loki's WebSocket; the view follows new lines while the cursor is on the last line
- `K` shows the full JSON line with stack traces expanded; `\f` adds a `| field="value"` filter
  for the field under the cursor and reruns the query
- Metrics view: a PromQL query drawn as a Braille line chart with a `last / min / max / avg`
  table, or an instant table with one column per label
- Grafana's `legend={{label}}`, units (`percent`, `bytes`, `s`, …) and `$__rate_interval`,
  `$__interval`, `$__range`
- Saved queries as plain `.logql` / `.promql` files, and per-view history
- Any number of Loki and Prometheus sources with Bearer or basic auth. Secrets can come from a
  command such as a password manager or sops, and are never passed on a command line

## Requirements

Works on Linux, macOS and Windows; CI tests all three.

- Neovim 0.10 or newer
- [`logcli`](https://grafana.com/docs/loki/latest/query/logcli/) for Loki sources
- `curl` for Prometheus sources
- `jq` *(optional)* to pretty-print JSON in the detail popup
- A terminal font with Braille glyphs for the charts, e.g. JetBrains Mono

| | logcli | curl | jq (optional) |
|---|---|---|---|
| **macOS** | `brew install logcli` | preinstalled | preinstalled on recent macOS, or `brew install jq` |
| **Linux** | `.deb`, `.rpm` or `logcli-linux-<arch>.zip` from [Loki releases](https://github.com/grafana/loki/releases) | preinstalled on most distributions | `apt` / `dnf` / `pacman install jq` |
| **Windows** | `logcli-windows-amd64.exe.zip` from [Loki releases](https://github.com/grafana/loki/releases) | preinstalled (Windows 10+) | `winget install jqlang.jq` |

If a tool is not on your `PATH`, give its full path in the config:
`logcli = "C:/tools/logcli.exe"` (also `curl =` and `jq =`).

Run `:checkhealth t7y` to check the tools and your sources.

## Installation

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "dzej1/t7y.nvim",
  cmd = { "Logs", "Metrics" },
  opts = {
    sources = {
      loki = { type = "loki", url = "http://localhost:3100" },
      prometheus = { type = "prom", url = "http://localhost:9090" },
    },
  },
}
```

<details>
<summary>Other plugin managers</summary>

```lua
-- packer.nvim
use({
  "dzej1/t7y.nvim",
  config = function()
    require("t7y").setup({ sources = { --[[ … ]] } })
  end,
})
```

```vim
" vim-plug
Plug 'dzej1/t7y.nvim'
lua require("t7y").setup({ sources = { --[[ … ]] } })
```

</details>

## Configuration

<details open>
<summary>Default options</summary>

```lua
{
  -- name = { type = "loki"|"prom", url = "...", token = ..., token_cmd = {...}, username = "..." }
  sources = {},
  -- credentials for every source that has none of its own:
  token = nil,          -- string, or function(source) -> string
  token_cmd = nil,      -- command printing the secret; runs once per nvim session
  scrape_interval = 60, -- seconds, used for $__rate_interval
  chart_height = 14,    -- rows; per query: `height=`
  logcli = "logcli",     -- external tools: names on PATH or full paths
  curl = "curl",
  jq = "jq",             -- optional
  saved_dir = vim.fn.stdpath("config") .. "/t7y-queries",
  history_size = 200,
  state_dir = vim.fn.stdpath("state") .. "/t7y", -- query history
  views = {
    logs = {
      source = nil,     -- default source; nil = the first loki source by name
      query = { "# since=1h limit=1000 live=off", '{job=~".+"}' },
      prefix_label = nil, -- label holding the text before a line's JSON; \f on the prefix filters on it
    },
    metrics = {
      source = nil,     -- nil = the first prom source by name
      query = { "# since=1h", "up" },
    },
  },
}
```

</details>

### Sources and authentication

The secret is sent as `Authorization: Bearer <secret>`, or as basic auth when the source has a
`username`. `logcli` gets it through environment variables and `curl` through stdin, so it is never on a command line.

<details>
<summary>Grafana Cloud (basic auth)</summary>

```lua
sources = {
  cloud_logs = {
    type = "loki",
    url = "https://logs-prod-012.grafana.net",
    username = "123456",
    token_cmd = { "op", "read", "op://Private/grafana-cloud/token" },
  },
  cloud_metrics = {
    type = "prom",
    url = "https://prometheus-prod-24-prod-eu-west-2.grafana.net/api/prom",
    username = "234567",
    token_cmd = { "op", "read", "op://Private/grafana-cloud/token" },
  },
},
```

</details>

<details>
<summary>Scaleway Cockpit (one token for logs and metrics)</summary>

```lua
sources = {
  logs = { type = "loki", url = "https://<datasource-id>.logs.cockpit.fr-par.scw.cloud" },
  metrics = { type = "prom", url = "https://<datasource-id>.metrics.cockpit.fr-par.scw.cloud/prometheus" },
},
token_cmd = { "sh", "-c", "sops -d --extract '[\"COCKPIT_TOKEN\"]' secrets.sops.yaml" },
```

</details>

<details>
<summary>Where the secret comes from (any OS)</summary>

`token_cmd` runs a program directly (no shell), so it works the same everywhere. Use a shell
only when you need pipes.

```lua
-- environment variable (all platforms)
token = function() return os.getenv("LOKI_TOKEN") end,

-- pass / gopass (Linux, macOS)
token_cmd = { "pass", "show", "monitoring/loki" },

-- 1Password CLI (all platforms)
token_cmd = { "op", "read", "op://Private/loki/token" },

-- Windows: PowerShell SecretManagement
token_cmd = { "powershell", "-NoProfile", "-Command", "Get-Secret -Name loki -AsPlainText" },

-- pipes need a shell: sh on Linux/macOS, powershell/cmd on Windows
token_cmd = { "sh", "-c", "sops -d secrets.yaml | yq .loki_token" },
```

</details>

For Mimir, Cortex and similar backends, include the Prometheus path prefix in `url`
(e.g. `…/prometheus`). t7y appends `/api/v1/query_range`.

## Usage

| Command | |
|---|---|
| `:Logs` | open the logs view (LogQL) |
| `:Metrics` | open the metrics view (PromQL) |

Each view opens in its own tab, with its own query, results, history, saved queries and running
jobs. Edit the query like any buffer and press `⏎` (or `:w`) to run it.

### Query options

The first `#` line of the query holds the options:

```
# since=6h unit=percent legend={{host}}
avg by (host) (rate(node_cpu_seconds_total{mode!="idle"}[$__rate_interval])) * 100
```

| Option | View | Meaning |
|---|---|---|
| `since=6h` | both | range ending now: `15m`, `2d`, `1h30m` |
| `from=… to=…` | both | absolute range: `2026-12-16T08:00` (local time) or RFC3339 |
| `source=name` | both | pick one of the configured sources |
| `live=on` | both | logs: stream new lines; metrics: rerun every `refresh=` (default `30s`) |
| `limit=1000` | logs | maximum number of lines |
| `type=instant` | metrics | table of current values instead of a chart |
| `unit=` | metrics | `percent`, `percentunit`, `bytes`, `binBps`, `s` |
| `legend={{label}}` | metrics | series names |
| `min=` `max=` | metrics | fixed Y axis |
| `height=` `step=` | metrics | chart rows, query resolution |
| `sort=asc` | metrics | instant tables: smallest value first |

An unknown option, an option for the other view or a bad value (`limt=5`, `since=soon`) is
reported as an error instead of being ignored. Grafana's `$__rate_interval`, `$__interval`,
`$__interval_ms` and `$__range` are substituted in PromQL.

### Keymaps

| Key | Where | Action |
|---|---|---|
| `⏎` / `:w` | query | run the query |
| `⇥` | both | jump between query and results |
| `\w` | both | save the query as… |
| `\o` | both | open a saved query |
| `\h` | both | query history |
| `\t` | both | switch between logs and metrics |
| `\l` | both | toggle live tail / auto-refresh |
| `\s` | both | pick the source |
| `K` / `⏎` | results | full log line (JSON + stack trace) / series labels |
| `\f` / `\F` | log results | filter `field="value"` / `field!="value"` for the field under the cursor |
| `\r` | log results | raw ↔ formatted lines |
| `q` | results | close the view (quits Neovim if it is the last tab) |

`\` is `<localleader>`.

### Saved queries and history

Saved queries are plain files, one per query, so you can edit, share and commit them:

```
~/.config/nvim/t7y-queries/
├── logs/checkout-errors.logql
└── metrics/http-probes.promql
```

History is kept per view in `state_dir` (default `stdpath("state")/t7y`). Running a query adds it to history.

### Log lines

JSON lines are shown as `time LEVEL [prefix] context message key=value…`. The `level`,
`context` and `message` fields get their own columns and the remaining keys are sorted. Text
before the first `{` (e.g. from a `line_format`) is kept as the prefix; set
`views.logs.prefix_label` to the label it comes from to make `\f` work on it. Lines that are not
JSON are shown unchanged.

## Tips

To use it as a standalone app, open it from a terminal popup bound to a key (tmux, WezTerm,
kitty, Windows Terminal):

```sh
nvim +Logs      # or +Metrics
```

The volume histogram is a second query,
`sum by (detected_level) (count_over_time(<your query> [step]))`, so its counts cover the whole
range even when the line `limit` cuts the list. The highlighted part of the time axis shows
which range the loaded lines cover.

## How it works

| | Endpoint |
|---|---|
| Log lines | `logcli query` → `GET /loki/api/v1/query_range` |
| Volume bars | `logcli query` (metric query) → `GET /loki/api/v1/query_range` |
| Live tail | `logcli query --tail` → WebSocket `/loki/api/v1/tail` |
| Metrics | `curl` → `GET /api/v1/query_range` or `/api/v1/query` |
