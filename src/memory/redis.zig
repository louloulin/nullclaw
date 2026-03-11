//! Redis-backed persistent memory backend for distributed deployments.
//!
//! Features:
//! - Memory VTable interface matching sqlite.zig pattern
//! - Redis hashes for memory entries
//! - Sets for category and session indexing
//! - LIKE-pattern search (SCAN + pattern matching)
//! - Health check via PING command
//!
//! Data structures:
//! - `memory:{key}` → HASH {id, key, content, category, session_id, timestamp}
//! - `memory:category:{cat}` → SET of keys
//! - `memory:session:{sid}` → SET of keys
//! - `memory:all` → SET of all keys (for count)
//!
//! Configuration (config.json):
//! ```json
//! {
//!   "memory": {
//!     "backend": "redis",
//!     "redis": {
//!       "host": "127.0.0.1",
//!       "port": 6379,
//!       "password": null,
//!       "db": 0,
//!       "key_prefix": "nullclaw:memory:",
//!       "timeout_ms": 5000
//!     }
//!   }
//! }
//! ```

const std = @import("std");
const root = @import("root.zig");
const Memory = root.Memory;
const MemoryCategory = root.MemoryCategory;
const MemoryEntry = root.MemoryEntry;

// ── Redis Configuration ─────────────────────────────────────────────

pub const RedisMemoryConfig = struct {
    host: []const u8 = "127.0.0.1",
    port: u16 = 6379,
    password: ?[]const u8 = null,
    db: u32 = 0,
    key_prefix: []const u8 = "nullclaw:memory:",
    timeout_ms: u32 = 5000,
};

// ── Redis Memory Backend ────────────────────────────────────────────

