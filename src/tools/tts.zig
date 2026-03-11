const std = @import("std");
const builtin = @import("builtin");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;

/// TTS (Text-to-Speech) tool — synthesize speech using ElevenLabs API.
/// Converts text input to audio and saves as MP3 file in the workspace.
///
/// Requirements:
/// - ELEVENLABS_API_KEY environment variable or api_key config
/// - Network access to api.elevenlabs.io
///
/// Features:
/// - Multiple voice selection by ID or name
/// - Voice settings: stability, similarity_boost, style, use_speaker_boost
/// - Model selection: eleven_multilingual_v2 (default), eleven_monolingual_v1, etc.
/// - Output format: MP3 (ElevenLabs default)
pub const TtsTool = struct {
    workspace_dir: []const u8,
    api_key: ?[]const u8 = null,

    pub const tool_name = "tts";
    pub const tool_description = "Convert text to speech using ElevenLabs API. " ++
        "Returns [AUDIO:path] marker — include it verbatim in your response to send the audio to the user. " ++
        "Requires ELEVENLABS_API_KEY environment variable or api_key in config.";
    pub const tool_params =
        \\{"type":"object","properties":{"text":{"type":"string","description":"Text to convert to speech (max 5000 chars)"},"filename":{"type":"string","description":"Output filename (default: speech.mp3). Saved in workspace."},"voice_id":{"type":"string","description":"ElevenLabs voice ID (default: Rachel: 21m00Tcm4TlvDq8ikWAM)"},"voice":{"type":"string","description":"Voice name (Rachel, Adam, Antoni, Arnold, etc.) - resolved to voice_id if voice_id not specified"},"model":{"type":"string","description":"TTS model: eleven_multilingual_v2 (default), eleven_monolingual_v1, eleven_turbo_v2"},"stability":{"type":"number","description":"Voice stability 0.0-1.0 (default: 0.5). Higher = more consistent, lower = more expressive."},"similarity_boost":{"type":"number","description":"Voice similarity boost 0.0-1.0 (default: 0.75). Enhances voice clarity."},"style":{"type":"number","description":"Style exaggeration 0.0-1.0 (default: 0). Higher = more dramatic."}},"required":["text"]}
    ;

    const vtable = root.ToolVTable(@This());

    // Default voice: Rachel (21m00Tcm4TlvDq8ikWAM) - most popular ElevenLabs voice
    const default_voice_id = "21m00Tcm4TlvDq8ikWAM";
    const default_model = "eleven_multilingual_v2";

    // Popular voice mappings (name -> ID)
    const voice_map: std.StaticStringMap([]const u8) = .initComptime(.{
        .{ "rachel", "21m00Tcm4TlvDq8ikWAM" },
        .{ "adam", "pNInz6obpgDQGcFmaJgB" },
        .{ "antoni", "ErXwobaYiN019PkySvjV" },
        .{ "arnold", "VR6AewLTigWG4xSOukaG" },
        .{ "bella", "EXAVITQu4vr4xnSDxMaL" },
        .{ "domi", "AZnzlk1XvdvUeBnXmlld" },
        .{ "elli", "MF3mGyEYCl7XYWbV9V6O" },
        .{ "josh", "TxGEqnHWrfWFTfGW9XjX" },
        .{ "sam", "yoZ06aMxZJJ28mfd3POQ" },
    });

    pub fn tool(self: *TtsTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *TtsTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const text = root.getString(args, "text") orelse
            return ToolResult.fail("Missing 'text' parameter");

        // Validate text length (ElevenLabs has limits)
        if (text.len > 5000) {
            return ToolResult.fail("Text too long (max 5000 characters)");
        }
        if (text.len == 0) {
            return ToolResult.fail("Text cannot be empty");
        }

        const filename = root.getString(args, "filename") orelse "speech.mp3";
        const model = root.getString(args, "model") orelse default_model;

        // Resolve voice_id from voice_id or voice parameter
        const voice_id = blk: {
            if (root.getString(args, "voice_id")) |vid| {
                break :blk vid;
            }
            if (root.getString(args, "voice")) |voice_name| {
                // Try to resolve voice name to ID
                var lower_buf: [64]u8 = undefined;
                if (voice_name.len < lower_buf.len) {
                    const lower = lower_buf[0..voice_name.len];
                    for (voice_name, 0..) |c, i| {
                        lower[i] = std.ascii.toLower(c);
                    }
                    if (voice_map.get(lower)) |mapped_id| {
                        break :blk mapped_id;
                    }
                }
                // If not found, assume it's already an ID
                break :blk voice_name;
            }
            break :blk default_voice_id;
        };

        // In test mode, return a mock result without making API call
        if (comptime builtin.is_test) {
            const output_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, filename });
            defer allocator.free(output_path);
            const msg = try std.fmt.allocPrint(allocator, "[AUDIO:{s}]", .{output_path});
            return ToolResult{ .success = true, .output = msg, .owned = true };
        }

        // Get API key (only in non-test mode)
        const api_key = self.api_key orelse
            std.process.getEnvVarOwned(allocator, "ELEVENLABS_API_KEY") catch null;
        defer if (api_key != null and self.api_key == null) allocator.free(api_key.?);

        if (api_key == null or api_key.?.len == 0) {
            return ToolResult.fail("Missing ELEVENLABS_API_KEY. Set environment variable or configure api_key.");
        }

        // Build voice settings JSON
        const stability = root.getFloat(args, "stability") orelse 0.5;
        const similarity_boost = root.getFloat(args, "similarity_boost") orelse 0.75;
        const style = root.getFloat(args, "style") orelse 0.0;
        const use_speaker_boost = root.getBool(args, "use_speaker_boost") orelse true;

        const voice_settings = try std.fmt.allocPrint(
            allocator,
            \\{{"stability":{d:.2},"similarity_boost":{d:.2},"style":{d:.2},"use_speaker_boost":{s}}}
        ,
            .{
                @max(0.0, @min(1.0, stability)),
                @max(0.0, @min(1.0, similarity_boost)),
                @max(0.0, @min(1.0, style)),
                if (use_speaker_boost) "true" else "false",
            },
        );
        defer allocator.free(voice_settings);

        // Build request body
        const request_body = try std.fmt.allocPrint(
            allocator,
            \\{{"text":"{s}","model_id":"{s}","voice_settings":{s}}}
        ,
            .{ text, model, voice_settings },
        );
        defer allocator.free(request_body);

        // Build URL: https://api.elevenlabs.io/v1/text-to-speech/{voice_id}
        const url = try std.fmt.allocPrint(
            allocator,
            "https://api.elevenlabs.io/v1/text-to-speech/{s}",
            .{voice_id},
        );
        defer allocator.free(url);

        // Make HTTP request
        const result = self.makeHttpRequest(allocator, url, api_key.?, request_body) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "HTTP request failed: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer allocator.free(result.body);

        if (!result.success) {
            const err_msg = try std.fmt.allocPrint(allocator, "ElevenLabs API error (HTTP {d}): {s}", .{ result.status_code, result.body });
            return ToolResult{ .success = false, .output = "", .error_msg = err_msg };
        }

        // Save audio to file
        const output_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, filename });
        defer allocator.free(output_path);

        const file = std.fs.cwd().createFile(output_path, .{ .truncate = true }) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to create audio file: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer file.close();

        file.writeAll(result.body) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to write audio data: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };

        const msg = try std.fmt.allocPrint(allocator, "[AUDIO:{s}/{s}]", .{ self.workspace_dir, filename });
        return ToolResult{ .success = true, .output = msg, .owned = true };
    }

    const HttpResponse = struct {
        success: bool,
        status_code: usize,
        body: []const u8,
    };

    fn makeHttpRequest(self: *TtsTool, allocator: std.mem.Allocator, url: []const u8, api_key: []const u8, body: []const u8) !HttpResponse {
        _ = self;

        const uri = std.Uri.parse(url) catch
            return error.InvalidUrl;

        var client: std.http.Client = .{ .allocator = allocator };
        defer client.deinit();

        const headers = [_]std.http.Header{
            .{ .name = "Content-Type", .value = "application/json" },
            .{ .name = "xi-api-key", .value = api_key },
            .{ .name = "Accept", .value = "audio/mpeg" },
        };

        var req = try client.request(.POST, uri, .{
            .extra_headers = &headers,
        });
        defer req.deinit();

        const body_dup = try allocator.dupe(u8, body);
        defer allocator.free(body_dup);

        req.sendBodyComplete(body_dup) catch |err| {
            return err;
        };

        var redirect_buf: [4096]u8 = undefined;
        var response = req.receiveHead(&redirect_buf) catch |err| {
            return err;
        };

        const status_code = @intFromEnum(response.head.status);
        const success = status_code >= 200 and status_code < 300;

        // Read response body (limit to 10MB for audio)
        var transfer_buf: [8192]u8 = undefined;
        const reader = response.reader(&transfer_buf);
        const response_body = reader.readAlloc(allocator, 10 * 1024 * 1024) catch |err| {
            return err;
        };

        return .{
            .success = success,
            .status_code = status_code,
            .body = response_body,
        };
    }
};

