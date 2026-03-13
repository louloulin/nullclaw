const std = @import("std");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;
const net_security = @import("../root.zig").net_security;

/// HTTP request tool for API interactions.
/// Supports GET, POST, PUT, DELETE, PATCH, HEAD, OPTIONS methods with
/// domain allowlisting, SSRF protection, and header redaction.
pub const HttpRequestTool = struct {
    allowed_domains: []const []const u8 = &.{}, // empty = allow all
    const max_redirects: u8 = 3;

    pub const tool_name = "http_request";
    pub const tool_description = "Make HTTP requests to external APIs. Supports GET, POST, PUT, DELETE, PATCH, HEAD, OPTIONS methods. " ++
        "Security: allowlist-only domains, no local/private hosts, SSRF protection.";
    pub const tool_params =
        \\{"type":"object","properties":{"url":{"type":"string","description":"HTTP or HTTPS URL to request"},"method":{"type":"string","description":"HTTP method (GET, POST, PUT, DELETE, PATCH, HEAD, OPTIONS)","default":"GET"},"headers":{"type":"object","description":"Optional HTTP headers as key-value pairs"},"body":{"type":"string","description":"Optional request body"}},"required":["url"]}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *HttpRequestTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *HttpRequestTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const url = root.getString(args, "url") orelse
            return ToolResult.fail("Missing 'url' parameter");

        const method_str = root.getString(args, "method") orelse "GET";

        validateRequestUrl(url, self.allowed_domains) catch |err| {
            return toolResultForUrlValidationError(err, false);
        };

        // Validate method
        const method = validateMethod(method_str) orelse {
            const msg = try std.fmt.allocPrint(allocator, "Unsupported HTTP method: {s}", .{method_str});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };

        // Parse custom headers from ObjectMap
        const headers_val = root.getValue(args, "headers");
        var header_list: std.ArrayList([2][]const u8) = .{};
        errdefer {
            for (header_list.items) |h| {
                allocator.free(h[0]);
                allocator.free(h[1]);
            }
            header_list.deinit(allocator);
        }
        if (headers_val) |hv| {
            if (hv == .object) {
                var it = hv.object.iterator();
                while (it.next()) |entry| {
                    const val_str = switch (entry.value_ptr.*) {
                        .string => |s| s,
                        else => continue,
                    };
                    try header_list.append(allocator, .{
                        try allocator.dupe(u8, entry.key_ptr.*),
                        try allocator.dupe(u8, val_str),
                    });
                }
            }
        }
        const custom_headers = header_list.items;
        defer {
            for (custom_headers) |h| {
                allocator.free(h[0]);
                allocator.free(h[1]);
            }
            header_list.deinit(allocator);
        }

        // Execute request using std.http.Client (Zig 0.15 API)
        var client: std.http.Client = .{ .allocator = allocator };
        defer client.deinit();

        const body: ?[]const u8 = root.getString(args, "body");
        var current_method = method;
        var current_body = body;
        var include_sensitive_headers = true;
        var redirects_followed: u8 = 0;
        var current_url = try allocator.dupe(u8, url);
        defer allocator.free(current_url);

        while (true) {
            const uri = std.Uri.parse(current_url) catch
                return ToolResult.fail("Invalid URL format");

            var extra_headers_buf: [32]std.http.Header = undefined;
            var privileged_headers_buf: [32]std.http.Header = undefined;
            const request_headers = buildRequestHeaders(
                custom_headers,
                include_sensitive_headers,
                extra_headers_buf[0..],
                privileged_headers_buf[0..],
            );

            var req = client.request(current_method, uri, .{
                .extra_headers = request_headers.extra,
                .privileged_headers = request_headers.privileged,
                .redirect_behavior = .unhandled,
            }) catch |err| {
                const msg = try std.fmt.allocPrint(allocator, "HTTP request failed: {}", .{err});
                return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
            };
            defer req.deinit();

            // Send body if present, otherwise send bodiless
            if (current_body) |b| {
                const body_dup = try allocator.dupe(u8, b);
                defer allocator.free(body_dup);
                req.sendBodyComplete(body_dup) catch |err| {
                    const msg = try std.fmt.allocPrint(allocator, "Failed to send body: {}", .{err});
                    return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
                };
            } else {
                req.sendBodiless() catch |err| {
                    const msg = try std.fmt.allocPrint(allocator, "Failed to send request: {}", .{err});
                    return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
                };
            }

            // Receive response head without auto-following redirects.
            var redirect_buf: [4096]u8 = undefined;
            var response = req.receiveHead(&redirect_buf) catch |err| {
                const msg = try std.fmt.allocPrint(allocator, "Failed to receive response: {}", .{err});
                return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
            };

            if (response.head.status.class() == .redirect) {
                if (redirects_followed >= max_redirects) {
                    return ToolResult.fail("Too many redirects");
                }

                const location = response.head.location orelse
                    return ToolResult.fail("Redirect response missing Location header");
                const location_copy = try allocator.dupe(u8, location);
                defer allocator.free(location_copy);

                var transfer_buf: [8192]u8 = undefined;
                const redirect_reader = response.reader(&transfer_buf);
                _ = redirect_reader.discardRemaining() catch |err| {
                    const msg = try std.fmt.allocPrint(allocator, "Failed to read redirect response body: {}", .{err});
                    return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
                };

                const redirect_target = resolveRedirectTarget(
                    allocator,
                    current_url,
                    location_copy,
                    self.allowed_domains,
                ) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.UnsupportedScheme => return toolResultForUrlValidationError(error.UnsupportedScheme, true),
                    error.InvalidUrl => return toolResultForUrlValidationError(error.InvalidUrl, true),
                    error.BlockedLocalHost => return toolResultForUrlValidationError(error.BlockedLocalHost, true),
                    error.DisallowedHost => return toolResultForUrlValidationError(error.DisallowedHost, true),
                    error.InvalidRedirectLocation => return toolResultForUrlValidationError(error.InvalidRedirectLocation, true),
                    error.RedirectLocationTooLong => return toolResultForUrlValidationError(error.RedirectLocationTooLong, true),
                };

                if (redirectConvertsToGet(current_method, response.head.status)) {
                    current_method = .GET;
                    current_body = null;
                }

                include_sensitive_headers = include_sensitive_headers and redirect_target.forward_sensitive_headers;
                allocator.free(current_url);
                current_url = redirect_target.url;
                redirects_followed += 1;
                continue;
            }

            const status_code = @intFromEnum(response.head.status);
            const success = status_code >= 200 and status_code < 300;

            // Read response body (limit to 1MB)
            var transfer_buf: [8192]u8 = undefined;
            const reader = response.reader(&transfer_buf);
            const response_body = reader.readAlloc(allocator, 1_048_576) catch |err| {
                const msg = try std.fmt.allocPrint(allocator, "Failed to read response body: {}", .{err});
                return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
            };
            defer allocator.free(response_body);

            // Build redacted headers display for custom request headers
            const redacted = redactHeadersForDisplay(allocator, custom_headers) catch "";
            defer if (redacted.len > 0) allocator.free(redacted);

            const output = if (redacted.len > 0)
                try std.fmt.allocPrint(
                    allocator,
                    "Status: {d}\nRequest Headers: {s}\n\nResponse Body:\n{s}",
                    .{ status_code, redacted, response_body },
                )
            else
                try std.fmt.allocPrint(
                    allocator,
                    "Status: {d}\n\nResponse Body:\n{s}",
                    .{ status_code, response_body },
                );

            if (success) {
                return ToolResult{ .success = true, .output = output, .owned = true };
            } else {
                const err_msg = try std.fmt.allocPrint(allocator, "HTTP {d}", .{status_code});
                return ToolResult{ .success = false, .output = output, .owned = true, .error_msg = err_msg };
            }
        }
    }
};