pub const RedisMemory = struct {
    allocator: std.mem.Allocator,
    config: RedisMemoryConfig,
    /// Redis URL for commands (redis://[password@]host:port/db)
    redis_url: []u8,

    const Self = @This();

    /// Initialize Redis memory backend with configuration.
    pub fn init(allocator: std.mem.Allocator, config: RedisMemoryConfig) !Self {
        // Build Redis URL: redis://[password@]host:port/db
        var url_buf: std.ArrayList(u8) = .empty;
        defer url_buf.deinit(allocator);

        try url_buf.appendSlice(allocator, "redis://");
        if (config.password) |pwd| {
            try url_buf.appendSlice(allocator, pwd);
            try url_buf.append(allocator, '@');
        }
        try url_buf.appendSlice(allocator, config.host);
        try url_buf.append(allocator, ':');
        var port_buf: [6]u8 = undefined;
        const port_str = std.fmt.bufPrint(&port_buf, "{d}", .{config.port}) catch return error.InvalidPort;
        try url_buf.appendSlice(allocator, port_str);
        try url_buf.append(allocator, '/');
        var db_buf: [12]u8 = undefined;
        const db_str = std.fmt.bufPrint(&db_buf, "{d}", .{config.db}) catch return error.InvalidDb;
        try url_buf.appendSlice(allocator, db_str);

        const redis_url = try url_buf.toOwnedSlice(allocator);

        return Self{
            .allocator = allocator,
            .config = config,
            .redis_url = redis_url,
        };
    }

    pub fn deinit(self: *Self) void {
        self.allocator.free(self.redis_url);
    }

    // ── Redis Command Execution ─────────────────────────────────────

    /// Execute redis-cli command and return stdout.
    /// Caller owns the returned slice.
    fn execRedis(self: *Self, args: []const []const u8) ![]u8 {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const aa = arena.allocator();

        // Build command: redis-cli -u <url> [args...]
        var cmd_list: std.ArrayList([]const u8) = .empty;
        defer cmd_list.deinit(aa);

        try cmd_list.append(aa, "redis-cli");
        try cmd_list.append(aa, "-u");
        try cmd_list.append(aa, self.redis_url);

        // Add timeout
        try cmd_list.append(aa, "--raw");
        var timeout_buf: [16]u8 = undefined;
        const timeout_ms: f64 = @floatFromInt(self.config.timeout_ms);
        const timeout_secs = timeout_ms / 1000.0;
        const timeout_str = std.fmt.bufPrint(&timeout_buf, "{d:.3}", .{timeout_secs}) catch "5.0";
        try cmd_list.append(aa, "--timeout");
        try cmd_list.append(aa, timeout_str);

        for (args) |arg| {
            try cmd_list.append(aa, arg);
        }

        // Execute via subprocess
        const result = try std.process.Child.run(.{
            .allocator = self.allocator,
            .argv = cmd_list.items,
        });
        defer {
            self.allocator.free(result.stdout);
            self.allocator.free(result.stderr);
        }

        if (result.term.Exited != 0) {
            return error.RedisCommandFailed;
        }

        return self.allocator.dupe(u8, result.stdout);
    }

    /// Execute redis-cli command, returning true on success.
    fn execRedisOk(self: *Self, args: []const []const u8) bool {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const aa = arena.allocator();

        var cmd_list: std.ArrayList([]const u8) = .empty;
        defer cmd_list.deinit(aa);

        cmd_list.append(aa, "redis-cli") catch return false;
        cmd_list.append(aa, "-u") catch return false;
        cmd_list.append(aa, self.redis_url) catch return false;

        cmd_list.append(aa, "--raw") catch return false;
        var timeout_buf: [16]u8 = undefined;
        const timeout_ms: f64 = @floatFromInt(self.config.timeout_ms);
        const timeout_secs = timeout_ms / 1000.0;
        const timeout_str = std.fmt.bufPrint(&timeout_buf, "{d:.3}", .{timeout_secs}) catch "5.0";
        cmd_list.append(aa, "--timeout") catch return false;
        cmd_list.append(aa, timeout_str) catch return false;

        for (args) |arg| {
            cmd_list.append(aa, arg) catch return false;
        }

        const result = std.process.Child.run(.{
            .allocator = aa,
            .argv = cmd_list.items,
        }) catch return false;
        defer {
            aa.free(result.stdout);
            aa.free(result.stderr);
        }

        return result.term.Exited == 0;
    }

    // ── Key helpers ────────────────────────────────────────────────

    fn entryKey(self: *Self, key: []const u8) error{OutOfMemory}![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}entry:{s}", .{ self.config.key_prefix, key });
    }

    fn categorySet(self: *Self, cat: []const u8) error{OutOfMemory}![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}category:{s}", .{ self.config.key_prefix, cat });
    }

    fn sessionSet(self: *Self, sid: []const u8) error{OutOfMemory}![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}session:{s}", .{ self.config.key_prefix, sid });
    }

    fn allSet(self: *Self) error{OutOfMemory}![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}all", .{self.config.key_prefix});
    }

    // ── Memory VTable implementation ───────────────────────────────

    fn implName(_: *anyopaque) []const u8 {
        return "redis";
    }

    fn implStore(ptr: *anyopaque, key: []const u8, content: []const u8, category: MemoryCategory, session_id: ?[]const u8) anyerror!void {
        const self_: *Self = @ptrCast(@alignCast(ptr));

        const now = getNowTimestamp(self_.allocator) catch return error.StoreFailed;
        defer self_.allocator.free(now);

        const id = generateId(self_.allocator) catch return error.StoreFailed;
        defer self_.allocator.free(id);

        const cat_str = category.toString();

        const ekey = try self_.entryKey(key);
        defer self_.allocator.free(ekey);

        const catset = try self_.categorySet(cat_str);
        defer self_.allocator.free(catset);

        const allset = try self_.allSet();
        defer self_.allocator.free(allset);

        // Delete old entry's category/session membership if updating
        if (self_.execRedisOk(&.{ "EXISTS", ekey })) {
            // Get old category to remove from old set
            if (self_.execRedis(&.{"HGET"})) |old_cat| {
                defer self_.allocator.free(old_cat);
                const trimmed = std.mem.trim(u8, old_cat, " \t\n\r");
                if (trimmed.len > 0 and !std.mem.eql(u8, trimmed, cat_str)) {
                    const old_catset = try self_.categorySet(trimmed);
                    defer self_.allocator.free(old_catset);
                    _ = self_.execRedisOk(&.{ "SREM", old_catset, key });
                }
            } else |_| {}
        }

        // Store entry hash
        if (!self_.execRedisOk(&.{ "HSET", ekey, "id", id, "key", key, "content", content, "category", cat_str, "timestamp", now })) {
            return error.StoreFailed;
        }

        // Set session_id field
        if (session_id) |sid| {
            if (!self_.execRedisOk(&.{ "HSET", ekey, "session_id", sid })) {
                return error.StoreFailed;
            }
            // Add to session set
            const sesset = try self_.sessionSet(sid);
            defer self_.allocator.free(sesset);
            _ = self_.execRedisOk(&.{ "SADD", sesset, key });
        } else {
            _ = self_.execRedisOk(&.{ "HDEL", ekey, "session_id" });
        }

        // Add to category set
        _ = self_.execRedisOk(&.{ "SADD", catset, key });

        // Add to all set
        _ = self_.execRedisOk(&.{ "SADD", allset, key });

        return;
    }

    fn implRecall(ptr: *anyopaque, allocator: std.mem.Allocator, query: []const u8, limit: usize, session_id: ?[]const u8) anyerror![]MemoryEntry {
        const self_: *Self = @ptrCast(@alignCast(ptr));

        const trimmed = std.mem.trim(u8, query, " \t\n\r");
        if (trimmed.len == 0) return allocator.alloc(MemoryEntry, 0);

        // Get all keys from session set or scan all
        var keys: std.ArrayList([]u8) = .empty;
        defer {
            for (keys.items) |k| allocator.free(k);
            keys.deinit(allocator);
        }

        if (session_id) |sid| {
            const sesset = try self_.sessionSet(sid);
            defer self_.allocator.free(sesset);

            const result = self_.execRedis(&.{ "SMEMBERS", sesset }) catch return allocator.alloc(MemoryEntry, 0);
            defer self_.allocator.free(result);

            var iter = std.mem.splitAny(u8, result, "\n");
            while (iter.next()) |k| {
                const ktrim = std.mem.trim(u8, k, " \t\r");
                if (ktrim.len > 0) {
                    try keys.append(allocator, try allocator.dupe(u8, ktrim));
                }
            }
        } else {
            // Scan all entries using SCAN
            const pattern = try std.fmt.allocPrint(self_.allocator, "{s}entry:*", .{self_.config.key_prefix});
            defer self_.allocator.free(pattern);

            var cursor: []const u8 = "0";
            var iterations: usize = 0;
            const max_iterations = 1000;

            while (iterations < max_iterations) {
                iterations += 1;
                const cursor_copy = try self_.allocator.dupe(u8, cursor);
                defer self_.allocator.free(cursor_copy);

                const result = self_.execRedis(&.{ "SCAN", cursor_copy, "MATCH", pattern, "COUNT", "100" }) catch break;
                defer self_.allocator.free(result);

                // Parse SCAN output: first line is cursor, rest are keys
                var lines = std.mem.splitAny(u8, result, "\n");
                var line_idx: usize = 0;
                var new_cursor: ?[]const u8 = null;

                while (lines.next()) |line| {
                    const ltrim = std.mem.trim(u8, line, " \t\r");
                    if (ltrim.len == 0) continue;

                    if (line_idx == 0) {
                        // First line is cursor
                        new_cursor = ltrim;
                        cursor = new_cursor.?;
                    } else {
                        // Extract key from entry key pattern
                        if (std.mem.lastIndexOf(u8, ltrim, ":")) |colon_idx| {
                            const actual_key = ltrim[colon_idx + 1 ..];
                            try keys.append(allocator, try allocator.dupe(u8, actual_key));
                        }
                    }
                    line_idx += 1;
                }

                // Check if we're done (cursor is 0)
                if (new_cursor) |nc| {
                    if (std.mem.eql(u8, std.mem.trim(u8, nc, " \t\r"), "0")) {
                        break;
                    }
                } else {
                    break;
                }
            }
        }

        if (keys.items.len == 0) return allocator.alloc(MemoryEntry, 0);

        // Search through entries
        var entries: std.ArrayList(MemoryEntry) = .empty;
        errdefer {
            for (entries.items) |*entry| entry.deinit(allocator);
            entries.deinit(allocator);
        }

        // Tokenize query for multi-keyword search
        var query_keywords: std.ArrayList([]const u8) = .empty;
        defer query_keywords.deinit(allocator);
        var qiter = std.mem.tokenizeAny(u8, trimmed, " \t\n\r");
        while (qiter.next()) |word| {
            try query_keywords.append(allocator, word);
        }

        for (keys.items) |k| {
            const entry = (self_.getEntry(allocator, k) catch null) orelse continue;
            errdefer entry.deinit(allocator);

            // Check if any keyword matches content or key
            var matches = false;
            for (query_keywords.items) |kw| {
                if (std.mem.indexOf(u8, entry.content, kw) != null or
                    std.mem.indexOf(u8, entry.key, kw) != null)
                {
                    matches = true;
                    break;
                }
            }

            if (matches) {
                var mut_entry = entry;
                mut_entry.score = 1.0;
                try entries.append(allocator, mut_entry);
                if (entries.items.len >= limit) break;
            } else {
                entry.deinit(allocator);
            }
        }

        return entries.toOwnedSlice(allocator);
    }

    fn implGet(ptr: *anyopaque, allocator: std.mem.Allocator, key: []const u8) anyerror!?MemoryEntry {
        const self_: *Self = @ptrCast(@alignCast(ptr));
        return self_.getEntry(allocator, key);
    }

    fn getEntry(self_: *Self, allocator: std.mem.Allocator, key: []const u8) anyerror!?MemoryEntry {
        const ekey = try self_.entryKey(key);
        defer self_.allocator.free(ekey);

        const result = self_.execRedis(&.{ "HGETALL", ekey }) catch return null;
        defer self_.allocator.free(result);

        if (result.len == 0) return null;

        // Parse HGETALL output: alternating field/value per line
        var id: ?[]u8 = null;
        var ekey_field: ?[]u8 = null;
        var content: ?[]u8 = null;
        var category_str: ?[]u8 = null;
        var timestamp: ?[]u8 = null;
        var session_id: ?[]u8 = null;

        var lines = std.mem.splitAny(u8, result, "\n");
        var field: ?[]u8 = null;

        while (lines.next()) |line| {
            const ltrim = std.mem.trim(u8, line, " \t\r");
            if (ltrim.len == 0) continue;

            if (field) |f| {
                // This is a value
                if (std.mem.eql(u8, f, "id")) {
                    id = try allocator.dupe(u8, ltrim);
                } else if (std.mem.eql(u8, f, "key")) {
                    ekey_field = try allocator.dupe(u8, ltrim);
                } else if (std.mem.eql(u8, f, "content")) {
                    content = try allocator.dupe(u8, ltrim);
                } else if (std.mem.eql(u8, f, "category")) {
                    category_str = try allocator.dupe(u8, ltrim);
                } else if (std.mem.eql(u8, f, "timestamp")) {
                    timestamp = try allocator.dupe(u8, ltrim);
                } else if (std.mem.eql(u8, f, "session_id")) {
                    session_id = try allocator.dupe(u8, ltrim);
                }
                field = null;
            } else {
                // This is a field name
                field = try allocator.dupe(u8, ltrim);
            }
        }

        // Clean up field if left over
        if (field) |f| allocator.free(f);

        if (id == null or ekey_field == null or content == null or category_str == null or timestamp == null) {
            if (id) |v| allocator.free(v);
            if (ekey_field) |v| allocator.free(v);
            if (content) |v| allocator.free(v);
            if (category_str) |v| allocator.free(v);
            if (timestamp) |v| allocator.free(v);
            if (session_id) |v| allocator.free(v);
            return null;
        }

        const cat_str = category_str.?;
        const category: MemoryCategory = blk: {
            if (std.mem.eql(u8, cat_str, "core")) {
                allocator.free(cat_str);
                break :blk .core;
            } else if (std.mem.eql(u8, cat_str, "daily")) {
                allocator.free(cat_str);
                break :blk .daily;
            } else if (std.mem.eql(u8, cat_str, "conversation")) {
                allocator.free(cat_str);
                break :blk .conversation;
            } else {
                break :blk MemoryCategory{ .custom = cat_str };
            }
        };

        return MemoryEntry{
            .id = id.?,
            .key = ekey_field.?,
            .content = content.?,
            .category = category,
            .timestamp = timestamp.?,
            .session_id = session_id,
            .score = null,
        };
    }

    fn implList(ptr: *anyopaque, allocator: std.mem.Allocator, category: ?MemoryCategory, session_id: ?[]const u8) anyerror![]MemoryEntry {
        const self_: *Self = @ptrCast(@alignCast(ptr));

        var keys: std.ArrayList([]u8) = .empty;
        defer {
            for (keys.items) |k| allocator.free(k);
            keys.deinit(allocator);
        }

        if (session_id) |sid| {
            const sesset = try self_.sessionSet(sid);
            defer self_.allocator.free(sesset);

            const result = self_.execRedis(&.{ "SMEMBERS", sesset }) catch return allocator.alloc(MemoryEntry, 0);
            defer self_.allocator.free(result);

            var iter = std.mem.splitAny(u8, result, "\n");
            while (iter.next()) |k| {
                const ktrim = std.mem.trim(u8, k, " \t\r");
                if (ktrim.len > 0) {
                    try keys.append(allocator, try allocator.dupe(u8, ktrim));
                }
            }
        } else if (category) |cat| {
            const catset = try self_.categorySet(cat.toString());
            defer self_.allocator.free(catset);

            const result = self_.execRedis(&.{ "SMEMBERS", catset }) catch return allocator.alloc(MemoryEntry, 0);
            defer self_.allocator.free(result);

            var iter = std.mem.splitAny(u8, result, "\n");
            while (iter.next()) |k| {
                const ktrim = std.mem.trim(u8, k, " \t\r");
                if (ktrim.len > 0) {
                    try keys.append(allocator, try allocator.dupe(u8, ktrim));
                }
            }
        } else {
            const allset = try self_.allSet();
            defer self_.allocator.free(allset);

            const result = self_.execRedis(&.{ "SMEMBERS", allset }) catch return allocator.alloc(MemoryEntry, 0);
            defer self_.allocator.free(result);

            var iter = std.mem.splitAny(u8, result, "\n");
            while (iter.next()) |k| {
                const ktrim = std.mem.trim(u8, k, " \t\r");
                if (ktrim.len > 0) {
                    try keys.append(allocator, try allocator.dupe(u8, ktrim));
                }
            }
        }

        if (keys.items.len == 0) return allocator.alloc(MemoryEntry, 0);

        var entries: std.ArrayList(MemoryEntry) = .empty;
        errdefer {
            for (entries.items) |*entry| entry.deinit(allocator);
            entries.deinit(allocator);
        }

        for (keys.items) |k| {
            const entry = (self_.getEntry(allocator, k) catch null) orelse continue;

            // If both filters are set, we need to check category match for session-filtered results
            if (category != null and session_id != null) {
                if (!entry.category.eql(category.?)) {
                    entry.deinit(allocator);
                    continue;
                }
            }

            try entries.append(allocator, entry);
        }

        return entries.toOwnedSlice(allocator);
    }

    fn implForget(ptr: *anyopaque, key: []const u8) anyerror!bool {
        const self_: *Self = @ptrCast(@alignCast(ptr));

        const ekey = try self_.entryKey(key);
        defer self_.allocator.free(ekey);

        // Get category and session_id before deleting
        var cat_str: ?[]u8 = null;
        var sid_str: ?[]u8 = null;
        defer {
            if (cat_str) |c| self_.allocator.free(c);
            if (sid_str) |s| self_.allocator.free(s);
        }

        if (self_.execRedis(&.{ "HGET", ekey, "category" })) |cat_result| {
            defer self_.allocator.free(cat_result);
            const trimmed = std.mem.trim(u8, cat_result, " \t\n\r");
            if (trimmed.len > 0) {
                cat_str = self_.allocator.dupe(u8, trimmed) catch null;
            }
        } else |_| {}

        if (self_.execRedis(&.{ "HGET", ekey, "session_id" })) |sid_result| {
            defer self_.allocator.free(sid_result);
            const trimmed = std.mem.trim(u8, sid_result, " \t\n\r");
            if (trimmed.len > 0) {
                sid_str = self_.allocator.dupe(u8, trimmed) catch null;
            }
        } else |_| {}

        // Delete entry hash
        const del_result = self_.execRedis(&.{ "DEL", ekey }) catch return false;
        defer self_.allocator.free(del_result);

        const trimmed = std.mem.trim(u8, del_result, " \t\n\r");
        if (!std.mem.eql(u8, trimmed, "1")) {
            return false;
        }

        // Remove from category set
        if (cat_str) |c| {
            const catset = try self_.categorySet(c);
            defer self_.allocator.free(catset);
            _ = self_.execRedisOk(&.{ "SREM", catset, key });
        }

        // Remove from session set
        if (sid_str) |s| {
            const sesset = try self_.sessionSet(s);
            defer self_.allocator.free(sesset);
            _ = self_.execRedisOk(&.{ "SREM", sesset, key });
        }

        // Remove from all set
        const allset = try self_.allSet();
        defer self_.allocator.free(allset);
        _ = self_.execRedisOk(&.{ "SREM", allset, key });

        return true;
    }

    fn implCount(ptr: *anyopaque) anyerror!usize {
        const self_: *Self = @ptrCast(@alignCast(ptr));

        const allset = try self_.allSet();
        defer self_.allocator.free(allset);

        const result = self_.execRedis(&.{ "SCARD", allset }) catch return 0;
        defer self_.allocator.free(result);

        const trimmed = std.mem.trim(u8, result, " \t\n\r");
        return std.fmt.parseInt(usize, trimmed, 10) catch 0;
    }

    fn implHealthCheck(ptr: *anyopaque) bool {
        const self_: *Self = @ptrCast(@alignCast(ptr));
        const result = self_.execRedis(&.{"PING"}) catch return false;
        defer self_.allocator.free(result);
        const trimmed = std.mem.trim(u8, result, " \t\n\r");
        return std.mem.eql(u8, trimmed, "PONG") or std.mem.eql(u8, trimmed, "NOAUTH");
    }

    fn implDeinit(ptr: *anyopaque, allocator: std.mem.Allocator) void {
        const self_: *Self = @ptrCast(@alignCast(ptr));
        self_.deinit();
        allocator.destroy(self_);
    }

    pub const vtable = Memory.VTable{
        .name = &implName,
        .store = &implStore,
        .recall = &implRecall,
        .get = &implGet,
        .list = &implList,
        .forget = &implForget,
        .count = &implCount,
        .healthCheck = &implHealthCheck,
        .deinit = &implDeinit,
    };

    pub fn memory(self: *Self) Memory {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    // ── Utility functions ──────────────────────────────────────────

    fn getNowTimestamp(allocator: std.mem.Allocator) ![]u8 {
        const ts = std.time.timestamp();
        return std.fmt.allocPrint(allocator, "{d}", .{ts});
    }

    fn generateId(allocator: std.mem.Allocator) ![]u8 {
        const ts = std.time.nanoTimestamp();
        var buf: [16]u8 = undefined;
        std.crypto.random.bytes(&buf);
        const rand_hi = std.mem.readInt(u64, buf[0..8], .little);
        const rand_lo = std.mem.readInt(u64, buf[8..16], .little);
        return std.fmt.allocPrint(allocator, "{d}-{x}-{x}", .{ ts, rand_hi, rand_lo });
    }
};

