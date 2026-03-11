const std = @import("std");
const builtin = @import("builtin");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;

/// Screen recording tool — capture screen video using platform-native commands.
/// macOS: `ffmpeg -f avfoundation -i "1" -t DURATION FILE` or `screencapture -v FILE`
/// Linux: `ffmpeg -f x11grab -i :0.0 -t DURATION FILE`
///
/// Note: Recording is time-limited. For long recordings, use larger duration parameter.
/// The tool blocks until recording completes.
pub const ScreenRecordTool = struct {
    workspace_dir: []const u8,

    pub const tool_name = "screen_record";
    pub const tool_description = "Record the screen as a video. Returns [VIDEO:path] marker — include it verbatim in your response to send the video to the user.";
    pub const tool_params =
        \\{"type":"object","properties":{"filename":{"type":"string","description":"Optional filename (default: screen_record.mp4). Saved in workspace."},"duration":{"type":"integer","description":"Recording duration in seconds (default: 5, max: 60)"},"quality":{"type":"string","enum":["low","medium","high"],"description":"Video quality (default: medium)"},"audio":{"type":"boolean","description":"Include system audio (default: false, macOS only)"}}}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *ScreenRecordTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *ScreenRecordTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const filename = root.getString(args, "filename") orelse "screen_record.mp4";
        const duration_raw = root.getInt(args, "duration") orelse 5;
        const quality = root.getString(args, "quality") orelse "medium";
        const audio = root.getBool(args, "audio") orelse false;

        // Clamp duration to max 60 seconds
        const duration: u32 = @intCast(@min(@max(duration_raw, 1), 60));

        // Build output path: workspace_dir/filename
        const output_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, filename });
        defer allocator.free(output_path);

        // In test mode, return a mock result without spawning a real process
        if (comptime builtin.is_test) {
            const msg = try std.fmt.allocPrint(allocator, "[VIDEO:{s}]", .{output_path});
            return ToolResult{ .success = true, .output = msg, .owned = true };
        }

        // Platform-specific screen recording command
        const result = switch (comptime builtin.os.tag) {
            .macos => try self.recordMacOS(allocator, output_path, duration, quality, audio),
            .linux => try self.recordLinux(allocator, output_path, duration, quality),
            else => {
                return ToolResult.fail("Screen recording not supported on this platform");
            },
        };
        defer result.deinit(allocator);

        if (result.success) {
            const msg = try std.fmt.allocPrint(allocator, "[VIDEO:{s}/{s}]", .{ self.workspace_dir, filename });
            return ToolResult{ .success = true, .output = msg, .owned = true };
        }
        const err_msg = try std.fmt.allocPrint(allocator, "Screen recording failed: {s}", .{if (result.stderr.len > 0) result.stderr else "unknown error"});
        return ToolResult{ .success = false, .output = "", .error_msg = err_msg };
    }

    /// macOS screen recording using ffmpeg (preferred) or screencapture
    fn recordMacOS(self: *ScreenRecordTool, allocator: std.mem.Allocator, output_path: []const u8, duration: u32, quality: []const u8, audio: bool) !process_util.RunResult {

        // Map quality to video settings
        const crf: []const u8 = if (std.mem.eql(u8, quality, "high"))
            "18"
        else if (std.mem.eql(u8, quality, "low"))
            "35"
        else
            "23";

        const duration_str = try std.fmt.allocPrint(allocator, "{}", .{duration});
        defer allocator.free(duration_str);

        // Try ffmpeg with avfoundation first
        // Note: "1" in avfoundation typically refers to screen capture device
        if (audio) {
            // With audio capture (requires screen audio device setup)
            const argv: []const []const u8 = &.{
                "ffmpeg",
                "-f",
                "avfoundation",
                "-framerate",
                "30",
                "-i",
                "1:0", // screen:audio
                "-t",
                duration_str,
                "-c:v",
                "libx264",
                "-crf",
                crf,
                "-preset",
                "ultrafast",
                "-c:a",
                "aac",
                "-y",
                output_path,
            };
            const result = process_util.run(allocator, argv, .{}) catch {
                return self.recordMacOSScreencapture(allocator, output_path, duration);
            };
            if (result.success) return result;
            result.deinit(allocator);
        } else {
            // Video only
            const argv: []const []const u8 = &.{
                "ffmpeg",
                "-f",
                "avfoundation",
                "-framerate",
                "30",
                "-i",
                "1", // screen only
                "-t",
                duration_str,
                "-c:v",
                "libx264",
                "-crf",
                crf,
                "-preset",
                "ultrafast",
                "-y",
                output_path,
            };
            const result = process_util.run(allocator, argv, .{}) catch {
                return self.recordMacOSScreencapture(allocator, output_path, duration);
            };
            if (result.success) return result;
            result.deinit(allocator);
        }

        // Fallback to screencapture
        return self.recordMacOSScreencapture(allocator, output_path, duration);
    }

    /// macOS fallback using native screencapture (video only)
    fn recordMacOSScreencapture(self: *ScreenRecordTool, allocator: std.mem.Allocator, output_path: []const u8, duration: u32) !process_util.RunResult {
        _ = self;

        const duration_str = try std.fmt.allocPrint(allocator, "{}", .{duration});
        defer allocator.free(duration_str);

        // screencapture -v is for video recording (macOS 14+)
        // -T sets duration, -D sets display
        const argv: []const []const u8 = &.{
            "screencapture",
            "-v",
            "-T",
            duration_str,
            "-D",
            "1",
            output_path,
        };

        const result = process_util.run(allocator, argv, .{}) catch {
            const stderr = try allocator.dupe(u8, "ffmpeg not found and screencapture video recording failed. Install ffmpeg: brew install ffmpeg");
            return process_util.RunResult{
                .success = false,
                .stdout = "",
                .stderr = stderr,
            };
        };
        return result;
    }

    /// Linux screen recording using ffmpeg with x11grab
    fn recordLinux(self: *ScreenRecordTool, allocator: std.mem.Allocator, output_path: []const u8, duration: u32, quality: []const u8) !process_util.RunResult {
        _ = self;

        // Map quality to video settings
        const crf: []const u8 = if (std.mem.eql(u8, quality, "high"))
            "18"
        else if (std.mem.eql(u8, quality, "low"))
            "35"
        else
            "23";

        const duration_str = try std.fmt.allocPrint(allocator, "{}", .{duration});
        defer allocator.free(duration_str);

        // Use ffmpeg with x11grab for Linux screen capture
        const argv: []const []const u8 = &.{
            "ffmpeg",
            "-f",
            "x11grab",
            "-framerate",
            "30",
            "-i",
            ":0.0",
            "-t",
            duration_str,
            "-c:v",
            "libx264",
            "-crf",
            crf,
            "-preset",
            "ultrafast",
            "-y",
            output_path,
        };

        const result = process_util.run(allocator, argv, .{}) catch {
            const stderr = try allocator.dupe(u8, "ffmpeg not found. Install with: sudo apt install ffmpeg");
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

test "screen_record tool name" {
    var srt = ScreenRecordTool{ .workspace_dir = "/tmp" };
    const t = srt.tool();
    try std.testing.expectEqualStrings("screen_record", t.name());
}

test "screen_record tool schema has required fields" {
    var srt = ScreenRecordTool{ .workspace_dir = "/tmp" };
    const t = srt.tool();
    const schema = t.parametersJson();
    try std.testing.expect(std.mem.indexOf(u8, schema, "filename") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "duration") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "quality") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "audio") != null);
}

