# Security Policy

## Supported versions

Security fixes go into the latest published release of `riverpod_devtools`.

## Reporting a vulnerability

Please **do not open a public issue** for a vulnerability. Report it privately
through GitHub's
[private vulnerability reporting](https://github.com/yutsuki3/riverpod_devtools/security/advisories/new)
with the affected version, how to reproduce it, and its impact.

## Scope and threat model

`riverpod_devtools` is a debugging tool. In **debug builds only**, the observer
opens a local HTTP server (`127.0.0.1`, ports 8788–8797) for the bundled MCP
server. By design:

- It refuses requests from web pages (`Origin` header) and DNS rebinding
  (non-loopback `Host` header). A way around either is a vulnerability.
- It has no authentication. Other processes on the same machine (on Android,
  other apps on the same device) can read provider values and, with the
  default `McpAccess.readWrite`, invalidate or set providers. Apps can limit
  this with `mcpAccess` and `redactValue` (`readOnly` stops changes, not
  reads), or open the port only for developers who opt in; see
  [MCP.md](packages/riverpod_devtools/MCP.md#security).
- There is no HTTP server or MCP access in profile or release builds, or on
  the web. Any way to reach one there would be a vulnerability. (DevTools
  itself, over the authenticated VM service, can still show provider events
  in profile mode.)