fn validateMethod(method: []const u8) ?std.http.Method {
    if (std.ascii.eqlIgnoreCase(method, "GET")) return .GET;
    if (std.ascii.eqlIgnoreCase(method, "POST")) return .POST;
    if (std.ascii.eqlIgnoreCase(method, "PUT")) return .PUT;
    if (std.ascii.eqlIgnoreCase(method, "DELETE")) return .DELETE;
    if (std.ascii.eqlIgnoreCase(method, "PATCH")) return .PATCH;
    if (std.ascii.eqlIgnoreCase(method, "HEAD")) return .HEAD;
    if (std.ascii.eqlIgnoreCase(method, "OPTIONS")) return .OPTIONS;
    return null;
}

const RequestHeaders = struct {
    extra: []const std.http.Header,
    privileged: []const std.http.Header,
};

const RedirectTarget = struct {
    url: []u8,
    forward_sensitive_headers: bool,
};

const UrlValidationError = error{
    UnsupportedScheme,
    InvalidUrl,
    BlockedLocalHost,
    DisallowedHost,
    InvalidRedirectLocation,
    RedirectLocationTooLong,
};

fn validateRequestUrl(url: []const u8, allowed_domains: []const []const u8) UrlValidationError!void {
    if (!std.mem.startsWith(u8, url, "http://") and !std.mem.startsWith(u8, url, "https://")) {
        return error.UnsupportedScheme;
    }

    const host = net_security.extractHost(url) orelse
        return error.InvalidUrl;

    if (net_security.isLocalHost(host)) {
        return error.BlockedLocalHost;
    }

    if (allowed_domains.len > 0 and !net_security.hostMatchesAllowlist(host, allowed_domains)) {
        return error.DisallowedHost;
    }
}

