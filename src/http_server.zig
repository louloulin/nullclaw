//! HTTP Static File Server for WebChat channel.
//!
//! Serves static files (HTML, JS, CSS, images) for the React frontend.
//! Handles SPA routing by falling back to index.html for non-file paths.
//!
//! This is designed to work alongside the WebSocket server:
//!   - HTTP GET /* → static files or index.html
//!   - WebSocket /ws → real-time chat

const std = @import("std");

const log = std.log.scoped(.http_server);

/// MIME types for common file extensions.
pub const MIME_TYPES = .{
    .{ ".html", "text/html; charset=utf-8" },
    .{ ".css", "text/css; charset=utf-8" },
    .{ ".js", "application/javascript; charset=utf-8" },
    .{ ".json", "application/json; charset=utf-8" },
    .{ ".png", "image/png" },
    .{ ".jpg", "image/jpeg" },
    .{ ".jpeg", "image/jpeg" },
    .{ ".gif", "image/gif" },
    .{ ".svg", "image/svg+xml" },
    .{ ".ico", "image/x-icon" },
    .{ ".woff", "font/woff" },
    .{ ".woff2", "font/woff2" },
    .{ ".ttf", "font/ttf" },
    .{ ".eot", "application/vnd.ms-fontobject" },
    .{ ".mp3", "audio/mpeg" },
    .{ ".wav", "audio/wav" },
    .{ ".mp4", "video/mp4" },
    .{ ".webm", "video/webm" },
    .{ ".pdf", "application/pdf" },
    .{ ".zip", "application/zip" },
    .{ ".xml", "application/xml" },
    .{ ".txt", "text/plain; charset=utf-8" },
};

/// Get MIME type for a file path.
pub fn getMimeType(path: []const u8) []const u8 {
    const ext = std.fs.path.extension(path);
    inline for (MIME_TYPES) |entry| {
        if (std.mem.eql(u8, ext, entry[0])) {
            return entry[1];
        }
    }
    return "application/octet-stream";
}

/// HTTP response status codes.
pub const Status = enum(u16) {
    ok = 200,
    created = 201,
    no_content = 204,
    moved_permanently = 301,
    found = 302,
    not_modified = 304,
    bad_request = 400,
    unauthorized = 401,
    forbidden = 403,
    not_found = 404,
    method_not_allowed = 405,
    request_entity_too_large = 413,
    internal_server_error = 500,
    not_implemented = 501,
    service_unavailable = 503,

    pub fn text(self: Status) []const u8 {
        return switch (self) {
            .ok => "OK",
            .created => "Created",
            .no_content => "No Content",
            .moved_permanently => "Moved Permanently",
            .found => "Found",
            .not_modified => "Not Modified",
            .bad_request => "Bad Request",
            .unauthorized => "Unauthorized",
            .forbidden => "Forbidden",
            .not_found => "Not Found",
            .method_not_allowed => "Method Not Allowed",
            .request_entity_too_large => "Request Entity Too Large",
            .internal_server_error => "Internal Server Error",
            .not_implemented => "Not Implemented",
            .service_unavailable => "Service Unavailable",
        };
    }
};