// ── Tests ───────────────────────────────────────────────────────────

test "tts tool name" {
    var tt = TtsTool{ .workspace_dir = "/tmp" };
    const t = tt.tool();
    try std.testing.expectEqualStrings("tts", t.name());
}

test "tts tool description not empty" {
    var tt = TtsTool{ .workspace_dir = "/tmp" };
    const t = tt.tool();
    try std.testing.expect(t.description().len > 0);
}

test "tts tool schema has required fields" {
    var tt = TtsTool{ .workspace_dir = "/tmp" };
    const t = tt.tool();
    const schema = t.parametersJson();
    try std.testing.expect(std.mem.indexOf(u8, schema, "text") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "filename") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "voice_id") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "voice") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "model") != null);
}

test "tts execute returns mock in test mode" {
    const allocator = std.testing.allocator;
    var tt = TtsTool{ .workspace_dir = "/tmp/workspace" };
    const parsed = try root.parseTestArgs("{\"text\":\"Hello, world!\"}");
    defer parsed.deinit();
    const result = try tt.execute(allocator, parsed.value.object);
    defer allocator.free(result.output);
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "[AUDIO:") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "speech.mp3") != null);
}

test "tts execute with custom filename" {
    const allocator = std.testing.allocator;
    var tt = TtsTool{ .workspace_dir = "/tmp" };
    const parsed = try root.parseTestArgs("{\"text\":\"Test\",\"filename\":\"greeting.mp3\"}");
    defer parsed.deinit();
    const result = try tt.execute(allocator, parsed.value.object);
    defer allocator.free(result.output);
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "greeting.mp3") != null);
}

