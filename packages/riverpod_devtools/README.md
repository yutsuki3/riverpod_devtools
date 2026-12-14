# riverpod_devtools

[![pub package](https://img.shields.io/pub/v/riverpod_devtools.svg)](https://pub.dev/packages/riverpod_devtools)
[![MCP](https://img.shields.io/badge/MCP-supported-blue)](https://modelcontextprotocol.io/)

A [DevTools](https://flutter.dev/devtools) extension for [Riverpod](https://riverpod.dev) - inspect and monitor your providers in real-time. **Now meets [MCP](https://modelcontextprotocol.io/)**, so AI coding tools can read that same live provider state too.

<img src="https://raw.githubusercontent.com/yutsuki3/riverpod_devtools/main/packages/riverpod_devtools/example/screenshot_inspector.png" width="100%" alt="Riverpod DevTools — provider inspector with live state and event log" />

## Features

- **AI Tool Integration (MCP)**: Let AI coding tools like Claude Code read live provider state, event logs, the dependency graph, and health stats — and drive state (invalidate/refresh a provider, or set its value) — via an optional bundled MCP server. See [MCP.md](MCP.md).
- **Provider Graph**: Interactive dependency graph — `watch`/`read`/`listen` edges, dependency-cycle highlighting, and click-to-focus with pan/zoom — built from precise static analysis.
- **State Inspector**: View the current state of your providers with type labels and optimized display, and invalidate/refresh them from the panel. Navigate the list from the keyboard (`↑`/`↓` move, `/` search, `Esc` clear). Open DevTools at any time: it loads what already exists, and starts over on hot restart.
- **Copy for AI**: One click copies a provider's status, value, error, dependencies and recent events as a short Markdown brief to paste into an AI chat.
- **Activity**: A provider's update rate (with sparkline), async load duration, and dispose→re-create churn, shown in its detail panel. Hot and slow providers are badged in the list.
- **Event Log**: Track provider lifecycle events with hierarchical grouping, sub-events, and value diffs. A recompute that keeps the provider alive is marked `RESET`, not `DISPOSED`.
- **Static Dependency Analysis**: Accurate provider dependency detection using CLI-based code analysis.
- **Light & Dark themes**: Seamlessly switch between light and dark modes.

## Screenshots

**Dependency Graph** — an interactive graph of `watch`/`read`/`listen` edges with runtime status colors, cycle highlighting, and click-to-focus:

<img src="https://raw.githubusercontent.com/yutsuki3/riverpod_devtools/main/packages/riverpod_devtools/example/screenshot_graph.png" width="100%" alt="Riverpod DevTools dependency graph" />

## 🤖 riverpod_devtools meets MCP

Your AI coding tool normally only sees your source code — not what's actually happening while your app runs. This package bundles an optional [MCP](https://modelcontextprotocol.io/) server so tools like Claude Code can read **live** Riverpod state straight from your running app, and act on it. Say your todos vanish after you switch tabs — just ask:

> "Todos vanish after I switch tabs. Find the cause and fix it."

<img src="https://raw.githubusercontent.com/yutsuki3/riverpod_devtools/main/docs/images/mcp_demo.gif" width="100%" alt="Illustrative animation: todos vanish after switching tabs; the AI agent reads the running app's provider logs through the MCP server, finds that todoListProvider was disposed and rebuilt empty, and fixes it" />

The AI reads the provider event log from the running app, sees that `todoListProvider` was disposed when you left the tab and rebuilt empty, and fixes it — confirming the cause from what actually happened instead of guessing from the code. (The animation is illustrative; the real tool output is compact JSON.)

Beyond event logs, the AI can inspect current state, the dependency graph, and per-provider health stats, and can drive state — invalidate/refresh a provider, or set it to a specific value to reproduce an edge case. Responses are compact by default to stay token-efficient.

**Try it in three steps** (Claude Code; other AI tools in [MCP.md](MCP.md#setup)):

1. `flutter pub add riverpod_devtools`
2. Register the observer: `ProviderScope(observers: [RiverpodDevToolsObserver()], child: ...)`
3. From the Flutter package directory, `claude mcp add --scope project riverpod_devtools_mcp -- dart run riverpod_devtools:riverpod_devtools_mcp`

Then `flutter run` in debug mode and ask your AI about provider state. The iOS Simulator and desktop apps need nothing else; on an Android emulator or a real device, forward the port first (`adb forward tcp:8788 tcp:8788`). The dependency-JSON steps in [Getting started](#getting-started) are only needed for the dependency graph.

See [MCP.md](MCP.md) for the full setup. Before you use it, read [what it exposes and how to limit it](MCP.md#security): `RiverpodDevToolsObserver(mcpAccess: McpAccess.readOnly)` makes it read-only, `McpAccess.disabled` opens no port, and `redactValue` hides secrets.

## Getting started

1.  Add `riverpod_devtools` to your `pubspec.yaml`:

    Run the command:

    ```bash
    flutter pub add riverpod_devtools
    ```

    Or manually add it:

    ```yaml
    dependencies:
      riverpod_devtools: ^1.7.0
      flutter_riverpod: '>=2.4.6 <4.0.0'
    ```

    **Note:** This package supports both Riverpod 2.x and 3.x.

2.  Add `RiverpodDevToolsObserver` to your `ProviderScope` and load static dependencies:

    While the DevTools extension is automatically detected, you **must** add the observer to enable communication between your app and the DevTools. Loading the dependency JSON (here and in step 3) only feeds the dependency graph; everything else works without it.

    ```dart
    import 'package:flutter/material.dart';
    import 'package:flutter_riverpod/flutter_riverpod.dart';
    import 'package:riverpod_devtools/riverpod_devtools.dart';

    void main() async {
      // Load static dependencies (only the dependency graph needs them).
      // Never throws: if the file is missing, it prints how to fix that.
      await RiverpodDevToolsRegistry.instance.loadFromAsset();

      runApp(
        ProviderScope(
          observers: [RiverpodDevToolsObserver()],
          child: const MyApp(),
        ),
      );
    }
    ```

3.  Declare the generated JSON in `pubspec.yaml`:

    ```yaml
    flutter:
      assets:
        - lib/riverpod_dependencies.json
    ```

4.  Give hand-written providers a `name:` matching their variable:

    ```dart
    final counterProvider = NotifierProvider<Counter, int>(
      Counter.new,
      name: 'counterProvider',
    );
    ```

    `dart run riverpod_devtools:analyze` lists the providers that need
    one. Without it, only that provider's dependencies are missing: its
    state, events and everything else still work, so an existing app can
    add names gradually. At runtime Riverpod only knows a provider by its `name`. Without one,
    DevTools and the MCP tools show its type (`NotifierProvider<Counter, int>`),
    several providers of the same type share that label, and it cannot be
    matched to the analyzer's data, so its dependencies show as
    **Provider Name Mismatch**. `@riverpod` providers are named by the
    generator and need nothing.

    Providers that do share a name (such as one overridden in a child
    `ProviderScope`) are tracked separately and listed as `name`, `name #2`.

## Usage

1.  Run your Flutter app.
2.  Open Flutter DevTools (use the link printed in the terminal).
3.  Look for the **"riverpod_devtools"** tab in DevTools. The first time,
    DevTools may ask whether to enable the extension: enable it. If the
    tab is missing, see
    [Troubleshooting](TROUBLESHOOTING.md#extension-not-showing-in-devtools).
4.  Interact with your app and watch the events and state updates in the DevTools tab.

## Static Dependency Analysis (Required for Dependency Graph)

**Important**: To enable the dependency graph feature, you must run the CLI tool to analyze your providers. This provides:

- **Accurate dependency detection** from source code (AST-based)
- **Dependency type identification** (watch/read/listen)
- **Source code location tracking** (file, line, column)
- **No heuristic false positives** from timing-based detection

### Setup

1. Run the analyzer to generate dependency metadata:

   ```bash
   # One-time generation
   dart run riverpod_devtools:analyze

   # Watch mode (recommended during development)
   dart run riverpod_devtools:analyze --watch
   ```

   This will create a `lib/riverpod_dependencies.json` file with all your provider dependencies.
   It also lists what is still missing for the graph: the pubspec asset
   entry, the `loadFromAsset()` call, and hand-written providers whose
   `name:` is missing or does not match their variable.

   In a [pub workspace](https://dart.dev/tools/pub/workspaces), run it in
   the app package: it also reads the workspace packages the app depends
   on, so providers declared there are in the same file.

2. Load the generated JSON in your `main()` (see Getting started above).

3. Add the JSON file to your app assets in `pubspec.yaml`.

### DevTools UI states

The Provider Details panel shows one of the following for dependencies:

- **Depends On / Used By**: Static analysis loaded and the provider name matches the JSON entry.
- **Provider Name Mismatch**: JSON is loaded, but the runtime provider name does not exactly match any entry (case-sensitive).
- **Static Analysis Required**: JSON was not loaded — run the analyzer and configure `main()` as shown above.

### Benefits

- **Static analysis**: Dependencies detected from AST at build time
- **Minimal code changes**: Only need to modify `main.dart` and `pubspec.yaml` assets — no `part` directives needed
- **Clear setup guidance**: DevTools UI shows collapsible instructions when setup is incomplete

## Migration from 0.4.x

Version 0.5.0 removes runtime-based dependency detection. If you relied on dependencies appearing without running the analyzer:

1. Run `dart run riverpod_devtools:analyze`
2. Load `lib/riverpod_dependencies.json` with `await RiverpodDevToolsRegistry.instance.loadFromAsset()` before `runApp()`
3. Add the JSON file to your `pubspec.yaml` assets

Event log and state inspection continue to work with only `RiverpodDevToolsObserver()` — the dependency graph requires static analysis.

## Additional information

-   **Repository**: [https://github.com/yutsuki3/riverpod_devtools](https://github.com/yutsuki3/riverpod_devtools)
-   **Issues**: [https://github.com/yutsuki3/riverpod_devtools/issues](https://github.com/yutsuki3/riverpod_devtools/issues)
-   **Troubleshooting**: [TROUBLESHOOTING.md](TROUBLESHOOTING.md)

Contributions are welcome!

## License

This package is released under the MIT License. See [LICENSE](LICENSE) for details.
