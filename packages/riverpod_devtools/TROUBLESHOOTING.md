# Troubleshooting Guide - Riverpod DevTools

## Static Dependency Analysis Issues

### Analyzer fails to run

**Symptoms**: `dart run riverpod_devtools:analyze` fails with errors.

**Possible Causes**:
- Running from wrong directory
- No `lib/` directory found
- Syntax errors in Dart files

**Solutions**:

1. Ensure you're in the project root directory (where `pubspec.yaml` is located):
   ```bash
   cd /path/to/your/project
   dart run riverpod_devtools:analyze
   ```

2. Check that `lib/` directory exists and contains `.dart` files

3. Fix any Dart syntax errors in your code first

4. Run flutter analyze to check for issues:
   ```bash
   flutter analyze
   ```

### Dependencies not detected (empty list)

**Symptoms**: Generated JSON file exists but shows no dependencies.

**Possible Causes**:
- Non-standard `ref` usage (e.g., assigned to variable)
- Complex provider patterns the analyzer doesn't recognize

**Diagnostic Steps**:

1. Check generated JSON file content:
   ```bash
   cat lib/riverpod_dependencies.json
   ```

2. Verify ref usage is direct:
   ```dart
   // ✅ Detected
   final provider = Provider((ref) {
     return ref.watch(counterProvider);
   });

   // ❌ Not detected
   final provider = Provider((ref) {
     final r = ref;
     return r.watch(counterProvider);
   });
   ```

3. The analyzer detects providers declared as top-level variables or `static`
   fields with a Riverpod constructor (`Provider(...)`,
   `NotifierProvider.autoDispose.family<..>(...)`, and so on), and `@riverpod`
   functions and classes. It collects their `ref.watch` / `read` / `listen`
   calls (also `this.ref` and `_ref`) from:
   - the provider callback: `Provider((ref) => ref.watch(...))`
   - the body of a `@riverpod` function or class
   - the notifier class a `*NotifierProvider` creates, such as
     `NotifierProvider(MyNotifier.new)`, including its superclasses and mixins
     in your `lib/`

   Not detected:
   - providers returned by your own factory functions
     (`final x = createProvider();`)
   - `ref` calls in other classes or helper functions the provider calls
   - dependencies passed under another name (`final r = ref;`)

   A `static` field's provider is known by its `name:` if it has one, else by
   its field name; when several share that name (a common `static final
   provider`), by `ClassName.fieldName`. Set `name:` to that value so the
   running provider matches:

   ```dart
   class Cart {
     static final provider = Provider(
       (ref) => ref.watch(itemsProvider),
       name: 'Cart.provider',
     );
   }
   ```

### Dependencies not showing in DevTools ("Static Analysis Required")

**Symptoms**: Provider Details shows **Static Analysis Required** instead of Depends On / Used By.

**Possible Causes**:
- Analyzer has not been run
- JSON file not loaded in `main()`
- JSON file not declared in `pubspec.yaml` assets

`dart run riverpod_devtools:analyze` ends with the steps it finds missing
(the assets entry, the `loadFromAsset()` call), and `loadFromAsset()`
prints the reason in the `flutter run` console when it cannot read the
file.

**Solutions**:

1. Run the analyzer:
   ```bash
   dart run riverpod_devtools:analyze
   ```

2. Verify JSON loading in `main()` (must run before `runApp()`):
   ```dart
   void main() async {
     await RiverpodDevToolsRegistry.instance.loadFromAsset();

     runApp(...);
   }
   ```

3. Add the JSON file to `pubspec.yaml`:
   ```yaml
   flutter:
     assets:
       - lib/riverpod_dependencies.json
   ```

4. Hot **restart** the app (not hot reload) after regenerating JSON

### Provider Name Mismatch warning

**Symptoms**: Provider Details shows **Provider Name Mismatch** instead of dependency lists.

**Possible Causes**:
- A hand-written provider has no `name:` (the most common cause)
- JSON was loaded, but the runtime provider name does not exactly match any entry in the JSON file (case-sensitive)
- Analyzer was run against a different codebase than the running app
- `riverpod_dependencies.json` is stale — regenerated after the analyzer gained
  `@riverpod` code-generation support (see below) but not re-run since

**Solutions**:

