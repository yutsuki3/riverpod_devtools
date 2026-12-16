## Unreleased

- **Docs.** The troubleshooting guide says what the analyzer and
  `loadFromAsset()` now report when the dependency graph is not set up, and
  that an unnamed provider only loses its own dependencies. MCP.md points
  to the README's Getting started for the dependency JSON, not to the MCP
  setup steps.
- **Docs.** MCP.md's Security section says which option prevents what
  (`readOnly` stops changes, not reads) and how a team can open the port
  only for developers who opt in with `--dart-define`.

## 1.8.0

- **Loading the dependency graph's data is one line.**
  `await RiverpodDevToolsRegistry.instance.loadFromAsset();` in `main()`
  replaces the `rootBundle.loadString` / `loadFromJson` / `try`-`catch`
  block the setup asked for. It initializes the Flutter binding itself,
  never throws, and does nothing in release builds. When
  `lib/riverpod_dependencies.json` is not in the app's assets, it prints
  how to fix that, and the MCP dependency graph's `edgesNote` says so
  instead of a generic hint. `loadFromJson` works as before, and the
  README, the examples and the DevTools setup instructions now show the
  one line.
- **The analyzer lists what the dependency graph still needs.**
  `dart run riverpod_devtools:analyze` (and `--watch`, which now prints its
  first result) ends with the setup steps it finds missing: the
  `flutter: assets:` entry in pubspec.yaml and a `loadFromAsset()` /
  `loadFromJson()` call. It also lists the hand-written providers that pass
  no `name:`, or another name than their variable, with the `name:` to add:
  at runtime Riverpod knows a provider only by that name, so DevTools and
  MCP showed them as "Provider Name Mismatch". `@riverpod` providers and a
  `name:` that is not a string literal are not reported.
- **The MCP dependency graph says when its data is out of date.**
  `get_dependency_graph` compares `lib/riverpod_dependencies.json` with the
  code in the directory the MCP server was started in, using the analyzer's
  own (syntax-only) parse, and its `edgesNote` says when the file no longer
  matches the code's providers and dependencies, so `edges` and
  `triggeredBy` may be wrong, and when the app is still running with an
  older file than the one on disk. Code that only moved is not reported,
  and the check is cached until a file changes.
- **Docs: enabling the extension.** The README and the troubleshooting
  guide say that DevTools may ask to enable the extension, and the guide
  gives the right minimum Flutter version (3.32, not 3.0).

## 1.7.0

