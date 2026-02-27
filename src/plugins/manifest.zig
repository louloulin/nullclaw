//! Plugin Manifest System
//!
//! This module provides plugin manifest parsing, validation, and metadata extraction.
//! It follows OpenClaw's manifest.ts design for plugin discovery and validation.

const std = @import("std");

/// Plugin kind/type classification
pub const PluginKind = enum {
    /// Channel plugin (communication channel)
    channel,
    /// Provider plugin (LLM provider)
    provider,
    /// Tool plugin (agent tool)
    tool,
    /// Skill plugin (agent skill)
    skill,
    /// Extension plugin (general extension)
    extension,

    /// Parse plugin kind from string
    pub fn fromString(s: []const u8) ?PluginKind {
        if (std.mem.eql(u8, s, "channel")) return .channel;
        if (std.mem.eql(u8, s, "provider")) return .provider;
        if (std.mem.eql(u8, s, "tool")) return .tool;
        if (std.mem.eql(u8, s, "skill")) return .skill;
        if (std.mem.eql(u8, s, "extension")) return .extension;

        // Try case-insensitive comparison
        const lower_buf = std.heap.page_allocator.alloc(u8, s.len) catch return null;
        defer std.heap.page_allocator.free(lower_buf);
        for (s, 0..) |c, i| {
            lower_buf[i] = std.ascii.toLower(c);
        }

        if (std.mem.eql(u8, lower_buf, "channel")) return .channel;
        if (std.mem.eql(u8, lower_buf, "provider")) return .provider;
        if (std.mem.eql(u8, lower_buf, "tool")) return .tool;
        if (std.mem.eql(u8, lower_buf, "skill")) return .skill;
        if (std.mem.eql(u8, lower_buf, "extension")) return .extension;

        return null;
    }

    /// Convert to string representation
    pub fn toString(kind: PluginKind) []const u8 {
        return switch (kind) {
            .channel => "channel",
            .provider => "provider",
            .tool => "tool",
            .skill => "skill",
            .extension => "extension",
        };
    }
};

/// JSON Schema type for configuration validation
pub const SchemaType = enum {
    object,
    string,
    number,
    boolean,
    array,
};

/// Property definition in ConfigSchema
pub const Property = struct {
    type: SchemaType,
    description: []const u8,
    default: ?std.json.Value = null,
    required: bool = false,
};

/// Configuration schema for plugin validation
pub const ConfigSchema = struct {
    type: SchemaType,
    properties: std.StringHashMap(Property),
    required: [][]const u8,

    /// Initialize ConfigSchema
    pub fn init(allocator: std.mem.Allocator) ConfigSchema {
        return .{
            .type = .object,
            .properties = std.StringHashMap(Property).init(allocator),
            .required = &[_][]const u8{},
        };
    }

    /// Deinitialize ConfigSchema
    pub fn deinit(schema: *ConfigSchema, allocator: std.mem.Allocator) void {
        var iter = schema.properties.iterator();
        while (iter.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            if (entry.value_ptr.description.len > 0) {
                allocator.free(entry.value_ptr.description);
            }
            // Clean up default value if it's a string
            if (entry.value_ptr.default) |def| {
                switch (def) {
                    .string => |s| allocator.free(s),
                    else => {},
                }
            }
        }
        schema.properties.deinit();
        allocator.free(schema.required);
    }
};

