//! The counter of `counter.zig` in a web page: the same `Counter`
//! component, with the web platform's drawn buttons. A web module has no
//! `main`: this root file exports the app, and the page's script
//! (`fabrum.js`) runs it.
//!
//!     zig build web   # then serve zig-out/web/counter/ with any static server
const fabrum = @import("fabrum");
const counter = @import("counter.zig");

pub const std_options = fabrum.app.platform.web.std_options;
pub const panic = fabrum.app.platform.web.panic;

comptime {
    fabrum.app.platform.web.exportApp(counter.Counter, .{ .step = 1 }, .{});
}
