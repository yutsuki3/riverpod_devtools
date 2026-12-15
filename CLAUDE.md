# CLAUDE.md

Guidance for AI agents (and new contributors) working in this repository.
Read this before making changes — the architecture has a few non-obvious
shapes that are easy to get wrong.

## What this project is

A [Flutter DevTools](https://flutter.dev/devtools) extension for
[Riverpod](https://riverpod.dev): it inspects and monitors providers in
real time (event log, current values, dependency graph, health stats). It
also bundles an optional **MCP server** so AI tools can read the same live
state and drive it (invalidate / refresh / set a provider).

Design values, in priority order: **clear for users, lightweight, stable,
easy for AI to consume.** New features are *not* a goal — prefer making the
existing surface clearer, lighter, and more reliable.

## Repository layout

```
packages/
  riverpod_devtools/            # Published package (pub.dev)
    lib/src/observer.dart          # RiverpodDevToolsObserver (in-app entry point)
    lib/src/http_server_io.dart    # In-app HTTP server (debug only, ports 8788–8797)
    lib/src/mcp/                    # MCP server + compact.dart (payload reshaping)
    lib/src/cli/                    # Static dependency analyzer (AST-based) + setup checks
    lib/src/dependency_asset.dart   # loadFromAsset() — the only registry code that needs Flutter
    bin/analyze.dart, bin/riverpod_devtools_mcp.dart  # Executables
    test/                           # Unit tests (strong coverage here)
  riverpod_devtools_extension/   # DevTools extension UI (Flutter web app)
    lib/src/providers/inspector_notifier.dart  # Consumes the event stream
example/                         # Standalone example app
tool/release.sh                  # Builds the extension web app + copies it into the package
```

## Data flow — there are TWO parallel paths

The observer is the single source of events. Each Riverpod lifecycle
callback serializes the value, builds an event map, and fans out to **two
independent consumers**:

```
                                   ┌─ developer.postEvent('riverpod:*')  ──▶ DevTools UI
RiverpodDevToolsObserver ──event──┤    (VM service Extension stream)         (extension package)
                                   └─ in-app HTTP server (debug only)  ──▶ MCP server ──▶ AI tool
                                        ports 8788–8797                     (compact.dart reshapes)
```

- **Path 1 (UI):** `postEvent` → the extension package's `InspectorNotifier`
  decodes events into typed models and renders them. The stream only carries
  what happens after DevTools subscribes, so on connect and after a hot
  restart (new main isolate) the UI first calls the
  `ext.riverpod_devtools.snapshot` service extension (debug only; it reads
  the HTTP server's buffer and snapshot), replays its events by `seq`, and
  skips live copies of the events the snapshot held. The response is built on
  the app's UI thread, so its events are capped (`maxResponseChars`,
  newest first, `omittedEvents` counts the rest); `providers` carries every
  current value and has the last word over the replayed log. `seq` is per observer
  and an app may run several, so never compare `seq` across events to drop or
  order them.
- **Path 2 (MCP):** the observer feeds an in-app HTTP server; the separate
  `riverpod_devtools_mcp` process discovers it (probes the port range),
  fetches `/logs` `/providers` `/graph` `/stats`, and reshapes payloads via
  `lib/src/mcp/compact.dart` before returning them to the AI. `/logs` is the
  exception: it takes `view=compact|summary` and the **app** applies
  compact.dart (header `x-riverpod-view` says so), so keep that file free of
  `dart:io` and MCP-only imports. Logs and the DevTools snapshot share one
  size budget (`lib/src/logs_response.dart`).

**Naming gotcha:** "MCP server" is overloaded. The in-app **HTTP server**
(`http_server_io.dart`) is what MCP connects to; the **MCP process**
(`bin/riverpod_devtools_mcp.dart`) is a separate stdio server. Be explicit
about which one you mean.

HTTP endpoints: `/ping`, `/logs`, `/providers`, `/graph`, `/stats`,
`POST /commands`, `DELETE /logs`.
Every successful response carries `x-riverpod-now` (the app's clock, epoch
ms): the MCP process states ages (`ago`, the logs `Now:` note) against it,
and states none for an app that does not send it (its own clock may differ
from a device's).
Service extensions (DevTools UI): `ext.riverpod_devtools.command`,
`ext.riverpod_devtools.snapshot`.
MCP tools: `list_riverpod_apps`, `get_riverpod_logs`, `get_provider_state`,
`get_dependency_graph`, `get_provider_stats`, `invalidate_provider`,
`set_provider_value`, `clear_riverpod_logs`.

## Executables run without Flutter

`bin/analyze.dart` and `bin/riverpod_devtools_mcp.dart` run on the Dart VM,
with no `dart:ui`. Everything they import, directly or not, must stay free
of `package:flutter`: `lib/src/cli/`, `lib/src/mcp/`, and
`static_dependencies.dart` (the analyzer reaches it through
`builder/provider_metadata.dart`). Flutter-only code for the registry goes
in `dependency_asset.dart` (`loadFromAsset()`, an extension). Tests run
under Flutter and would not notice, so `test/bin_imports_test.dart` walks
both executables' imports and fails if one reaches Flutter.

The MCP process also reads the code it is started next to:
`lib/src/mcp/graph_freshness.dart` runs `RiverpodAnalyzer.collect()` (the
same parse as `analyze`, no file written) to say in the graph's `edgesNote`
when `riverpod_dependencies.json` is stale.

## The two packages do NOT share code

This is deliberate (`packages/riverpod_devtools/lib/src/provider_stats.dart`
documents it) and the single biggest footgun. Logic is **implemented twice**,
so a rule change must be made in both places or the UI and MCP will disagree:

| Concept        | Package copy                                        | Extension copy                                                    |
|----------------|-----------------------------------------------------|-------------------------------------------------------------------|
| Provider stats | `lib/src/provider_stats.dart`                       | `lib/src/utils/provider_stats.dart`                               |
| Event model    | serialized in `observer.dart` / `utils/serialization.dart` | `lib/src/models/provider_event.dart`, `provider_info.dart` |

When you change stats thresholds or the event shape, **grep both packages.**
A drift guard (`test/provider_stats_sync_test.dart` in the main package)
machine-checks that the shared stats constants and the sparkline bucketing
function stay identical across the two copies.

## Wire format is an implicit contract across THREE places

The serialized event/value shape is coupled, with no shared schema. If you
change it, update all three:

1. **Producer** — `lib/src/utils/serialization.dart` + `observer.dart`
   (`_buildProviderEventData`).
2. **MCP reshaper** — `lib/src/mcp/compact.dart`.
3. **UI decoder** — extension `inspector_notifier.dart` (`_normalizeValue`, `_subscribeToEvents`).

**Identity.** State is per instance: `instanceId` is one provider in one
container (shared by all observers, found by `==` like Riverpod does).
Display names can be shared, so the app and stats group by `instanceId`, and
the extension keys everything by a label (`name`, `name #2`) that it derives
from it. Static dependencies are per *definition* (a family, or a name), so
the graph has one node per definition.

## Compact vs full (MCP output contract)

`compact.dart` is the AI-facing reshaping layer and is purely functional /
heavily unit-tested. Keep it that way.

- Values over `_maxValueChars` (200) collapse to summaries like
  `Type(n items)` / `{…n keys}`; the `lossy: true` flag is preserved so the
  AI knows truncation happened.
- Numbers and booleans stay typed (`4`, not `"4"`), and a small collection
  is JSON built from its `items` / `entries` (toString text, then a count,
  when that is too long); an `AsyncValue` is
  flattened to `{asyncState, isLoading?, value?, error?, progress?}` (no
  stack trace). This is compact's job only: the wire format, which the UI
  decodes, keeps the serializer's `{type, string}` / parsed-toString shape.
- Stats are ordered most-interesting-first.
- `edgesNote` setup hints are preserved even in compact view.
- `view: "full"` is the escape hatch that skips compact's reshaping (values
  are still bounded by the serializer caps below).
- Output budget: logs, state and stats results are cut to
  `maxToolOutputChars` (40k) in every view, most useful entries first, with a
  `Note:` saying what was left out (`budgetState` / `budgetStats` /
  `budgetEvents` / `budgetSummary`). A large app otherwise overflows the AI
  client's tool-result limit.

The MCP tool descriptions (in `riverpod_devtools_mcp_server.dart`) are
carefully written — they state mutation effects, auto-port behavior, and
ambiguity handling. Treat them as part of the product; keep them accurate.

**Serializer caps (upstream of compact).** `serializeValue`
(`lib/src/utils/serialization.dart`) bounds work/payload *at the source*, on
both paths, so `view: "full"` is capped too: depth (10), collection breadth
(first 100 elements, with `truncated`/`totalItems`; a collection over the cap
gets `string: "Type(n items)"` instead of a full toString()), and string
length (4000 chars). `toJson()` output gets the same caps; since it must stay
plain JSON, a cut list ends with `"… n more items"` and a cut map gets a
`"…": "n more entries"` key. Anything trimmed is flagged `lossy: true`.
`String` values are never parsed, `asyncState` comes from the `AsyncValue`
type (never from toString() text) with `isLoading: true` added for a data /
error state that is refreshing, and a throwing toString() becomes a
placeholder. An `AsyncValue`'s fields (`value`, `error`, `stackTrace`,
`progress`) are read from the object, not parsed from its toString(), so an
error message with a comma stays whole; the wire shape
(`value: {value: …}` / `{error:, stackTrace:}` / `{}`) is the same.
`compactValue` prefers `totalItems` when summarizing a truncated
collection so the reported count is the true size.

## Commands

```bash
# Main package (from packages/riverpod_devtools)
flutter pub get
flutter analyze
flutter test

# Extension UI (from packages/riverpod_devtools_extension)
flutter pub get
flutter analyze
flutter test

# Rebuild the extension and copy the web build into the published package
./tool/release.sh          # builds riverpod_devtools_extension and copies to
                           # packages/riverpod_devtools/extension/devtools/build
./tool/check_release.sh    # right before publishing: versions, CHANGELOG,
                           # extension files in the archive, pub publish --dry-run

# Regenerate an example's static dependency graph (run from that example dir)
dart run riverpod_devtools:analyze
```

The built extension lives in
`packages/riverpod_devtools/extension/devtools/build/` and ships inside the
**published pub.dev package**, but — unlike the rest of the repo — it is
**not committed to git**: it's git-ignored (`build/` in the root
`.gitignore`) and re-included only at publish time via
`packages/riverpod_devtools/extension/devtools/.pubignore` (`!build`),
matching the pattern `package:devtools_extensions` itself documents for
extension authors. This is deliberate — see [Releasing](#releasing) for why
and what it means for the release flow. `analyzer` and `dart_mcp` are
runtime dependencies (used by the CLI / MCP binaries), which is why the SDK
minimums are relatively high.

## Releasing

`tool/release.sh <X.Y.Z>` is the entry point; it syncs the version and
rebuilds the bundled extension, then prints the manual checklist. **Every
place a version or release note lives** (keep this list in sync when adding
a new one):

| Location | Updated by |
|----------|------------|
| `packages/riverpod_devtools/pubspec.yaml` | release.sh |
| `packages/riverpod_devtools/extension/devtools/config.yaml` | release.sh |
| `packages/riverpod_devtools_extension/pubspec.yaml` | release.sh |
| `lib/src/mcp_constants.dart` (`riverpodDevToolsVersion`, MCP handshake) | release.sh |
| `packages/riverpod_devtools/README.md` install snippet (shown on pub.dev) | release.sh |
| `packages/riverpod_devtools/CHANGELOG.md` — new entry; fold `Unreleased` into it | **manual** |
| Root `README.md` Version Compatibility table — new row only when the Flutter/riverpod constraints change | **manual** |
| `extension/devtools/build/` — rebuilt web app | release.sh, but **not committed** (see below) |

**Pitfall:** the `"version"` fields in `riverpod_dependencies.json`, the CLI
analyzer (`lib/src/cli/analyzer.dart`), and their tests are the
**dependency-JSON format version**, not the package version. Never bump them
during a release.

**Pitfall — the extension build is git-ignored, not committed:**
`extension/devtools/build/` is excluded from git (root `.gitignore`) and
re-included in the published archive only via
`packages/riverpod_devtools/extension/devtools/.pubignore`. This means:
- `git status` after `tool/release.sh` will **not** show the rebuilt
  extension as a change to commit — that's expected, not a sign the build
  was skipped.
- You **must run `tool/release.sh` (or otherwise rebuild) immediately before
  `flutter pub publish`**, in the same working tree, every release — there
  is no committed fallback copy to publish from if you skip it or publish
  from a stale checkout.
- This is deliberate: it avoids committing large regenerated binary diffs
  (canvaskit, fonts, `main.dart.js`) on every release, and matches the
  pattern `package:devtools_extensions` documents for extension authors —
  see the "Extension build output" comment in `.gitignore` and
  `extension/devtools/.pubignore` for the mechanics.

After the sync: run `flutter analyze` + `flutter test` in **both** packages
(extension needs `--platform chrome`), commit the version/CHANGELOG sync
(the rebuilt extension has nothing to commit — see above), run
`tool/check_release.sh` **from the same tree you just built in**, publish, then
tag `vX.Y.Z`. The check fails on a version place out of sync, a missing
CHANGELOG entry, any extension build file the archive would leave out or
change (the published 1.4.0 lacked its fonts and icons, cause unknown), and
any `pub publish --dry-run` warning. CI (`release-check.yml`) runs the same
build and check on every PR, but the release is published from your tree,
so run it there too. A final
`grep -rn "<old-version>" --include="*.yaml" --include="*.md" --include="*.dart" .`
(excluding build output and format-version fields) should come back empty.

## Conventions

- The observer's HTTP server and MCP path only run in **debug mode**; they
  never start in profile/release or on web.
- Security boundaries of the HTTP server live in `requestRejection`
  (Origin / Host / Content-Type), the `POST /commands` body cap, and the
  observer's `mcpAccess` / `redactValue` options. `redactValue` runs before
  events fan out, so DevTools and MCP see the same redacted value. The threat
  model is in `SECURITY.md`; keep it, the MCP.md Security section and the
  code in agreement.
- Keep changes minimal and behavior-preserving unless the task says
  otherwise. Prefer adding a regression test over expanding scope.
- A PR that changes the extension UI must show the affected screen. The
  mock app renders the extension with fixture data — no target app or
  DevTools session needed:
  `cd packages/riverpod_devtools_extension && flutter run -d chrome -t lib/main_mock.dart`.
  Attach a screenshot when you can run Flutter. When authored in an
  environment without a Flutter SDK, instead write exact reproduction
  steps in the PR (mock URL parameters like `?select=<provider>` plus any
  clicks) so a reviewer can see the state in under a minute. When adding a
  new UI state, also add a fixture for it to `main_mock.dart` so the state
  stays reproducible.