1. Give the provider a `name:` equal to its variable name. Riverpod has no
   access to variable names at runtime, so an unnamed provider is reported
   as its type (e.g. `Provider<int>`), which never matches the JSON:
   ```dart
   final myProvider = Provider((ref) => 0, name: 'myProvider');
   ```

   `dart run riverpod_devtools:analyze` lists every hand-written provider
   whose `name:` is missing or differs, with the `name:` to add. Only those
   providers lose their dependencies; everything else works, so they can
   be fixed gradually.

2. Re-run the analyzer after renaming providers:
   ```bash
   dart run riverpod_devtools:analyze
   ```

3. Debug registered provider names:
   ```dart
   print(RiverpodDevToolsRegistry.instance.allProviderNames);
   ```

4. If **every** (or nearly every) provider reports `name_mismatch` even though
   `riverpod_dependencies.json` loaded and setup otherwise looks correct, and
   your app uses `@riverpod` code generation (`riverpod_generator`), make sure
   you're on a `riverpod_devtools` version that detects annotated providers —
   older analyzer versions only recognized hand-written
   `final xProvider = Provider(...)` declarations, so a codegen-heavy app got
   effectively no static metadata for its `@riverpod` functions/classes.
   Re-run the analyzer after upgrading:
   ```bash
   dart run riverpod_devtools:analyze
   ```

5. If only `@riverpod` classes or functions ending in `Notifier` mismatch
   (`CounterNotifier` shows as `counterProvider` at runtime but the JSON says
   `counterNotifierProvider`): riverpod_generator 3.0+ strips that suffix. The
   analyzer follows the generator version in `pubspec.lock` and the
   `riverpod_generator` options in `build.yaml` since 1.2.1; upgrade and re-run
   it. `@Riverpod(name: ...)` is honored as well.

### "Ambiguous Provider Name" / analyzer warns a name is declared more than once

**Symptom**: `dart run riverpod_devtools:analyze` prints
`"_filter" is declared more than once: lib/a.dart, lib/b.dart`, and DevTools
shows **Ambiguous Provider Name** instead of the provider's dependencies (MCP:
`dependenciesSource: "ambiguous"`, and `get_dependency_graph` names it in
`edgesNote`).

**Cause**: Two providers have the same name — typically private providers
such as `final _filter = Provider(...)` in different files. At runtime the
app only sees a provider's name, not its file, so it cannot tell which
declaration is running. Rather than show one provider's dependencies on the
other, both are left without static dependencies. (Declarations that depend
on exactly the same providers are kept, since the result is the same.)

**Solution**: Give each provider a unique name — rename one of the variables,
or pass a distinct `name:` that the analyzer and the runtime both use:
```dart
// lib/a.dart
final _articleFilter = Provider((ref) => ref.watch(aProvider));
// lib/b.dart
final _userFilter = Provider((ref) => ref.watch(bProvider));
```
Then re-run `dart run riverpod_devtools:analyze` and hot-restart.

### Providers from another package of a pub workspace are missing

**Symptoms**: Your app is a member of a pub workspace and providers declared
in a sibling package (or the dependencies between them) are not in the graph.

**Solutions**:
1. Run the analyzer in the **app** package (the one that loads
   `riverpod_dependencies.json`), not at the workspace root. The output
   says `Including workspace packages: ...`.
2. The analyzer only follows `dependencies:` of workspace members. A
   package the app reaches only through `dev_dependencies`, or that is not
   listed in the root pubspec's `workspace:`, is not read.
3. Version 1.6.0 and earlier read only the app's own `lib/`.
   There, run the analyzer in each package, merge the files with
   `jq -s '{version: "1.0.0", generatedAt: (map(.generatedAt) | max), providers: (map(.providers) | add)}'`,
   and load the merged file once. Calling `loadFromJson` once per file
   does not work: each call replaces what the previous one loaded.

## General DevTools Issues

### Extension not showing in DevTools

**Symptoms**: "riverpod_devtools" tab not visible in Flutter DevTools.

**Solutions**:

1. Ensure you've added the observer:
   ```dart
   ProviderScope(
     observers: [RiverpodDevToolsObserver()],
     child: MyApp(),
   )
   ```

2. Check that the extension is enabled. DevTools asks before it runs an
   extension from a package: if you dismissed or declined that, enable
   **riverpod_devtools** from the DevTools extensions menu.

3. Restart DevTools:
   - Close DevTools
   - Hot restart the app
   - Reopen DevTools

4. Check the Flutter version:
   ```bash
   flutter --version
   # riverpod_devtools needs Flutter 3.32 or later
   ```

### No events appearing in DevTools

**Symptoms**: Extension loads but shows no provider events.

**Solutions**:

1. Verify observer is in ProviderScope
2. Ensure app is in debug mode. Since 1.3.0, DevTools opened after the app
   started loads the existing providers and recent events from the app (with
   large state only the newest events, up to about 4 MB — the event log says
   how many were left out); in
   profile mode (or with an older `riverpod_devtools` in the app) it can only
   show what happens after it opens, so trigger provider interactions
   (navigate, tap buttons) or hot restart
3. Check console for errors

## MCP Issues

### Quick diagnostic checklist

When an MCP tool (`get_riverpod_logs`, `get_provider_state`, etc.) isn't
available or isn't returning what you expect, work through these in order —
each one isolates a different part of the setup:

1. Is the Flutter app running in **debug mode** (`flutter run`)? The HTTP
   server never starts in profile/release builds, or on web.
2. Is `RiverpodDevToolsObserver()` registered in
   `ProviderScope(observers: [...])`?
3. Is the app-side HTTP server reachable? Query it directly, bypassing MCP
   entirely:
   ```bash
   curl http://127.0.0.1:8788/ping
   ```
   A healthy response looks like:
   ```json
   {"riverpodDevtools": true, "port": 8788, "providerCount": 86, "eventCount": 1000}
   ```
   If this fails, the problem is on the app side (steps 1–2) or the port —
   each debug app binds the first free port in `8788`–`8797`, so retry with
   `8789`, `8790`, etc. if several apps are running.
