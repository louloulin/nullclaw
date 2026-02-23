const std = @import("std");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;

/// Tailscale tool for managing serve/funnel tunnels.
///
/// Provides actions:
/// - serve: Expose a local port to the tailnet (private)
/// - funnel: Expose a local port to the public internet
/// - status: List active tunnels
/// - reset: Close all tunnels
///
/// Requires: tailscale CLI installed and authenticated
pub const TailscaleTool = struct {
    workspace_dir: []const u8 = ".",

    pub const tool_name = "tailscale";
    pub const tool_description = "Manage Tailscale serve/funnel tunnels for exposing local services. " ++
        "Actions: 'serve' (expose to tailnet), 'funnel' (expose to public internet), " ++
        "'status' (list active tunnels), 'reset' (close all tunnels). " ++
        "Requires tailscale CLI installed and authenticated.";
    pub const tool_params =
        \\{"type":"object","properties":{"action":{"type":"string","description":"Action: serve, funnel, status, or reset"},"port":{"type":"integer","description":"Local port to expose (required for serve/funnel)"},"hostname":{"type":"string","description":"Optional custom hostname (e.g., myapp.ts.net)"}},"required":["action"]}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *TailscaleTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *TailscaleTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const action = root.getString(args, "action") orelse
            return ToolResult.fail("Missing 'action' parameter");

        if (std.mem.eql(u8, action, "serve")) {
            return self.doServe(allocator, args);
        } else if (std.mem.eql(u8, action, "funnel")) {
            return self.doFunnel(allocator, args);
        } else if (std.mem.eql(u8, action, "status")) {
            return self.doStatus(allocator);
        } else if (std.mem.eql(u8, action, "reset")) {
            return self.doReset(allocator);
        } else {
            const msg = try std.fmt.allocPrint(allocator, "Unknown action: {s}. Use: serve, funnel, status, reset", .{action});
            return ToolResult{ .success = false, .output = "", .error_msg = msg };
        }
    }

    /// Expose a local port to the tailnet (private)
    fn doServe(self: *TailscaleTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const port = root.getInt(args, "port") orelse
            return ToolResult.fail("Missing 'port' parameter for serve action");

        if (port < 1 or port > 65535) {
            return ToolResult.fail("Port must be between 1 and 65535");
        }

        var port_buf: [8]u8 = undefined;
        const port_str = std.fmt.bufPrint(&port_buf, "{d}", .{port}) catch
            return ToolResult.fail("Failed to format port");

        // Run: tailscale serve <port>
        var child = std.process.Child.init(
            &.{ "tailscale", "serve", port_str },
            allocator,
        );
        child.stdout_behavior = .Pipe;
        child.stderr_behavior = .Pipe;

        const spawn_result = child.spawnAndWait() catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to run tailscale serve: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg };
        };

        switch (spawn_result) {
            .Exited => |code| {
                if (code == 0) {
                    const hostname = root.getString(args, "hostname");
                    if (hostname) |h| {
                        const output = try std.fmt.allocPrint(allocator, "Tailscale serve active on https://{s} (tailnet only)", .{h});
                        return ToolResult{ .success = true, .output = output };
                    }
                    // Try to get the hostname from tailscale status
                    if (self.getTailnetUrl(allocator)) |url| {
                        const output = try std.fmt.allocPrint(allocator, "Tailscale serve active on {s} (tailnet only)", .{url});
                        allocator.free(url);
                        return ToolResult{ .success = true, .output = output };
                    }
                    return ToolResult.ok("Tailscale serve active (tailnet only)");
                } else {
                    const msg = try std.fmt.allocPrint(allocator, "tailscale serve failed with exit code {d}", .{code});
                    return ToolResult{ .success = false, .output = "", .error_msg = msg };
                }
            },
            else => {
                return ToolResult.fail("tailscale serve was signaled or stopped unexpectedly");
            },
        }
    }

    /// Expose a local port to the public internet
    fn doFunnel(self: *TailscaleTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const port = root.getInt(args, "port") orelse
            return ToolResult.fail("Missing 'port' parameter for funnel action");

        if (port < 1 or port > 65535) {
            return ToolResult.fail("Port must be between 1 and 65535");
        }

        var port_buf: [8]u8 = undefined;
        const port_str = std.fmt.bufPrint(&port_buf, "{d}", .{port}) catch
            return ToolResult.fail("Failed to format port");

        // Run: tailscale funnel <port>
        var child = std.process.Child.init(
            &.{ "tailscale", "funnel", port_str },
            allocator,
        );
        child.stdout_behavior = .Pipe;
        child.stderr_behavior = .Pipe;

        const spawn_result = child.spawnAndWait() catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to run tailscale funnel: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg };
        };

        switch (spawn_result) {
            .Exited => |code| {
                if (code == 0) {
                    const hostname = root.getString(args, "hostname");
                    if (hostname) |h| {
                        const output = try std.fmt.allocPrint(allocator, "Tailscale funnel active on https://{s} (public internet)", .{h});
                        return ToolResult{ .success = true, .output = output };
                    }
                    if (self.getTailnetUrl(allocator)) |url| {
                        const output = try std.fmt.allocPrint(allocator, "Tailscale funnel active on {s} (public internet)", .{url});
                        allocator.free(url);
                        return ToolResult{ .success = true, .output = output };
                    }
                    return ToolResult.ok("Tailscale funnel active (public internet)");
                } else {
                    const msg = try std.fmt.allocPrint(allocator, "tailscale funnel failed with exit code {d}. Note: Funnel must be enabled on your tailnet.", .{code});
                    return ToolResult{ .success = false, .output = "", .error_msg = msg };
                }
            },
            else => {
                return ToolResult.fail("tailscale funnel was signaled or stopped unexpectedly");
            },
        }
    }

    /// List active tunnels
    fn doStatus(self: *TailscaleTool, allocator: std.mem.Allocator) !ToolResult {
        _ = self;

        // Run: tailscale serve status --json
        var child = std.process.Child.init(
            &.{ "tailscale", "serve", "status", "--json" },
            allocator,
        );
        child.stdout_behavior = .Pipe;
        child.stderr_behavior = .Pipe;

        child.spawn() catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to run tailscale serve status: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg };
        };

        var output: ?[]const u8 = null;
        if (child.stdout) |*stdout| {
            output = stdout.readToEndAlloc(allocator, 64 * 1024) catch null;
        }

        _ = child.wait() catch {};

        if (output) |out| {
            defer allocator.free(out);
            if (out.len > 0) {
                const result = try allocator.dupe(u8, out);
                return ToolResult{ .success = true, .output = result };
            }
        }

        // Try non-JSON status
        var child2 = std.process.Child.init(
            &.{ "tailscale", "serve", "status" },
            allocator,
        );
        child2.stdout_behavior = .Pipe;
        child2.stderr_behavior = .Pipe;

        child2.spawn() catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to run tailscale serve status: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg };
        };

        var output2: ?[]const u8 = null;
        if (child2.stdout) |*stdout2| {
            output2 = stdout2.readToEndAlloc(allocator, 64 * 1024) catch null;
        }

        _ = child2.wait() catch {};

        if (output2) |out| {
            defer allocator.free(out);
            if (out.len > 0) {
                const result = try allocator.dupe(u8, out);
                return ToolResult{ .success = true, .output = result };
            }
        }

        return ToolResult.ok("No active Tailscale tunnels");
    }

    /// Close all tunnels
    fn doReset(self: *TailscaleTool, allocator: std.mem.Allocator) !ToolResult {
        _ = self;

        // Run: tailscale serve reset
        var child = std.process.Child.init(
            &.{ "tailscale", "serve", "reset" },
            allocator,
        );
        child.stdout_behavior = .Pipe;
        child.stderr_behavior = .Pipe;

        const spawn_result = child.spawnAndWait() catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to run tailscale serve reset: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg };
        };

        switch (spawn_result) {
            .Exited => |code| {
                if (code == 0) {
                    return ToolResult.ok("All Tailscale tunnels closed");
                } else {
                    const msg = try std.fmt.allocPrint(allocator, "tailscale serve reset failed with exit code {d}", .{code});
                    return ToolResult{ .success = false, .output = "", .error_msg = msg };
                }
            },
            else => {
                return ToolResult.fail("tailscale serve reset was signaled or stopped unexpectedly");
            },
        }
    }

    /// Get the current tailnet URL from tailscale status
    fn getTailnetUrl(self: *TailscaleTool, allocator: std.mem.Allocator) ?[]const u8 {
        _ = self;

        // Run: tailscale status --json
        var child = std.process.Child.init(
            &.{ "tailscale", "status", "--json" },
            allocator,
        );
        child.stdout_behavior = .Pipe;

        child.spawn() catch return null;
        errdefer _ = child.wait() catch {};

        var output: ?[]const u8 = null;
        if (child.stdout) |*stdout| {
            output = stdout.readToEndAlloc(allocator, 64 * 1024) catch null;
        }
        defer if (output) |out| allocator.free(out);

        _ = child.wait() catch {};

        const out = output orelse return null;

        // Parse JSON to find DNSName
        if (std.mem.indexOf(u8, out, "\"DNSName\"")) |start| {
            // Find the value
            var pos = start + 9; // Skip "DNSName"
            // Skip whitespace and colon
            while (pos < out.len and (out[pos] == ' ' or out[pos] == '\t' or out[pos] == ':' or out[pos] == '\n' or out[pos] == '\r')) : (pos += 1) {}
            if (pos < out.len and out[pos] == '"') {
                pos += 1;
                const value_start = pos;
                while (pos < out.len and out[pos] != '"') : (pos += 1) {}
                if (pos < out.len) {
                    const dns_name = out[value_start..pos];
                    // Remove trailing dot if present
                    var end = dns_name.len;
                    if (end > 0 and dns_name[end - 1] == '.') {
                        end -= 1;
                    }
                    const clean_name = dns_name[0..end];
                    const url = std.fmt.allocPrint(allocator, "https://{s}", .{clean_name}) catch return null;
                    return url;
                }
            }
        }

        return null;
    }
};