test "screen_record execute returns mock in test mode" {
    const allocator = std.testing.allocator;
    var srt = ScreenRecordTool{ .workspace_dir = "/tmp/workspace" };
    const parsed = try root.parseTestArgs("{}");
    defer parsed.deinit();
    const result = try srt.execute(allocator, parsed.value.object);
    defer allocator.free(result.output);
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "[VIDEO:") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "screen_record.mp4") != null);
}

test "screen_record execute with custom filename" {
    const allocator = std.testing.allocator;
    var srt = ScreenRecordTool{ .workspace_dir = "/tmp" };
    const parsed = try root.parseTestArgs("{\"filename\":\"demo.mp4\"}");
    defer parsed.deinit();
    const result = try srt.execute(allocator, parsed.value.object);
    defer allocator.free(result.output);
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "demo.mp4") != null);
}

test "screen_record execute with duration" {
    const allocator = std.testing.allocator;
    var srt = ScreenRecordTool{ .workspace_dir = "/tmp" };
    const parsed = try root.parseTestArgs("{\"duration\":10}");
    defer parsed.deinit();
    const result = try srt.execute(allocator, parsed.value.object);
    defer allocator.free(result.output);
    try std.testing.expect(result.success);
}

test "screen_record execute with quality setting" {
    const allocator = std.testing.allocator;
    var srt = ScreenRecordTool{ .workspace_dir = "/tmp" };
    const parsed = try root.parseTestArgs("{\"quality\":\"high\"}");
    defer parsed.deinit();
    const result = try srt.execute(allocator, parsed.value.object);
    defer allocator.free(result.output);
    try std.testing.expect(result.success);
}

test "screen_record execute with audio setting" {
    const allocator = std.testing.allocator;
    var srt = ScreenRecordTool{ .workspace_dir = "/tmp" };
    const parsed = try root.parseTestArgs("{\"audio\":true,\"duration\":3}");
    defer parsed.deinit();
    const result = try srt.execute(allocator, parsed.value.object);
    defer allocator.free(result.output);
    try std.testing.expect(result.success);
}
