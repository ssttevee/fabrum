//! The stream example of `stream.zig` in a web page: the same `Lines`
//! component. The source of lines is the page function `streams.ticks`
//! (see `web/stream.html`). Each result goes to the console as a line that
//! starts with `svc ` (the browser tests read them).
//!
//!     zig build web   # then serve zig-out/web/ and open stream/
const fabrum = @import("fabrum");
const stream = @import("stream.zig");
const web = fabrum.app.platform.web;

pub const std_options: @import("std").Options = blk: {
    var options = web.std_options;
    options.log_level = .info;
    break :blk options;
};
pub const panic = web.panic;

comptime {
    web.exportApp(stream.Lines, .{}, .{});
}
