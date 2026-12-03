# Architecture

Tern Grafana is one Tern plugin package: the repository root holds `plugin.toml`, and every shipped source lives
under `plugin/`. SDK facts this design relies on are recorded with evidence in
[sdk-capability-matrix.md](sdk-capability-matrix.md); the local backend stack used for fixtures and integration
runs is described in [dev-stack.md](dev-stack.md).

## Rule: pure core, thin host glue

- `plugin/lib/**` is pure Luau. It never references the `tern` global. Whatever it needs (JSON decoder, the JSON
  null sentinel, clock values, pane size, config) is passed in through an `Env` table. It runs under the standalone
  `luau` binary, so every decision is unit tested in `tests/unit/` against recorded fixtures.
- Only `plugin/host.luau`, `plugin/window.luau`, `plugin/block_runner.luau` and the `plugin/*_host.luau` /
  `plugin/*_window.luau` adapters call `tern.*`. They execute effects and feed results back; they decide nothing.
- Views are plain `{k, p, c}` tables built by `plugin/lib/ui.luau`, not `tern.ui` builders.

## Module map

```
plugin.toml                manifest: lenses, blocks, styles; entries under plugin/
plugin/
  host.luau                host half: defines every block and lens lazily (a block's state and view modules are
                           required when the first block of that kind opens), starts the pollers
  block_runner.luau        runs a lib machine (lib/effect.luau) as a Tern block: Env, effects, messages, render,
                           save; one host-wide liveness timer for all blocks
  env_host.luau            builds the Env a machine sees (clock, pane size, cached config with the host default)
  transport_host.luau      executes http effects: auth resolution, tern.fetch or curl fallback
  credentials_host.luau    runs lib/auth's keychain and login-shell plans; secrets stay in VM memory
  config_host.luau         reads and caches the config file
  blob_host.luau           turns view assets (SVG/PNG bytes) into blob ids, cached by content hash
  lens_host.luau           runs a lens (lib/lens/*) over a finished command's capture
  poller_host.luau         shared scaffolding of the background pollers: timer loop, stuck guard, kv summary
  alerts_poll_host.luau    alerts summary poller; watches_poll_host.luau, irm_poll_host.luau likewise
  settings_host.luau, silence_host.luau, annotations_host.luau, irm_host.luau, hosts_host.luau
                           adapters for blocks or hooks with host-side effects of their own (config writes,
                           silence and annotation writes, command hooks, per-host default context)
  window.luau              window half entry: requires the *_window modules below
  links_window.luau        route.link (tern-grafana:// and Grafana URLs)
  commands_window.luau     palette commands
  alerts_window.luau       the one status formatter (alerts, IRM and watches segments), alert and watch toasts,
                           and the 1 s timer of lib/alerts/status_cycle; watches_window.luau: "Grafana: Watches";
                           carly_window.luau: Carly exports and context;
                           investigate_window.luau: agent handoff; visibility_window.luau: visible panes to kv
  tern-grafana.css         styles, including chart series classes bound to theme variables
  lib/
    effect.luau            the machine contract: Effect, Msg, Machine (see Effects)
    env.luau               Env type and helpers (no tern access)
    ui.luau                {k,p,c} node builders
    block_kit.luau         context, link and one-line edit helpers the block machines share
    suggest_cache.luau     bounded per-context suggestion lists for the Query and Logs blocks
    audit.luau             audit lines for write decisions; visibility.luau: pane visibility records
    str.luau hash.luau url.luau tbl.luau regex.luau read_file.luau   small shared helpers (trim/first line,
                           FNV-1a hashes, percent-encoding, sorted keys, ...)
    config/                config schema, validation, context routing (route.luau)
    auth/                  credential source descriptions (token_cmd/env/file), header building
    transport/             Request/Response types, URL joining, curl argv building, error classification
    frame/                 Frame model, conversions (Prometheus, Grafana data frames, Loki)
    source/                request builders and parsers per backend: prom, metrics (direct or via Grafana),
                           grafana, loki, tempo, ops, irm; response.luau shares error handling
    time/                  range parsing (now-6h), step/interval math, LTTB, the shared time range (shared.luau)
    units/                 Grafana unit ids, value formatting, thresholds -> tones
    render/                SVG builders: svg_timeseries (with ts_data for data preparation, svg_paths for path
                           data, ts_gradient for fills), svg_bars, svg_pie, svg_gauge, svg_heatmap, svg_timeline,
                           svg_xy, svg_geomap, svg_flame, svg_nodegraph, svg_canvas, svg_kit (shared pieces);
                           legend, axis, grid, layout, cursor, series, table, chart_view; assets and blob_cache
    panels/                panel registry (supports/view per Grafana panel type, modules required lazily), one
                           module per panel type, field config (fieldconfig, fieldname, fieldmatch, fielddisplay),
                           reducers, mappings, migrations; transforms/ holds Grafana's transformations
    dashboard/             dashboard and panel blocks: model, layout from gridPos, variables, interpolation,
                           repeat, ladder, queries; state.luau is the machine, split into types, core, advance,
                           answers, keys, links, picker, png and search
    datasources/           datasource modules (types.luau the contract, registry.luau the registry and job
                           engine; one module per datasource plugin, incident.luau the reference)
    query/ logs/ trace/ alerts/ silences/ ops/ settings/ impact/ watches/ irm/ annotations/ investigate/
    compat/                block state machines (state.luau) with their views; compat is the dashboard
                           compatibility scan, investigate the agent handoff
    carly/                 Carly exports and context (compacted to a byte budget)
    hosts/                 per-remote-host default context
    lens/                  promtool, amtool, logcli, curl capture parsers and views
    links/                 tern-grafana:// encode/decode, Grafana URL recognition, route.link decisions
```

