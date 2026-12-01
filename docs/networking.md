# Networking: a portable HTTP and WebSocket client (design)

This page is a design. No code for it exists yet. It describes a later
package, here called `net`. The package gives an app one Zig API for HTTP and
WebSocket, with two back ends:

- Native: `std.http.Client` for HTTP, and a small WebSocket client on a
  `std.Io` stream.
- Web: `fetch` and `WebSocket`, through the async imports and the posts from
  JS that fabrum core already has (see [platforms](platforms.md#async-imports-on-the-web)).

The example in this page is a chat client. It loads the history with HTTP and
then listens on a WebSocket. Where the package lives is an open question (Q5
in the [roadmap](roadmap.md)). The design does not depend on the answer.

## Goals and limits

- One API. The app code for HTTP and WebSocket does not change per platform.
- Messages in, messages out. The app gets results as runtime messages and
  never blocks `update`.
- The web limits show in the API. A browser sets its own headers, enforces CORS
  and has no raw sockets. The API does not hide these limits. It allows only
  what both back ends can do.
- The package does not parse JSON, handle sign-in or keep tokens. The app does.

## HTTP

HTTP is one request and one reply. It maps to an async import with an
encoded argument. The package does the encoding.

```zig
pub const Request = struct {
    method: Method = .GET,
    url: []const u8,
    headers: []const Header = &.{},
    body: ?[]const u8 = null,
    /// Milliseconds for the whole request. Zero is no limit.
    timeout_ms: u32 = 0,
};

pub const Response = struct {
    status: u16,
    headers: []const Header,
    body: []const u8,
};

pub const Result = union(enum) {
    ok: Response, // any HTTP status, 404 included
    failed: Failure, // no response: network, timeout, CORS, abort
};

/// Starts a request. The result is posted to `handler`.
pub fn send(ctx: anytype, key: anytype, request: Request, handler: Handler(Result)) !void;
```

- `send` calls `ctx.runImportKey(key, Http, encode(request), reply)`. A
  small wrapper decodes the reply into a `Result`. The decode step is a
  task of the package, so the app handler takes a typed `Result`.
- A status 404 is a response, not a failure. This is the same on `fetch` and on
  `std.http.Client`.
- The web back end gives the function `tasks.net_http` to `start`. It builds
  a `fetch` call from the encoded request and returns the encoded response.
  The package ships this function as a JS file, like `tasks.js`.
- The body is bytes in both directions. A streamed body is not in the first
  version. A response limit (`max_body`) protects the memory of the app.
- The app cancels with `ctx.cancel(key)`. A canceled request posts nothing.
- Headers that a browser forbids (`Host`, `Cookie` and others) are an error on
  the web and are sent as given on a native platform. The package lists them and
  reports `error.ForbiddenHeader` on every platform, so a test on a native
  platform finds the problem.

## WebSocket

A WebSocket is a long-lived connection with many messages in each direction.
It is not one async import. It is a **connection**: an object that the app owns
and that posts messages to a handler until it closes.

```zig
pub const Event = union(enum) {
    open,
    text: []const u8,
    binary: []const u8,
    /// The connection ended. `code` and `reason` are from the close frame.
    closed: struct { code: u16, reason: []const u8, clean: bool },
    /// The connection is not usable. A `closed` event follows.
    failed: Failure,
    /// The send queue has room again (see "Back pressure").
    writable,
};

pub const Socket = struct {
    pub fn open(ctx: anytype, url: []const u8, options: Options, handler: Handler(Event)) !Socket;
    pub fn sendText(self: *Socket, text: []const u8) SendError!void;
    pub fn sendBinary(self: *Socket, bytes: []const u8) SendError!void;
    pub fn close(self: *Socket, code: u16, reason: []const u8) void;
};
```

- The app stores a `Socket` in its state. A `Socket` is a small handle: a number
  and a pointer to the connection table of the package.
- `Event` is the payload of one handler. The slices in an event are valid until
  `update` returns. The app copies what it keeps.
- A chat client opens the socket after sign-in. It sends text frames that hold
  JSON. It handles `.text` events in `update`.
- Subprotocols (`options.protocols`) and the URL query string work on both back
  ends. Custom headers do not work on a browser. A native back end rejects them
  too, for the same reason.

### How a stream of messages maps to runtime messages

Each incoming WebSocket message becomes one runtime message.

- Web: `ws.onmessage` calls `fabrum.post(handle, bytes)`. The handle comes from
  `interop.onPost`. The event kind is the first byte of the posted data (open,
  text, binary, closed, failed, writable). The package decodes the byte in a
  handler of its own, then posts an `Event` to the app. `Fabrum.post` runs the
  module through `enter`, so a frame runs after each message.
- Native: a reader thread (`Io.Group.concurrent`) reads frames and calls
  `Poster.post`. `Poster` is thread safe. The reader copies each frame, as the
  web path does.
- One socket gives its events in order. A runtime message queue keeps the order.
- A handler number is removed when the socket closes (`interop.offPost`), and
  also when the owner component goes away. A late message for a removed number
  does nothing.

### Back pressure

Both directions need a limit, or one slow side fills the memory of the other.

**Outgoing.** The app can send faster than the network takes.

- `send*` copies the data into a send queue. The queue has a byte limit
  (`options.send_buffer`, default 1 MiB). When the limit is full, `send*` returns
  `error.WouldBlock` and the data is not queued. Later, the socket posts
  `.writable` when the queue is below half of the limit.
- Web: the queue is the `WebSocket.bufferedAmount`. The JS side polls it with a
  timer while it is above the limit (the browser has no event for it).
- Native: the writer thread drains the queue. A condition on the queue posts
  `.writable`.

**Incoming.** The server can send faster than `update` runs.

- The browser `WebSocket` has no pause. The package counts the bytes that are
  posted and not yet delivered. If the count passes `options.receive_buffer`,
  the socket closes with code 1008 (policy) and posts `.failed(.overflow)`. The
  app decides on a larger limit, or on a protocol with credits.
- Native: the reader thread stops reading when the count passes the limit. TCP
  then pushes back on the server. This is real back pressure.
- A protocol with credits (the app tells the server how much to send) works on
  both back ends and needs nothing from the package.
- The package posts at most one message for each frame. It never merges frames,
  so the app sees the real boundaries.

### Reconnect

Reconnect is a policy. The package gives a helper, and the app can ignore it.

- `Options.reconnect` has `initial_ms`, `max_ms`, a factor and a jitter. The default
  is no reconnect.
- When a socket ends without a clean close, the package waits and opens a new
  connection. It posts `.closed` for the old connection and `.open` for the new.
  The timer uses the runtime timers (`ui.after`), so it works on the web and
  natively. The wait grows after each failure, and a successful open resets it.
- A reconnect keeps the handler and the options. It does not replay messages.
  The app does that, on `.open`: it asks the server for the messages after the last
  one that the app knows. A chat client does this with a message ID.
- `Socket.close` stops the reconnect. The page going offline (the `offline`
  event of the browser) pauses the timer until the page is online again.

## What fabrum core must provide

These parts exist after FW-015:

- Async imports with a name and bytes, cancel by key, and a fake page for tests.
- App imports in the same wasm module, and `fabrum.post` with
  `interop.onPost` for posts from JS.
- `Poster` for posts from threads on native platforms, and `ui.after` timers.

These parts are missing. Each is a small change in core:

1. **A stream import.** `runImport` gives one answer. A socket needs many events
   from one start. The package can use `onPost` today, but then the package must
   do the work that core does for tasks: tie the life of the connection to its
   owner, and cancel it when the owner goes away. A `ctx.runStream(Op, arg, handler)`
   in core would do this: it takes the same key and cancel rules and keeps
   the record until the stream ends or the owner is removed. Its handler takes
   many `Reply` values.
2. **Owner cleanup for handler numbers.** `interop.onPost` numbers are removed by the
   app today. A hook that removes them when the owner component is destroyed
   would prevent leaks.
3. **A binary reply.** `ImportReply` has bytes already. A frame kind byte is
   enough for the package, so no change is needed. A typed `Reply` with a tag
   would make the decode simpler, but this is optional.
4. **A limit on queued posts per source.** Back pressure on the incoming side
   needs the count of posts that were not delivered yet. Core knows the queue.
   It could give a `Poster` an optional budget, so the package does not count by
   itself.
5. **Page state in `Services`.** The `online` and `offline` state, so that the
   reconnect timer can pause. The `onPost` example in the `fetch` example does
   this in app code. A service would make it uniform.

None of these blocks the first version of the package. The first version can
ship HTTP on `runImportKey`, and a WebSocket on `onPost` with its own cleanup.

## Not in the first version

- Streaming request and response bodies, and server-sent events.
- HTTP/2 push, WebTransport, and raw TCP or UDP sockets.
- A cookie store, redirects control, and caching. The browser does these on the
  web. The native back end sends no cookies unless the app asks for it.
- Certificate pinning. A browser cannot do it. A native app can use the
  `std.http.Client` options.

## Tests

- A fake back end in the package, like the fake page of the harness. A test
  opens a socket, pushes events, fills the send queue and checks the
  messages.
- The web back end runs in Node with the fake page, and in the three browsers
  against a local server with a WebSocket echo.
- The native back end runs against the same local server.
