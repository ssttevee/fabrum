//! The terminal screen of `grid.zig` in a web page: the same `Terminal`
//! component, drawn in a canvas by the web platform. Click the grid to
//! focus it, then type.
//!
//!     zig build web   # then serve zig-out/web/grid/ with any static server
const fabrum = @import("fabrum");
const grid_example = @import("grid.zig");

pub const std_options = fabrum.app.platform.web.std_options;
pub const panic = fabrum.app.platform.web.panic;

comptime {
    fabrum.app.platform.web.exportApp(grid_example.Terminal, .{}, .{});
}