## Configuration

One JSON file on the machine running the host half: `$XDG_CONFIG_HOME/tern-grafana/config.json`
(default `~/.config/tern-grafana/config.json`). It never contains secrets, only descriptions of where to get them.

```json
{
  "version": 1,
  "default_context": "lab",
  "contexts": {
    "lab": {
      "grafana": {
        "url": "http://localhost:3000",
        "auth": { "type": "bearer", "token_cmd": ["op", "read", "op://dev/grafana/token"] },
        "org_id": 1,
        "datasources": { "prometheus": "prom3", "loki": "loki", "tempo": "tempo", "alertmanager": "am" }
      },
      "prometheus": {
        "url": "http://localhost:9090",
        "auth": { "type": "none" },
        "headers": { "X-Scope-OrgID": "tenant-1" },
        "path_prefix": "",
        "tls": { "ca_file": null, "cert_file": null, "key_file": null, "insecure": false },
        "timeout_ms": 15000
      },
      "alertmanager": { "url": "http://localhost:9093" },
      "loki": { "url": "http://localhost:3100" },
      "tempo": { "url": "http://localhost:3200" }
    }
  }
}
```

- An endpoint is `{url, auth?, headers?, path_prefix?, tls?, timeout_ms?}`. `auth` is one of
  `{type="none"}`, `{type="bearer", token_cmd|token_env|token_file}`,
  `{type="basic", username, password_cmd|password_env|password_file}`.
- A context may hold a `grafana` endpoint, direct endpoints, or both. Routing (`lib/config/route.luau`) picks per
  signal (metrics, logs, traces, alerts): a configured direct endpoint wins; otherwise the Grafana datasource of
  that signal, queried through `/api/ds/query` or the datasource proxy.
- Any `tls` field set forces the curl transport for that endpoint, because `tern.fetch` has no TLS options.
- Feature sections (`query`, `alerts`, `annotations`, `impact`, `watches`, `hosts`) are added by the milestones
  that own them and documented in `docs/configuration.md`.

Secrets: tokens are resolved in the host half on demand, held only in host VM memory with a TTL, and passed to
curl through stdin (`--config -`), never argv. They are never written to kv, files, logs, fixtures, block args,
saved state or URLs.

## Data model

