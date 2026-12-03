# tern-grafana

**Tern Grafana** brings Grafana and Prometheus-compatible backends into
[Tern](https://stencil.so/tern) as native blocks: PromQL queries, dashboards,
alerts, silences, logs and server health, next to the commands that changed
them. Panels Tern cannot draw fall back to Grafana's own renderer, then to a
browser pane.

![A Grafana dashboard drawn natively in Tern](docs/screenshots/dashboard.png)

> Public beta, in active development. See [Features](#features) for what is done and what is planned.

- **Query** PromQL with metric and label autocomplete; read values under a
  keyboard cursor; switch graph and table.
- **Open a Grafana link** (`/d/`, `/d-solo/`, `/explore`, alert pages) and get
  the native block instead of a browser.
- **Triage alerts** from Grafana unified alerting, Alertmanager or Prometheus;
  firing counts in Tern's widget bar.
- **Silence an alert** prefilled from its labels, with a preview of what it
  covers. Nothing is written until you confirm.
- **Handle on-call and incidents** from Grafana IRM: acknowledge or resolve
  alert groups, see who is on call, follow incidents.
- **Tail Loki logs** with level colors, volume bars and one-click label filters.
- **Check a Prometheus server**: scrape targets, cardinality, build and flags.
- `promtool`, `amtool`, `logcli` and `curl` output renders natively.
- **Annotate deploys** you run in Tern (`helm upgrade`, `kubectl apply`,
  `terraform apply`, ...) and compare signals before and after.
- **Ask Carly** about metrics, alerts, dashboards and logs, or hand an alert
  to an agent with **Investigate**.

Every signal can come from Grafana (its datasources, through `/api/ds/query`
and the datasource proxy) or directly from Prometheus, Thanos, Mimir, Cortex,
VictoriaMetrics, Alertmanager and Loki. Credentials are resolved on demand and
never stored.

## Query

**Grafana: Query** in the palette opens a PromQL scratchpad on the default
context, drawn as a time series graph or an instant table.

| Graph | Cursor read-out |
| --- | --- |
| ![Query block graph](docs/screenshots/query-graph.png) | ![The legend reads values under the cursor](docs/screenshots/query-cursor.png) |

![Query block table view](docs/screenshots/query-table.png)

Any link opens it on a query:

```
tern-grafana://query?context=lab&expr=rate(node_cpu_seconds_total%5B5m%5D)&from=now-6h&to=now
```

| Keys | |
| --- | --- |
| `/` `i` | edit the query (suggestions: `tab` accepts, `ctrl+space` shows) |
| `g` `t` | graph (range query), table (instant query) |
| `left` `right` | move the cursor; with `shift`, ten samples |
| `[` `]` `-` `+` | shift the range, zoom out, zoom in |
| `1` .. `9` | last 5m, 15m, 1h, 3h, 6h, 12h, 24h, 2d, 7d |
| `r` `a` `c` | run again, auto-refresh, next context |
| `h` `y` `o` | history, copy, open in Grafana Explore |
| `I` `?` | investigate, help |

Details: [Query block](docs/query.md).

## Dashboards

**Grafana: Dashboard** searches the dashboards your Grafana user can see and
opens one with its rows, grid layout, variables (`v` opens the picker),
repeats, library panels, time range and auto-refresh. Each panel takes the
first rung of a ladder that works:

1. drawn natively: every core Grafana panel type (time series, stat, gauge
   including Grafana 12.4's radial gauge, bar gauge, table, text, logs, pie,
   bar, histogram, trend, XY, candlestick, heatmap, state timeline, status
   history, flame graph, traces, node graph, geomap, canvas, alert list,
   annotation list, dashboard list, news) plus the community clock, dynamic
   text, treemap and Zabbix Problems panels, with the panel's `noValue`, time
   overrides, description, links, transformations, overrides and multiple y
   axes honored; panels on SQL, Elasticsearch and other backend datasources,
   server-side expressions and `-- Dashboard --` reuse run natively too
   ([details and limits](docs/dashboards.md#native-panels));
2. a PNG from Grafana's image renderer, when the server has one;
3. the reason, and `o` to open the panel in a Tern browser pane.

Panels show what Grafana shows around the data: a heart after the title for
linked Grafana alert rules (firing, pending, normal), the dashboard's
annotation layers on time series, alert state history included,
[paged tables with data links](docs/dashboards.md#tables) in their cells, and
every time in the [dashboard's time zone](docs/dashboards.md#time-zones).
Ad hoc filter variables get a picker that adds, edits and removes filters and
rewrites Prometheus and Loki queries as Grafana does
([ad hoc filters](docs/dashboards.md#ad-hoc-filters)). The treemap draws with
d3's tilings and Grafana's colors
([treemap](docs/dashboards.md#treemap-marcusolsson-treemap-panel)).

**Datasource plugins** that do their work in Grafana's frontend are ported, so
their panels and query variables run natively through Grafana: Zabbix (metrics,
item ids, trigger counts and problems), JSON API, Grafana Cloud cardinality and
Grafana Incident. What they cannot reproduce, such as JSONata fields or Zabbix
direct database connections, takes the ladder with the reason
([datasource plugins](docs/dashboards.md#datasource-plugins)).

| Logs panel | Grafana-rendered PNG |
| --- | --- |
| ![Dashboard with logs and latency panels](docs/screenshots/dashboard-logs-traces.png) | ![Panel rendered by Grafana's image renderer](docs/screenshots/dashboard-png-fallback.png) |

![Panel falling back to a browser pane](docs/screenshots/dashboard-browser-fallback.png)

| Charts | Stat, gauges and noValue |
| --- | --- |
| ![Bar chart, histogram, trend, XY, candlestick, heatmap and state timelines](docs/screenshots/panels-charts.png) | ![Stat panels, radial gauges including two with no query showing their noValue, and bar gauges](docs/screenshots/panels-gauges-tables.png) |

| Flame graph, node graph and lists | Canvas, legacy graph and clocks |
| --- | --- |
| ![Flame graph, node graph, alert list and annotation list](docs/screenshots/panels-flame-nodes-lists.png) | ![Canvas, migrated legacy graph and ticking clock panels](docs/screenshots/panels-canvas-clocks.png) |

| Zabbix: metrics, trigger counts, Problems panel | Dynamic text |
| --- | --- |
| ![Zabbix time series, unacknowledged problems stat, problems by severity and the Problems panel](docs/screenshots/panels-zabbix.png) | ![Dynamic text panels with HTML status rows, Markdown tables and stat cards](docs/screenshots/panels-dynamictext.png) |

![Treemap panels with threshold colors and grouping by job](docs/screenshots/panels-treemap.png)

`p` pins the focused panel as its own Panel block with the same range keys
and cursor.

```
tern-grafana://dashboard?context=lab&uid=tern-variables&from=now-6h
```

| Keys | |
| --- | --- |
| arrows `tab` `shift+tab` | move between panels |
| `enter` `esc` | expand the focused panel, back |
| `1` .. `9` `[` `]` `-` `+` `0` | range keys; `0` is the dashboard's own range |
| `r` `a` | refresh now, pause or resume auto-refresh |
| `v` `/` | variable picker, open another dashboard |
| `o` `O` `y` | panel or dashboard in a browser pane, copy the Grafana URL |
| `p` `c` `C` | pin the panel, collapse its row, expand every row |
| `l` `I` | labels on a logs panel, investigate |

Details: [Dashboards](docs/dashboards.md).

### Compatibility report

**Grafana: Compatibility** scans every dashboard a context's user can see and
shows, per panel, which rung it takes and why, with counts grouped by reason
across the whole stack. `/` filters, `enter` opens a dashboard or a panel
natively, `m` copies the report as Markdown, `r` rescans. Use it to see what
still falls back on your Grafana before you rely on a dashboard in Tern.

![Compatibility report on the dev stack](docs/screenshots/compat-report.png)

Details: [Compatibility report](docs/compat.md).

## Alerts and silences

**Grafana: Alerts** opens the inbox: firing, pending and silenced alerts from
Grafana unified alerting, Alertmanager v2 or Prometheus, grouped by labels,
with runbook and dashboard links from annotations. A status segment shows
firing counts per polled context, toned by the worst severity; clicking it
opens the inbox. Segments show in the widget bar's **Plugin segments** widget,
which Tern does not place by default: add it with the palette's
**Edit widgets…**. With `alerts.toasts` on, newly firing alerts raise a toast.

| Inbox | Rules (`v`) |
| --- | --- |
| ![Alerts inbox](docs/screenshots/alerts-inbox.png) | ![Rules view with health and last evaluation](docs/screenshots/alerts-rules.png) |

`s` on an alert (or **Grafana: Silences**) opens a silence prefilled with the
alert's matchers and previews the alerts it covers. A confirmation panel shows
matchers, times, comment, server and affected alerts; only `y` or **Confirm**
writes it. Expiring a silence is confirmed the same way.

![Confirming a new silence](docs/screenshots/silence-confirm.png)

```json
"alerts": { "contexts": ["prod", "lab"], "poll_s": 60, "toasts": true }
```

| Keys (inbox) | |
| --- | --- |
| `j` `k` `enter` `space` | move, open a group or an alert |
| `/` `m` | filter, show silenced and inhibited |
| `o` `d` `g` | runbook, dashboard (native), source query or rule |
| `s` `y` `i` | silence, copy matchers, investigate |
| `v` `c` `C` `r` | rules view, next and previous context, refresh |

Details: [Alerts](docs/alerts.md).

## On-call and incidents (Grafana IRM)

**Grafana: On-call** lists a context's open OnCall alert groups (state,
integration, age, alert count, detail with the latest alerts) and every
schedule with who is on call now and next. **Grafana: Incidents** lists open
IRM incidents with severity, status and how long they have been open, and an
incident's detail with roles and timeline. Both read IRM through the context's
Grafana endpoint and token; the OnCall host is discovered from the IRM app.

Acknowledge, unacknowledge, resolve, unresolve and silence (with a duration),
and declaring an incident, changing its status or severity or adding a note,
are staged first: the confirmation panel says what changes, that incident hooks
may notify people, and that IRM records the action under the service account.
Only `y` or **Confirm** sends it. The status segment shows `IRM: 2 alert groups,
1 incident` while something is open. Set `irm.user` to your OnCall email and
the block marks you in each schedule and the segment says
`IRM: you are on call until 22:00`.

| Alert groups | Schedules (`tab`) |
| --- | --- |
| ![On-call alert groups, firing and acknowledged](docs/screenshots/irm-oncall.png) | ![Schedules with who is on call now and next, you marked](docs/screenshots/irm-schedules.png) |

![Open incidents with severity, status and age](docs/screenshots/irm-incidents.png)

The screenshots come from a local fake IRM serving scrubbed captures
(`scripts/fake-irm/server.py`), so names and titles are placeholders.

Details: [Grafana IRM](docs/irm.md).

## Logs

**Grafana: Logs** runs LogQL against Loki directly or through Grafana's Loki
datasource: lines newest first with a colored level, volume bars per level,
suggestions for labels, values and pipeline stages, and a polling tail (`t`).
A line's detail lists its stream labels, structured metadata and parsed
fields as chips; a click (or `f` / `x`) filters for or against that value.

| Lines and volume | Line detail |
| --- | --- |
| ![Logs block](docs/screenshots/logs.png) | ![Label chips in a line's detail](docs/screenshots/logs-detail.png) |

```
tern-grafana://logs?context=lab&expr=%7Bjob%3D%22loggen%22%7D&from=now-15m
```

| Keys | |
| --- | --- |
| `/` `i` `enter` | edit, open a line's detail |
| `f` `x` | filter for, filter out the selected chip |
| `t` `v` | tail, volume bars |
| `1` .. `9` `[` `]` `-` `+` | range keys |
| `r` `c` `y` `o` | run again, next context, copy the line, open in Explore |

Details: [Logs block](docs/logs.md).

## Traces

**Grafana: Trace** shows one Tempo trace as a waterfall and searches traces
with TraceQL, against Tempo directly or through Grafana's Tempo datasource.
Spans are indented by depth with bars at their offset, colored per service;
error spans are red and the critical path is bright. A span's detail lists its
kind, status, self time, attributes, events, links and resource. Missing
parents, clock skew and duplicate spans are shown, not hidden. The Search tab
suggests tags and values as chips that extend the query.

| Waterfall | Span detail |
| --- | --- |
| ![Trace waterfall](docs/screenshots/trace-waterfall.png) | ![Span detail under its row](docs/screenshots/trace-detail.png) |

![TraceQL search with tag chips](docs/screenshots/trace-search.png)

```
tern-grafana://trace?context=lab&q=%7Bstatus%3Derror%7D&from=now-6h
```

| Keys | |
| --- | --- |
| `tab` | switch between Trace and Search |
| `enter` `o` | span detail or open the trace, open in a new block |
| `h` `l` `space` | fold, unfold |
| `e` `E` `p` | next, previous error span, parent |
| `/` | type a trace id, edit the TraceQL query |
| `y` `Y` `r` `c` | copy span id, trace id, reload, next context |

Details: [Trace block](docs/traces.md).

## Correlation

Metrics, logs and traces link to each other in the same context and range:

- **Exemplars.** Range queries in the Query block and dashboard time series
  draw exemplars as diamonds. `x` selects the nearest one and shows its trace
  id and labels; `enter` opens the trace.
- **Jumps.** `L` in the Query block or a dashboard panel opens the matching
  logs; `M` in the Logs block opens metrics for the line's labels; `T` (or a
  line's `trace` chip) opens the line's trace; `L` on a span opens its logs.
- **Shared time.** `S` syncs the range and cursor across Query, Dashboard,
  Panel, Logs and Trace search blocks.

| Exemplars | Exemplar to trace |
| --- | --- |
| ![Exemplars drawn on a latency graph](docs/screenshots/exemplars.png) | ![Exemplar opened in the trace block](docs/screenshots/exemplar-trace.png) |

| Shared time range and cursor | Trace chips on log lines |
| --- | --- |
| ![Two synced Query blocks](docs/screenshots/shared-time.png) | ![Log lines with trace chips](docs/screenshots/logs-trace-chip.png) |

![A span's logs opened from the trace block](docs/screenshots/trace-span-logs.png)

Details: [exemplars](docs/query.md#exemplars), [shared time](docs/query.md#shared-time),
[logs jumps](docs/logs.md), [trace logs](docs/traces.md#trace-tab).

## Ops

**Grafana: Ops** shows a Prometheus server's own health, directly or through
Grafana's datasource proxy: scrape targets (`u` unhealthy only, `d` dropped),
TSDB cardinality (top series, labels and pairs, each opening a breakdown
query), the rules view, and build, runtime, config and flags.

| Targets | Cardinality |
| --- | --- |
| ![Scrape targets](docs/screenshots/ops-targets.png) | ![TSDB cardinality](docs/screenshots/ops-cardinality.png) |

Details: [Ops](docs/ops.md).

## Command lenses

These commands render natively in the terminal; Tern's **Native/Raw** toggle
shows the original output. Pipelines and redirected output are never lensed.

| Command | You get |
| --- | --- |
| `promtool query instant\|range\|series\|labels ...` | series with sparks and a Graph/Table switch, or a table |
| `promtool check rules`, `promtool check config ...`, `promtool test rules ...` | pass or fail per file, with findings |
| `curl .../api/v1/query*` (Prometheus, Grafana datasource proxy, Loki), `curl .../api/ds/query` | series, a table, log lines or the error |
| `amtool alert ...`, `amtool silence ...` | alert and silence grids |
| `logcli query ...` | log lines with levels and labels, or metric results |

```sh
promtool query instant http://localhost:9090 up
```

| `promtool query` | `promtool check` |
| --- | --- |
| ![promtool query lens](docs/screenshots/lens-promtool-query.png) | ![promtool check lens](docs/screenshots/lens-promtool-check.png) |

| `curl` | `amtool` |
| --- | --- |
| ![curl lens](docs/screenshots/lens-curl.png) | ![amtool lens](docs/screenshots/lens-amtool.png) |

![logcli lens](docs/screenshots/lens-logcli.png)

Details: [Lenses](docs/lenses.md).

## Deploy annotations and impact

Off until configured. When a command you run in Tern matches a deploy pattern
(`helm upgrade`, `kubectl apply`, `kubectl rollout restart`, `terraform apply`,
`argocd app sync`, `flux reconcile`, ...), Tern Grafana can:

- post a Grafana annotation with the command (secrets redacted), its duration,
  directory and git commit. The first time per context an approve block shows
  exactly what will be posted and asks **Always**, **Once** or **Never**;
- open an impact block comparing signals over the window before the command
  and after it: your configured queries, or request rate, 5xx ratio and p95
  latency guessed from the server's metric names.

| Approve | Posted |
| --- | --- |
| ![Approving a deploy annotation](docs/screenshots/annotations-approve.png) | ![Annotation posted, impact watch beside it](docs/screenshots/annotations-posted.png) |

| Guessed signals | Configured signals |
| --- | --- |
| ![Impact block with guessed signals](docs/screenshots/impact-guessed.png) | ![Impact block with configured signals](docs/screenshots/impact-configured.png) |

```json
"annotations": { "enabled": true, "context": "prod" },
"impact": { "enabled": true, "window": "15m" }
```

**Grafana: Deploy annotation decisions** lists remembered choices; `x`
forgets one. Details: [Deploy annotations and impact](docs/annotations.md).

## Carly and Investigate

Carly, Tern's assistant, gets four functions (`promql`, `alerts`,
`find_dashboard`, `logs`) that answer summaries, never raw samples or
credentials, plus a one-line firing summary with each question:

```lua
local r = await(plugins["tern-grafana"].promql("sum by (code) (rate(http_requests_total[$__rate_interval]))", "1h"))
return r.series[1]
```

**Investigate** (`i` on an alert, `I` in the Query block or on a dashboard
panel) opens a preview of the prompt: labels, queries, range, a summary of the
recent values and links back to Grafana. Tern's default agent starts only when
you press Send.

| Alert detail | Prompt preview |
| --- | --- |
| ![Alert detail with Investigate](docs/screenshots/investigate-alert-detail.png) | ![Investigate prompt preview](docs/screenshots/investigate-preview.png) |

Details: [Carly](docs/carly.md), [Investigate](docs/investigate.md).

## Watches and per-host contexts

`watches` are personal PromQL alerts Tern evaluates itself, with `for` and a
severity: firing watches show in the status segment and toast when they start
firing or resolve; **Grafana: Watches** opens the most urgent one's query.
`hosts` picks the default context per machine, so one config file serves a
laptop and remote hosts.

```json
"watches": [
  { "name": "api-errors", "context": "prod", "op": ">", "threshold": 0.05, "for": "5m", "severity": "critical",
    "expr": "sum(rate(http_requests_total{code=~\"5..\"}[5m])) / sum(rate(http_requests_total[5m]))" }
],
"hosts": { "*.prod.example.com": "prod", "ci-*": "staging" }
```

| Watch toast | Per-host default context |
| --- | --- |
| ![Toast when a watch starts firing](docs/screenshots/watches-toast.png) | ![Blocks opened on the host's default context](docs/screenshots/hosts-default-context.png) |

Details: [Threshold watches](docs/watches.md), [Per-host default contexts](docs/hosts.md).

## Grafana links

Links under a configured Grafana base URL open natively:

| Link | Opens |
| --- | --- |
| `/explore?...` (Prometheus or Loki datasource of the context) | Query or Logs block |
| `/d/<uid>/<slug>?from=...&var-x=...&viewPanel=<id>` | Dashboard block |
| `/d-solo/<uid>/<slug>?panelId=<id>` | Panel block |
| alert list and alert rule pages | Alerts inbox |
| anything else | Tern browser pane |

Plugin links (`tern-grafana://query`, `dashboard`, `panel`, `logs`,
`alerts?view=rules`) open wherever Tern hands a URL to plugin routes: links in
Tern Grafana's own views, and links other plugins open. In terminal output Tern
0.9.33 only makes http(s) URLs clickable, so print the Grafana URL there (the
table above); a `tern-grafana://` link in a shell is plain text. Links never
carry credentials.

## Install

```sh
tern plugin install github.com/contrafy/tern-grafana
```

For development, load a checkout in place (reloads on save):

```sh
tern plugin link /path/to/tern-grafana
```

Then connect Grafana: open **Grafana: Settings** from the palette and pick
**Connect Grafana** (the first starter, or `c` in the context list). Paste
your Grafana URL (for example `https://you.grafana.net`) and a service account
token. The block signs in with the token first, shows who you are signed in
as, finds your Prometheus, Loki and Tempo datasources, then stores the token in
the OS keychain and writes the context. Nothing is stored until Grafana
accepts the token.

### Get a Grafana Cloud token

1. Open your stack (`https://<stack>.grafana.net`) and go to
   **Administration > Users and access > Service accounts**.
2. **Add service account**. Role **Viewer** is enough to read dashboards,
   metrics, logs and alerts; choose **Editor** to also create silences and
   deploy annotations.
3. **Add service account token**, then copy it (it starts with `glsa_` and is
   shown only once) and paste it into Connect Grafana.

The same steps work on a self-hosted Grafana 11, 12 or 13.

The config lives in `~/.config/tern-grafana/config.json`
(`$XDG_CONFIG_HOME/tern-grafana/config.json` when set). The Settings block
edits it safely and tests each endpoint; the whole file is validated and every
problem reported with its JSON path ([configuration](docs/configuration.md),
[Settings block](docs/settings.md)). After Connect Grafana it looks like:

```json
{
  "default_context": "you",
  "contexts": {
    "you": {
      "grafana": {
        "url": "https://you.grafana.net",
        "auth": { "type": "bearer", "token_keychain": "you/grafana" },
        "datasources": { "prometheus": "grafanacloud-prom", "loki": "grafanacloud-logs", "tempo": "grafanacloud-traces" }
      }
    }
  }
}
```

![Settings block testing endpoints](docs/screenshots/settings-tests.png)

Tested with Tern 0.9.33 on macOS; Tern on Linux and remote hosts is not
verified yet (see [Features](#features)).

To remove: `tern plugin remove tern-grafana`.

## Credentials

Each endpoint resolves its credential at request time from one of:

- `token_keychain` (`password_keychain` for basic auth): an item in the OS
  keychain, service `tern-grafana` (macOS login keychain via `security`,
  Linux Secret Service via `secret-tool`). Connect Grafana and **Update token**
  (`u` on a grafana endpoint) store it for you; removing the context offers to
  delete it.
- `token_env`: an environment variable. When Tern does not have it (Tern
  started from the Dock does not see variables exported in `~/.zshrc`), the
  plugin reads it from your login shell.
- Advanced, for password managers: `token_cmd`, an argv run without a shell,
  for example `["op", "read", "op://vault/grafana/token"]` (needs the 1Password
  CLI), or `token_file`, a file readable only by you (mode `0600`).

Auth is bearer, basic, or none, plus extra headers such as `X-Scope-OrgID`.
Custom CAs, mutual TLS and insecure TLS go through `curl`. A literal token or
password in the config is rejected. Apart from the keychain item you ask it to
store, the plugin never writes a credential anywhere: not to disk, Tern's
key-value store, logs, block arguments or saved state, and it only talks to
the URLs you configure. See [SECURITY.md](SECURITY.md).

## Compatibility

| Backend | Versions |
| --- | --- |
| Grafana | 11, 12, 13 (dev stack: 11.6, 12.4, 13.3; 13.4 API shapes checked on Grafana Cloud) |
| Prometheus | 2.53 LTS, 3.x |
| Alertmanager | 0.27+ |
| Loki | 3.x |
| Tempo | 2.x, 3.x |

Thanos, Mimir, Cortex and VictoriaMetrics work through the same Prometheus
HTTP API (`path_prefix` for Mimir, tenant headers such as `X-Scope-OrgID`).

## Features

v1.0 is when every row reads done. Release history: [CHANGELOG.md](CHANGELOG.md).

| Feature | Status |
| --- | --- |
| **Contexts and settings** | |
| One validated config: Grafana and direct endpoints per context | done |
| Credentials from `token_cmd`, env or `0600` file; bearer, basic, headers | done |
| Custom CA, mutual TLS, insecure TLS via `curl` | done |
| **Grafana: Settings**: edit safely, test each endpoint | done |
| Per-host default context (`hosts`) | done |
| **Query** | |
| PromQL input with metric, label and value autocomplete | done |
| Native graph with keyboard cursor and legend read-out; table view | done |
| Range keys, auto-refresh, history, open in Explore | done |
| Grafana units, value formatting, thresholds as tones | done |
| **Dashboards** | |
| Search and open; grid layout, rows, repeats, library panels | done |
| Variables with picker; time range, auto-refresh | done |
| Ad hoc filter variables with a picker | done |
| Native rendering of every core panel type and `grafana-clock-panel` | done |
| Dynamic text, treemap and Zabbix Problems panels | done |
| Panel `noValue`, time overrides, descriptions, links, transparent | done |
| Panel alert states and annotation layers, alert state history included | done |
| Table pagination and data links; dashboard time zones | done |
| Grafana transformations, field overrides, multiple y axes, log scales | done |
| Backend datasources (SQL, Elasticsearch, ...), expressions, `-- Dashboard --` | done |
| Zabbix: metrics, item ids, trigger counts, problems | done |
| JSON API, Grafana Cloud cardinality and Grafana Incident datasources | done |
| Grafana image renderer PNG, then browser pane, per panel | done |
| Pin a panel as its own block | done |
| Compatibility report across every dashboard | done |
| Auto-refresh pauses in background tabs; identical data is not redrawn | done |
| **Alerts and silences** | |
| Inbox: Grafana unified alerting, Alertmanager v2, Prometheus | done |
| Status segment firing counts; opt-in toasts | done |
| Alerting and recording rules with health and last error | done |
| Create silence with preview and confirm; list, expire | done |
| **On-call and incidents (Grafana IRM)** | |
| OnCall alert groups and schedules; who is on call, including you | done |
| Acknowledge, resolve, silence alert groups with confirmation | done |
| Incidents with timeline; declare, status, severity, note with confirmation | done |
| IRM status segment | done |
| **Logs and traces** | |
| Loki logs: LogQL suggestions, level colors, volume bars, tail | done |
| Label, metadata and parsed-field chips that filter the query | done |
| Tempo trace waterfall and TraceQL search | done |
| Exemplars to traces | done |
| Jump between logs, metrics and traces | done |
| Shared time range and cursor across blocks | done |
| **Ops** | |
| Targets, cardinality, build/runtime/config/flags; direct or via Grafana | done |
| **Command lenses** | |
| `promtool query` | done |
| `promtool check rules\|config`, `promtool test rules` | done |
| `curl` against `/api/v1/query*` and `/api/ds/query` | done |
| `amtool alert\|silence`, `logcli query` | done |
| **Terminal workflow** | |
| Grafana links open native blocks; browser pane otherwise | done |
| Deploy annotations: approve Always/Once/Never per context | done |
| Deploy impact: configured or guessed signals, before and after | done |
| Personal PromQL threshold watches | done |
| Carly exports and firing summary | done |
| Investigate with a prompt preview | done |
| **Platform** | |
| Tern on macOS | done |
| Tern on Linux | planned |
| Remote SSH hosts | planned |
| First tagged release, v0.1.0 | done |

| Backend | Query | Dashboards | Alerts | Silences | Ops | Logs | Traces | Lenses |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Prometheus direct | done | - | done | - | done | - | - | done |
| Grafana (Prometheus datasource) | done | done | done | - | done | - | - | done |
| Alertmanager | - | - | done | done | - | - | - | done |
| Grafana-managed alerting | - | - | done | done | - | - | - | - |
| Loki (direct or via Grafana) | - | done | - | - | - | done | - | done |
| Tempo (direct or via Grafana) | - | done | - | - | - | - | done | - |

`-`: not applicable. Prometheus-compatible servers (Thanos, Mimir, Cortex,
VictoriaMetrics) follow the Prometheus direct row. Lenses: `promtool` and
`curl` for Prometheus, `amtool` for Alertmanager, `logcli` and `curl` for Loki.

## Development

```sh
make bootstrap          # pinned luau, luau-lsp, StyLua, selene into .tools/
make check              # format check, lint, typecheck, unit tests
make stack-up           # Grafana 11, 12 and 13, Prometheus 2.53 and 3, Alertmanager, Loki, Tempo in Docker
make fixtures-capture   # record test fixtures from the running stack
scripts/dev-tern.sh     # a sandboxed Tern under /tmp, never your own config
tern plugin link .      # load the checkout in place; reloads on save
```

More: [architecture](docs/architecture.md), [dev stack](docs/dev-stack.md),
[SDK capability matrix](docs/sdk-capability-matrix.md),
[contributing](CONTRIBUTING.md), [security](SECURITY.md), [support](SUPPORT.md).

## License

[MIT](LICENSE)