/// HTTP request parser.
pub const HttpRequest = struct {
    method: []const u8,
    path: []const u8,
    version: []const u8,
    headers: std.StringHashMap([]const u8),
    raw: []const u8,

    pub fn deinit(self: *HttpRequest, allocator: std.mem.Allocator) void {
        var iter = self.headers.iterator();
        while (iter.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            // Values point into raw buffer, don't free
        }
        self.headers.deinit();
        allocator.free(self.raw);
    }

    /// Parse an HTTP request from raw bytes.
    pub fn parse(allocator: std.mem.Allocator, data: []const u8) !?HttpRequest {
        // Find end of headers
        const header_end = std.mem.indexOf(u8, data, "\r\n\r\n") orelse return null;

        // Parse request line
        var lines = std.mem.splitSequence(u8, data[0..header_end], "\r\n");
        const request_line = lines.next() orelse return null;

        var parts = std.mem.splitScalar(u8, request_line, ' ');
        const method = parts.next() orelse return null;
        const path = parts.next() orelse return null;
        const version = parts.next() orelse return null;

        // Allocate raw buffer first so headers can point into it
        const raw = try allocator.dupe(u8, data);
        errdefer allocator.free(raw);

        // Compute offsets into raw
        const method_offset = @intFromPtr(method.ptr) - @intFromPtr(data.ptr);
        const path_offset = @intFromPtr(path.ptr) - @intFromPtr(data.ptr);
        const version_offset = @intFromPtr(version.ptr) - @intFromPtr(data.ptr);

        // Parse headers (pointing into raw)
        var headers = std.StringHashMap([]const u8).init(allocator);
        errdefer headers.deinit();

        var header_lines = std.mem.splitSequence(u8, raw[0..header_end], "\r\n");
        _ = header_lines.next(); // Skip request line

        while (header_lines.next()) |line| {
            if (line.len == 0) break;
            if (std.mem.indexOf(u8, line, ":")) |colon| {
                const name = std.mem.trim(u8, line[0..colon], " \t");
                const value = std.mem.trim(u8, line[colon + 1 ..], " \t");

                // Copy name to owned memory
                const name_owned = try allocator.dupe(u8, name);
                headers.put(name_owned, value) catch {
                    allocator.free(name_owned);
                    return error.OutOfMemory;
                };
            }
        }

        return HttpRequest{
            .method = raw[method_offset .. method_offset + method.len],
            .path = raw[path_offset .. path_offset + path.len],
            .version = raw[version_offset .. version_offset + version.len],
            .headers = headers,
            .raw = raw,
        };
    }

    /// Get a header value (case-insensitive).
    pub fn getHeader(self: *const HttpRequest, name: []const u8) ?[]const u8 {
        var iter = self.headers.iterator();
        while (iter.next()) |entry| {
            if (std.ascii.eqlIgnoreCase(entry.key_ptr.*, name)) {
                return entry.value_ptr.*;
            }
        }
        return null;
    }
};

/// HTTP response builder.
pub const HttpResponse = struct {
    status: Status,
    headers: std.ArrayList(u8),
    body: []const u8,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) error{OutOfMemory}!HttpResponse {
        return .{
            .status = .ok,
            .headers = try std.ArrayList(u8).initCapacity(allocator, 256),
            .body = &.{},
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *HttpResponse) void {
        self.headers.deinit(self.allocator);
    }

    /// Set response status.
    pub fn setStatus(self: *HttpResponse, status: Status) void {
        self.status = status;
    }

    /// Add a header.
    pub fn addHeader(self: *HttpResponse, name: []const u8, value: []const u8) !void {
        try self.headers.appendSlice(self.allocator, name);
        try self.headers.appendSlice(self.allocator, ": ");
        try self.headers.appendSlice(self.allocator, value);
        try self.headers.appendSlice(self.allocator, "\r\n");
    }

    /// Set response body.
    pub fn setBody(self: *HttpResponse, body: []const u8) void {
        self.body = body;
    }

    /// Build the complete response bytes.
    pub fn build(self: *HttpResponse) ![]u8 {
        var buf = std.ArrayList(u8).initCapacity(self.allocator, 1024) catch return error.OutOfMemory;

        // Build status line
        var status_buf: [64]u8 = undefined;
        const status_line = std.fmt.bufPrint(&status_buf, "HTTP/1.1 {d} {s}\r\n", .{ @intFromEnum(self.status), self.status.text() }) catch return error.OutOfMemory;
        try buf.appendSlice(self.allocator, status_line);

        // Add headers
        try buf.appendSlice(self.allocator, self.headers.items);
        try buf.appendSlice(self.allocator, "\r\n");

        // Add body
        try buf.appendSlice(self.allocator, self.body);

        return buf.toOwnedSlice(self.allocator);
    }
};