/// Plugin manifest structure
/// Follows OpenClaw's PluginManifest design
pub const PluginManifest = struct {
    allocator: std.mem.Allocator,
    /// Unique plugin identifier
    id: []const u8,
    /// Human-readable plugin name
    name: []const u8,
    /// Plugin version (semver)
    version: []const u8,
    /// Plugin description
    description: []const u8,
    /// Plugin type/kind
    kind: PluginKind,
    /// Channel names provided by this plugin
    channels: [][]const u8,
    /// Provider names provided by this plugin
    providers: [][]const u8,
    /// Tool names provided by this plugin
    tools: [][]const u8,
    /// Optional configuration schema
    config_schema: ?ConfigSchema = null,
    /// Optional author name
    author: []const u8 = "",
    /// Optional license
    license: []const u8 = "",
    /// Optional homepage URL
    homepage: []const u8 = "",
    /// Optional repository URL
    repository: []const u8 = "",

    /// Parse plugin manifest from JSON string
    pub fn parse(allocator: std.mem.Allocator, json_str: []const u8) !PluginManifest {
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_str, .{
            .ignore_unknown_fields = true,
        });
        defer parsed.deinit();

        const obj = parsed.value.object;

        // Required fields
        const id = try extractString(allocator, obj, "id");
        errdefer allocator.free(id);

        const name = try extractString(allocator, obj, "name");
        errdefer allocator.free(name);

        const version = try extractString(allocator, obj, "version");
        errdefer allocator.free(version);

        const description = try extractString(allocator, obj, "description");
        errdefer allocator.free(description);

        const kind_str = try extractString(allocator, obj, "kind");
        defer allocator.free(kind_str);

        const kind = PluginKind.fromString(kind_str) orelse
            return error.InvalidPluginKind;

        // Optional fields with defaults
        const author = extractString(allocator, obj, "author") catch "";
        errdefer if (author.len > 0) allocator.free(author);

        const license = extractString(allocator, obj, "license") catch "";
        errdefer if (license.len > 0) allocator.free(license);

        const homepage = extractString(allocator, obj, "homepage") catch "";
        errdefer if (homepage.len > 0) allocator.free(homepage);

        const repository = extractString(allocator, obj, "repository") catch "";
        errdefer if (repository.len > 0) allocator.free(repository);

        // Array fields
        const channels = try extractStringArray(allocator, obj, "channels");
        errdefer {
            for (channels) |item| allocator.free(item);
            allocator.free(channels);
        }

        const providers = try extractStringArray(allocator, obj, "providers");
        errdefer {
            for (providers) |item| allocator.free(item);
            allocator.free(providers);
        }

        const tools = try extractStringArray(allocator, obj, "tools");
        errdefer {
            for (tools) |item| allocator.free(item);
            allocator.free(tools);
        }

        // Optional config schema
        var config_schema: ?ConfigSchema = null;
        if (obj.get("configSchema")) |config_val| {
            if (config_val == .object) {
                config_schema = try parseConfigSchema(allocator, config_val.object);
            }
        }

        return PluginManifest{
            .allocator = allocator,
            .id = id,
            .name = name,
            .version = version,
            .description = description,
            .kind = kind,
            .channels = channels,
            .providers = providers,
            .tools = tools,
            .config_schema = config_schema,
            .author = author,
            .license = license,
            .homepage = homepage,
            .repository = repository,
        };
    }

    /// Load plugin manifest from file
    pub fn loadFromFile(allocator: std.mem.Allocator, path: []const u8) !PluginManifest {
        const file = try std.fs.cwd().openFile(path, .{});
        defer file.close();

        const size = try file.getEndPos();
        const content = try allocator.alloc(u8, size);
        errdefer allocator.free(content);

        _ = try file.readAll(content);

        const manifest = try parse(allocator, content);
        allocator.free(content); // Free the file content after parsing

        return manifest;
    }

    /// Validate manifest structure and required fields
    pub fn validate(manifest: *const PluginManifest) !void {
        // Validate required fields are not empty
        if (manifest.id.len == 0) return error.EmptyId;
        if (manifest.name.len == 0) return error.EmptyName;
        if (manifest.version.len == 0) return error.EmptyVersion;
        if (manifest.description.len == 0) return error.EmptyDescription;

        // Validate version format (basic semver check)
        if (!isValidVersion(manifest.version)) {
            return error.InvalidVersionFormat;
        }

        // Validate that arrays match the plugin kind
        switch (manifest.kind) {
            .channel => {
                if (manifest.channels.len == 0) return error.ChannelPluginRequiresChannels;
            },
            .provider => {
                if (manifest.providers.len == 0) return error.ProviderPluginRequiresProviders;
            },
            .tool => {
                if (manifest.tools.len == 0) return error.ToolPluginRequiresTools;
            },
            .skill, .extension => {
                // Skills and extensions can have any combination
            },
        }

        // Validate config schema if present
        if (manifest.config_schema) |*schema| {
            try validateConfigSchema(schema);
        }
    }

    /// Get metadata as formatted string
    pub fn getMetadata(manifest: *const PluginManifest, allocator: std.mem.Allocator) ![]const u8 {
        return std.fmt.allocPrint(allocator,
            \\Plugin: {s} v{s}
            \\  ID: {s}
            \\  Kind: {s}
            \\  Description: {s}
            \\  Author: {s}
            \\  Channels: {d}
            \\  Providers: {d}
            \\  Tools: {d}
        , .{
            manifest.name,
            manifest.version,
            manifest.id,
            manifest.kind.toString(),
            manifest.description,
            if (manifest.author.len > 0) manifest.author else "Unknown",
            manifest.channels.len,
            manifest.providers.len,
            manifest.tools.len,
        });
    }

    /// Deinitialize manifest and free all owned memory
    pub fn deinit(manifest: *PluginManifest) void {
        const allocator = manifest.allocator;

        // Free owned strings
        if (manifest.id.len > 0) allocator.free(manifest.id);
        if (manifest.name.len > 0) allocator.free(manifest.name);
        if (manifest.version.len > 0) allocator.free(manifest.version);
        if (manifest.description.len > 0) allocator.free(manifest.description);
        if (manifest.author.len > 0) allocator.free(manifest.author);
        if (manifest.license.len > 0) allocator.free(manifest.license);
        if (manifest.homepage.len > 0) allocator.free(manifest.homepage);
        if (manifest.repository.len > 0) allocator.free(manifest.repository);

        // Free arrays
        for (manifest.channels) |item| allocator.free(item);
        allocator.free(manifest.channels);

        for (manifest.providers) |item| allocator.free(item);
        allocator.free(manifest.providers);

        for (manifest.tools) |item| allocator.free(item);
        allocator.free(manifest.tools);

        // Free config schema if present
        if (manifest.config_schema) |*schema| {
            schema.deinit(allocator);
        }
    }
};