// ── Tests ───────────────────────────────────────────────────────────

test "tailscale tool name" {
    var tt = TailscaleTool{};
    const t = tt.tool();
    try std.testing.expectEqualStrings("tailscale", t.name());
}

test "tailscale tool description not empty" {
    var tt = TailscaleTool{};
    const t = tt.tool();
    try std.testing.expect(t.description().len > 0);
}

test "tailscale schema has action" {
    var tt = TailscaleTool{};
    const t = tt.tool();
    const schema = t.parametersJson();
    try std.testing.expect(std.mem.indexOf(u8, schema, "action") != null);
}

test "tailscale schema has port" {
    var tt = TailscaleTool{};
    const t = tt.tool();
    const schema = t.parametersJson();
    try std.testing.expect(std.mem.indexOf(u8, schema, "port") != null);
}

test "execute rejects missing action parameter" {
    var tt = TailscaleTool{};
    const t = tt.tool();
    const parsed = try root.parseTestArgs("{}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "action") != null);
}

test "execute rejects unknown action" {
    var tt = TailscaleTool{};
    const t = tt.tool();
    const parsed = try root.parseTestArgs("{\"action\": \"invalid\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    defer if (result.error_msg) |e| std.testing.allocator.free(e);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "Unknown") != null);
}

test "execute rejects serve without port" {
    var tt = TailscaleTool{};
    const t = tt.tool();
    const parsed = try root.parseTestArgs("{\"action\": \"serve\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "port") != null);
}

test "execute rejects funnel without port" {
    var tt = TailscaleTool{};
    const t = tt.tool();
    const parsed = try root.parseTestArgs("{\"action\": \"funnel\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "port") != null);
}

test "execute rejects invalid port (too low)" {
    var tt = TailscaleTool{};
    const t = tt.tool();
    const parsed = try root.parseTestArgs("{\"action\": \"serve\", \"port\": 0}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "Port") != null);
}

test "execute rejects invalid port (too high)" {
    var tt = TailscaleTool{};
    const t = tt.tool();
    const parsed = try root.parseTestArgs("{\"action\": \"serve\", \"port\": 70000}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "Port") != null);
}

test "tailscale parameters JSON is valid" {
    var tt = TailscaleTool{};
    const t = tt.tool();
    const schema = t.parametersJson();
    try std.testing.expect(schema[0] == '{');
    try std.testing.expect(std.mem.indexOf(u8, schema, "hostname") != null);
}
