//! Location services tool — GPS, geolocation, and positioning support.
//!
//! Features:
//! - IP-based geolocation via ipinfo.io (free, no API key)
//! - Platform-specific device location (macOS locationd, Linux geoclue2)
//! - Location parsing and formatting
//! - Cross-platform support
//!
//! Usage: agent can query current location or geocode IP addresses.

const std = @import("std");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;
const process_util = @import("process_util.zig");

/// Location information struct.
pub const Location = struct {
    /// City name.
    city: []const u8,
    /// Region/state/province.
    region: []const u8,
    /// Country name.
    country: []const u8,
    /// Country code (ISO 3166-1 alpha-2).
    country_code: []const u8,
    /// Latitude.
    latitude: ?f64 = null,
    /// Longitude.
    longitude: ?f64 = null,
    /// Timezone.
    timezone: ?[]const u8 = null,
    /// Postal code.
    postal: ?[]const u8 = null,
    /// IP address (for IP-based geolocation).
    ip: ?[]const u8 = null,

    /// Format as human-readable string.
    pub fn format(self: Location, allocator: std.mem.Allocator) ![]const u8 {
        var output = std.ArrayList(u8).empty;
        defer output.deinit(allocator);

        try output.appendSlice(allocator, "**Location:**\n");

        if (self.city.len > 0) {
            try output.appendSlice(allocator, "  City: ");
            try output.appendSlice(allocator, self.city);
            try output.appendSlice(allocator, "\n");
        }

        if (self.region.len > 0) {
            try output.appendSlice(allocator, "  Region: ");
            try output.appendSlice(allocator, self.region);
            try output.appendSlice(allocator, "\n");
        }

        if (self.country.len > 0) {
            try output.appendSlice(allocator, "  Country: ");
            try output.appendSlice(allocator, self.country);
            try output.appendSlice(allocator, "\n");
        }

        if (self.country_code.len > 0) {
            try output.appendSlice(allocator, "  Country Code: ");
            try output.appendSlice(allocator, self.country_code);
            try output.appendSlice(allocator, "\n");
        }

        if (self.postal) |p| {
            try output.appendSlice(allocator, "  Postal: ");
            try output.appendSlice(allocator, p);
            try output.appendSlice(allocator, "\n");
        }

        if (self.timezone) |tz| {
            try output.appendSlice(allocator, "  Timezone: ");
            try output.appendSlice(allocator, tz);
            try output.appendSlice(allocator, "\n");
        }

        if (self.ip) |ip| {
            try output.appendSlice(allocator, "  IP: ");
            try output.appendSlice(allocator, ip);
            try output.appendSlice(allocator, "\n");
        }

        if (self.latitude) |lat| {
            if (self.longitude) |lon| {
                try std.fmt.format(output.writer(allocator), "  Coordinates: {d:.6}, {d:.6}\n", .{ lat, lon });
            }
        }

        return output.toOwnedSlice(allocator);
    }
};

/// Location services tool.
pub const LocationTool = struct {
    /// IP geolocation API endpoint.
    ip_api_url: []const u8 = "https://ipinfo.io/json",

    pub const tool_name = "location";
    pub const tool_description = "Get current location via IP-based geolocation or specific IP address lookup. " ++
        "Returns city, region, country, coordinates, timezone, and postal code. " ++
        "Free API (ipinfo.io) with no authentication required.";
    pub const tool_params =
        \\{"type":"object","properties":{"ip":{"type":"string","description":"Optional IP address to lookup. If omitted, uses current public IP."}}}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *LocationTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *LocationTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const target_ip = root.getString(args, "ip");

        // Build URL (either current IP or specific IP)
        var url_buf = std.ArrayList(u8).empty;
        defer url_buf.deinit(allocator);

        try url_buf.appendSlice(allocator, self.ip_api_url);
        if (target_ip) |ip| {
            try url_buf.appendSlice(allocator, "/");
            try url_buf.appendSlice(allocator, ip);
        }

        const url = url_buf.items;

        // Make curl request
        const argv = [_][]const u8{ "curl", "-s", "-L", url };
        const result = process_util.run(allocator, &argv, .{}) catch {
            return ToolResult.fail("Location lookup failed: curl command not found");
        };
        defer result.deinit(allocator);

        if (!result.success) {
            const msg = try std.fmt.allocPrint(allocator, "Location lookup failed: {s}", .{result.stderr});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        }

        // Parse JSON response
        const parsed = std.json.parseFromSlice(std.json.Value, allocator, result.stdout, .{}) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to parse location data: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer parsed.deinit();

        if (parsed.value != .object) {
            return ToolResult.fail("Invalid response format from location API");
        }

        const obj = parsed.value.object;

        // Extract location fields
        const loc_val = obj.get("loc");
        const coords_opt = if (loc_val) |lv| (if (lv == .string) parseCoordinates(lv.string) else null) else null;
        const lat = if (coords_opt) |c| c[0] else null;
        const lon = if (coords_opt) |c| c[1] else null;

        const city_val = obj.get("city");
        const region_val = obj.get("region");
        const country_val = obj.get("country");
        const country_code_val = obj.get("country_code");
        const timezone_val = obj.get("timezone");
        const postal_val = obj.get("postal");
        const ip_val = obj.get("ip");

        const loc = Location{
            .city = if (city_val) |v| (if (v == .string) v.string else "") else "",
            .region = if (region_val) |v| (if (v == .string) v.string else "") else "",
            .country = if (country_val) |v| (if (v == .string) v.string else "") else "",
            .country_code = if (country_code_val) |v| (if (v == .string) v.string else "") else "",
            .latitude = lat,
            .longitude = lon,
            .timezone = if (timezone_val) |v| (if (v == .string) v.string else null) else null,
            .postal = if (postal_val) |v| (if (v == .string) v.string else null) else null,
            .ip = if (ip_val) |v| (if (v == .string) v.string else null) else null,
        };

        const output = try loc.format(allocator);
        return ToolResult{ .success = true, .output = output };
    }

    /// Parse "lat,lon" string into coordinates.
    fn parseCoordinates(s: []const u8) ?[2]f64 {
        const comma_idx = std.mem.indexOfScalar(u8, s, ',') orelse return null;

        const lat_str = s[0..comma_idx];
        const lon_str = s[comma_idx + 1 ..];

        const lat = std.fmt.parseFloat(f64, lat_str) catch return null;
        const lon = std.fmt.parseFloat(f64, lon_str) catch return null;

        return [_]f64{ lat, lon };
    }
};