4. Does the MCP command run **from the Flutter package directory** — the one
   whose `pubspec.yaml` lists `riverpod_devtools`? See
   [MCP.md's monorepo/subdirectory note](MCP.md#setup) if `.mcp.json` lives
   above that directory.
5. Has the MCP client been **restarted or reloaded** since `.mcp.json` was
   added or changed? Most MCP clients, including Claude Code, only read
   `.mcp.json` at session/client startup — adding or editing it mid-session
   does not make new tools appear until you restart. If `/ping` (step 3)
   succeeds but the tools still aren't available in your AI tool, this is the
   most likely cause.

If `/ping` works but you still need to inspect state immediately without
restarting, the other endpoints (`/logs`, `/providers`, `/graph`, `/stats`)
are reachable the same way as a stopgap:
```bash
curl 'http://127.0.0.1:8788/logs?view=compact'   # slim, every event
curl http://127.0.0.1:8788/logs                  # raw, newest ~4 MB only
curl http://127.0.0.1:8788/providers
curl http://127.0.0.1:8788/stats
curl http://127.0.0.1:8788/graph
```

### AI tool reports "No running Flutter app ... was found on ports 8788–8797"

The MCP server probes `localhost:8788`–`8797` and found nothing. Check, in order:

1. The Flutter app is running in **debug mode** (`flutter run`). The HTTP endpoint never starts in profile/release builds, and not on web.
2. `RiverpodDevToolsObserver()` is registered in `ProviderScope(observers: [...])`.
3. You're on a **real device or Android emulator** — those have their own network namespace, so forward the port first: `adb forward tcp:8788 tcp:8788` (Android) or `iproxy` (iOS device). Desktop apps and the iOS Simulator need no forwarding.

### AI tool says the app did not answer, or is probably paused

Since 1.2.1 every MCP request to the app is bounded. You get one of:

- *"The Flutter app on port 8788 accepted the connection but did not answer
  within 10s"* — when the tool targeted that port.
- *"Port(s) 8788 accepted the connection but did not answer"* — when the tool
  was looking for the app (no `port` given).

Both mean something is listening but cannot reply. Almost always the app is
**paused in the debugger** (a breakpoint, or "pause on exceptions"): resume it
in your IDE or DevTools and retry. For `invalidate_provider` /
`set_provider_value`, the command may still be applied once the app resumes —
check `get_provider_state` before sending it again. If the app is not paused,
another program may be holding the port.

### Direct requests to the app return `403`

Since 1.2.0 the app's HTTP server refuses requests that could come from a web
page open on the same machine. You get `403` with a one-line reason when the
request:

- carries an `Origin` header (browsers always send one — so calling the
  endpoints from a web page or browser extension is not supported),
- has a `Host` other than `localhost`, `127.0.0.1` or `[::1]` (any port is
  fine, so `adb forward` / `iproxy` keep working), or
- is `POST /commands` without `Content-Type: application/json`.

The bundled MCP server and plain `curl` are not affected. For commands, send
JSON:

```bash
curl -X POST http://127.0.0.1:8788/commands \
  -H 'Content-Type: application/json' \
  -d '{"action":"invalidate","provider":"counterProvider"}'
```

### The MCP server times out on its very first launch

`dart run riverpod_devtools:riverpod_devtools_mcp` compiles the server the first time it runs (~10–20 s), which can exceed an MCP client's startup timeout. Retry / restart the AI tool — subsequent launches reuse the compiled snapshot and start in well under a second. The snapshot is rebuilt after `flutter pub get` or dependency changes.

### `get_dependency_graph` returns empty `edges`

If the response contains an `edgesNote`, follow it: it means static dependency data isn't loaded (run `dart run riverpod_devtools:analyze`, load `lib/riverpod_dependencies.json` in `main()`, add it to the pubspec assets, hot-restart) or the loaded data matches no running provider by name (re-run the analyzer). Without an `edgesNote`, the running providers genuinely have no static dependencies.

### `invalidate_provider` / `set_provider_value` is rejected with `ambiguous: true`

Several live providers share that display name (DevTools lists them as `name`, `name #2` and targets the one you picked). The error lists candidate `instanceId`s — call the tool again passing one of them as `provider`. You can see each provider's `instanceId` (and a `nameIsUnique` flag) in `get_provider_state`.

### `set_provider_value` returns `supported: false`

By design, v1 only writes **primitive** values (int/double/bool/String/null) into providers with a writable notifier (`StateProvider`, `NotifierProvider`). Plain / `FutureProvider` / `StreamProvider` providers, and providers whose state is an object or `AsyncValue`, cannot be set — use `invalidate_provider` instead.

### Two apps are running and tools hit the wrong one

Call `list_riverpod_apps` and pass the chosen `port` to every other tool. Each debug app binds the first free port in `8788`–`8797`. To tell them apart, give each one a name — `RiverpodDevToolsObserver(appName: 'shop')` — which `list_riverpod_apps` shows next to its `platform` and `pid`.

## JSON File Issues

### JSON file not found at runtime

**Symptoms**: App crashes with "Unable to load asset: lib/riverpod_dependencies.json"

**Solutions**:

1. Ensure the analyzer has been run:
   ```bash
   dart run riverpod_devtools:analyze
   ```

2. Verify the file exists:
   ```bash
   ls lib/riverpod_dependencies.json
   ```

3. Declare the file in `pubspec.yaml` assets:
   ```yaml
   flutter:
     assets:
       - lib/riverpod_dependencies.json
   ```

### JSON file outdated

**Symptoms**: Changes to providers not reflected in DevTools

**Solutions**:

1. Re-run the analyzer after making changes:
   ```bash
   dart run riverpod_devtools:analyze
   ```

2. Consider using watch mode during development:
   ```bash
   dart run riverpod_devtools:analyze --watch
   ```

3. Hot restart (not hot reload) after regenerating JSON

## Performance Issues

### Slow analysis times

**Symptoms**: `dart run riverpod_devtools:analyze` takes a long time.

**Solutions**:

1. Upgrade `riverpod_devtools`. Older versions semantically resolved every
   file (each file's transitive imports included), which took **minutes** on
   provider-heavy apps; current versions do a syntax-only parse, so even
   large projects finish in about a second. The first run still pays
   `dart run`'s one-time compile (~10–20s); later runs are fast.

2. The analyzer parses all `.dart` files in `lib/` (skipping `.g.dart` /
   `.freezed.dart`), so runtime scales with the amount of source, not with
   your dependency graph.

3. Use watch mode during development to avoid re-running manually:
   ```bash
   dart run riverpod_devtools:analyze --watch
   ```

4. The generated JSON file is small and loads quickly at app startup.

### DevTools UI lag with many providers

**Symptoms**: Extension UI becomes slow with many providers.

**Solutions**:

1. Use provider search/filter
2. Select specific providers instead of viewing all
3. Clear event log periodically
4. Check for memory leaks in app (disposed providers)

## Getting Help

If you encounter issues not covered here:

1. Check existing issues: [GitHub Issues](https://github.com/yutsuki3/riverpod_devtools/issues)
2. Provide the following information when reporting:
   - Flutter version (`flutter --version`)
   - Riverpod version
   - `riverpod_devtools` version
   - Minimal reproduction code
   - Generated `lib/riverpod_dependencies.json` (if relevant)
   - Console error messages

## Additional Resources

- [Riverpod Documentation](https://riverpod.dev)
- [DevTools Documentation](https://flutter.dev/devtools)
