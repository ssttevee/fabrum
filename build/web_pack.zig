//! A build tool for `zig build web`: it makes the PWA files of one web
//! example from the templates in `src/app/platform/web/pwa/`.
//!
//!     web_pack <out_dir> <title> <sw_template> <manifest_template> <file>...
//!
//! A `<file>` is a path, or `name=path` for a file that is published under
//! another name.
//!
//! It writes `sw.js` and `manifest.webmanifest` into `out_dir`. The service
//! worker caches `./`, the manifest and each `<file>` by its base name. Its
//! version is a hash of the names and the contents of the files and the
//! templates, so a new build gets a new cache and the old cache is deleted.
const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 6) {
        std.log.err("usage: web_pack <out_dir> <title> <sw_template> <manifest_template> <file>...", .{});
        std.process.exit(2);
    }
    const out_dir = args[1];
    const title = args[2];
    const cwd = std.Io.Dir.cwd();

    const sw_template = try cwd.readFileAlloc(io, args[3], gpa, .limited(1 << 20));
    defer gpa.free(sw_template);
    const manifest_template = try cwd.readFileAlloc(io, args[4], gpa, .limited(1 << 20));
    defer gpa.free(manifest_template);

    var hasher: std.crypto.hash.sha2.Sha256 = .init(.{});
    hasher.update(sw_template);
    hasher.update(manifest_template);
    hasher.update(title);
    var files: std.Io.Writer.Allocating = .init(gpa);
    defer files.deinit();
    try files.writer.writeAll("\"./\", \"manifest.webmanifest\"");
    for (args[5..]) |arg| {
        // `name=path` publishes the file under another name than its own
        const split = std.mem.indexOfScalar(u8, arg, '=');
        const path = if (split) |i| arg[i + 1 ..] else arg;
        const name = if (split) |i| arg[0..i] else std.fs.path.basename(arg);
        const bytes = try cwd.readFileAlloc(io, path, gpa, .limited(64 << 20));
        defer gpa.free(bytes);
        hasher.update(name);
        hasher.update(bytes);
        try files.writer.print(", \"{s}\"", .{name});
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    var version_buffer: [16]u8 = undefined;
    const version = try std.fmt.bufPrint(&version_buffer, "{x}", .{digest[0..8]});

    try cwd.createDirPath(io, out_dir);
    var out = try cwd.openDir(io, out_dir, .{});
    defer out.close(io);

    const sw = try replace(gpa, sw_template, &.{
        .{ "__VERSION__", version },
        .{ "__FILES__", files.written() },
    });
    defer gpa.free(sw);
    try out.writeFile(io, .{ .sub_path = "sw.js", .data = sw });

    const manifest = try replace(gpa, manifest_template, &.{.{ "__TITLE__", title }});
    defer gpa.free(manifest);
    try out.writeFile(io, .{ .sub_path = "manifest.webmanifest", .data = manifest });
}

fn replace(gpa: std.mem.Allocator, template: []const u8, pairs: []const [2][]const u8) ![]u8 {
    var current = try gpa.dupe(u8, template);
    for (pairs) |pair| {
        const next = try std.mem.replaceOwned(u8, gpa, current, pair[0], pair[1]);
        gpa.free(current);
        current = next;
    }
    return current;
}