/// HTTP Static File Server.
pub const HttpServer = struct {
    allocator: std.mem.Allocator,
    static_dir: []const u8,
    index_file: []const u8,
    max_file_size: usize,

    const MAX_FILE_SIZE: usize = 10 * 1024 * 1024; // 10MB max file size

    pub fn init(allocator: std.mem.Allocator, static_dir: []const u8) HttpServer {
        return .{
            .allocator = allocator,
            .static_dir = static_dir,
            .index_file = "index.html",
            .max_file_size = MAX_FILE_SIZE,
        };
    }

    /// Handle an HTTP request and return response bytes.
    /// Caller owns returned memory.
    pub fn handleRequest(self: *HttpServer, req: *HttpRequest) ![]u8 {
        // Only support GET and HEAD
        if (!std.mem.eql(u8, req.method, "GET") and !std.mem.eql(u8, req.method, "HEAD")) {
            return self.sendError(.method_not_allowed, "Method Not Allowed");
        }

        // Parse path (strip query string)
        const path = if (std.mem.indexOf(u8, req.path, "?")) |q|
            req.path[0..q]
        else
            req.path;

        // Security: prevent directory traversal
        if (std.mem.indexOf(u8, path, "..") != null) {
            return self.sendError(.forbidden, "Forbidden");
        }

        // Decode URL-encoded path
        var decoded_path: [4096]u8 = undefined;
        const decoded = decodeUrl(path, &decoded_path) catch {
            return self.sendError(.bad_request, "Invalid URL");
        };

        // Build file path
        var file_path_buf: [4096]u8 = undefined;
        const file_path = if (std.mem.eql(u8, decoded, "/"))
            std.fmt.bufPrint(&file_path_buf, "{s}/{s}", .{ self.static_dir, self.index_file }) catch return self.sendError(.internal_server_error, "Path too long")
        else
            std.fmt.bufPrint(&file_path_buf, "{s}{s}", .{ self.static_dir, decoded }) catch return self.sendError(.internal_server_error, "Path too long");

        // Try to open file
        const file = std.fs.openFileAbsolute(file_path, .{}) catch |err| {
            if (err == error.FileNotFound) {
                // For SPA, fallback to index.html for non-API routes
                if (!std.mem.startsWith(u8, decoded, "/api/")) {
                    const index_path = std.fmt.bufPrint(&file_path_buf, "{s}/{s}", .{ self.static_dir, self.index_file }) catch return self.sendError(.internal_server_error, "Path too long");
                    const index_file = std.fs.openFileAbsolute(index_path, .{}) catch {
                        return self.sendError(.not_found, "Not Found");
                    };
                    defer index_file.close();
                    return self.serveFile(index_file, "/index.html", req);
                }
                return self.sendError(.not_found, "Not Found");
            }
            return self.sendError(.internal_server_error, "Internal Server Error");
        };
        defer file.close();

        return self.serveFile(file, decoded, req);
    }

    /// Serve a file with proper headers.
    fn serveFile(self: *HttpServer, file: std.fs.File, path: []const u8, req: *HttpRequest) ![]u8 {
        const stat = file.stat() catch |err| {
            log.warn("Failed to stat file: {}", .{err});
            return self.sendError(.internal_server_error, "Internal Server Error");
        };

        // Check file size
        if (stat.size > self.max_file_size) {
            return self.sendError(.request_entity_too_large, "File Too Large");
        }

        // Check If-Modified-Since for caching
        if (req.getHeader("If-Modified-Since")) |ims| {
            // Simple check - just return 304 if header exists
            // A proper implementation would parse and compare dates
            _ = ims;
            return self.sendStatus(.not_modified);
        }

        // Read file content
        const content = file.readToEndAlloc(self.allocator, self.max_file_size) catch |err| {
            log.warn("Failed to read file: {}", .{err});
            return self.sendError(.internal_server_error, "Internal Server Error");
        };
        defer self.allocator.free(content);

        // Build response
        var resp = try HttpResponse.init(self.allocator);
        defer resp.deinit();

        var content_length_buf: [32]u8 = undefined;
        const content_length = std.fmt.bufPrint(&content_length_buf, "{d}", .{content.len}) catch "0";

        try resp.addHeader("Content-Type", getMimeType(path));
        try resp.addHeader("Content-Length", content_length);
        try resp.addHeader("Connection", "keep-alive");
        try resp.addHeader("Cache-Control", "public, max-age=3600");

        // Set CORS headers for development
        try resp.addHeader("Access-Control-Allow-Origin", "*");
        try resp.addHeader("Access-Control-Allow-Methods", "GET, HEAD, OPTIONS");

        // For HEAD requests, don't send body
        if (std.mem.eql(u8, req.method, "HEAD")) {
            return resp.build();
        }

        resp.setBody(content);
        return resp.build();
    }

    /// Send a status-only response.
    fn sendStatus(self: *HttpServer, status: Status) []u8 {
        var resp = HttpResponse.init(self.allocator) catch return &.{};
        defer resp.deinit();
        resp.setStatus(status);
        return resp.build() catch &.{};
    }

    /// Send an error response.
    pub fn sendError(self: *HttpServer, status: Status, message: []const u8) []u8 {
        var resp = HttpResponse.init(self.allocator) catch return &.{};
        defer resp.deinit();
        resp.setStatus(status);

        const body = std.fmt.allocPrint(self.allocator,
            \\<!DOCTYPE html>
            \\<html><head><title>{d} {s}</title></head>
            \\<body><h1>{d} {s}</h1><p>{s}</p></body></html>
        , .{ @intFromEnum(status), status.text(), @intFromEnum(status), status.text(), message }) catch "<html><body>Error</body></html>";
        defer self.allocator.free(body);

        resp.setBody(body);
        resp.addHeader("Content-Type", "text/html; charset=utf-8") catch {};
        return resp.build() catch &.{};
    }
};