- **The analyzer supports pub workspaces (#215).** Run in a workspace
  member, `dart run riverpod_devtools:analyze` now also reads the `lib/` of
  the workspace packages that member depends on (through `dependencies:`,
  directly or through each other), so providers declared there and the
  dependencies between them are in the one `riverpod_dependencies.json`.
  Workspace packages it does not depend on are left out. Their locations
  are relative to the member (`../core/lib/...`), `--watch` watches them
  too, and the riverpod_generator version that decides `@riverpod` names
  is read from the workspace root's `pubspec.lock`. Outside a workspace
  nothing changes.

## 1.6.0

- **MCP values keep their type and lose the nesting.** In the compact views
  (the default), numbers and booleans are now JSON numbers and booleans
  (`4`, `true`) instead of strings (`"4"`, `"true"`), so an AI can tell them
  from string values. A small list, set or map is JSON as well, so a list
  of `Todo`s reads `[{"id": 1, "done": false}, …]` like a single `Todo`
  does, not `"[Todo(id: 1, done: false), …]"`. An `AsyncValue` is one flat
  object: `{"asyncState": "data", "value": 23}` instead of
  `{"asyncState": "data", "value": {"value": 23}}`, `{"asyncState": "loading"}`
  without an empty `value`, and `{"asyncState": "error", "error": "…"}`
  without the stack trace (`view: "full"` still has it). The DevTools UI and
  `view: "full"` are unchanged.
- **MCP results say how long ago things happened.** `get_provider_state`
  entries carry `ago` (e.g. `"ago": "12s"`) next to `lastUpdated`, and
  `get_riverpod_logs` adds a note with the app's current time and how long
  ago the oldest and newest events were. Times are measured on the app's
  clock (sent as an `x-riverpod-now` header), so a device whose clock
  differs from the computer's is still right. `ts` and `lastUpdated` stay
  epoch ms, which `since` / `until` take.
- **MCP logs no longer make one failure look like two, or a disposed
  provider look alive.** An async provider's error is logged as an update
  to `AsyncError` and then a failed event; in the compact view the failed
  event now carries `sameFailureAs` (the `seq` of that update). The
  `summary` view gives each provider a `status` (`active`, `failed` or
  `disposed`, from its last event), so a disposed provider's `lastValue`
  reads as what it held before, not its current value.
- **Easier MCP setup and clearer command errors.** The README opens
  the MCP section with a three-step quick start, and notes that the
  dependency JSON is only needed for the graph. When port 8788 is busy,
  the app now prints the port it uses (and the `adb forward` / `iproxy`
  command for it) in the `flutter run` console; before, that went only to
  the DevTools log. `invalidate_provider` / `set_provider_value` on an
  unknown name now say the app has not created it (or its scope is gone)
  and suggest close names, and `set_provider_value` on an object state points to
  `invalidate_provider`. `list_riverpod_apps` finding no app now lists
  what to check, like the other tools do, and `get_provider_state`
  filtered to a disposed provider says where its history is instead of
  returning a bare `[]`. The example app's providers are all named after
  their variables, as the README asks.
- **Fix: Copy for AI and the copy buttons copy again in DevTools.** The
  extension runs in an iframe that may not write to the clipboard, so a
  click copied nothing and said nothing. Copies now go through DevTools
  (which also works in an IDE's embedded DevTools), and a copy that fails
  is no longer shown as copied.
- **Fix: an `AsyncValue` error message is no longer cut at its first
  comma.** `AsyncError(StateError('a, b'))` showed as `Bad state: a` in
  DevTools and to the AI. Its fields are now read from the object instead
  of parsed from its `toString()`, which also keeps a `String` value that
  looks like a number (`AsyncData('42')`) a string.

## 1.5.1

- **Fix: pub.dev score back to 160.** The State Inspector screenshot's
  description was over pub.dev's 160-character limit, which cost 10 pub
  points. It is shorter now, and a test keeps both descriptions under the
  limit. No code changes.

## 1.5.0

- **MCP results fit an AI client's limit, however large the app.**
  `get_riverpod_logs`, `get_provider_state` and `get_provider_stats` now keep
  their result to about 40,000 characters in every view. An app with
  thousands of providers returned hundreds of thousands, more than Claude
  Code accepts (25k tokens by default). The most useful entries are kept
  (newest events; failed, then recently updated providers; the most
  interesting stats), and a `Note:` says how many were left out, which ones
  (families grouped, e.g. `itemProvider ×2950`) and how to read them.
- **Fix: an app with more than ~2,000 providers no longer loses track of live
  ones.** Past that count, a provider that was still alive got a new id on its
  next change: DevTools and `get_provider_state` showed it twice (one copy
  frozen at an old value), and commands by name (Invalidate, Refresh,
  `set_provider_value`) answered that it was unknown. Only disposed providers
  are forgotten now.
- **Fix (Riverpod 2.x): a provider nothing listens to stays listed when a
  dependency changes.** Riverpod keeps it until it is read again, but it was
  reported as disposed and dropped from DevTools and `get_provider_state`. It
  now shows as a state reset, like any other recompute.
- **DevTools shows a value, not how it was sent.** Current State and the
  event log listed the serializer's wrapper (`type`, `items`, `truncated`,
  `totalItems`, `lossy`) as if it were fields. Now the type and async state
  sit on one line (`List<int>`, `first 100 of 10,000`, `data · refreshing`)
  above the value itself. A collection shows its first 10 elements until
  "Show all", and sizes have thousands separators.
- **An AsyncValue shows what it holds.** The fields of its data, its error
  message, or nothing while it loads, instead of a `value:` row to expand or
  an empty `{}`. The event log reads the same way: `loading → {condition:
  sunny}` and `error: …` instead of `{} → {value: …}`.
- **The value diff compares the data.** `itemCount: 2 → 3` instead of the
  same change under a `value` level (two for an AsyncValue). A type change
  such as `AsyncLoading<User> → AsyncData<User>` gets a line of its own.
- **Copy for AI matches what DevTools shows.** The value is plain data with
  a `Type:` line (`AsyncLoading<User> (loading)`), so a loading value no
  longer reads as `{}`, and an error is its message rather than a garbled
  stack trace.
- **Fix: fields named `type`, `value` or `string` are shown as fields.** A
  nested `toJson()` map such as `{type: admin, name: Ann}` or `{value: 5,
  unit: kg}` was taken for the serializer's wrapper: its `type` became a type
  label and vanished when expanded, and the collapsed row read `5`.
- **A provider whose last build threw is marked Failed, not Active.** Its
  Current State no longer repeats the error text that the Error section
  right below already shows.
- **The Stats tab is folded into the inspector.** The detail panel has an
  Activity section for the selected provider: a sparkline and count of its
  updates, its async load times and how often it was re-created, with hot
  and slow values flagged. The list marks hot and slow providers with ⚡ / ⌛
  badges but does not re-sort by them, so a row still moves only when its
  provider fails, recovers or is disposed. The rate and sparkline now age
  every second, so a provider that goes quiet loses its hot flag within
  about 10 seconds instead of keeping it until the next event. Dependencies
  has a "Show in graph" link that opens the graph focused on the provider.
  MCP's `get_provider_stats` is unchanged.
- **The provider list puts failed providers first and disposed ones last.**
  A family moves up with its failed instance. Otherwise rows keep the order
  they appeared in, so they only move when a provider fails, recovers or is
  disposed.

## 1.4.1

- **Fix: the DevTools extension ships with all of its files again.** The
  published 1.4.0 package was missing the extension's fonts, asset manifests
  and icons.
- **Fix: DevTools shows the real size of a large collection.** The event log
  and the collapsed rows of the value tree counted only the elements that were
  sent, so a list of 10,000 items read as `[100 items]`. MCP output was
  already correct.

## 1.4.0

**Re-run `dart run riverpod_devtools:analyze` after upgrading.** It now finds
dependencies it missed before and reports provider names declared more than
once.

- **Breaking (dependency floor): `flutter_riverpod` / `riverpod` now need
  2.4.6 or later** (was 2.3.0). On 2.3.0–2.4.5 a failing async provider
  recorded no `provider_failed` event, so the declared minimum never fully
  worked. CI now also tests the minimum itself.
- **New: `RiverpodDevToolsObserver(mcpAccess: ...)`.** `McpAccess.readOnly`
  lets MCP tools read state but refuses `invalidate_provider`,
  `set_provider_value` and `clear_riverpod_logs`; `McpAccess.disabled` opens
  no local port at all. The
  default, `readWrite`, is unchanged. DevTools is not affected.
- **New: `RiverpodDevToolsObserver(redactValue: ...)`** replaces values before
  they are recorded (for DevTools and MCP alike), so secrets such as auth
  tokens never reach an AI tool. For async providers it gets the data inside
  the `AsyncValue`. A redactor that throws records `<redaction failed>`,
  never the value. Provider names, family arguments and error messages are
  not redacted.
- **New: `RiverpodDevToolsObserver(appName: ...)`.** `list_riverpod_apps`
  shows it, with each app's `platform` and `pid`, to tell apart several apps
  running at once.
- **Security: the debug HTTP server limits what a local client can do.** A
  `POST /commands` body over 64 KB is refused with 413, and idle connections
  close after 30 seconds.
- **Security: the MCP server connects to `127.0.0.1` instead of `localhost`**,
  the address the app listens on, so it cannot reach a different process
  listening on `::1`. Its instructions now tell the AI to treat provider
  values as data and to confirm mutating tools with the user.
- See the new **Security** section of MCP.md for what the server exposes.
- **Fix: `get_riverpod_logs` accepts the event kinds its output shows.**
  `type: "failed"` (or `added` / `updated` / `disposed`) used to return
  nothing, which read as "no failures"; it now matches like
  `provider_failed`. An unknown `type` is an error that lists the accepted
  values.
- **Fix: a refresh of an async provider shows as loading.** Reloading a
  provider that already has data (e.g. after `invalidate`) keeps the previous
  value with `asyncState: data`, so the reload looked settled and its time
  was not measured. Such values now carry `isLoading: true` (also in MCP
  output and after `redactValue`), DevTools marks them `(refreshing)`, and
  the reload counts as a load in the stats.
- **Fix: providers that share a name no longer show each other's
  dependencies.** Two providers declared with the same name (e.g. private
  `_filter` in two files) were both written to `riverpod_dependencies.json`,
  but loading kept only one, and the other provider showed its dependencies.
  Such a name is now reported as ambiguous instead: the analyzer warns with
  both file paths, DevTools shows **Ambiguous Provider Name**, events carry
  `dependenciesSource: "ambiguous"` with the files in
  `dependenciesAmbiguousIn`, and `get_dependency_graph` names it in
  `edgesNote`. See TROUBLESHOOTING.md.
- **Fix: loading `riverpod_dependencies.json` is all-or-nothing.** One
  invalid entry used to keep the entries before it and drop the rest; now a
  file that fails to parse changes nothing (and `get_dependency_graph`'s
  `edgesNote` no longer claims `edges` is empty when earlier data remains).
  A successful reload replaces what the previous file provided instead of
  merging with it; providers registered in code are kept.
- **Fix: re-running the analyzer without source changes leaves
  `riverpod_dependencies.json` untouched**, instead of rewriting it with a
  new `generatedAt` (a diff with no content change, especially with
  `--watch`).
- **Fix: an observer only opens its MCP port once it sees a provider.** An
  observer created in a `build` method (a new, never-attached one on every
  rebuild) used to take one of the ten ports each time, until no port was
  left.
- **Fix: filtering by a provider name that the app has never observed
  says so.** `get_riverpod_logs`, `get_provider_state` and
  `get_provider_stats` add a note with similar names (e.g. `countProvider` →
  `counterProvider`) instead of an empty result with no hint.
- **Fix: a failure is recorded even when the error's `toString()` throws.**
  The event used to be lost and the observer raised a second error; its
  message is now `<toString() threw …>`.
- **Fix: the analyzer sees dependencies inside notifier classes.** A provider
  such as `NotifierProvider(MyNotifier.new)` was listed with none. `ref` calls
  in the notifier, its superclasses and mixins now count, also from other files.
- **Fix: the analyzer lists providers declared as `static` fields.** One is
  known by its `name:`, else its field name, or `ClassName.field` when several
  would share it.
- **Fix: only Riverpod constructors are listed as providers.** Any initializer
  containing the text "Provider" (`DataProviderClient()`) was listed. Providers
  built by your own factory functions are no longer listed either.
- **Fix: a provider overridden in a child scope is its own instance.** The
  parent's and the child's state shared one `instanceId`, so
  `get_provider_state` showed only the last value and disposing the child
  removed the parent too. Ids are now per container and provider, and never
  repeat across observers. A command by name picks the only live instance, so a
  discarded child scope no longer makes it ambiguous.
- **Fix: providers sharing a name are no longer mixed.** DevTools lists them as
  `name`, `name #2`, each with its own value, events, stats and commands.
  `get_provider_stats` and the log summary count them separately, adding
  `instanceId`, and the `provider` filter also takes an `instanceId`.
- **Fix: a re-created `autoDispose` family instance keeps its `instanceId`**
  instead of getting a new one each time, and two observers of one container
  agree on ids, so a command by name no longer reads as ambiguous.
- **Fix: families work in the dependency graph.** A family was shown as a
  `fam` node with the edges plus one disconnected `fam(1)` node per instance,
  and its updates never appeared in `triggeredBy`. `get_dependency_graph` and
  the Graph view now have one node per family, with the number of instances
  (`instances`, `fam ×2`); focusing `fam(1)` focuses `fam`. `triggeredBy`
  names the instance that changed. For a family this is a weaker guess, since
  static analysis cannot know which instance a dependent watches.

## 1.3.1

- **Fix: reading logs over MCP no longer stalls an app with large state.**
  `get_riverpod_logs` made the app encode its whole event buffer on the UI
  thread, whatever the view (27 MB and a visible stall in an app updating a
  100-item list). The app now does the `compact` / `summary` reshaping itself,
  so those send only what is shown and still cover every event. `view: "full"`
  returns the newest events that fit in about 4 MB; a note says how many older
  ones were left out and which `until` reads them. `GET /logs` takes the same
  `view` parameter and is capped the same way when called directly.

## 1.3.0

- **Fix: DevTools shows what already exists when it opens late, and starts
  over on hot restart.** The extension only saw events sent after it
  subscribed, so opening DevTools after the app started showed an empty list
  until something changed, and after a hot restart providers of the previous
  run stayed listed as active. The observer now registers an
  `ext.riverpod_devtools.snapshot` service extension (debug mode); on connect
  the extension loads the current providers and the buffered events from it,
  then continues with live events, skipping any it already has. When a hot
  restart replaces the main isolate, the inspector is cleared and reloaded. It
  also subscribes again after a reconnect. With several observers (e.g. a
  separate `ProviderContainer`), the snapshot merges all of them. Current
  values are always loaded; past events are loaded newest first up to about
  4 MB, so an app with large state does not stall when DevTools connects. The
  event log then says how many older events were left out; hot restart to
  record from the start. MCP log tools are not affected.
- **Fix: DevTools Invalidate / Refresh work with several observers.** Commands
  reached only the observer created last, so the providers of any other
  container reported "unknown". They now go to the observer where the provider
  is live; a name live in more than one container is refused as ambiguous.

## 1.2.1

- **Fix: the analyzer names `@riverpod` providers the way riverpod_generator
  does.** riverpod_generator 3.0+ strips a trailing `Notifier`
  (`CounterNotifier` -> `counterProvider`), but the analyzer recorded
  `counterNotifierProvider`, so those providers showed "Provider Name Mismatch"
  and had no dependency data. The analyzer now reads the generator version from
  `pubspec.lock` and its naming options (`provider_name_prefix` / `_suffix`,
  the family variants, `provider_name_strip_pattern`) from `build.yaml`, and
  honors `@Riverpod(name: ...)`. Re-run `dart run riverpod_devtools:analyze`.
- **Fix: the analyzer records the right provider for `.notifier`, `.future`
  and family calls.** `ref.watch(counterProvider.notifier)` was recorded as a
  dependency on `notifier`, `userProvider.future` as `future`, and a family call
  such as `ref.watch(userFamily(1))` was not recorded at all. They now resolve to
  `counterProvider`, `userProvider` and `userFamily` (import prefixes and
  `.select(...)` still work). Re-run `dart run riverpod_devtools:analyze`.
- **Fix: provider values are shown as they are.** A `String` value that looked
  like `Name(key: value)` was parsed into structure and lost the rest of its
  text (`'Error (code: 42)'` became `{code: 42}`), and a string or class whose
  text started with `AsyncLoading` / `AsyncData` / `AsyncError` was reported
  with an `asyncState`, which also skewed load-time stats. Strings are now kept
  verbatim, `asyncState` is set only for real `AsyncValue`s, and a parse that
  drops text is flagged `lossy`. A `toString()` that throws no longer breaks
  the event: it is recorded with a placeholder.
- **Fix: values with `toJson()` are size-limited like other values.** Models
  from `freezed` / `json_serializable` were serialized in full on every update,
  so one large list could add hundreds of KB per event. Their `toJson()` output
  now keeps the first 100 items of each list or map and 4000 characters of each
  string, ends a cut collection with a marker such as `"… 99900 more items"`,
  and is flagged `lossy`. A huge plain collection is no longer converted to one
  long string just to be cut.
- **Fix: MCP tool calls no longer hang when the app does not answer.** Only
  opening the connection had a time limit, so a call to an app that accepted
  the connection but never replied (typically one paused at a breakpoint) could
  wait forever. A whole request, body included, now ends after 10 seconds with
  an `isError` result that says the app is probably paused in the debugger, and
  for `invalidate_provider` / `set_provider_value` that the command may still
  be applied once it resumes. App discovery is bounded the same way, and when
  no app answers but a port accepted the connection, the tools say that the
  app is probably paused instead of "no app found".
- **DevTools: the event log tells a recompute from a removal.** A disposal that
  only reset the provider's state (a dependency changed, or Invalidate /
  Refresh) was listed as `DISPOSED` like a real removal. It now reads `RESET`,
  "state reset — still alive". The "Provider Name Mismatch" hint also says to
  give hand-written providers a `name:`.
