const std = @import("std");
const builtin = @import("builtin");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;

/// Whisper STT (Speech-to-Text) tool — transcribe audio using OpenAI Whisper API.
/// Accepts audio files and returns transcribed text.
///
/// Requirements:
/// - OPENAI_API_KEY environment variable or api_key config
/// - Network access to api.openai.com
/// - Audio file in workspace (or absolute path)
///
/// Features:
/// - Multiple audio formats: mp3, mp4, mpeg, mpga, m4a, wav, webm
/// - Language specification for better accuracy
/// - Model selection: whisper-1 (default)
/// - Response formats: json (default), text, srt, verbose_json, vtt
/// - Timestamp granularities for verbose_json
pub const WhisperTool = struct {
    workspace_dir: []const u8,
    api_key: ?[]const u8 = null,

    pub const tool_name = "whisper";
    pub const tool_description = "Transcribe audio files using OpenAI Whisper API. " ++
        "Supports mp3, mp4, mpeg, mpga, m4a, wav, webm formats. " ++
        "Returns transcribed text. Requires OPENAI_API_KEY environment variable or api_key in config.";
    pub const tool_params =
        \\{"type":"object","properties":{"file":{"type":"string","description":"Path to audio file (relative to workspace or absolute)"},"language":{"type":"string","description":"ISO-639-1 language code (e.g., en, zh, es) for better accuracy"},"model":{"type":"string","description":"Whisper model: whisper-1 (default)"},"response_format":{"type":"string","description":"Output format: json (default), text, srt, verbose_json, vtt"},"temperature":{"type":"number","description":"Sampling temperature 0.0-1.0 (default: 0). Higher = more random."},"prompt":{"type":"string","description":"Optional prompt to guide transcription style"}},"required":["file"]}
    ;

    const vtable = root.ToolVTable(@This());

    // Supported audio extensions
    const supported_extensions = [_][]const u8{ "mp3", "mp4", "mpeg", "mpga", "m4a", "wav", "webm" };

    const default_model = "whisper-1";
    const api_url = "https://api.openai.com/v1/audio/transcriptions";

    pub fn tool(self: *WhisperTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *WhisperTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const file_path = root.getString(args, "file") orelse
            return ToolResult.fail("Missing 'file' parameter");

        // Resolve file path
        const resolved_path: []const u8 = if (std.fs.path.isAbsolute(file_path))
            file_path
        else
            blk: {
                break :blk try std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, file_path });
            };
        defer if (!std.fs.path.isAbsolute(file_path)) allocator.free(resolved_path);

        // Validate file extension
        const ext = std.fs.path.extension(resolved_path);
        if (ext.len == 0) {
            return ToolResult.fail("File has no extension");
        }
        const ext_lower = ext[1..]; // Skip the dot
        var is_supported = false;
        for (supported_extensions) |supported| {
            if (std.ascii.eqlIgnoreCase(ext_lower, supported)) {
                is_supported = true;
                break;
            }
        }
        if (!is_supported) {
            const msg = try std.fmt.allocPrint(allocator, "Unsupported audio format: {s}. Supported: mp3, mp4, mpeg, mpga, m4a, wav, webm", .{ext});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        }

        // Read audio file
        const audio_data = std.fs.cwd().readFileAlloc(allocator, resolved_path, 25 * 1024 * 1024) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to read audio file: {} (max 25MB)", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer allocator.free(audio_data);

        // Get API key
        const api_key = self.api_key orelse
            std.process.getEnvVarOwned(allocator, "OPENAI_API_KEY") catch null;
        defer if (api_key != null and self.api_key == null) allocator.free(api_key.?);

        if (api_key == null or api_key.?.len == 0) {
            return ToolResult.fail("Missing OPENAI_API_KEY. Set environment variable or configure api_key.");
        }

        // In test mode, return a mock result without making API call
        if (comptime builtin.is_test) {
            const msg = try std.fmt.allocPrint(allocator, "Transcription of {s}: This is a test transcription.", .{file_path});
            return ToolResult{ .success = true, .output = msg };
        }

        // Get optional parameters
        const model = root.getString(args, "model") orelse default_model;
        const language = root.getString(args, "language");
        const response_format = root.getString(args, "response_format") orelse "json";
        const temperature = root.getFloat(args, "temperature");
        const prompt = root.getString(args, "prompt");

        // Build multipart form data
        const boundary = "----NullClawWhisperBoundary7hG9kL2mN";
        const multipart_body = self.buildMultipartBody(
            allocator,
            boundary,
            .{
                .file_name = std.fs.path.basename(resolved_path),
                .file_data = audio_data,
                .file_ext = ext_lower,
                .model = model,
                .language = language,
                .response_format = response_format,
                .temperature = temperature,
                .prompt = prompt,
            },
        ) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to build request: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer allocator.free(multipart_body);

        // Make HTTP request
        const result = self.makeHttpRequest(allocator, api_key.?, boundary, multipart_body) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "HTTP request failed: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer allocator.free(result.body);

        if (!result.success) {
            const err_msg = try std.fmt.allocPrint(allocator, "OpenAI Whisper API error (HTTP {d}): {s}", .{ result.status_code, result.body });
            return ToolResult{ .success = false, .output = "", .error_msg = err_msg };
        }

        // Parse response based on format
        const output = if (std.mem.eql(u8, response_format, "text"))
            try allocator.dupe(u8, result.body)
        else if (std.mem.eql(u8, response_format, "json") or std.mem.eql(u8, response_format, "verbose_json"))
            parseJsonResponse(allocator, result.body) catch
                try allocator.dupe(u8, result.body)
        else
            try allocator.dupe(u8, result.body);

        return ToolResult{ .success = true, .output = output };
    }

    const MultipartParams = struct {
        file_name: []const u8,
        file_data: []const u8,
        file_ext: []const u8,
        model: []const u8,
        language: ?[]const u8,
        response_format: []const u8,
        temperature: ?f64,
        prompt: ?[]const u8,
    };

    fn buildMultipartBody(self: *WhisperTool, allocator: std.mem.Allocator, boundary: []const u8, params: MultipartParams) ![]const u8 {
        _ = self;
        var body: std.ArrayList(u8) = .{};
        errdefer body.deinit(allocator);

        const writer = body.writer(allocator);

        // Add file part
        try writer.print("--{s}\r\n", .{boundary});
        try writer.print("Content-Disposition: form-data; name=\"file\"; filename=\"{s}\"\r\n", .{params.file_name});
        try writer.print("Content-Type: audio/{s}\r\n\r\n", .{params.file_ext});
        try writer.writeAll(params.file_data);
        try writer.writeAll("\r\n");

        // Add model field
        try writer.print("--{s}\r\n", .{boundary});
        try writer.print("Content-Disposition: form-data; name=\"model\"\r\n\r\n{s}\r\n", .{params.model});

        // Add language if specified
        if (params.language) |lang| {
            try writer.print("--{s}\r\n", .{boundary});
            try writer.print("Content-Disposition: form-data; name=\"language\"\r\n\r\n{s}\r\n", .{lang});
        }

        // Add response_format
        try writer.print("--{s}\r\n", .{boundary});
        try writer.print("Content-Disposition: form-data; name=\"response_format\"\r\n\r\n{s}\r\n", .{params.response_format});

        // Add temperature if specified
        if (params.temperature) |temp| {
            try writer.print("--{s}\r\n", .{boundary});
            try writer.print("Content-Disposition: form-data; name=\"temperature\"\r\n\r\n{d:.2}\r\n", .{temp});
        }

        // Add prompt if specified
        if (params.prompt) |prmpt| {
            try writer.print("--{s}\r\n", .{boundary});
            try writer.print("Content-Disposition: form-data; name=\"prompt\"\r\n\r\n{s}\r\n", .{prmpt});
        }

        // End boundary
        try writer.print("--{s}--\r\n", .{boundary});

        return body.toOwnedSlice(allocator);
    }

    fn parseJsonResponse(allocator: std.mem.Allocator, body: []const u8) ![]const u8 {
        const parsed = std.json.parseFromSlice(std.json.Value, allocator, body, .{}) catch
            return allocator.dupe(u8, body);
        defer parsed.deinit();

        if (parsed.value == .object) {
            if (parsed.value.object.get("text")) |text_val| {
                if (text_val == .string) {
                    return allocator.dupe(u8, text_val.string);
                }
            }
        }
        return allocator.dupe(u8, body);
    }

    const HttpResponse = struct {
        success: bool,
        status_code: usize,
        body: []const u8,
    };

    fn makeHttpRequest(self: *WhisperTool, allocator: std.mem.Allocator, api_key: []const u8, boundary: []const u8, body: []const u8) !HttpResponse {
        _ = self;

        const uri = std.Uri.parse(api_url) catch
            return error.InvalidUrl;

        var client: std.http.Client = .{ .allocator = allocator };
        defer client.deinit();

        const content_type = try std.fmt.allocPrint(allocator, "multipart/form-data; boundary={s}", .{boundary});
        defer allocator.free(content_type);

        const headers = [_]std.http.Header{
            .{ .name = "Content-Type", .value = content_type },
            .{ .name = "Authorization", .value = api_key },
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

        // Read response body (limit to 1MB for transcription response)
        var transfer_buf: [8192]u8 = undefined;
        const reader = response.reader(&transfer_buf);
        const response_body = reader.readAlloc(allocator, 1024 * 1024) catch |err| {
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

test "whisper tool name" {
    var wt = WhisperTool{ .workspace_dir = "/tmp" };
    const t = wt.tool();
    try std.testing.expectEqualStrings("whisper", t.name());
}

test "whisper tool description not empty" {
    var wt = WhisperTool{ .workspace_dir = "/tmp" };
    const t = wt.tool();
    try std.testing.expect(t.description().len > 0);
}

test "whisper tool schema has required fields" {
    var wt = WhisperTool{ .workspace_dir = "/tmp" };
    const t = wt.tool();
    const schema = t.parametersJson();

    try std.testing.expect(std.mem.indexOf(u8, schema, "file") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "language") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "model") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "response_format") != null);
}

test "whisper tool execute with missing file" {
    var wt = WhisperTool{ .workspace_dir = "/tmp" };
    const t = wt.tool();

    const parsed = try root.parseTestArgs("{}");
    defer parsed.deinit();

    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "Missing") != null);
}