/// Extract a string field from JSON object
fn extractString(allocator: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8) ![]const u8 {
    if (obj.get(key)) |val| {
        if (val == .string) {
            return allocator.dupe(u8, val.string);
        }
        return error.FieldNotString;
    }
    return error.MissingRequiredField;
}

/// Extract a string array from JSON object (defaults to empty array if missing)
fn extractStringArray(allocator: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8) ![][]const u8 {
    if (obj.get(key)) |val| {
        if (val == .array) {
            const list = try allocator.alloc([]const u8, val.array.items.len);
            errdefer {
                for (list) |item| {
                    if (item.len > 0) allocator.free(item);
                }
                allocator.free(list);
            }

            for (val.array.items, 0..) |item, i| {
                if (item == .string) {
                    list[i] = try allocator.dupe(u8, item.string);
                } else {
                    return error.ArrayItemNotString;
                }
            }
            return list;
        }
        return error.FieldNotArray;
    }
    // Return empty array if field is missing
    return &[_][]const u8{};
}

/// Parse config schema from JSON object
fn parseConfigSchema(allocator: std.mem.Allocator, obj: std.json.ObjectMap) !ConfigSchema {
    var schema = ConfigSchema.init(allocator);
    errdefer schema.deinit(allocator);

    // Parse type
    if (obj.get("type")) |type_val| {
        if (type_val == .string) {
            if (std.mem.eql(u8, type_val.string, "object")) {
                schema.type = .object;
            } else if (std.mem.eql(u8, type_val.string, "string")) {
                schema.type = .string;
            } else if (std.mem.eql(u8, type_val.string, "number")) {
                schema.type = .number;
            } else if (std.mem.eql(u8, type_val.string, "boolean")) {
                schema.type = .boolean;
            } else if (std.mem.eql(u8, type_val.string, "array")) {
                schema.type = .array;
            } else {
                return error.UnknownSchemaType;
            }
        }
    }

    // Parse properties
    if (obj.get("properties")) |props_val| {
        if (props_val == .object) {
            var prop_iter = props_val.object.iterator();
            while (prop_iter.next()) |entry| {
                const prop_name = entry.key_ptr.*;
                const prop_obj = entry.value_ptr.*;

                if (prop_obj != .object) continue;

                var property = Property{
                    .type = .string, // default
                    .description = "",
                    .default = null,
                    .required = false,
                };

                // Extract property type
                if (prop_obj.object.get("type")) |type_val| {
                    if (type_val == .string) {
                        if (std.mem.eql(u8, type_val.string, "string")) {
                            property.type = .string;
                        } else if (std.mem.eql(u8, type_val.string, "number")) {
                            property.type = .number;
                        } else if (std.mem.eql(u8, type_val.string, "boolean")) {
                            property.type = .boolean;
                        } else if (std.mem.eql(u8, type_val.string, "array")) {
                            property.type = .array;
                        } else if (std.mem.eql(u8, type_val.string, "object")) {
                            property.type = .object;
                        }
                    }
                }

                // Extract description
                if (prop_obj.object.get("description")) |desc_val| {
                    if (desc_val == .string) {
                        property.description = try allocator.dupe(u8, desc_val.string);
                    }
                }

                // Extract default value
                if (prop_obj.object.get("default")) |default_val| {
                    property.default = try copyJsonValue(allocator, default_val);
                }

                // Extract required flag
                if (prop_obj.object.get("required")) |req_val| {
                    if (req_val == .bool) {
                        property.required = req_val.bool;
                    }
                }

                const key_copy = try allocator.dupe(u8, prop_name);
                try schema.properties.put(key_copy, property);
            }
        }
    }

    // Parse required array
    if (obj.get("required")) |req_val| {
        if (req_val == .array) {
            schema.required = try allocator.alloc([]const u8, req_val.array.items.len);
            for (req_val.array.items, 0..) |item, i| {
                if (item == .string) {
                    schema.required[i] = try allocator.dupe(u8, item.string);
                } else {
                    return error.RequiredArrayItemNotString;
                }
            }
        }
    }

    return schema;
}