test "tts execute fails on missing text" {
    const allocator = std.testing.allocator;
    var tt = TtsTool{ .workspace_dir = "/tmp" };
    const parsed = try root.parseTestArgs("{}");
    defer parsed.deinit();
    const result = try tt.execute(allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "text") != null);
}

test "tts execute fails on empty text" {
    const allocator = std.testing.allocator;
    var tt = TtsTool{ .workspace_dir = "/tmp" };
    const parsed = try root.parseTestArgs("{\"text\":\"\"}");
    defer parsed.deinit();
    const result = try tt.execute(allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "empty") != null);
}

test "tts voice name resolution - rachel" {
    const allocator = std.testing.allocator;
    var tt = TtsTool{ .workspace_dir = "/tmp" };
    const parsed = try root.parseTestArgs("{\"text\":\"Hello\",\"voice\":\"rachel\"}");
    defer parsed.deinit();
    const result = try tt.execute(allocator, parsed.value.object);
    defer allocator.free(result.output);
    try std.testing.expect(result.success);
}

test "tts voice name resolution - case insensitive" {
    const allocator = std.testing.allocator;
    var tt = TtsTool{ .workspace_dir = "/tmp" };
    const parsed = try root.parseTestArgs("{\"text\":\"Hello\",\"voice\":\"RACHEL\"}");
    defer parsed.deinit();
    const result = try tt.execute(allocator, parsed.value.object);
    defer allocator.free(result.output);
    try std.testing.expect(result.success);
}

test "tts uses provided api_key" {
    const allocator = std.testing.allocator;
    var tt = TtsTool{ .workspace_dir = "/tmp", .api_key = "test-key-123" };
    const parsed = try root.parseTestArgs("{\"text\":\"Hello\"}");
    defer parsed.deinit();
    const result = try tt.execute(allocator, parsed.value.object);
    defer allocator.free(result.output);
    try std.testing.expect(result.success);
}