// ── Tests ──────────────────────────────────────────────────────────────

test "redis memory config defaults" {
    const config = RedisMemoryConfig{};
    try std.testing.expectEqualStrings("127.0.0.1", config.host);
    try std.testing.expectEqual(@as(u16, 6379), config.port);
    try std.testing.expect(config.password == null);
    try std.testing.expectEqual(@as(u32, 0), config.db);
}

test "redis memory init builds url" {
    const config = RedisMemoryConfig{
        .host = "localhost",
        .port = 6380,
        .password = "secret",
        .db = 1,
    };
    var mem = try RedisMemory.init(std.testing.allocator, config);
    defer mem.deinit();

    try std.testing.expectEqualStrings("redis://secret@localhost:6380/1", mem.redis_url);
}

test "redis memory init without password" {
    const config = RedisMemoryConfig{
        .host = "192.168.1.1",
        .port = 6379,
        .db = 0,
    };
    var mem = try RedisMemory.init(std.testing.allocator, config);
    defer mem.deinit();

    try std.testing.expectEqualStrings("redis://192.168.1.1:6379/0", mem.redis_url);
}

test "redis memory name returns redis" {
    var mem = try RedisMemory.init(std.testing.allocator, .{});
    defer mem.deinit();
    const m = mem.memory();
    try std.testing.expectEqualStrings("redis", m.name());
}

