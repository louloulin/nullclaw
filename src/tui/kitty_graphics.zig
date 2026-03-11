//! Kitty Graphics Protocol implementation
//! Supports displaying images in terminals that support the Kitty graphics protocol
//! See: https://sw.kovidgoyal.net/kitty/graphics-protocol/

const std = @import("std");

/// Kitty graphics protocol commands
pub const KittyGraphics = struct {
    /// Transmission methods
    pub const Transmission = enum {
        file,    // 'T' - file transfer
        direct,  // 't' - direct (for small images)
    };

    /// Image format codes for Kitty protocol
    pub const Format = enum(u8) {
        png,
        jpeg,
        gif,
        webp,
        svg,
    };

    /// Get the format code for the enum value
    pub fn formatCode(f: Format) u8 {
        return switch (f) {
            .png => 24,
            .jpeg => 26,
            .gif => 27,
            .webp => 28,
            .svg => 32,
        };
    }

    /// Create a graphics command to display an image
    /// Caller owns the returned memory
    pub fn createImageCommand(
        allocator: std.mem.Allocator,
        id: u32,
        width: u32,
        height: u32,
        data: []const u8,
        format: Format,
        transmission: Transmission,
    ) ![]const u8 {
        // Encode data as base64
        const base64_encoded = try std.base64.standardEncoder.encode(allocator, data);
        defer allocator.free(base64_encoded);

        // Build the command
        // Format: ESC_Ga=Tf=24i=<id>s=<width>v=<height>d=<base64_data>ESC_BACKSLASH
        const transm_char: u8 = switch (transmission) {
            .file => 'T',
            .direct => 't',
        };

        // First, create the header (without data)
        const header = try std.fmt.allocPrint(
            allocator,
            "\x1b_Ga={c}f={d}i={d}s={d}v={d}",
            .{ transm_char, @intFromEnum(format), id, width, height }
        );
        defer allocator.free(header);

        // Combine header with base64 data
        const full_cmd = try std.fmt.allocPrint(
            allocator,
            "{s}d={s}\x1b\\",
            .{ header, base64_encoded }
        );

        return full_cmd;
    }

    /// Delete a specific image by ID
    /// Buffer size 32 is sufficient for format "\x1b_Gd=<u32>\x1b\\" (max 20 chars)
    pub fn deleteImage(id: u32) [32]u8 {
        var buf: [32]u8 = undefined;
        // Safety: buffer size verified sufficient for all u32 values
        const len = std.fmt.bufPrint(&buf, "\x1b_Gd={d}\x1b\\", .{id}) catch unreachable;
        std.debug.assert(len.len <= buf.len);
        return buf[0..len].*;
    }

    /// Delete all images
    pub const delete_all_images = "\x1b_Ga=d\x1b\\";

    /// Query terminal for graphics support
    pub const query_support = "\x1b_Gq?q\x1b\\";

    /// Check if a terminal likely supports Kitty graphics protocol
    /// This is a heuristic check based on common supported terminals
    pub fn supportsKittyGraphics() bool {
        // Check KITTY_WINDOW_ID environment variable (set by Kitty terminal)
        if (std.os.getenv("KITTY_WINDOW_ID") != null) {
            return true;
        }

        // Check TERMINAL environment variable
        const term = std.os.getenv("TERMINAL") orelse "";
        if (std.mem.eql(u8, term, "kitty")) {
            return true;
        }

        // Check TERM environment variable for known compatible terminals
        const term_program = std.os.getenv("TERM") orelse "";
        // Some terminals claim xterm-kitty compatibility
        if (std.mem.containsAtLeast(u8, term_program, 8, "xterm-")) {
            // Check if it's specifically xterm-kitty
            if (std.mem.endsWith(u8, term_program, "kitty")) {
                return true;
            }
        }

        return false;
    }

    /// Image data structure for storing cached images
    pub const Image = struct {
        id: u32,
        width: u32,
        height: u32,
        data: []const u8,
        format: Format,
    };
};

/// Helper to load an image from file and create a Kitty graphics command
pub fn loadAndCreateImageCommand(
    allocator: std.mem.Allocator,
    path: []const u8,
    id: u32,
    width: u32,
    height: u32,
) ![]const u8 {
    // Read the image file
    const file = try std.fs.cwd().openFile(path, .{});
    defer file.close();

    const file_size = try file.getEndPos();
    const image_data = try allocator.alloc(u8, file_size);
    defer allocator.free(image_data);

    const bytes_read = try file.readAll(image_data);
    if (bytes_read != file_size) {
        return error.IncompleteRead;
    }

    // Determine format from file extension
    var format_code: u8 = 24; // default to png
    if (std.mem.endsWith(u8, path, ".jpg") or std.mem.endsWith(u8, path, ".jpeg")) {
        format_code = 26;
    } else if (std.mem.endsWith(u8, path, ".gif")) {
        format_code = 27;
    } else if (std.mem.endsWith(u8, path, ".webp")) {
        format_code = 28;
    } else if (std.mem.endsWith(u8, path, ".svg")) {
        format_code = 32;
    }

    const format: KittyGraphics.Format = @enumFromInt(format_code);

    return try KittyGraphics.createImageCommand(
        allocator,
        id,
        width,
        height,
        image_data,
        format,
        .file,
    );
}

test "KittyGraphics supportsKittyGraphics" {
    // This test just checks the function exists and can be called
    const result = KittyGraphics.supportsKittyGraphics();
    _ = result;
}

test "KittyGraphics delete command" {
    const cmd = KittyGraphics.deleteImage(1);
    const expected = "\x1b_Gd=1\x1b\\";
    try std.testing.expectEqualSlices(u8, expected, &cmd);
}
