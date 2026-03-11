const std = @import("std");
const builtin = @import("builtin");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;

/// Camera tool — capture photos using platform-native commands.
/// macOS: `imagesnap FILE` (requires: brew install imagesnap)
/// Linux: `fswebcam FILE` or `ffmpeg -f v4l2 -i /dev/video0 -frames:v 1 FILE`
pub const CameraTool = struct {
    workspace_dir: []const u8,

    pub const tool_name = "camera";
    pub const tool_description = "Capture a photo from the device camera. Returns [IMAGE:path] marker — include it verbatim in your response to send the image to the user.";
    pub const tool_params =
        \\{"type":"object","properties":{"filename":{"type":"string","description":"Optional filename (default: camera.png). Saved in workspace."},"device":{"type":"string","description":"Optional device path (Linux: /dev/video0, macOS: default camera)"},"quality":{"type":"string","enum":["low","medium","high"],"description":"Image quality (default: medium)"}}}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *CameraTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *CameraTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const filename = root.getString(args, "filename") orelse "camera.png";
        const device = root.getString(args, "device");
        const quality = root.getString(args, "quality") orelse "medium";

        // Build output path: workspace_dir/filename
        const output_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, filename });
        defer allocator.free(output_path);

        // In test mode, return a mock result without spawning a real process
        if (comptime builtin.is_test) {
            const msg = try std.fmt.allocPrint(allocator, "[IMAGE:{s}]", .{output_path});
            return ToolResult{ .success = true, .output = msg, .owned = true };
        }

        // Platform-specific camera capture command
        const result = switch (comptime builtin.os.tag) {
            .macos => try self.captureMacOS(allocator, output_path, quality),
            .linux => try self.captureLinux(allocator, output_path, device, quality),
            else => {
                return ToolResult.fail("Camera capture not supported on this platform");
            },
        };
        defer result.deinit(allocator);

        if (result.success) {
            const msg = try std.fmt.allocPrint(allocator, "[IMAGE:{s}/{s}]", .{ self.workspace_dir, filename });
            return ToolResult{ .success = true, .output = msg, .owned = true };
        }
        const err_msg = try std.fmt.allocPrint(allocator, "Camera capture failed: {s}", .{if (result.stderr.len > 0) result.stderr else "unknown error"});
        return ToolResult{ .success = false, .output = "", .error_msg = err_msg };
    }

    /// macOS camera capture using imagesnap
    fn captureMacOS(self: *CameraTool, allocator: std.mem.Allocator, output_path: []const u8, quality: []const u8) !process_util.RunResult {
        _ = self;
        _ = quality; // imagesnap doesn't support quality flags, but could use resolution

        // Try imagesnap first (brew install imagesnap)
        const argv: []const []const u8 = &.{ "imagesnap", "-q", output_path };
        const result = process_util.run(allocator, argv, .{}) catch {
            // If imagesnap fails, try alternative: using screencapture with window selection
            // or provide helpful error message
            const stderr = try allocator.dupe(u8, "imagesnap not found. Install with: brew install imagesnap");
            return process_util.RunResult{
                .success = false,
                .stdout = "",
                .stderr = stderr,
            };
        };
        return result;
    }

    /// Linux camera capture using fswebcam or ffmpeg
    fn captureLinux(self: *CameraTool, allocator: std.mem.Allocator, output_path: []const u8, device: ?[]const u8, quality: []const u8) !process_util.RunResult {
        const actual_device = device orelse "/dev/video0";

        // Map quality to resolution
        const resolution: []const u8 = if (std.mem.eql(u8, quality, "high"))
            "1920x1080"
        else if (std.mem.eql(u8, quality, "low"))
            "320x240"
        else
            "640x480";

        // Try fswebcam first (more common on Linux)
        const fswebcam_argv: []const []const u8 = &.{ "fswebcam", "-d", actual_device, "-r", resolution, "--no-banner", output_path };
        const fswebcam_result = process_util.run(allocator, fswebcam_argv, .{}) catch {
            // If fswebcam fails, try ffmpeg as fallback
            return self.captureLinuxFFmpeg(allocator, output_path, actual_device, resolution);
        };

        if (fswebcam_result.success) {
            return fswebcam_result;
        }
        fswebcam_result.deinit(allocator);

        // fswebcam found but failed, try ffmpeg
        return self.captureLinuxFFmpeg(allocator, output_path, actual_device, resolution);
    }

    /// Linux camera capture using ffmpeg (fallback)
    fn captureLinuxFFmpeg(self: *CameraTool, allocator: std.mem.Allocator, output_path: []const u8, device: []const u8, resolution: []const u8) !process_util.RunResult {
        _ = self;

        // Parse resolution into width and height
        var width: []const u8 = "640";
        var height: []const u8 = "480";
        if (std.mem.indexOf(u8, resolution, "x")) |sep_idx| {
            width = resolution[0..sep_idx];
            height = resolution[sep_idx + 1 ..];
        }

        const video_size = try std.fmt.allocPrint(allocator, "{s}x{s}", .{ width, height });

        const ffmpeg_argv: []const []const u8 = &.{
            "ffmpeg",
            "-f",
            "v4l2",
            "-video_size",
            video_size,
            "-i",
            device,
            "-frames:v",
            "1",
            "-y", // overwrite output
            output_path,
        };

        const result = process_util.run(allocator, ffmpeg_argv, .{}) catch {
            const stderr = try allocator.dupe(u8, "Neither fswebcam nor ffmpeg found. Install with: sudo apt install fswebcam ffmpeg");
            return process_util.RunResult{
                .success = false,
                .stdout = "",
                .stderr = stderr,
            };
        };
        return result;
    }
};

const process_util = @import("process_util.zig");

// ── Tests ───────────────────────────────────────────────────────────

test "camera tool name" {
    var ct = CameraTool{ .workspace_dir = "/tmp" };
    const t = ct.tool();
    try std.testing.expectEqualStrings("camera", t.name());
}

test "camera tool schema has filename" {
    var ct = CameraTool{ .workspace_dir = "/tmp" };
    const t = ct.tool();
    const schema = t.parametersJson();
    try std.testing.expect(std.mem.indexOf(u8, schema, "filename") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "device") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "quality") != null);
}

test "camera execute returns mock in test mode" {
    const allocator = std.testing.allocator;
    var ct = CameraTool{ .workspace_dir = "/tmp/workspace" };
    const parsed = try root.parseTestArgs("{}");
    defer parsed.deinit();
    const result = try ct.execute(allocator, parsed.value.object);
    defer allocator.free(result.output);
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "[IMAGE:") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "camera.png") != null);
}

test "camera execute with custom filename" {
    const allocator = std.testing.allocator;
    var ct = CameraTool{ .workspace_dir = "/tmp" };
    const parsed = try root.parseTestArgs("{\"filename\":\"photo.png\"}");
    defer parsed.deinit();
    const result = try ct.execute(allocator, parsed.value.object);
    defer allocator.free(result.output);
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "photo.png") != null);
}

test "camera execute with quality setting" {
    const allocator = std.testing.allocator;
    var ct = CameraTool{ .workspace_dir = "/tmp" };
    const parsed = try root.parseTestArgs("{\"filename\":\"hq.png\",\"quality\":\"high\"}");
    defer parsed.deinit();
    const result = try ct.execute(allocator, parsed.value.object);
    defer allocator.free(result.output);
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "hq.png") != null);
}