- **Docs: hand-written providers need `name:`.** Riverpod only knows a provider
  by its `name` at runtime, so an unnamed one shows up as its type and never
  matches the analyzer's data. Getting started now says so, and the
  TROUBLESHOOTING example that implied the variable name was enough is fixed.
  MCP.md and TROUBLESHOOTING also describe the value size limits (`lossy`,
  the `toJson()` markers) and the "did not answer / probably paused" errors,
  and TROUBLESHOOTING no longer claims that dependencies inside a hand-written
  `Notifier` class are detected (tracked in #141).

## 1.2.0

- **Security: the debug-mode HTTP server now refuses requests from web
  pages.** It is bound to loopback, but a page open in a browser on the same
  machine could still reach it: a `text/plain` POST could invalidate or set
  provider state, and DNS rebinding could read provider values and logs. Every
  request carrying an `Origin` header, or a `Host` other than `localhost`,
  `127.0.0.1` or `[::1]`, now gets `403`, and `POST /commands` requires
  `Content-Type: application/json`. The bundled MCP server, `curl`, and
  `adb forward` / `iproxy` setups are unaffected. Debug builds only; the server
  never starts in profile or release.
- **Fix: a provider that recomputes is no longer shown as disposed.** Riverpod
  reports a disposal both when a provider is removed and when it merely
  recomputes, and an equal result sends no update. DevTools then showed the live
  provider as "Disposed" with Invalidate / Refresh disabled (and "Copy for AI"
  said so), and `get_provider_state` could return `[]` for it. Such disposal
  events now carry `stateReset: true`, and both keep the provider active. On
  Riverpod 2.x these events are logged once the recompute has run. Limits:
  Riverpod 3.0-3.2 cannot report the difference, so there only Invalidate /
  Refresh commands are covered; on 2.x, invalidating a provider that nothing
  listens to still reads as disposed.
- **Example app:** its providers now declare `name:`, so it shows readable names
  and its dependencies.
- **Fix: a `sinceSeq` poll cut short by `limit` now says so.** `limit` keeps
  the most recent events, so `sinceSeq` + `limit` returned only the newest
  ones and the older events in between were skipped with no warning — an AI
  that then advanced `sinceSeq` lost them for good. The app reports how many
  matching events `limit` left out in an `x-riverpod-omitted-by-limit`
  response header, and `get_riverpod_logs` adds a `Note:` text block for it
  (the event list itself is unchanged).
- **DevTools: tooltips on the two icon-only buttons.** The search-clear (✕)
  button and the diff dialog's close button had no label for hover or screen
  readers; they now read "Clear search" and "Close".
- **DevTools: keyboard navigation in the provider list.** The list was
  mouse-only. With the list or search field focused: `↑`/`↓` move the
  selection (skipping family headers and collapsed instances, scrolling the
  row into view, works on the filtered list and from inside the search
  field), `/` jumps to the search field, and `Esc` clears the search first and
  then the selection. A mouse click on a row keeps keyboard focus on the list,
  and the footer hint lists the keys.
- **DevTools: "Copy for AI" button in the provider detail panel.** Pasting a
  provider's situation into an AI chat meant copying the value, error,
  dependencies and recent events one by one. The button next to the provider
  name copies them as one short Markdown brief: status, current value
  (unwrapped to plain JSON and cut at 1500 chars, flagged when truncated),
  the error with the top of its stack trace, what it depends on / is used by
  (or why that data is unavailable), and the latest 5 events with their
  `seq` and trigger. The brief is built when you click, so it reflects the
  live state. When dependency data is unavailable, including because
  `riverpod_dependencies.json` failed to load, it says how to fix it.
- **MCP: `get_riverpod_logs` can poll incrementally with `sinceSeq`, and
  reports lost events.** Events already carry a monotonic `seq`, but the only
  time filter was epoch-ms `since`, so following a running app meant
  re-reading (and re-paying tokens for) overlapping windows. `sinceSeq`
  returns only events with a higher `seq`. Because the buffer is capped at
  1000 events (and `clear_riverpod_logs` empties it), a poll can silently
  miss events; when the events between `sinceSeq` and the oldest buffered one
  are gone, the result now carries an extra `Note:` text block with the count.
  The event list itself is still a plain JSON array, and the app reports the
  oldest buffered `seq` in an `x-riverpod-oldest-seq` response header, so
  existing consumers are unaffected.
- **MCP: clearer "app not found" errors and setup docs for more AI tools.**
  The "no app found" / "cannot connect" tool errors now also say that an
  Android emulator/device or a real iOS device needs its port forwarded
  (`adb forward` / `iproxy`) — a setup that leaves a running app invisible to
  the MCP server — instead of only listing the debug-mode, dependency and
  observer checks. `MCP.md` gains setup snippets for Cursor,
  VS Code (Copilot), Codex CLI and Gemini CLI (taken from each client's own
  docs), and a short snippet to paste into `CLAUDE.md` / `AGENTS.md` so an AI
  knows which tool to use when.
- **MCP: tools now declare annotations.** The five read tools
  (`list_riverpod_apps`, `get_riverpod_logs`, `get_provider_state`,
  `get_dependency_graph`, `get_provider_stats`) are marked `readOnlyHint`, so
  MCP clients can auto-approve them instead of prompting on every call. The
  tools that change the app or discard history (`invalidate_provider`,
  `set_provider_value`, `clear_riverpod_logs`) are marked non-read-only,
  destructive and idempotent. All are `openWorldHint: false` (they only talk
  to the local app). Annotations are advisory hints; behavior is unchanged.
- **Fix: MCP tools now report failures as errors.** The MCP server relayed
  every app response as a successful tool result, so an AI could not tell a
  failed call from a good one: invalid `limit`/`since`/`until` (HTTP 400) and
  commands answered with `status: "error"` (unknown or ambiguous provider,
  unsupported `set`, ...) all came back with `isError: false`. Both HTTP
  4xx/5xx and `status: "error"` bodies now set `isError: true`; the body is
  passed through unchanged, so the cause and any `ambiguous` candidate
  `instanceId`s still reach the caller. The app's HTTP responses are unchanged.
- **Fix: `dart run riverpod_devtools:analyze` writes project-relative file
  paths.** `riverpod_dependencies.json` recorded every `location.file` as an
  absolute path of the machine that ran the analyzer, so the generated file
  (which lives in `lib/` and is typically committed) churned in git on every
  machine and checkout location. Locations are now relative to the project
  root (e.g. `lib/pages/home.dart`) with `/` separators on every platform,
  making the output reproducible. Only the recorded paths change — provider
  and dependency extraction is untouched. Re-run
  `dart run riverpod_devtools:analyze` once to migrate an existing file.
- **pub.dev: the library no longer blocks Web / WASM analysis.** The observer
  imported `package:flutter_riverpod`, which pulls in `flutter_test` →
  `dart:io` and made pana mark the package as not WASM-compatible. It now
  imports `package:riverpod/riverpod.dart`, so `riverpod` is a new direct
  dependency (same `>=2.3.0 <4.0.0` range; no change to your code). Also fixed
  an unescaped `<primitive>` in a doc comment.

## 1.1.2

- **Perf: `dart run riverpod_devtools:analyze` is dramatically faster on
  large projects.** The CLI resolved every file semantically
  (`AnalysisContextCollection` + `getResolvedUnit`), which re-resolves each
  file's transitive imports — near "files × whole program" work, taking
  minutes on provider-heavy apps. But the extraction is purely syntactic
  (provider patterns, `ref.watch/read/listen` by name, `@riverpod` by
  annotation name) and never used the resolution, so the analyzer now does a
  plain syntax-only parse per file (`parseFile`). Cost is proportional to
  source size only — typically minutes → well under a second — and the
  generated `riverpod_dependencies.json` is identical. `--watch` re-analysis
  gets the same speedup. A file that fails to read/parse now skips only
  itself (matching the previous per-file behavior), and the pipeline no
  longer needs a resolvable SDK, which also made `analyze()` end-to-end
  testable.
- **Fix: `dart run riverpod_devtools:analyze` no longer fails to compile on
  `analyzer` 14+.** `ArgumentList.arguments`'s element type changed from
  `NodeList<Expression>` to `NodeList<Argument>` (a new sealed interface
  implemented by both `Expression` and the new `NamedArgument`; the old
  `NamedExpression` was removed) — a genuine breaking type change that can't
  be bridged with a single static type, since `Argument`/`NamedArgument`
  don't exist pre-14 and `NamedExpression` doesn't exist on 14+. The
  `ref.watch`/`read`/`listen` argument extractor now resolves the argument's
  expression dynamically instead of relying on either shape, restoring
  compatibility across the package's full declared `analyzer: >=6.0.0
  <15.0.0` range instead of breaking on whichever version `pub get`
  resolves.

## 1.1.1

- **Fix: non-finite numbers no longer crash the observer.** A provider value
  containing `double.infinity`, `double.negativeInfinity`, or `double.nan`
  could throw an uncaught `Converting object to an encodable object failed:
  Infinity` from `developer.postEvent`, because those are valid `num`s that
  Dart's `json.encode` (with no `toEncodable` fallback) rejects. Both routes
  that let a non-finite number reach the payload are now sealed: the
  `toJson()` sanitizer (`_jsonSafe`) rewrites non-finite doubles to their
  string form (`"Infinity"`/`"-Infinity"`/`"NaN"`), and the `toString()`
  parser no longer turns `num.tryParse('Infinity')` into a live non-finite
  double (it keeps the original string). Finite numbers are unaffected.
- **Fix: `dart run riverpod_devtools:analyze` now detects `@riverpod`
  code-generated providers.** The analyzer previously only recognized
  hand-written `final xProvider = SomeProvider(...)` top-level declarations.
  Apps using `riverpod_generator` (`@riverpod` functions/classes) got zero
  matching static metadata for those providers — even though
  `riverpod_dependencies.json` loaded successfully, every runtime event for
  them reported `dependenciesSource: 'name_mismatch'`, since the generated
  provider variable (in the excluded `.g.dart` file) never appeared in the
  analyzer's output. `@riverpod`/`@Riverpod(...)`-annotated functions and
  classes are now recognized in the *source* file, and named using
  `riverpod_generator`'s own convention (`<lowerCamelCase(name)>Provider`),
  so their static dependencies attach correctly at runtime.
- **Docs: MCP setup for monorepo / subdirectory / FVM Flutter apps.** `MCP.md`
  now documents the shell-wrapper `.mcp.json` config needed when the Flutter
  package (the one depending on `riverpod_devtools`) lives below the
  directory `.mcp.json` is read from — a common monorepo layout — including
  an FVM example (`fvm dart run ...`).
- **Docs: MCP connection diagnostics.** `TROUBLESHOOTING.md`'s MCP Issues
  section now leads with a quick diagnostic checklist (debug mode, observer
  registered, `curl .../ping` health check with the expected response shape,
  running from the right package directory, MCP client restarted after
  `.mcp.json` changes) so a broken setup can be isolated to app-side vs.
  MCP-client-side without guesswork. `MCP.md` now calls out that most MCP
  clients only read `.mcp.json` at startup, so tools added mid-session need a
  client restart/reload.

## 1.1.0

Reliability and lightness release: bounded serialization cost for large state,
faster MCP tool calls, a snappier extension under event bursts, and setup
failures that explain themselves instead of degrading silently.

- **Serialization is now bounded at the source.** `serializeValue` previously
  capped only recursion depth; a provider holding a huge `List`/`Map`/`Set`
  (or an object with a very long `toString()`) was fully re-serialized on
  every update, on both the DevTools and MCP paths. Collections now serialize
  only their first 100 elements — flagged with `truncated: true` and the true
  `totalItems` — and the stored string form is capped at 4000 chars. Anything
  trimmed carries the existing `lossy: true` marker, and MCP compact summaries
  report the true (pre-cap) collection size. Large-state apps can keep the
  observer enabled without paying an unbounded per-event cost.
- **Dependency-JSON load failures are now visible everywhere.** A broken
  `riverpod_dependencies.json` used to degrade silently to "no dependencies":
  - The registry retains the parse error (`RiverpodDevToolsRegistry.loadError`).
  - `get_dependency_graph` returns a dedicated `edgesNote` with the actual
    parse error (distinct from "never loaded" and "name mismatch").
  - Events carry `dependenciesSource: 'load_error'` plus the reason
    (`dependenciesLoadError`), and the DevTools extension's Dependencies
    section shows a "Dependency Data Failed to Load" panel with the error and
    the fix command — instead of the generic setup instructions.
  - The README / doc-comment setup snippet now logs the load failure reason
    instead of recommending an empty `catch (_) {}`.
- **MCP: app discovery is cached (~5s).** Tool calls that omit `port` no
  longer re-ping all 10 ports (1s timeout each) on every call; a failed
  request to a cached port invalidates the cache so a restarted app on a new
  port is re-discovered automatically. One `HttpClient` is used per scan
  instead of one per port. `list_riverpod_apps` always scans fresh.
- **MCP: `get_dependency_graph` explains an empty `edges`** — when no static
  dependency data is loaded (or none of the running providers match it by
  name), the response carries an `edgesNote` describing why `edges` is empty
  and how to fix it, instead of being indistinguishable from "no
  dependencies". The note survives the compact view.
- **MCP: the server reports its real version** in the initialize handshake
  (was hardcoded to `0.1.0`); `tool/release.sh` keeps it in sync.
- **Extension: smoother under event bursts.** The event list is rebuilt in a
  single pass per event (previously a full copy plus a head insert), and the
  per-provider stats recompute is throttled to at most once per 250ms with a
  trailing pass so the final state after a burst is never stale.
- **Reliability fixes:**
  - The `ext.riverpod_devtools.command` service extension is only marked
    registered after registration actually succeeds, so a transient failure
    no longer permanently disables DevTools Invalidate/Refresh for the rest
    of the isolate's life.
  - The `POST /commands` invalid-body error message no longer contains a
    truncated placeholder (`"value"?: }` → `"value"?: <primitive>}`), so an
    AI reading it can self-correct against valid JSON.
- **Examples build from a fresh clone** — the generated
  `riverpod_dependencies.json` is now committed for both example apps, so
  `flutter run` works immediately and the dependency-graph demo is live out
  of the box.
- **Docs**: TROUBLESHOOTING.md gained an MCP section covering the real
  failure modes (app not found / port forwarding, first-launch compile
  timeout, empty graph edges, `ambiguous: true`, `supported: false`,
  multi-app port selection); MCP.md links to it and notes the one-time
  ~10–20s first-launch compile of the MCP server.

## 1.0.0

First stable release. This milestone makes the bundled MCP server a first-class, token-efficient interface for AI coding tools — reading live provider state and driving it — and rounds out the DevTools extension with an interactive dependency graph and a per-provider performance/health dashboard. The public API (`RiverpodDevToolsObserver`, the analyzer CLI, the MCP server) is now considered stable and follows semantic versioning.

- Added the `set_provider_value` MCP tool: set a provider's state to a specific primitive value (int/double/bool/String/null) for providers with a writable notifier (`StateProvider`, `NotifierProvider`). Unsupported providers are rejected with `supported: false`.

- **MCP: flag lossy/approximate serialized values**: cyclic references and values truncated by the depth limit now carry `lossy: true` in both the raw and compact serialized forms, so an AI reading the value can tell it's a placeholder rather than an accurate reading.

- **MCP: token-efficient responses**:
    - `get_riverpod_logs` and `get_provider_state` now return a **compact** representation by default — slim events/entries with summarized values, dropping the repeated static-dependency metadata, `providerId`, and the verbose nested `{type, string, items/entries}` value trees that the GUI needs but an AI does not. In a realistic case the compact log payload is about a quarter the size of the raw one, so far more history fits in an AI's context per call.
    - New `view` parameter: `get_riverpod_logs` accepts `compact` (default), `summary` (per-provider counts by kind plus each provider's latest value — "what happened" without the full stream), and `full` (the complete raw events, for when you need a value the compact form summarized). `get_provider_state` accepts `compact` (default) and `full`.
    - `get_dependency_graph` and `get_provider_stats` are compact by default too: the graph returns just the topology (dropping per-edge file/line/column and node bookkeeping — `view: "full"` restores them), and stats drop the 30-bucket sparkline array and near-zero fields, ordered most-interesting-first (flagged providers, then by update rate) so "which provider is misbehaving?" is answered from the top (`view: "full"` returns the raw stats).
    - `get_riverpod_logs` gained `since`/`until` parameters (a timestamp window in epoch ms), so an AI can pull just a recent slice of the event history without clearing the buffer. The `GET /logs` endpoint accepts the same query parameters.
    - Tightened every tool/parameter description. Tool descriptions are sent to the AI on every session, so this is a fixed per-session saving — the total dropped by ~50% (~1,735 → ~860 tokens) with the shared context (compact-by-default, debug mode, auto port) moved into the server instructions instead of repeated on each tool.

- **MCP: robust provider identity**:
    - Every provider now gets a stable, session-unique `instanceId`, and each event / state snapshot carries it plus a `nameIsUnique` flag. Previously providers were tracked purely by display name, so two unnamed providers of the same type (both `Provider<int>`) or two providers sharing an explicit `name:` collided: one silently overwrote the other in the state snapshot and the command target map, so `get_provider_state` hid one of them and `invalidate_provider` could hit the wrong one. Distinct providers are now kept distinct and individually addressable.
    - `invalidate_provider` (and the `POST /commands` endpoint / DevTools command extension) accept either a provider name or an exact `instanceId`. When a name is shared by more than one provider the command is rejected with `ambiguous: true` and the list of candidate `instanceId`s, instead of silently acting on an arbitrary one. A successful command echoes back the resolved `provider` name and `instanceId`.
    - `GET /providers` keeps a separate entry per instance for same-named providers and can be filtered by `instanceId` as well as by name; the dependency-graph runtime status merges same-named instances with "active" winning over "failed".

- **Fixes**:
    - Value serialization no longer misreports a genuinely non-cyclic value as a `<Cyclic Reference>`. The recursion-depth guard ran after a value was added to the cycle-detection set but returned without removing it, so an object first reached past the depth limit stayed marked as "seen" and a later, shallower occurrence of the same object was wrongly flagged as a cycle. The depth check now runs before cycle tracking.
- **Invalidate / Refresh reliability**:
    - Fixed a spurious `Provider "…" is not alive` error when invalidating or refreshing the same provider a second time. Invalidate/refresh disposes the provider, and its rebuild is not always reported back before the next command, so tracking "what is live right now" made the second command think the still-in-use provider was gone. Commands now target the stable provider definition (kept across dispose, bounded to avoid unbounded growth), so a provider can be invalidated/refreshed repeatedly. `invalidate_provider` (MCP) gains the same robustness — a provider that has been observed stays targetable, and `refresh` recreates it even if it was since disposed.
    - Provider Details: a fast double-click no longer fires a second command while the first is still in flight (an in-flight guard, not just the disabled button state, now blocks it), and the command result — success or a long error — is shown on its own full-width line below the buttons (icon + up to two lines, full text on hover) instead of being clipped to an unreadable sliver. Switching to another provider clears the previous provider's result label.
    - Unified selection across the Inspector, Graph, and Stats views: the graph now derives its focus from the shared selection instead of a separate focus field, so selecting provider(s) in one view carries over to the others (including multi-selections). Ctrl/Cmd+Click multi-selects in the graph just like the provider list; a plain click still selects only that node (and re-clicking it deselects). Selecting a row in the Stats view jumps to the Inspector with just that provider selected, replacing any prior multi-selection.
    - The dependency-graph legend moved to the bottom-right corner so it no longer overlaps the provider nodes, which are laid out from the left edge.
    - Dependency graph: clicking the already-selected node now deselects it (clears selection and focus), matching the provider list where re-clicking the selected provider deselects it. Previously a re-click was a no-op.
    - Provider list clicks are reliable again: tiles now use a real tap gesture instead of a raw pointer listener, so the surrounding "tap empty area to deselect" handler no longer fires on every tile click. Previously a selection only survived if the click was released fast enough — slow clicks were silently undone.
    - Clearing the selection (empty-area tap or the Clear button) is now a single atomic state change instead of one rebuild per selected provider.
    - The dependency graph toolbar has a fixed height, so the "Show all" button appearing/disappearing no longer resizes the toolbar and shifts the canvas.
    - Panel-header action buttons ("Clear", "Show all") now sit flush against the panel's right edge — a `Flexible` title competing with a `Spacer` used to leave a dead gap after the actions at wide layouts.
    - The Provider Details status row (badge + Invalidate/Refresh) scales down gracefully at narrow panel widths instead of overflowing.
- **Infrastructure & UX** ([#57](https://github.com/yutsuki3/riverpod_devtools/issues/57)):
    - **MCP port auto-discovery**: the in-app HTTP server now binds the first free port in `8788`–`8797` instead of failing when `8788` is taken, so two debug apps can run at once. The MCP server discovers running apps by probing the range; a new `list_riverpod_apps` tool reports each app's port / provider count / event count, and every tool accepts an optional `port` to target a specific app (auto-selected when only one is running).
- **Performance diagnostics: update frequency, async load duration, churn** ([#56](https://github.com/yutsuki3/riverpod_devtools/issues/56)):
    - New "Stats" tab in the DevTools extension: a per-provider dashboard of update rate (with a 30s sparkline of recent update activity), total updates (with a comparative bar), async load duration (min/avg/max of observed `loading`→`data`/`error` transitions), and dispose→re-create churn count, aggregated from the event log. Rows that exceed a threshold are highlighted and sorted to the top by default (with a "needs attention" count in the header); a legend explains the thresholds. Click a column header to re-sort; click a row to jump to that provider in the Inspector view.
    - Providers exceeding a threshold (>10 updates/sec sustained, or a load over 2s) get a warning badge in the provider list too.
    - New `get_provider_stats` MCP tool (and `GET /stats` on the local HTTP endpoint) returning the same aggregation — including per-provider `updateBuckets` (30s update histogram) — so AI tools can be asked "which provider is rebuilding excessively?" without pulling and analyzing the full event log.
- **Interactive dependency graph view** ([#55](https://github.com/yutsuki3/riverpod_devtools/issues/55)):
    - New Inspector / Graph view switcher in the DevTools extension. The Graph view renders providers as a layered DAG (dependencies left, dependents right) with pan/zoom, edge styling per dependency kind (`watch` solid, `read` dashed, `listen` dotted), status coloring (active / disposed / failed with error badge), and dependency-cycle highlighting.
    - Clicking a node selects it (Provider Details shown alongside, including Invalidate/Refresh) and focuses the graph on its transitive dependencies and dependents in one gesture; "Show all" returns to the full graph. The provider search query dims non-matching nodes, and an on-screen legend explains the edge styles, node states, and gestures.
    - The observer now attaches `dependencyDetails` (kind + source location per dependency, from the static-analysis registry) to `provider_added` events so the extension can style edges.
- **State operations: invalidate / refresh from DevTools and MCP** ([#54](https://github.com/yutsuki3/riverpod_devtools/issues/54)):
    - The observer now tracks live provider instances (with their owning container) and can execute `invalidate` / `refresh` commands against them. Debug mode only.
    - New `ext.riverpod_devtools.command` service extension so the DevTools extension can run commands on any platform; the DevTools Provider Details panel gains **Invalidate** and **Refresh** buttons (disabled for disposed providers, with inline success/error feedback).
    - New `invalidate_provider` MCP tool (and `POST /commands` on the local HTTP endpoint) so AI tools can reproduce flows end-to-end: clear logs → invalidate → read logs. The tool description flags it as a state-mutating action.
- **MCP tool expansion** ([#53](https://github.com/yutsuki3/riverpod_devtools/issues/53)):
    - New `get_provider_state` MCP tool (and `GET /providers` on the local HTTP endpoint): a current-state snapshot of live providers — name, status (`active`/`failed`), latest value, error details when failed, and last-update timestamp — so AI tools no longer need to replay the event log to answer "what is the current state". Disposed providers are evicted from the snapshot; `clear_riverpod_logs` does not affect it.
    - New `get_dependency_graph` MCP tool (and `GET /graph`): nodes with runtime status merged in, plus directed dependency edges (`watch`/`read`/`listen`, with source locations) from the static-analysis registry. An optional `provider` parameter returns only that provider's transitive dependencies and dependents.
- **First-class error capture** ([#52](https://github.com/yutsuki3/riverpod_devtools/issues/52)):
    - The observer now implements `providerDidFail` (Riverpod 2.x and 3.x signatures) and emits a `provider_failed` event carrying the error's runtime type, message (capped at 2000 chars), and a trimmed stack trace (Riverpod-internal frames dropped, max 20 frames).
    - DevTools extension: failed events appear in the Event Log with a red FAILED badge and expandable error details; providers currently in a failed state show an error badge in the provider list and a dedicated "Error" section (message + collapsible stack trace + copy button) in Provider Details. The error clears when the provider next updates successfully.
    - MCP / HTTP endpoint: `get_riverpod_logs` and `GET /logs` accept a new `type` filter (e.g. `provider_failed` to fetch only errors).
- **Causality chain (why did this provider rebuild?)** ([#51](https://github.com/yutsuki3/riverpod_devtools/issues/51)):
    - Every observer event now carries a monotonic `seq` number for unambiguous ordering (timestamps collide within a millisecond).
    - `provider_updated` events now carry `triggeredBy` — the dependency update(s) that likely caused the recomputation, inferred from the static dependency graph plus temporal proximity and marked `triggerConfidence: "inferred"`.
    - DevTools extension: update cascades are rendered as indented chains in the Event Log, with a clickable "caused by X" chip that selects and flashes the triggering provider; the Provider Details "Last Update" section also shows the trigger.
    - MCP: the new fields flow through `get_riverpod_logs` automatically, so AI tools can trace update cascades.
- **MCP**:
    - `get_riverpod_logs` now accepts optional `limit` (most recent N events) and `provider` (exact provider name) parameters, so AI tools can fetch only the relevant slice of the buffer instead of up to 1000 full events. The local HTTP endpoint (`GET /logs`) accepts the same values as query parameters.
- **Performance**:
    - `RiverpodDevToolsObserver` is now near-zero overhead when nothing can consume its events (release/profile builds without a DevTools client attached): value serialization is skipped entirely instead of running on every provider change.
    - Value serialization uses identity-based cycle detection, avoiding deep user-defined `==`/`hashCode` calls (e.g. freezed models with large collections) on every event, and no longer builds an object's `toString()` when it serializes via `toJson()`.
    - The Riverpod 2.x/3.x API probe in the observer is cached, so it no longer throws and catches a `NoSuchMethodError` on every event on Riverpod 2.x.
    - The MCP event buffer is now a ring buffer with O(1) eviction (previously each event shifted the whole 1000-entry list once full).
    - Static dependency names are cached per provider in the registry instead of being rebuilt from metadata on every provider event.
    - DevTools extension: the filtered provider/event lists are memoized per state change instead of being re-filtered and re-sorted on every widget rebuild, and appending an event no longer copies the event list twice.
    - DevTools extension: "Used By" is now answered from a reverse-dependency index rebuilt only when the provider map changes (previously a full providers × dependencies scan on every detail-panel rebuild), the "Last Update" section reads the provider's latest event in O(1) instead of filtering the whole event log, and event de-duplication no longer schedules a Timer per incoming event.
- **Fixes**:
    - `AsyncValue` states (`data`/`loading`/`error`) are shown again in the extension UI — the `asyncState` marker was unreachable in serialization because the structured `toString()` parser returned first.
    - DevTools extension: the Event Log "Clear All" button now actually clears the log (it was a no-op).
    - DevTools extension: providers that are disposed and later re-created are no longer evicted from the provider list by the disposed-provider cleanup.
    - DevTools extension: event IDs are now unique even when a provider emits multiple events within the same millisecond, preventing duplicate-key errors in the event list.
- **Dev**:
    - Widened the extension package's `vm_service` constraint to `>=14.0.0 <16.0.0` so it resolves with Flutter >=3.32 (which pins `vm_service` 15.0.0).

## 0.6.2

- **Docs**:
    - Highlighted MCP support in the README (badge, tagline, Features list, dedicated section) and pub.dev metadata (`description`, `topics`) — no code changes.

## 0.6.1

- **Dependencies**:
    - Widened the `analyzer` constraint from `^6.0.0` to `>=6.0.0 <15.0.0` to cover the current latest `analyzer` release and improve the pub.dev "supports latest dependencies" score.
- **Example**:
    - Replaced `StateProvider` with `NotifierProvider`/`Notifier` in the bundled example so it keeps compiling across the full supported `flutter_riverpod` range (`2.3.0`–`4.0.0`), including when resolved to Riverpod 3.x.

## 0.6.0

- **MCP Integration**:
    - Added a bundled MCP server (`dart run riverpod_devtools:riverpod_devtools_mcp`) so AI tools like Claude Code can read live Riverpod provider event logs from a running app. See [MCP.md](MCP.md).
    - `RiverpodDevToolsObserver` now starts a local, debug-only HTTP server (`localhost:8788`) that the MCP server reads from.
    - HTTP server start failures are now logged via `dart:developer` instead of being silently swallowed.
- **Breaking**:
    - Raised minimum SDKs to Dart `^3.7.0` and Flutter `>=3.32.0` to accommodate the MCP server's `dart_mcp` dependency. Stay on `riverpod_devtools: ^0.5.0` if you can't upgrade yet.

## 0.5.0

- **Static Dependency Analysis (CLI)**:
    - Added `dart run riverpod_devtools:analyze` to generate `lib/riverpod_dependencies.json`.
    - Added AST-based provider dependency extraction (watch/read/listen) with source locations.
    - Added `RiverpodDevToolsRegistry` for loading static metadata in your app.
    - **Breaking**: Removed runtime-based dependency detection; dependencies now come from static analysis only.
- **DevTools UI**:
    - Updated Provider Details for the static-analysis workflow (setup instructions, provider name mismatch handling).
    - Redesigned caution messages as collapsible dropdowns.
    - Added selectable text and copy buttons in the extension UI.
    - Refactored the extension codebase into modular files for maintainability.
- **Stability**:
    - Improved serialization error handling and recursion safety.
    - Fixed provider type detection order in the CLI analyzer.
    - Internal refactor: `ListUtils`, deduplicated observer event payload building.
- **Documentation & pub.dev**:
    - Added TROUBLESHOOTING guide and updated README for CLI setup.
    - Added pubspec metadata (platforms, topics, homepage, screenshots).
- **Example**:
    - Updated example apps for CLI-based static analysis.
    - Removed debug print statements on JSON load failure.

## 0.4.4

- **Improved Data Serialization**:
    - Significantly improved serialization for custom classes by parsing structured `toString()` output.
    - Fixed issues where collection string representations were misinterpreted as custom classes.
    - Enhanced recursive item serialization for Lists, Maps, and Sets.
- **Tree View & Event Log UI**:
    - Added support for the `entity` metadata key in the JSON tree view, allowing for better representation of complex objects.
    - Improved value formatting in the Event Log.
- **Stability**:
    - Refined internal parsing logic to avoid misidentification of data types.

## 0.4.3

- **UI Improvements (Provider Details)**:
    - Improved dependency chip layout for better readability.
- **Tree View Refinements**:
    - JSON Tree View now collapses by default to reduce noise.
    - Refined JSON object unwrapping to prioritize meaningful data (prioritize `entries` over `string` representation).
    - Filtered out internal metadata keys from the tree view display.
- **Event Log Enhancements**:
    - Added support for collapsible long strings in the Event Log.
    - Improved overall readability of event details.
- **Stability & Performance**:
    - Fixed memory leaks by ensuring disposed providers and empty event lists are properly cleaned up.

## 0.4.2

- Fixed missing DevTools extension build files (index.html and other assets) that prevented the extension from loading properly

## 0.4.1

- Fixed devtools config.yaml version mismatch (was 0.3.0, now matches package version 0.4.1)

## 0.4.0

- Added Learning-based Dependency Tracking to support dependency visualization in Riverpod 3.x
- Support for Light Mode UI with VS Code-inspired color themes
- Improved Event Log UI with hierarchical grouping (e.g., `Recomputed` status for invalidation waves)
- Added new event types: `invalidate`, `refresh`, `rebuild`, `dependencyChangeEvent`, and `asyncComplete`
- Optimized data serialization and display:
    - Added type labels (e.g., `String`, `int`) in Tree View
    - Fixed Map/Set display to unwrap internal metadata for better readability
    - Added "Show more" button for large collections
    - Implemented caching for value string conversions
- Enhanced Event Log filtering with multi-selection and "Show All" toggle
- Expanded `flutter_riverpod` dependency range to `>=2.3.0 <4.0.0`
- Updated example app with comprehensive demo pages for different provider types

## 0.3.0

- Refresh provider list UI and add filtering feature
- Add example pages (`collections`, `lifecycle`, `todo`, `async`) and new demos for Set, Map, and nested collections

## 0.2.0

- **Breaking**: Updated to support both Riverpod 2.x and 3.x (`flutter_riverpod: '>=2.6.1 <4.0.0'`)
- Updated `RiverpodDevToolsObserver` to handle API changes in Riverpod 3.0
- Improved compatibility layer for seamless migration between Riverpod versions
- Fixed pub.dev warnings about outdated dependencies

## 0.1.0

- Initial release of access to the Riverpod DevTools extension.
- Added `RiverpodDevToolsObserver` to track provider events.