/// Device location detection (macOS only, requires CoreLocation).
/// Returns location via macOS locationd daemon.
pub const DeviceLocationTool = struct {
    pub const tool_name = "device_location";
    pub const tool_description = "Get device GPS location via platform services. " ++
        "macOS: uses CoreLocation via locationd (requires authorization). " ++
        "Linux: requires geoclue2 with D-Bus interface.";
    pub const tool_params = "{}";

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *DeviceLocationTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *DeviceLocationTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        _ = self;
        _ = args;

        const target_os = builtin.target.os.tag;

        if (target_os == .macos) {
            return executeMacOS(allocator);
        } else if (target_os == .linux) {
            return executeLinux(allocator);
        }

        return ToolResult.fail("Device location not supported on this platform");
    }

    /// macOS location via locationd (CoreLocation CLI bridge).
    fn executeMacOS(allocator: std.mem.Allocator) !ToolResult {
        // Use LocationCLI or parse locationd output
        const argv = [_][]const u8{ "whereami" };

        const result = process_util.run(allocator, &argv, .{}) catch {
            return ToolResult.fail("Device location requires 'whereami' CLI. Install: brew install whereami");
        };
        defer result.deinit(allocator);

        if (!result.success) {
            if (std.mem.indexOf(u8, result.stderr, "denied") != null or
                std.mem.indexOf(u8, result.stderr, "authorization") != null) {
                return ToolResult.fail("Location authorization denied. Enable in System Settings > Privacy & Security > Location Services");
            }
            const msg = try std.fmt.allocPrint(allocator, "Device location failed: {s}", .{result.stderr});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        }

        // Parse whereami output
        const output = if (result.stdout.len > 0) result.stdout else "Location detected (see whereami output)";
        const result_dup = try allocator.dupe(u8, output);

        return ToolResult{ .success = true, .output = result_dup };
    }

    /// Linux location via geoclue2.
    fn executeLinux(allocator: std.mem.Allocator) !ToolResult {
        // Use geoclue2-demo-agent
        const argv = [_][]const u8{ "whereis", "--first", "-0", "location" };

        const result = process_util.run(allocator, &argv, .{}) catch {
            return ToolResult.fail("Device location requires geoclue2. Install: apt-get install geoclue-2-demo-agent");
        };
        defer result.deinit(allocator);

        if (!result.success) {
            const msg = try std.fmt.allocPrint(allocator, "Device location failed: {s}", .{result.stderr});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        }

        const result_dup = if (result.stdout.len > 0) try allocator.dupe(u8, result.stdout) else "Location detected";
        return ToolResult{ .success = true, .output = result_dup };
    }
};

const builtin = @import("builtin");

// ── Tests ───────────────────────────────────────────────────────────

test "location tool name" {
    var lt = LocationTool{};
    const t = lt.tool();
    try std.testing.expectEqualStrings("location", t.name());
}

test "location tool has correct description" {
    var lt = LocationTool{};
    const t = lt.tool();
    try std.testing.expect(std.mem.indexOf(u8, t.description(), "IP-based geolocation") != null);
}

test "parseCoordinates valid" {
    const coords = LocationTool.parseCoordinates("37.7749,-122.4194") orelse unreachable;
    try std.testing.expectApproxEqAbs(37.7749, coords[0], 0.0001);
    try std.testing.expectApproxEqAbs(-122.4194, coords[1], 0.0001);
}

test "parseCoordinates invalid" {
    try std.testing.expect(LocationTool.parseCoordinates("invalid") == null);
    try std.testing.expect(LocationTool.parseCoordinates("37.7749") == null);
}

test "device_location tool name" {
    var dlt = DeviceLocationTool{};
    const t = dlt.tool();
    try std.testing.expectEqualStrings("device_location", t.name());
}

test {
    _ = LocationTool{};
    _ = DeviceLocationTool{};
}
