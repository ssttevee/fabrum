# Networking: a portable HTTP and WebSocket client (design)

This page is a design. No code for the package exists yet. It describes a later
package, here called `net`. The core part that it needs, the stream import
(`Update.runStream`), exists. The package gives an app one Zig API for HTTP and
WebSocket, with two back ends:

- Native: `std.http.Client` for HTTP, and a small WebSocket client on a
  `std.Io` stream.
- Web: `fetch` and `WebSocket`, through the async imports and the streams that
  fabrum core already has (see [platforms](platforms.md#async-imports-on-the-web)
  and [streams](platforms.md#streams-on-the-web)).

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
It is not one async import. It is a **stream** (`Update.runStream`) with a
send path (`Update.streamSend`). The connection belongs to its owner, has a
key, and ends when the owner goes away or the app cancels it.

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
    /// Frames that the source dropped, as a count (see "Back pressure").
    dropped: u32,
};

pub const Socket = struct {
    pub fn open(ctx: anytype, key: anytype, url: []const u8, options: Options, handler: Handler(Event)) !Socket;
    pub fn sendText(self: *Socket, ctx: anytype, text: []const u8) SendError!void;
    pub fn sendBinary(self: *Socket, ctx: anytype, bytes: []const u8) SendError!void;
    pub fn close(self: *Socket, ctx: anytype, code: u16, reason: []const u8) void;
};
```

- `Socket` is a small handle: the key of the stream. `open` calls
  `ctx.runStreamKey(key, WebSocket, encode(url, options), stream_handler)`.
  `sendText` and `sendBinary` encode a frame (a kind byte and the data) and call
  `ctx.streamSend(key, frame)`. `close` sends a close frame the same way.
- The stream handler of the package decodes each `StreamEvent.item` into an
  `Event` and posts it to the handler of the app. A `StreamEvent.end` or
  `.failed` becomes `.closed` or `.failed`.
- `Event` is the payload of one handler. The slices in an event are valid until
  `update` returns. The app copies what it keeps.
- A chat client opens the socket after sign-in. It sends text frames that hold
  JSON. It handles `.text` events in `update`.
- Subprotocols (`options.protocols`) and the URL query string work on both back
  ends. Custom headers do not work on a browser. A native back end rejects them
  too, for the same reason.

### How the messages map to runtime messages

Each incoming WebSocket message becomes one stream item, and so one runtime
message.

- Web: the page function `streams.net_websocket` opens a `WebSocket`. In
  `ws.onmessage` it calls `emit` with the frame (the kind byte and the data).
  `onInput` gives the frames of `streamSend` to `ws.send`. The page function
  ends the stream when the socket closes.
- Native: the operation runs on a task thread. It reads frames from the
  connection and calls `stream.emit`. A second thread, or the same thread with
  `stream.takeInput`, writes the frames of `streamSend`.
- One socket gives its events in order. The runtime queue keeps the order. Nothing
  arrives after `ctx.cancel(key)`, and the connection is closed by the source
  when `emit` reports that the stream is closed.
- The life of the connection is tied to its owner by the stream record. No
  handler number needs a manual cleanup.

### Back pressure

Both directions need a limit, or one slow side fills the memory of the other.

**Outgoing.** The app can send faster than the network takes.

- `streamSend` copies the data into the input queue of the stream. The queue
  has a byte limit (`StreamBudget.input_bytes`; the package sets it from
  `options.send_buffer`, default 1 MiB). When it is full, `streamSend` returns
  `error.WouldBlock` and the data is not queued. The package maps this to
  `SendError.WouldBlock`. Later, it posts `.writable`.
- Web: the page also has `WebSocket.bufferedAmount`. The page function stops
  taking input while `bufferedAmount` is above the limit, and returns `1` from
  the input path through the queue limit. The browser has no event for the
  buffer, so a timer polls it.
- Native: the writer drains the input queue with `stream.waitInput`. When
  the queue is below half of the limit, the package posts `.writable`.

**Incoming.** The server can send faster than `update` runs. Each stream has a
budget of queued items and bytes (`StreamBudget.items`, `.bytes`; the package
sets them from `options.receive_buffer`).

- Native: the reader thread calls `stream.emit`. When the budget is full,
  `emit` waits, so the thread stops reading. TCP then pushes back on the
  server. This is real back pressure.
- Web: the browser `WebSocket` has no pause. The page function calls `emit`.
  When it returns `"full"`, the function can not keep the frame in the browser.
  It has two policies, set by `options.overflow`:
  - `.fail` (the default): the function closes the socket with code 1008
    (policy), and the stream fails with `.failed(.overflow)`. The app decides
    on a larger limit, or on a protocol with credits.
  - `.drop`: the function drops the frame and counts it. When `drained()` is
    resolved, it posts the next item as a `dropped` count, so the app sees the loss.
- A protocol with credits (the app tells the server how much to send) works on
  both back ends and needs nothing from the package.
- The package posts at most one event for each frame. It never merges frames,
  so the app sees the real boundaries.
- The same rules work for a server-sent event stream and a long poll. Their
  sources (a `fetch` body reader, an `EventSource`) can pause or not in the
  same way, so the adapter picks a policy.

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

These parts exist:

- Async imports with a name and bytes, cancel by key, and a fake page for tests
  (FW-015).
- Streams (FW-022): `Update.runStream`, `runStreamKey`, `Ui.taskStream` and
  `Update.streamSend`. They take the owner, key and cancel rules of imports.
  A stream gives items in order and never after a cancel. It has a budget of
  items and bytes. A native source waits when the budget is full. A page source
  gets `"full"` from `emit` and waits on `drained()`. The harness has a fake page
  for streams (`streamItem`, `streamEnd`, `streamsSent`).
- App imports in the same wasm module, and `fabrum.post` with
  `interop.onPost` for posts from JS.
- `Poster` for posts from threads on native platforms, and `ui.after` timers.

This part is missing and is a small change in core:

1. **Page state in `Services`.** The `online` and `offline` state, so that the
   reconnect timer can pause. The `onPost` example in the `fetch` example does
   this in app code. A service would make it uniform.

The first version of the package can ship HTTP on `runImportKey`, and a
WebSocket on `runStreamKey`.

## Not in the first version

- Streaming request and response bodies. A server-sent event adapter on `runStream` is possible later.
- HTTP/2 push, WebTransport, and raw TCP or UDP sockets.
- A cookie store, redirects control, and caching. The browser does these on the
  web. The native back end sends no cookies unless the app asks for it.
- Certificate pinning. A browser cannot do it. A native app can use the
  `std.http.Client` options.

## Tests

- The fake page of the harness (`Options.imports = .fake`) covers streams. A test
  opens a socket, pushes frames with `streamItem`, fills the input queue and checks
  the messages. The package does not need a fake back end of its own.
- The web back end runs in Node with the fake page, and in the three browsers
  against a local server with a WebSocket echo.
- The native back end runs against the same local server.