/// Decode URL-encoded string (percent encoding).
fn decodeUrl(encoded: []const u8, buf: []u8) ![]u8 {
    var pos: usize = 0;
    var i: usize = 0;

    while (i < encoded.len and pos < buf.len) {
        if (encoded[i] == '%' and i + 2 < encoded.len) {
            const hex = encoded[i + 1 .. i + 3];
            const byte = std.fmt.parseInt(u8, hex, 16) catch {
                buf[pos] = encoded[i];
                pos += 1;
                i += 1;
                continue;
            };
            buf[pos] = byte;
            pos += 1;
            i += 3;
        } else if (encoded[i] == '+') {
            buf[pos] = ' ';
            pos += 1;
            i += 1;
        } else {
            buf[pos] = encoded[i];
            pos += 1;
            i += 1;
        }
    }

    return buf[0..pos];
}

// ════════════════════════════════════════════════════════════════════════════
// Tests
// ════════════════════════════════════════════════════════════════════════════

test "getMimeType returns correct types" {
    try std.testing.expectEqualStrings("text/html; charset=utf-8", getMimeType("index.html"));
    try std.testing.expectEqualStrings("text/css; charset=utf-8", getMimeType("style.css"));
    try std.testing.expectEqualStrings("application/javascript; charset=utf-8", getMimeType("app.js"));
    try std.testing.expectEqualStrings("application/json; charset=utf-8", getMimeType("data.json"));
    try std.testing.expectEqualStrings("image/png", getMimeType("logo.png"));
    try std.testing.expectEqualStrings("application/octet-stream", getMimeType("unknown.xyz"));
}

test "decodeUrl handles percent encoding" {
    var buf: [100]u8 = undefined;
    const decoded = try decodeUrl("hello%20world", &buf);
    try std.testing.expectEqualStrings("hello world", decoded);
}

test "decodeUrl handles plus as space" {
    var buf: [100]u8 = undefined;
    const decoded = try decodeUrl("hello+world", &buf);
    try std.testing.expectEqualStrings("hello world", decoded);
}

test "decodeUrl handles special chars" {
    var buf: [100]u8 = undefined;
    const decoded = try decodeUrl("%2Fpath%2Fto%2Ffile", &buf);
    try std.testing.expectEqualStrings("/path/to/file", decoded);
}

test "HttpRequest parse basic GET" {
    const req_data = "GET /index.html HTTP/1.1\r\nHost: localhost:8080\r\nUser-Agent: Test\r\n\r\n";
    var req = (try HttpRequest.parse(std.testing.allocator, req_data)).?;
    defer req.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("GET", req.method);
    try std.testing.expectEqualStrings("/index.html", req.path);
    try std.testing.expectEqualStrings("HTTP/1.1", req.version);
    try std.testing.expectEqualStrings("localhost:8080", req.getHeader("Host").?);
    try std.testing.expectEqualStrings("Test", req.getHeader("User-Agent").?);
}

test "HttpRequest returns null for incomplete" {
    const incomplete = "GET / HTTP/1.1\r\n";
    try std.testing.expect(try HttpRequest.parse(std.testing.allocator, incomplete) == null);
}

test "HttpResponse build basic" {
    var resp = try HttpResponse.init(std.testing.allocator);
    defer resp.deinit();

    resp.setStatus(.ok);
    try resp.addHeader("Content-Type", "text/plain");
    resp.setBody("Hello, World!");

    const bytes = try resp.build();
    defer std.testing.allocator.free(bytes);

    try std.testing.expect(std.mem.startsWith(u8, bytes, "HTTP/1.1 200 OK\r\n"));
    try std.testing.expect(std.mem.indexOf(u8, bytes, "Content-Type: text/plain") != null);
    try std.testing.expect(std.mem.endsWith(u8, bytes, "Hello, World!"));
}

test "Status text" {
    try std.testing.expectEqualStrings("OK", Status.ok.text());
    try std.testing.expectEqualStrings("Not Found", Status.not_found.text());
    try std.testing.expectEqualStrings("Internal Server Error", Status.internal_server_error.text());
}

// Run all tests
test {
    std.testing.refAllDecls(@This());
}