```luau
type FieldType = "time" | "number" | "string" | "boolean" | "other"
type Field = {
	name: string,
	type: FieldType,
	values: { any },            -- dense; a missing value is Frame.NULL, never nil
	labels: { [string]: string }?,
	config: { unit: string?, displayName: string?, decimals: number?, min: number?, max: number? }?,
}
type Frame = {
	name: string?,
	refId: string?,
	fields: { Field },
	meta: { type: string?, executedQueryString: string?, notices: { { severity: string, text: string } }? }?,
}
type QueryError = {
	kind: "auth" | "network" | "timeout" | "http" | "parse" | "query" | "unsupported",
	message: string,
	status: number?,
}
type QueryResult = { ok: true, frames: { Frame }, warnings: { string } } | { ok: false, error: QueryError }
```

Times are epoch milliseconds. Prometheus sample strings (`"NaN"`, `"+Inf"`, `"-Inf"`) become numbers. A time
series is one frame with a time field and one number field carrying the series labels, the same shape Grafana's
multi-frame time series uses, so Grafana and direct results flow into the same renderers.

## Effects

Click action names are plugin-defined, except `copy`: Tern handles it itself and copies the clicked node's text,
so buttons that copy something else use their own action name (`copy-matchers`, `copy-prompt`, `copy-config`).

Every block is a pure state machine (`Effect.Machine` in `lib/effect.luau`), with its state in
`lib/<feature>/state.luau` and its view next to it:

```luau
init(args: { string }, saved: any, env: Env) -> (State, { Effect })
update(state: State, msg: Msg, env: Env) -> (State, { Effect }, changed: boolean?)
key(state: State, key: Key, env: Env) -> (State, { Effect }, changed: boolean)   -- optional fast path
view(state: State, env: Env) -> (View, Assets?)   -- View: a node (the main region) or { main, dock, layer }
title(state: State) -> string?
save(state: State) -> any            -- JSON values, never secrets
```

`Effect` is a tagged table executed by `block_runner.luau`: `{kind = "http", tag, route, request}` (`route` from
`lib/config/route.luau` names the context, endpoint and via), `{kind = "timer", tag, ms}`,
`{kind = "kv_set", key, value}`, `{kind = "toast", level, text, sub}`, `{kind = "open", target}`,
`{kind = "copy", text}`, `{kind = "exit"}`, `{kind = "focus", id?}` and `{kind = "reveal", id, at}`. Results come
back as messages (`{kind = "http_done", tag, response}`, `{kind = "tick", tag}`, `{kind = "event", ev}`,
`{kind = "key", key}`). A generation counter in state drops late responses after the user changed the query or
range.

No-op contract: `update` (and `key`) may return `changed = false` only when nothing `view` or `save` reads
changed (a stale-generation answer, a hidden-tab re-arm tick, a poll that adopted nothing); the runner then skips
render and save but still executes the effects. `nil` or `true` mean the state may have changed.

A block's `main` region scrolls with the mouse wheel but not with keys, so a machine that moves a keyboard
selection emits `reveal` with the selected node's view id (region name, then each ancestor's `key` or index, joined
with `.`), which the runner sends as the TSP `["reveal", id, at]` frame op.

`Assets` maps an asset key to `{mime, bytes}`; `image` nodes reference assets by `p.asset`. `blob_host.luau`
replaces `asset` with a blob id from `cx:blob`, reusing ids for unchanged bytes (Tern keeps every blob file, so
an unchanged chart must never mint a new blob): `lib/render/blob_cache.luau` keeps the last bytes and id per asset
key, plus a bounded LRU of ids by content hash.

Block `init` is idempotent: Tern restores blocks after a restart by re-running `init` with the same args and saved
state, so one-shot effects (opening panes, posting annotations, creating silences) only ever follow a user event.

## Charts

Time series are SVG documents built in `lib/render/svg_timeseries.luau` and shown in an `image` node. Tern does not
resolve `var()` in SVG attributes or inline styles, so every stroke and fill is a class (`tg-s1` ... `tg-s10` for the
first ten palette colors, the `tg-gc<n>` color classes past them, `tg-grid`, `tg-axis`, `tg-th-<tone>`) that
`plugin/tern-grafana.css` binds to theme variables; a theme switch
recolors without a re-render. An SVG blob is capped at 256 KiB, so the renderer downsamples (LTTB) to a point
budget and drops series beyond a cap with a legend note. Tern strips SVG `<title>`, and a plugin block knows its pane
size only in terminal cells (`cx.cols`/`cx.rows`, which track the pane since Tern 0.9; 80x24 on 0.7), never in px, so:

- A dashboard panel's `maxDataPoints` is its width in px on Grafana's grid laid over the block's width (cells x
  7.9 px), as Grafana takes it from the panel's container; the Query block's is the `query.max_points` config.
- Point read-out is a keyboard cursor drawn as an overlay child of the `image` node (a flex spacer plus a 1-px
  line), which moves without a new blob; the legend shows values at the cursor.

Native kinds cover the rest: `meter` for gauge and bargauge, `rate` and `text` for stat, `chart` spark for lens
sparklines (a stat's sparkline is an SVG behind its value, as BigValue's chart), `table`/`el` grids for tables,
`text` for logs.

## Rendering ladder

For each dashboard panel `lib/dashboard/ladder.luau` decides:

1. Native: the panel registry supports the panel type and options, and every query resolved.
2. Grafana PNG: the context has Grafana and `/api/frontend/settings` reports `rendererAvailable`. A render takes
   about 5 s, so it is requested asynchronously behind a placeholder and cached per panel, range and size.
3. Browser: open the panel (`/d-solo/...`) or dashboard in a Tern browser pane, which reuses the user's own Grafana
   login cookie.

The reason for each fallback is shown on the panel.

## Datasource modules

Grafana datasource plugins whose frontends do work in the browser (format variables, query a datasource proxy,
post-process frames) get a pure port under `lib/datasources/`, one module per plugin, registered in
`registry.luau`. The Dashboard block consults the registry before its built-in rules: a registered type is
decided by its module alone. The contract (`types.luau`, `DsModule`; every field but `types` optional):

| Field | Used for |
| --- | --- |
| `types` | the datasource plugin ids the module covers |
| `blocker(target, ctx, env)` | the ladder reason for a target it cannot reproduce, nil when it can |
| `shape(target, ctx, env)` | backend datasources: the target as the plugin's frontend hands it to `/api/ds/query` (refId, datasource, intervalMs, maxDataPoints are added by the caller) |
| `format(values, var, list, ctx)` | the plugin's custom variable formatter (the generic shaping uses it when there is no `shape`) |
| `postprocess(frames, targets, ctx, env)` | backend datasources: the frames of its targets, rewritten as the frontend does after the query |
| `start(targets, ctx, env)`, `step(job, answers, env)` | frontend datasources and browser request chains: a job per datasource instance; each step gets the answers of every request the previous one asked for (by tag) and returns the job, the next requests and, at the end, the outcome |
| `variable(query, ctx, env)` | query variables (the plugin's `metricFindQuery`): a job advanced by the same `step`, ending in options |

`DsContext` carries the scope (variables and built-ins of the target group), range, interval, max points,
`now_ms`, Grafana's datasource list, the target's instance and Grafana's major version. Requests are relative to
the dashboard's Grafana (datasource proxy `/api/datasources/proxy/uid/<uid>`, resources, API, `/api/ds/query`)
and go out with the user's credentials.

The engine (`registry.luau`: `begin`, `answer`, `panelData`) collects a step's answers and runs the next step;
a job that asks for nothing, repeats or misnames a tag, or takes more than `MAX_STEPS` rounds ends with an error,
and a job's error shows on each of its targets like an `/api/ds/query` error. In the Dashboard block a panel's
query is its `/api/ds/query` part plus its jobs (`Queries.build`); its identity includes the jobs' first
requests. Job requests are tagged `ds/<gen>/<panel gen>/<job>/<request tag>/<panel key>` (variables:
`dsv/<gen>/<var gen>/<request tag>/<name>`), so answers to a superseded query are dropped; the panel shows
when every part answered, frames in target order (`Queries.combine`). An unchanged query keeps its jobs
running across advances.

Secrets: the frontend settings' datasource `url` and `jsonData` (copied into `Datasource.url` and
`json_data`) may hold credentials (JSON API keeps API keys in `jsonData.queryParams`). They live in memory only:
never in saved state, block args, logs, kv or compat output. Error texts lose query strings
(`Registry.redact`, `Registry.json`).

## Links