fn toolResultForUrlValidationError(err: UrlValidationError, redirect: bool) ToolResult {
    return switch (err) {
        error.UnsupportedScheme => if (redirect)
            ToolResult.fail("Redirect target must use http:// or https://")
        else
            ToolResult.fail("Only http:// and https:// URLs are allowed"),
        error.InvalidUrl => if (redirect)
            ToolResult.fail("Invalid redirect target URL")
        else
            ToolResult.fail("Invalid URL: cannot extract host"),
        error.BlockedLocalHost => if (redirect)
            ToolResult.fail("Redirect target blocked: local/private host")
        else
            ToolResult.fail("Blocked local/private host"),
        error.DisallowedHost => if (redirect)
            ToolResult.fail("Redirect target host is not in http_request.allowed_domains")
        else
            ToolResult.fail("Host is not in http_request.allowed_domains"),
        error.InvalidRedirectLocation => ToolResult.fail("Invalid redirect target URL"),
        error.RedirectLocationTooLong => ToolResult.fail("Redirect target URL is too long"),
    };
}

fn buildRequestHeaders(
    custom_headers: []const [2][]const u8,
    include_sensitive_headers: bool,
    extra_headers_buf: []std.http.Header,
    privileged_headers_buf: []std.http.Header,
) RequestHeaders {
    var extra_count: usize = 0;
    var privileged_count: usize = 0;

    for (custom_headers) |h| {
        const header: std.http.Header = .{ .name = h[0], .value = h[1] };
        if (isSensitiveHeader(h[0])) {
            if (include_sensitive_headers and privileged_count < privileged_headers_buf.len) {
                privileged_headers_buf[privileged_count] = header;
                privileged_count += 1;
            }
            continue;
        }
        if (extra_count < extra_headers_buf.len) {
            extra_headers_buf[extra_count] = header;
            extra_count += 1;
        }
    }

    return .{
        .extra = extra_headers_buf[0..extra_count],
        .privileged = privileged_headers_buf[0..privileged_count],
    };
}

