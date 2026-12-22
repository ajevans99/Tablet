# 0008: An MCP server for AI assistants

**Status:** accepted (December 2026)

## Context

People increasingly ask an AI assistant (Claude Code, Codex, VS Code's agent mode) about the
database they're looking at: "why is this row's total wrong?", "which orders have no customer?".
The assistant can't see Tablet's window, and pointing it at the file directly means a second
tool with its own access to the user's files, which a sandboxed app can't hand over anyway.

The [Model Context Protocol](https://modelcontextprotocol.io) is how these assistants call tools.
Tablet can serve one: the assistant reads the databases already open in Tablet's windows, through
the same read-only connections, and can point the user at rows in the window they're using.

## Decision

### The official Swift SDK, behind a small HTTP adapter

Tablet uses [modelcontextprotocol/swift-sdk](https://github.com/modelcontextprotocol/swift-sdk)
1.0 rather than its own protocol code. It serves both protocol eras: 2026-07-28, where each
request carries its own `_meta` and there's no handshake, and the `initialize` revisions
(2024-11-05 to 2025-11-25) that most assistants still use. It passes the protocol's conformance
suite, so Tablet doesn't track the spec itself.

The SDK's HTTP transports are framework-neutral: they take an `HTTPRequest` and return an
`HTTPResponse`, which may be a stream of server-sent events. Tablet supplies the socket:
`LocalHTTPServer` is an HTTP/1.1 server on Network.framework's `NWListener`, with keep-alive,
pipelining, chunked bodies, `Expect: 100-continue` (curl sends it for bodies over 1 KB), and
chunked streaming of event streams. It refuses requests it can't frame safely (both
`Content-Length` and `Transfer-Encoding`, or differing lengths) and limits headers to 64 KB and
bodies to 4 MB. SwiftNIO, which the SDK's examples use, is a large dependency for one loopback
endpoint that Network.framework already serves.

One `StatelessHTTPServerTransport` serves every client. The tools keep no state between calls,
so `initialize` clients don't need sessions: the transport answers `initialize` and later
requests alike. `GET` and `DELETE` get 405, as the spec says for a server without sessions.

The protocol code and tools live in the `TabletMCP` target of the SQLiteCore package, so
`swift test` runs them in CI, including end-to-end tests that drive the server over the loopback
interface with the SDK's own client in both eras.

### Off by default, local only, with a token

Settings ▸ MCP Server turns it on; nothing listens until then. When on:

- It listens on `127.0.0.1` only (port 47811 by default, changeable), so other machines can't
  connect. The app needs the `com.apple.security.network.server` entitlement for this.
- `OriginValidator.localhost` refuses requests whose `Origin` isn't a localhost origin (403) or
  whose `Host` isn't a loopback name (421). A web page can't reach the server, even through DNS
  rebinding.
- Every request needs `Authorization: Bearer <token>`. The token is 32 random bytes, made the
  first time the server starts and kept in Tablet's preferences; Settings copies it inside a
  ready-made configuration (an `mcpServers` JSON entry, or a `claude mcp add` command) and can
  reset it. Without it, any app on the Mac could read the open databases, sandboxed or not.

### Tools

| Tool | What it does |
|---|---|
| `list_databases` | The databases open in windows, frontmost first, with table counts and file details. |
| `list_tables` | Tables and views with column counts and approximate row counts. |
| `describe_table` | Columns, keys, indexes, triggers and the `CREATE` statement. |
| `run_query` | One statement that reads, its first rows (100 by default, at most 1,000). |
| `get_selection` | The frontmost window's table or query, sort, filters, focused cell and selected rows. |
| `show_in_tablet` | Shows a table, optionally filtered, or opens a query tab and runs it. |

The first five are marked read-only. A `database` argument takes a path, a file name or a name
without its extension, and defaults to the frontmost window's database. Only databases open in
Tablet can be read: the sandbox gives Tablet no others, and the tools don't open files.

Every call reads on a connection of its own, made from the window's connection and closed after
the call, so an assistant's query never waits behind the window or slows it down, and always
sees the current file. `run_query` uses `describeQuery` (decision 0006), which refuses statements
that write, and reads `limit + 1` rows to tell whether there were more. Values keep their types
in JSON; TEXT over 4,000 characters is cut short with its length, and a BLOB is its size, with
base64 when it's at most 1 KB. A query stops after 30 seconds: the call's task group interrupts
the connection, and the assistant gets an error it can act on.

Results are both `structuredContent` and the same JSON as text, for clients that read only text.

## Consequences

- An assistant can only see what the user opened, and can't change it; `show_in_tablet` changes
  what the window shows, never the database.
- `show_in_tablet` with `sql` adds a query to the window's saved queries, like ⌥⌘N would.
- `get_selection` reads the first 50 selected rows; the count covers all of them.
- The server stops when Tablet quits; assistants report it as unavailable until Tablet runs.

## Revisit when

- Assistants commonly support a local transport that needs no port and no token.
- People want resources (a database's schema as a document) or prompts, not just tools.