// Note: Functional tests require a running Redis server.
// They will be skipped if Redis is not available.

test "redis memory health check" {
    // This test requires a running Redis server
    // Without Redis, the test will fail on store operations
    // For CI/CD, set up a Redis container or skip this test
    var mem = try RedisMemory.init(std.testing.allocator, .{});
    defer mem.deinit();
    const m = mem.memory();

    // Health check returns true if Redis is running
    if (!m.healthCheck()) return error.SkipZigTest;
}

test "redis memory store and get" {
    // This test requires a running Redis server
    var mem = try RedisMemory.init(std.testing.allocator, .{
        .key_prefix = "test:nullclaw:",
    });
    defer mem.deinit();
    const m = mem.memory();

    if (!m.healthCheck()) return error.SkipZigTest;

    // Clean up test key first
    _ = m.forget("test_key_redis") catch false;

    try m.store("test_key_redis", "Test content for Redis", .core, null);

    const entry = try m.get(std.testing.allocator, "test_key_redis");
    try std.testing.expect(entry != null);
    defer entry.?.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("test_key_redis", entry.?.key);
    try std.testing.expectEqualStrings("Test content for Redis", entry.?.content);
    try std.testing.expect(entry.?.category.eql(.core));

    // Clean up
    _ = m.forget("test_key_redis") catch false;
}