fn resolveRedirectTarget(
    allocator: std.mem.Allocator,
    current_url: []const u8,
    location: []const u8,
    allowed_domains: []const []const u8,
) (UrlValidationError || error{OutOfMemory})!RedirectTarget {
    const current_uri = std.Uri.parse(current_url) catch return error.InvalidRedirectLocation;
    const redirect_buf = try allocator.alloc(u8, current_url.len + location.len + 1);
    defer allocator.free(redirect_buf);
    @memcpy(redirect_buf[0..location.len], location);

    var aux_buf = redirect_buf;
    const next_uri = current_uri.resolveInPlace(location.len, &aux_buf) catch |err| switch (err) {
        error.NoSpaceLeft => return error.RedirectLocationTooLong,
        error.UnexpectedCharacter,
        error.InvalidFormat,
        error.InvalidPort,
        => return error.InvalidRedirectLocation,
    };

    const next_url = try std.fmt.allocPrint(allocator, "{f}", .{next_uri.fmt(.all)});
    errdefer allocator.free(next_url);
    try validateRequestUrl(next_url, allowed_domains);

    const current_host = net_security.extractHost(current_url) orelse
        return error.InvalidRedirectLocation;
    const next_host = net_security.extractHost(next_url) orelse
        return error.InvalidRedirectLocation;

    return .{
        .url = next_url,
        .forward_sensitive_headers = std.ascii.eqlIgnoreCase(current_uri.scheme, next_uri.scheme) and
            std.http.Client.sameParentDomain(current_host, next_host),
    };
}

fn redirectConvertsToGet(method: std.http.Method, status: std.http.Status) bool {
    return switch (status) {
        .see_other => true,
        .moved_permanently, .found => method == .POST,
        else => false,
    };
}

/// Parse headers from a JSON object string: {"Key": "Value", ...}
/// Returns array of [2][]const u8 pairs. Caller owns memory.
fn parseHeaders(allocator: std.mem.Allocator, headers_json: ?[]const u8) ![]const [2][]const u8 {
    const json = headers_json orelse return &.{};
    if (json.len < 2) return &.{};

    var list: std.ArrayList([2][]const u8) = .{};
    errdefer {
        for (list.items) |h| {
            allocator.free(h[0]);
            allocator.free(h[1]);
        }
        list.deinit(allocator);
    }

    // Simple JSON object parser: find "key": "value" pairs
    var pos: usize = 0;
    while (pos < json.len) {
        // Find next key (quoted string)
        const key_start = std.mem.indexOfScalarPos(u8, json, pos, '"') orelse break;
        const key_end = std.mem.indexOfScalarPos(u8, json, key_start + 1, '"') orelse break;
        const key = json[key_start + 1 .. key_end];

        // Skip to colon and value
        pos = key_end + 1;
        const colon = std.mem.indexOfScalarPos(u8, json, pos, ':') orelse break;
        pos = colon + 1;

        // Skip whitespace
        while (pos < json.len and (json[pos] == ' ' or json[pos] == '\t' or json[pos] == '\n')) : (pos += 1) {}

        if (pos >= json.len or json[pos] != '"') {
            pos += 1;
            continue;
        }
        const val_start = pos;
        const val_end = std.mem.indexOfScalarPos(u8, json, val_start + 1, '"') orelse break;
        const value = json[val_start + 1 .. val_end];
        pos = val_end + 1;

        try list.append(allocator, .{
            try allocator.dupe(u8, key),
            try allocator.dupe(u8, value),
        });
    }

    return list.toOwnedSlice(allocator);
}

/// Redact sensitive headers for display output.
/// Headers with names containing authorization, api-key, apikey, token, secret,
/// or password (case-insensitive) get their values replaced with "***REDACTED***".
fn redactHeadersForDisplay(allocator: std.mem.Allocator, headers: []const [2][]const u8) ![]const u8 {
    if (headers.len == 0) return "";

    var buf: std.ArrayList(u8) = .{};
    errdefer buf.deinit(allocator);

    for (headers, 0..) |h, i| {
        if (i > 0) try buf.appendSlice(allocator, ", ");
        try buf.appendSlice(allocator, h[0]);
        try buf.appendSlice(allocator, ": ");
        if (isSensitiveHeader(h[0])) {
            try buf.appendSlice(allocator, "***REDACTED***");
        } else {
            try buf.appendSlice(allocator, h[1]);
        }
    }

    return buf.toOwnedSlice(allocator);
}