/// Copy a JSON value (deep copy for strings)
fn copyJsonValue(allocator: std.mem.Allocator, val: std.json.Value) !std.json.Value {
    return switch (val) {
        .string => |s| std.json.Value{ .string = try allocator.dupe(u8, s) },
        .array => |arr| blk: {
            var new_arr = std.json.Array.init(allocator);
            try new_arr.ensureTotalCapacity(arr.items.len);
            for (arr.items) |item| {
                new_arr.appendAssumeCapacity(try copyJsonValue(allocator, item));
            }
            break :blk std.json.Value{ .array = new_arr };
        },
        .object => |obj| blk: {
            var new_obj = std.json.ObjectMap.init(allocator);
            var iter = obj.iterator();
            while (iter.next()) |entry| {
                const key_copy = try allocator.dupe(u8, entry.key_ptr.*);
                const val_copy = try copyJsonValue(allocator, entry.value_ptr.*);
                try new_obj.put(key_copy, val_copy);
            }
            break :blk std.json.Value{ .object = new_obj };
        },
        else => val, // bool, null, number can be copied directly
    };
}

/// Validate config schema structure
fn validateConfigSchema(schema: *const ConfigSchema) !void {
    _ = schema;
    // Basic validation - can be extended
    return;
}

/// Check if version string is valid (basic semver validation)
fn isValidVersion(version: []const u8) bool {
    if (version.len == 0) return false;

    // Basic check: should contain at least one dot
    var dot_count: usize = 0;
    for (version) |c| {
        if (c == '.') dot_count += 1;
    }

    return dot_count >= 1;
}

// Test cases
test "parse plugin manifest" {
    const json =
        \\{
        \\  "id": "test-plugin",
        \\  "name": "Test Plugin",
        \\  "version": "1.0.0",
        \\  "description": "A test plugin",
        \\  "kind": "tool",
        \\  "channels": [],
        \\  "providers": [],
        \\  "tools": ["test_tool"],
        \\  "author": "Test Author",
        \\  "configSchema": {
        \\    "type": "object",
        \\    "properties": {
        \\      "apiKey": {
        \\        "type": "string",
        \\        "description": "API key for service",
        \\        "required": true
        \\      }
        \\    },
        \\    "required": ["apiKey"]
        \\  }
        \\}
    ;

    const allocator = std.testing.allocator;
    const manifest = try PluginManifest.parse(allocator, json);
    defer manifest.deinit();

    try std.testing.expectEqualStrings("test-plugin", manifest.id);
    try std.testing.expectEqualStrings("Test Plugin", manifest.name);
    try std.testing.expectEqualStrings("1.0.0", manifest.version);
    try std.testing.expect(manifest.kind == .tool);
    try std.testing.expectEqual(@as(usize, 1), manifest.tools.len);
}

test "validate plugin manifest" {
    const json =
        \\{
        \\  "id": "test-channel",
        \\  "name": "Test Channel",
        \\  "version": "1.0.0",
        \\  "description": "A test channel plugin",
        \\  "kind": "channel",
        \\  "channels": ["test_channel"],
        \\  "providers": [],
        \\  "tools": []
        \\}
    ;

    const allocator = std.testing.allocator;
    var manifest = try PluginManifest.parse(allocator, json);
    defer manifest.deinit();

    try manifest.validate();
}

test "validate channel plugin without channels should fail" {
    const json =
        \\{
        \\  "id": "test-channel",
        \\  "name": "Test Channel",
        \\  "version": "1.0.0",
        \\  "description": "A test channel plugin",
        \\  "kind": "channel",
        \\  "channels": [],
        \\  "providers": [],
        \\  "tools": []
        \\}
    ;

    const allocator = std.testing.allocator;
    var manifest = try PluginManifest.parse(allocator, json);
    defer manifest.deinit();

    try std.testing.expectError(error.ChannelPluginRequiresChannels, manifest.validate());
}

test "plugin kind from string" {
    try std.testing.expectEqual(PluginKind.channel, PluginKind.fromString("channel").?);
    try std.testing.expectEqual(PluginKind.provider, PluginKind.fromString("provider").?);
    try std.testing.expectEqual(PluginKind.tool, PluginKind.fromString("tool").?);
    try std.testing.expectEqual(PluginKind.skill, PluginKind.fromString("skill").?);
    try std.testing.expectEqual(PluginKind.extension, PluginKind.fromString("extension").?);
    try std.testing.expectEqual(@as(?PluginKind, null), PluginKind.fromString("invalid"));
}