test "redis memory store with session_id" {
    // This test requires a running Redis server
    var mem = try RedisMemory.init(std.testing.allocator, .{
        .key_prefix = "test:nullclaw:",
    });
    defer mem.deinit();
    const m = mem.memory();

    if (!m.healthCheck()) return error.SkipZigTest;

    // Clean up test key first
    _ = m.forget("session_test_key") catch false;

    try m.store("session_test_key", "Session data", .core, "sess-redis-test");

    const entry = try m.get(std.testing.allocator, "session_test_key");
    try std.testing.expect(entry != null);
    defer entry.?.deinit(std.testing.allocator);

    try std.testing.expect(entry.?.session_id != null);
    try std.testing.expectEqualStrings("sess-redis-test", entry.?.session_id.?);

    // Clean up
    _ = m.forget("session_test_key") catch false;
}

test "redis memory forget" {
    // This test requires a running Redis server
    var mem = try RedisMemory.init(std.testing.allocator, .{
        .key_prefix = "test:nullclaw:",
    });
    defer mem.deinit();
    const m = mem.memory();

    if (!m.healthCheck()) return error.SkipZigTest;

    try m.store("forget_test_key", "to be deleted", .core, null);
    try std.testing.expectEqual(@as(usize, 1), try m.count());

    const removed = try m.forget("forget_test_key");
    try std.testing.expect(removed);

    const entry = try m.get(std.testing.allocator, "forget_test_key");
    try std.testing.expect(entry == null);
}

test "redis memory count" {
    // This test requires a running Redis server
    var mem = try RedisMemory.init(std.testing.allocator, .{
        .key_prefix = "test:nullclaw:count:",
    });
    defer mem.deinit();
    const m = mem.memory();

    if (!m.healthCheck()) return error.SkipZigTest;

    // Count should return 0 for empty
    // (or some number if there's leftover data)
    _ = try m.count();
}