/// Check if a header name is sensitive (case-insensitive substring check).
fn isSensitiveHeader(name: []const u8) bool {
    // Convert to lowercase for comparison
    var lower_buf: [256]u8 = undefined;
    if (name.len > lower_buf.len) return false;
    const lower = lower_buf[0..name.len];
    for (name, 0..) |c, i| {
        lower[i] = std.ascii.toLower(c);
    }
    if (std.mem.indexOf(u8, lower, "authorization") != null) return true;
    if (std.mem.indexOf(u8, lower, "api-key") != null) return true;
    if (std.mem.indexOf(u8, lower, "apikey") != null) return true;
    if (std.mem.indexOf(u8, lower, "token") != null) return true;
    if (std.mem.indexOf(u8, lower, "secret") != null) return true;
    if (std.mem.indexOf(u8, lower, "password") != null) return true;
    return false;
}

// ── Tests ───────────────────────────────────────────────────────────

test "http_request tool name" {
    var ht = HttpRequestTool{};
    const t = ht.tool();
    try std.testing.expectEqualStrings("http_request", t.name());
}

test "http_request tool description not empty" {
    var ht = HttpRequestTool{};
    const t = ht.tool();
    try std.testing.expect(t.description().len > 0);
}

test "http_request schema has url" {
    var ht = HttpRequestTool{};
    const t = ht.tool();
    const schema = t.parametersJson();
    try std.testing.expect(std.mem.indexOf(u8, schema, "url") != null);
}

test "http_request schema has headers" {
    var ht = HttpRequestTool{};
    const t = ht.tool();
    const schema = t.parametersJson();
    try std.testing.expect(std.mem.indexOf(u8, schema, "headers") != null);
}

test "validateMethod accepts valid methods" {
    try std.testing.expect(validateMethod("GET") != null);
    try std.testing.expect(validateMethod("POST") != null);
    try std.testing.expect(validateMethod("PUT") != null);
    try std.testing.expect(validateMethod("DELETE") != null);
    try std.testing.expect(validateMethod("PATCH") != null);
    try std.testing.expect(validateMethod("HEAD") != null);
    try std.testing.expect(validateMethod("OPTIONS") != null);
    try std.testing.expect(validateMethod("get") != null); // case insensitive
}

test "validateMethod rejects invalid" {
    try std.testing.expect(validateMethod("INVALID") == null);
}

// ── redactHeadersForDisplay tests ──────────────────────────

test "redactHeadersForDisplay redacts Authorization" {
    const headers = [_][2][]const u8{
        .{ "Authorization", "Bearer secret-token" },
    };
    const result = try redactHeadersForDisplay(std.testing.allocator, &headers);
    defer std.testing.allocator.free(result);
    try std.testing.expect(std.mem.indexOf(u8, result, "***REDACTED***") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "secret-token") == null);
}

test "redactHeadersForDisplay preserves Content-Type" {
    const headers = [_][2][]const u8{
        .{ "Content-Type", "application/json" },
    };
    const result = try redactHeadersForDisplay(std.testing.allocator, &headers);
    defer std.testing.allocator.free(result);
    try std.testing.expect(std.mem.indexOf(u8, result, "application/json") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "REDACTED") == null);
}

test "redactHeadersForDisplay redacts api-key and token" {
    const headers = [_][2][]const u8{
        .{ "X-API-Key", "my-key" },
        .{ "X-Secret-Token", "tok-123" },
    };
    const result = try redactHeadersForDisplay(std.testing.allocator, &headers);
    defer std.testing.allocator.free(result);
    try std.testing.expect(std.mem.indexOf(u8, result, "my-key") == null);
    try std.testing.expect(std.mem.indexOf(u8, result, "tok-123") == null);
}

test "redactHeadersForDisplay empty returns empty" {
    const result = try redactHeadersForDisplay(std.testing.allocator, &.{});
    try std.testing.expectEqualStrings("", result);
}