`tern-grafana://<action>?<query>` links (`query`, `dashboard`, `panel`, `alerts`, `silence`, `logs`, `trace`,
`ops`, `settings`, `browse`) carry no secrets. The window half claims every such link, wraps the handler in
`pcall`, and on error answers `{url = ...}` for Grafana URLs (the browser still opens) or `{handled = true}` for
private links, so a link never falls through to the OS. Grafana URLs under a configured Grafana base URL (plain
clicks in terminal output included) are claimed the same way and opened natively.

A block's `cx:open` goes through our own `route.link`, which claims Grafana URLs, so the host half asks for the
browser with `tern-grafana://browse?url=<encoded>` and the window answers `{url = <decoded>}`. The window half's own
`cx:open` skips routes and opens the browser directly.

## Cross-half state

The halves share only `tern.kv` keys under `tern-grafana.` (for example the alert summary the status segment shows,
the shared time range, query history, focused panes for poll throttling). kv is a 0644 file readable by any local
program, and block args and saved state are written to the daemon's state file, so none of them hold secrets or
query results beyond small summaries.

Toasts come from the window half (its timers receive a `cx`) or from a live block's `cx`; host timers have no `cx`.
A window timer reads one kv summary per 1 s tick, round robin over the alerts, IRM and watches summaries and the two
toast records (`lib/alerts/status_cycle.luau`), rebuilds the segments and calls `tern.chrome.refresh()` only when
they changed; the formatter returns the last built segments without calling into Tern. Tern counts native calls and
waits for the CPU against each call's wall-time cap, and on a busy machine one kv read can wait hundreds of ms, so
no window call makes more than one kv read (docs/sdk-capability-matrix.md, Tern 0.9.33 re-verification). Since Tern
0.9.33 the segments show in the widget bar's "Plugin segments" widget, which users place themselves. Tern keeps one
status formatter per plugin (a second `tern.chrome.status` registration replaces the first), so
`plugin/alerts_window.luau` owns the formatter and the cycle appends every other feature's segments (watches and IRM
today); new segments must be added to the cycle, whose signature covers them. Carly's context provider (4 ms) reads
the alerts summary the cycle last read. Host `command_finished` carries `line`, `pane`, `status` and `took_ms` but
no `cwd`, so the host pairs it with the `cwd` from `command_started` per pane.

## Window load budget

Tern runs `plugin/window.luau` under the window's 50 ms budget, and a trip disables the whole window half: link
routes, palette commands, status segments and Carly all disappear until the next reload. Since Tern 0.9 a hook that
runs over its budget at any later time (a host handler over 2 s, a window callback over 50 ms, a formatter over 4 ms)
is also paused: 5 s, doubling for each trip within 10 minutes, up to 5 minutes, with its due timers waiting; a paused
status formatter shows no segments (docs/sdk-capability-matrix.md, Tern 0.9.13 re-verification). Every module required at
load is read, compiled and JIT-compiled inside that budget, so load cost grows with the bytes loaded (about 0.11 ms
per KiB on an M-series Mac): when the window modules required their lib stacks at the top, the entry loaded
243 KiB in 48 modules and took 26-28 ms warm, 40 ms on the first load after a file change, with a sandbox
reporting `load exceeded 50 ms` under load. Rules:

- `plugin/*_window.luau` require at the top only what registration itself needs (small constant tables such as
  `lib/carly/specs`, type-only modules); everything else is required inside the handler that uses it (route,
  command, timer, event, Carly export or context). A cached `require` costs a table lookup.
- Chrome formatters and Carly's context provider (4 ms budget) never require: `alerts_window` loads the segment
  stack in `tern.timer(0, ...)` ticks right after the entry, one group per tick (alerts, IRM and the cycle, watches;
  the watches group is the largest at about 11 ms), and its formatter shows nothing until the cycle's first tick;
  `carly_window` loads `lib/carly/context` in a timer of its own.
- Nothing at load parses config or JSON or reads kv; the first link reads and caches the config.

`make window-load` (`scripts/check-window-load.sh`, part of `make check`) follows the top-level requires from
`plugin/window.luau` and fails above 40 KiB; after the change the entry loads 23 KiB in 9 modules, about 2.3 ms
warm (7 ms on the first load after a file change), also with every core busy.
