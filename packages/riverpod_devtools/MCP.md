# MCP Integration

`riverpod_devtools` ships an optional [Model Context Protocol](https://modelcontextprotocol.io/) (MCP) server that lets AI tools like Claude Code read live Riverpod provider state from your running Flutter app — event logs, current values, the dependency graph, and health stats — and drive it (invalidate/refresh a provider, or set its value).

With this set up, you can ask Claude Code things like:

> "Look at the current provider logs and fix any behavior that differs from the spec."

## How it works

1. `RiverpodDevToolsObserver` (already required for the DevTools extension — see [README](README.md#getting-started)) starts a local HTTP server on `localhost` (the first free port in `8788`–`8797`) whenever your Flutter app runs in debug mode.
2. The bundled `riverpod_devtools_mcp` executable runs as a separate process (started by your AI tool over stdio) and relays requests to that HTTP server.
3. It exposes a set of tools for **reading** state (logs, current state, dependency graph, stats) and **acting** on it (invalidate/refresh a provider, set a value) — see [Tools](#tools) below.

## Setup

This requires `riverpod_devtools` to already be set up per the main [README](README.md#getting-started) (dependency added, `RiverpodDevToolsObserver` registered).

**1. Add the MCP server to Claude Code**

Create a `.mcp.json` in your project root (commit it so your whole team gets it):

```json
{
  "mcpServers": {
    "riverpod_devtools_mcp": {
      "type": "stdio",
      "command": "dart",
      "args": ["run", "riverpod_devtools:riverpod_devtools_mcp"]
    }
  }
}
```

Or register it with the CLI instead of editing the file by hand:

```bash
claude mcp add --scope project riverpod_devtools_mcp -- dart run riverpod_devtools:riverpod_devtools_mcp
```

This works the same way as `dart run riverpod_devtools:analyze` — no path needed, since `riverpod_devtools` is already a dependency of your Flutter app.

> **Monorepo / subdirectory Flutter app:** the command above assumes it runs from the Flutter package directory — the one whose `pubspec.yaml` lists `riverpod_devtools` as a dependency. If `.mcp.json` lives at a repository root above that directory (a common monorepo layout), `dart run` won't find the package from there. Wrap the command in a shell that `cd`s into the Flutter package first:
>
> ```json
> {
>   "mcpServers": {
>     "riverpod_devtools_mcp": {
>       "type": "stdio",
>       "command": "/bin/sh",
>       "args": [
>         "-lc",
>         "cd path/to/flutter_package && dart run riverpod_devtools:riverpod_devtools_mcp"
>       ]
>     }
>   }
> }
> ```
>
> Using [FVM](https://fvm.app/) to manage the Flutter/Dart SDK version? Swap in `fvm dart`:
>
> ```json
> "args": [
>   "-lc",
>   "cd path/to/flutter_package && fvm dart run riverpod_devtools:riverpod_devtools_mcp"
> ]
> ```
>
> If your MCP client supports a separate working-directory field, prefer setting that over the shell wrapper — check its docs, since this varies by client.

> **New or changed `.mcp.json` mid-session?** Most MCP clients (including Claude Code) only read `.mcp.json` at startup. If you add or edit it while a session is already running, restart or reload the client — the new tools won't appear otherwise. See [Troubleshooting](#troubleshooting) if tools are still missing after that.

> **First launch is slow (one-time):** `dart run` compiles the MCP server the first time it starts, which can take ~10–20 seconds before the server responds — some MCP clients may report a startup timeout on that very first attempt. Just retry (or restart your AI tool): subsequent launches reuse the compiled snapshot and start in well under a second. The compile messages go to stderr, so they never interfere with the MCP protocol on stdout. The snapshot is rebuilt after `flutter pub get` / dependency changes.

**Using another AI tool?** The server is a standard stdio MCP server, so any MCP client can run it with the same command (`dart run riverpod_devtools:riverpod_devtools_mcp`, from the Flutter package directory). Each client has its own config format; these are taken from the clients' own docs:

- **Cursor** — `.cursor/mcp.json` (project) or `~/.cursor/mcp.json` (global):
  ```json
  {
    "mcpServers": {
      "riverpod_devtools_mcp": {
        "command": "dart",
        "args": ["run", "riverpod_devtools:riverpod_devtools_mcp"]
      }
    }
  }
  ```
- **VS Code (GitHub Copilot)** — `.vscode/mcp.json`. Note the top-level key is `servers`, not `mcpServers`:
  ```json
  {
    "servers": {
      "riverpod_devtools_mcp": {
        "type": "stdio",
        "command": "dart",
        "args": ["run", "riverpod_devtools:riverpod_devtools_mcp"],
        "cwd": "${workspaceFolder}"
      }
    }
  }
  ```
- **Codex CLI** — `~/.codex/config.toml` (or `.codex/config.toml` in a trusted project), or `codex mcp add`:
  ```toml
  [mcp_servers.riverpod_devtools_mcp]
  command = "dart"
  args = ["run", "riverpod_devtools:riverpod_devtools_mcp"]
  ```
  ```bash
  codex mcp add riverpod_devtools_mcp -- dart run riverpod_devtools:riverpod_devtools_mcp
  ```
- **Gemini CLI** — `.gemini/settings.json` (project) or `~/.gemini/settings.json` (user); `cwd` is optional and useful for monorepos:
  ```json
  {
    "mcpServers": {
      "riverpod_devtools_mcp": {
        "command": "dart",
        "args": ["run", "riverpod_devtools:riverpod_devtools_mcp"]
      }
    }
  }
  ```
  or `gemini mcp add riverpod_devtools_mcp dart run riverpod_devtools:riverpod_devtools_mcp`.

Other clients: check their docs for where to register a stdio server. The first-launch and monorepo notes above apply to every client.

**2. Run your Flutter app in debug mode**

```bash
flutter run
```

**3. Ask Claude Code to inspect the logs**

The `get_riverpod_logs` tool is now available and Claude Code will call it automatically when you ask about provider state or runtime behavior. Ask it to clear the buffer (`clear_riverpod_logs`) before reproducing a specific flow so only the relevant events show up.

### Tell your AI when to use it

MCP clients list the tools, but a short note in your AI tool's instruction file (`CLAUDE.md`, `AGENTS.md`, `.cursor/rules`, ...) makes it reach for them at the right moment. A starting point:

```markdown
## Riverpod state (riverpod_devtools MCP)

When debugging provider state, unexpected rebuilds, or provider errors in the
running debug app, read the live state instead of guessing:
- Current values: `get_provider_state` (prefer over logs for "what is it now").
- What happened / why it rebuilt: `get_riverpod_logs` (filter with `provider`,
  `type`, `limit`; updates carry `triggeredBy`).
- Too many rebuilds or slow loads: `get_provider_stats`.
- To reproduce a flow: `clear_riverpod_logs` -> act (or `invalidate_provider`)
  -> `get_riverpod_logs`.
`invalidate_provider` and `set_provider_value` change the running app; use them
only to reproduce or test a scenario.
```

## Tools

Every tool below (except `list_riverpod_apps`) accepts an optional `port` parameter. When a single app is running it is selected automatically; when several are running, call `list_riverpod_apps` first and pass the chosen `port`.

| Tool | Description |
|---|---|
| `list_riverpod_apps` | Lists the running debug apps that expose Riverpod events, with each app's `port`, `appName` (when the app sets `RiverpodDevToolsObserver(appName: ...)`), `platform`, `pid`, provider count, and event count (each app binds the first free port in `8788`–`8797`, once its observer sees its first provider). Use this only when more than one app is running, to pick a `port` for the other tools. Apps on an older package version omit `appName` / `platform` / `pid`. |
| `get_riverpod_logs` | Returns buffered provider lifecycle events (`provider_added`, `provider_updated`, `provider_failed`, `provider_disposed`). Not a general app log — Riverpod state changes only. **Responses are compact by default** (slim events with summarized values), which is typically ~4× smaller than the raw payload; pass `view: "summary"` for a per-provider overview (counts by kind, `status` — `active`, `failed` or `disposed` after the provider's last logged event; a disposed provider's `lastValue` is what it held before — and each provider's latest value, no per-event stream) or `view: "full"` for the complete raw events (full nested value trees, stack traces, static-dependency metadata) when you need a value the compact form summarized. Filter with `limit` (most recent N), `provider` (exact name or `instanceId`), `type` (one kind: `added`, `updated`, `failed` or `disposed`, as compact output shows it, or the same with a `provider_` prefix — e.g. `failed` for errors only; any other value returns an error listing these), `since`/`until` (a timestamp window in epoch ms — narrows to a recent window without clearing the buffer), and `sinceSeq` (only events with a higher `seq` — pass the highest `seq` you already saw to fetch just what is new; if events in between were evicted, cleared, or cut off by `limit` — which keeps the most recent — a `Note:` text block is appended saying how many were lost); the buffer holds up to 1000 events. Timestamps (`ts`, `since`, `until`) are epoch ms on the app's clock; a note after the events gives that clock's current time (`Now:`) and how long ago the oldest and newest events were, so the AI does not have to guess the time or trust its own clock (an app older than this version does not send its clock, and gets no note). Every event carries a monotonic `seq`, and `provider_updated` events may carry `triggeredBy` — the dependency update(s) that likely caused the recomputation (inferred from the static graph + temporal proximity) — so update cascades ("why did this provider rebuild?") can be traced. A family dependency matches any of its instances and `triggeredBy` names the one that changed, which may not be the one the provider watches. A `provider_disposed` event with `stateReset: true` means the provider only recomputed (a dependency changed, or it was invalidated / refreshed) and is still alive; without it the provider was really removed. An async provider's error is logged as a `provider_updated` to the `AsyncError` followed by a `provider_failed`; in the compact view the failed event carries `sameFailureAs`, the `seq` of that update, so the two read as one failure. |
| `get_provider_state` | Returns the **current** state of live providers (one entry per provider: name, a stable `instanceId`, status `active`/`failed`, latest value, error details when failed, last-update timestamp, and in the compact view `ago`, how long before now that was, e.g. `12s`) — use this instead of `get_riverpod_logs` when you want current values rather than history. **Compact by default**; pass `view: "full"` for the complete snapshot (includes `providerId` and the static dependency list). When `nameIsUnique` is `false` the name is shared by several providers, so use the `instanceId` to target a specific one. Disposed providers are not listed: filtering by one returns `[]` with a `Note:` that points to its history in `get_riverpod_logs`. Optional `provider` parameter matches a name or an exact `instanceId`. |
| `get_dependency_graph` | Returns the provider dependency graph: nodes (providers with runtime status `active`/`failed`/`unknown`) and directed edges from dependent to dependency with the dependency kind (`watch`/`read`/`listen`). Nodes are definitions: a family is one node, with `instances` counting its live instances, and focusing `fam(1)` focuses `fam`. Edges come from static analysis, so the app must have loaded `riverpod_dependencies.json` (see [Getting started](README.md#getting-started)). When edges may be missing, `edgesNote` says why: no data loaded, or data out of date. The MCP server checks the latter itself against the code in the directory it was started in: it reports `lib/riverpod_dependencies.json` that no longer matches the code's providers and dependencies (code that only moved does not count), or an app still running with an older file than the one on disk. Both notes are hedged on the app being built from that directory. **Compact by default** (topology only); pass `view: "full"` for each edge's source location (file/line/column) and per-node metadata. Optional `provider` parameter restricts the result to that provider's transitive dependencies and dependents. |
| `get_provider_stats` | Returns aggregated activity/health stats per provider instance (providers sharing a name, such as one overridden in a child scope, are separate entries with an `instanceId`; the `provider` filter takes a name or an `instanceId`): update count and rate, async load duration (min/avg/max of observed `loading`→`data`/`error` transitions), dispose→re-create churn count, and `highFrequency`/`slowLoading` warning flags. **Compact by default**, ordered most-interesting-first (flagged, then by rate) and without the 30s sparkline buckets; pass `view: "full"` for the raw stats including `updateBuckets`. Use this to answer "which provider is rebuilding excessively?" or "is anything loading unusually slowly?" without analyzing the full event log yourself. Optional `provider` parameter to fetch a single provider. |
| `invalidate_provider` | **Mutates app state**: invalidates a provider (by name or by exact `instanceId`), forcing it to recompute (state resets to what `build()` produces). Pass `refresh: true` to re-read it immediately instead of waiting for the next read/listener. The provider must have been observed by the app at least once; it can be invalidated repeatedly, and `refresh` recreates it even if it was since disposed. If several providers share the same name the call is rejected with `ambiguous: true` and the candidate `instanceId`s — pass the exact one. Useful for reproducing flows (`clear_riverpod_logs` → `invalidate_provider` → `get_riverpod_logs`) or testing how the UI reacts to a state reset. |
| `set_provider_value` | **Mutates app state**: sets a provider (by name or exact `instanceId`) to a specific primitive `value` (number, boolean, string, or null) — unlike `invalidate_provider`, which only resets it to what `build()` produces. Only providers with a writable notifier and primitive state are supported (e.g. `StateProvider`, `NotifierProvider`); plain/`Future`/`Stream` providers, or providers whose state is an object or `AsyncValue`, are rejected with `supported: false` and a reason. If several providers share the name the call is rejected with the candidate `instanceId`s. Use it to force an edge-case state and observe how the UI reacts. |
| `clear_riverpod_logs` | Clears the event buffer (the `get_provider_state` snapshot is unaffected — clearing history does not change current state). |

## Requirements & limitations

- The HTTP server only starts in debug mode (`kDebugMode == true`) and only on native platforms (Android, iOS, macOS, Linux, Windows). Web is not supported.
- It answers only local, non-browser clients: requests with an `Origin` header or a `Host` other than `localhost` / `127.0.0.1` / `[::1]` get `403` (see [TROUBLESHOOTING.md](TROUBLESHOOTING.md#direct-requests-to-the-app-return-403)).
- Each debug app binds the first free port in the range `8788`–`8797`, so two apps can run at once; the MCP server discovers them by probing the range (see `list_riverpod_apps`). Manual `adb forward` / `iproxy` for real devices should forward the app's port: 8788, or, when that was busy, the one the app prints in the `flutter run` console.
- The machine running this MCP server must be able to reach `localhost:8788` (or the next free port) where the Flutter app is running. This holds for:
  - Desktop apps (macOS/Linux/Windows) running on the same machine
  - iOS Simulator (shares the host's network)
- It does **not** work out of the box for:
  - Real devices (iOS/Android) — the device has its own network namespace; you'd need manual port forwarding (e.g. `iproxy` for iOS, `adb forward tcp:8788 tcp:8788` for Android)
  - Android Emulator — same reason, needs `adb forward tcp:8788 tcp:8788`
- The first `dart run riverpod_devtools:riverpod_devtools_mcp` launch compiles the server (~10–20s); later launches are fast. If your AI tool times out once right after setup, retry.
- Values are size-limited where the app records them, so even `view: "full"` never returns more than: 10 levels of nesting, the first 100 items of each list / map / set, and 4000 characters of each string (including `toJson()` output and `toString()` text). A trimmed value carries `lossy: true`; a cut collection reports its real size in `totalItems`, or, inside `toJson()` output, ends with `"… N more items"` (lists) or a `"…": "N more entries"` key (maps). String values are reported verbatim, and `asyncState` appears only on Riverpod `AsyncValue`s. A data or error state that is being refreshed (it keeps its previous value while it reloads) also carries `isLoading: true`.
- In the compact views (the default), numbers and booleans are JSON numbers and booleans (`4`, `true`), so they are not confused with the strings `"4"` / `"true"`. A small list, set or map is JSON too (`[{"id": 1, "done": false}]`), in the same shape as a single object; one too long for that is its `toString()` text, or a count such as `List<Todo>(40 items)`. An `AsyncValue` is one flat object: `{"asyncState": "data", "value": 23}`, `{"asyncState": "loading"}`, or `{"asyncState": "error", "error": "Bad state: boom"}` (no stack trace; `view: "full"` has it), plus `isLoading: true` while a data or error state refreshes.
- Every read tool except `get_dependency_graph` keeps its result to about 40,000 characters (roughly 10k tokens), in every view, so a large app does not overflow the AI client's tool-result limit (Claude Code's is 25k tokens by default). When something is left out, a `Note:` text block says how many entries, which ones (families grouped, e.g. `itemProvider ×2950`), and how to read them:
  - `get_riverpod_logs` keeps the newest events (`summary`: the providers with the most events); call again with the `until` the note names, or narrow with `provider` / `type`.
  - `get_provider_state` keeps failed providers first, then the most recently updated, listed in name order; pass `provider` to read one.
  - `get_provider_stats` keeps its most interesting entries (the compact order); pass `provider` to read one.
- A request the app does not answer within 10 seconds ends with an error instead of waiting forever — usually the app is paused in the debugger (see [TROUBLESHOOTING.md](TROUBLESHOOTING.md#ai-tool-says-the-app-did-not-answer-or-is-probably-paused)).

### Unknown provider names

When `get_riverpod_logs`, `get_provider_state` or `get_provider_stats` is filtered by a `provider` that the app has never observed (a typo, or a provider that was never created), the result is still empty, and a `Note:` text block says so and suggests similar names (e.g. `countProvider` → `counterProvider`). Without the note, an empty result means the provider exists but nothing matched the other filters.

## Security

The HTTP server is for local debugging. Know what it exposes before you use it:

- **Who can reach it.** It listens on loopback (`127.0.0.1`) only, in debug builds only, and refuses requests from web pages (an `Origin` header) and DNS rebinding (a non-loopback `Host`). It has **no password**: any other process on the same machine can read every provider value and, unless you opt out, invalidate or set providers. On Android that includes **other apps on the same device or emulator**, because apps share the device's loopback.
- **What reaches the AI.** Every value the AI reads is sent to your AI provider like the rest of the conversation. Provider values can also carry text written by users or servers; the MCP server tells the AI to treat it as data, but review mutating tool calls before you approve them.

Limit it with the observer's options:

```dart
RiverpodDevToolsObserver(
  // readWrite (default) | readOnly: reads only, no invalidate/set/clear |
  // disabled: open no port at all (DevTools keeps working).
  mcpAccess: McpAccess.readOnly,
  // Replace secrets before they are recorded, for DevTools and MCP alike.
  redactValue: (provider, value) =>
      provider == 'authTokenProvider' ? '<redacted>' : value,
)
```

`redactValue` gets the provider's name (a family's name for its instances) and, for async providers, the data inside the `AsyncValue`, so loading / error states still show. Give secret providers a `name:`: unnamed ones are known only by their type. If the redactor throws, `<redaction failed>` is recorded instead of the value. Provider names, family arguments (`userProvider('<token>')`) and error messages are recorded as they are, so keep secrets out of them.

Pick the option for what you need to prevent. `readOnly` stops changes, not reads: it hides nothing.

| To prevent | Use |
|---|---|
| Other processes or apps changing provider state | `McpAccess.readOnly` |
| Secrets being read, or sent to your AI provider | `redactValue` |
| Opening a port at all | `McpAccess.disabled` |

In a team, the observer is shared code, so its default applies to everyone's debug builds. To open the port only for developers who use MCP, set the access from a `--dart-define`:

```dart
RiverpodDevToolsObserver(
  mcpAccess: const bool.fromEnvironment('RIVERPOD_MCP')
      ? McpAccess.readWrite // or McpAccess.readOnly
      : McpAccess.disabled,
)
```

Then `flutter run --dart-define=RIVERPOD_MCP=true` turns MCP on for that run only. Everyone else opens no port, and DevTools keeps working for all.

Report vulnerabilities as described in [SECURITY.md](https://github.com/yutsuki3/riverpod_devtools/blob/main/SECURITY.md).

## Troubleshooting

See the [MCP Issues section of TROUBLESHOOTING.md](TROUBLESHOOTING.md#mcp-issues).