test "isSensitiveHeader checks" {
    try std.testing.expect(isSensitiveHeader("Authorization"));
    try std.testing.expect(isSensitiveHeader("X-API-Key"));
    try std.testing.expect(isSensitiveHeader("X-Secret-Token"));
    try std.testing.expect(isSensitiveHeader("password-header"));
    try std.testing.expect(!isSensitiveHeader("Content-Type"));
    try std.testing.expect(!isSensitiveHeader("Accept"));
}

// ── execute-level tests ──────────────────────────────────────

test "execute rejects missing url parameter" {
    var ht = HttpRequestTool{};
    const t = ht.tool();
    const parsed = try root.parseTestArgs("{}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "url") != null);
}

test "execute rejects non-http scheme" {
    var ht = HttpRequestTool{};
    const t = ht.tool();
    const parsed = try root.parseTestArgs("{\"url\": \"ftp://example.com\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "http") != null);
}

test "execute rejects localhost SSRF" {
    var ht = HttpRequestTool{};
    const t = ht.tool();
    const parsed = try root.parseTestArgs("{\"url\": \"http://127.0.0.1:8080/admin\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "local") != null);
}

test "execute rejects localhost SSRF with URL userinfo" {
    var ht = HttpRequestTool{};
    const t = ht.tool();
    const parsed = try root.parseTestArgs("{\"url\": \"http://user:pass@127.0.0.1:8080/admin\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "local") != null);
}

test "execute rejects localhost SSRF with unbracketed ipv6 authority" {
    var ht = HttpRequestTool{};
    const t = ht.tool();
    const parsed = try root.parseTestArgs("{\"url\": \"http://::1:8080/admin\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "local") != null);
}

test "execute rejects private IP SSRF" {
    var ht = HttpRequestTool{};
    const t = ht.tool();
    const parsed = try root.parseTestArgs("{\"url\": \"http://192.168.1.1/admin\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
}

test "execute rejects 10.x private range" {
    var ht = HttpRequestTool{};
    const t = ht.tool();
    const parsed = try root.parseTestArgs("{\"url\": \"http://10.0.0.1/secret\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
}

test "execute rejects unsupported method" {
    var ht = HttpRequestTool{};
    const t = ht.tool();
    const parsed = try root.parseTestArgs("{\"url\": \"https://example.com\", \"method\": \"INVALID\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    defer if (result.error_msg) |e| std.testing.allocator.free(e);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "Unsupported") != null);
}

test "execute rejects invalid URL format" {
    var ht = HttpRequestTool{};
    const t = ht.tool();
    const parsed = try root.parseTestArgs("{\"url\": \"http://\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
}

test "execute rejects non-allowlisted domain" {
    const domains = [_][]const u8{"example.com"};
    var ht = HttpRequestTool{ .allowed_domains = &domains };
    const t = ht.tool();
    const parsed = try root.parseTestArgs("{\"url\": \"https://evil.com/path\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "allowed_domains") != null);
}

test "http_request parameters JSON is valid" {
    var ht = HttpRequestTool{};
    const t = ht.tool();
    const schema = t.parametersJson();
    try std.testing.expect(schema[0] == '{');
    try std.testing.expect(std.mem.indexOf(u8, schema, "method") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "body") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "headers") != null);
}

test "validateMethod case insensitive" {
    try std.testing.expect(validateMethod("get") != null);
    try std.testing.expect(validateMethod("Post") != null);
    try std.testing.expect(validateMethod("pUt") != null);
    try std.testing.expect(validateMethod("delete") != null);
    try std.testing.expect(validateMethod("patch") != null);
    try std.testing.expect(validateMethod("head") != null);
    try std.testing.expect(validateMethod("options") != null);
}

test "validateMethod rejects empty string" {
    try std.testing.expect(validateMethod("") == null);
}

test "validateMethod rejects CONNECT TRACE" {
    try std.testing.expect(validateMethod("CONNECT") == null);
    try std.testing.expect(validateMethod("TRACE") == null);
}

test "validateRequestUrl rejects localhost" {
    try std.testing.expectError(
        error.BlockedLocalHost,
        validateRequestUrl("http://127.0.0.1/admin", &.{}),
    );
}

test "resolveRedirectTarget rejects localhost target" {
    try std.testing.expectError(
        error.BlockedLocalHost,
        resolveRedirectTarget(
            std.testing.allocator,
            "https://example.com/start",
            "http://127.0.0.1/admin",
            &.{},
        ),
    );
}

test "resolveRedirectTarget rejects non allowlisted host" {
    const domains = [_][]const u8{"example.com"};
    try std.testing.expectError(
        error.DisallowedHost,
        resolveRedirectTarget(
            std.testing.allocator,
            "https://example.com/start",
            "https://evil.com/elsewhere",
            &domains,
        ),
    );
}

test "resolveRedirectTarget resolves relative target" {
    const redirect = try resolveRedirectTarget(
        std.testing.allocator,
        "https://example.com/api/v1/items",
        "../next?page=2",
        &.{},
    );
    defer std.testing.allocator.free(redirect.url);

    try std.testing.expectEqualStrings("https://example.com/api/next?page=2", redirect.url);
    try std.testing.expect(redirect.forward_sensitive_headers);
}

test "resolveRedirectTarget drops sensitive headers across domains" {
    const redirect = try resolveRedirectTarget(
        std.testing.allocator,
        "https://api.example.com/v1/items",
        "https://other.example.net/landing",
        &.{},
    );
    defer std.testing.allocator.free(redirect.url);

    try std.testing.expect(!redirect.forward_sensitive_headers);
}

test "buildRequestHeaders separates sensitive headers" {
    const custom_headers = [_][2][]const u8{
        .{ "Content-Type", "application/json" },
        .{ "Authorization", "Bearer test-token" },
    };
    var extra_headers_buf: [4]std.http.Header = undefined;
    var privileged_headers_buf: [4]std.http.Header = undefined;
    const request_headers = buildRequestHeaders(
        &custom_headers,
        true,
        extra_headers_buf[0..],
        privileged_headers_buf[0..],
    );

    try std.testing.expectEqual(@as(usize, 1), request_headers.extra.len);
    try std.testing.expectEqual(@as(usize, 1), request_headers.privileged.len);
    try std.testing.expectEqualStrings("Content-Type", request_headers.extra[0].name);
    try std.testing.expectEqualStrings("Authorization", request_headers.privileged[0].name);
}

test "buildRequestHeaders omits sensitive headers after cross-domain redirect" {
    const custom_headers = [_][2][]const u8{
        .{ "Authorization", "Bearer test-token" },
    };
    var extra_headers_buf: [2]std.http.Header = undefined;
    var privileged_headers_buf: [2]std.http.Header = undefined;
    const request_headers = buildRequestHeaders(
        &custom_headers,
        false,
        extra_headers_buf[0..],
        privileged_headers_buf[0..],
    );

    try std.testing.expectEqual(@as(usize, 0), request_headers.extra.len);
    try std.testing.expectEqual(@as(usize, 0), request_headers.privileged.len);
}

test "redirectConvertsToGet mirrors HTTP redirect semantics" {
    try std.testing.expect(redirectConvertsToGet(.POST, .found));
    try std.testing.expect(redirectConvertsToGet(.PATCH, .see_other));
    try std.testing.expect(!redirectConvertsToGet(.GET, .found));
    try std.testing.expect(!redirectConvertsToGet(.PUT, .temporary_redirect));
}

// ── parseHeaders tests ──────────────────────────────────────

test "parseHeaders basic" {
    const headers = try parseHeaders(std.testing.allocator, "{\"Content-Type\": \"application/json\"}");
    defer {
        for (headers) |h| {
            std.testing.allocator.free(h[0]);
            std.testing.allocator.free(h[1]);
        }
        std.testing.allocator.free(headers);
    }
    try std.testing.expectEqual(@as(usize, 1), headers.len);
    try std.testing.expectEqualStrings("Content-Type", headers[0][0]);
    try std.testing.expectEqualStrings("application/json", headers[0][1]);
}

test "parseHeaders null returns empty" {
    const headers = try parseHeaders(std.testing.allocator, null);
    try std.testing.expectEqual(@as(usize, 0), headers.len);
}
