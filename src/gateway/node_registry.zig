//! Node Registry — manages remote node registration and health tracking.
//!
//! Handles:
//!   - Node discovery and registration
//!   - Node health tracking
//!   - Node authentication
//!   - Node metrics collection

const std = @import("std");

pub const NodeRegistry = struct {
    allocator: std.mem.Allocator,
    /// Registered nodes indexed by node ID.
    nodes: std.StringHashMap(Node),
    /// Last cleanup timestamp.
    last_cleanup: i64,

    pub const Node = struct {
        id: []const u8,
        /// Node endpoint URL.
        endpoint: []const u8,
        /// Node API key/token for authentication.
        api_key: []const u8,
        /// Whether node is enabled.
        enabled: bool,
        /// Last health check timestamp.
        last_health_check: i64,
        /// Health status.
        healthy: bool,
        /// Number of requests handled.
        request_count: u64,
        /// Error count.
        error_count: u64,
        /// Node metadata.
        metadata: std.StringHashMap([]const u8),

        pub fn init(id: []const u8, endpoint: []const u8) Node {
            return .{
                .id = id,
                .endpoint = endpoint,
                .api_key = "",
                .enabled = true,
                .last_health_check = 0,
                .healthy = false,
                .request_count = 0,
                .error_count = 0,
                .metadata = std.StringHashMap([]const u8).init(std.heap.page_allocator),
            };
        }
    };

    pub const NodeConfig = struct {
        id: []const u8,
        endpoint: []const u8,
        api_key: []const u8 = "",
        enabled: bool = true,
    };

    /// Initialize a new node registry.
    pub fn init(allocator: std.mem.Allocator) !NodeRegistry {
        return .{
            .allocator = allocator,
            .nodes = std.StringHashMap(Node).init(allocator),
            .last_cleanup = std.time.timestamp(),
        };
    }

    /// Deinitialize and free resources.
    pub fn deinit(nr: *NodeRegistry) void {
        var iter = nr.nodes.valueIterator();
        while (iter.next()) |node| {
            node.metadata.deinit();
        }
        nr.nodes.deinit();
    }

    /// Register a new node.
    pub fn registerNode(nr: *NodeRegistry, config: NodeConfig) !void {
        var node = Node.init(config.id, config.endpoint);
        node.api_key = try nr.allocator.dupe(u8, config.api_key);
        node.enabled = config.enabled;

        try nr.nodes.put(try nr.allocator.dupe(u8, config.id), node);
    }

    /// Unregister a node.
    pub fn unregisterNode(nr: *NodeRegistry, id: []const u8) void {
        if (nr.nodes.fetchRemove(id)) |kv| {
            kv.value.metadata.deinit();
        }
    }

    /// Get node by ID.
    pub fn getNode(nr: *const NodeRegistry, id: []const u8) ?*Node {
        return nr.nodes.getPtr(id);
    }

    /// Update node health status.
    pub fn updateHealth(nr: *NodeRegistry, id: []const u8, healthy: bool) void {
        if (nr.nodes.getPtr(id)) |node| {
            node.healthy = healthy;
            node.last_health_check = std.time.timestamp();
        }
    }

    /// Record a request for a node.
    pub fn recordRequest(nr: *NodeRegistry, id: []const u8) void {
        if (nr.nodes.getPtr(id)) |node| {
            node.request_count += 1;
        }
    }

    /// Record an error for a node.
    pub fn recordError(nr: *NodeRegistry, id: []const u8) void {
        if (nr.nodes.getPtr(id)) |node| {
            node.error_count += 1;
        }
    }

    /// Get node status.
    pub fn getNodeStatus(nr: *const NodeRegistry, id: []const u8) ?Node {
        return nr.nodes.get(id);
    }

    /// List all healthy nodes.
    pub fn listHealthyNodes(nr: *const NodeRegistry) []const []const u8 {
        var names = nr.allocator.alloc([]const u8, nr.nodes.count()) catch return &.{};
        var count: usize = 0;

        var iter = nr.nodes.valueIterator();
        while (iter.next()) |node| {
            if (node.enabled and node.healthy) {
                names[count] = node.id;
                count += 1;
            }
        }

        return names[0..count];
    }

    /// Get JSON representation of all nodes.
    pub fn listNodesJson(nr: *const NodeRegistry, allocator: std.mem.Allocator) ![]u8 {
        var buf = std.ArrayList(u8).init(allocator);
        try buf.writer().writeAll("{\"nodes\":[");

        var iter = nr.nodes.valueIterator();
        var first = true;
        while (iter.next()) |node| {
            if (!first) try buf.writer().writeAll(",");
            first = false;

            try buf.writer().print(
                "{{\"id\":\"{s}\",\"endpoint\":\"{s}\",\"enabled\":{},\"healthy\":{},\"requests\":{d},\"errors\":{d}}}",
                .{ node.id, node.endpoint, node.enabled, node.healthy, node.request_count, node.error_count }
            );
        }

        try buf.writer().writeAll("]}");
        return buf.toOwnedSlice();
    }

    /// Get the number of registered nodes.
    pub fn nodeCount(nr: *const NodeRegistry) usize {
        return nr.nodes.count();
    }

    /// Get the number of healthy nodes.
    pub fn healthyNodeCount(nr: *const NodeRegistry) usize {
        var count: usize = 0;
        var iter = nr.nodes.valueIterator();
        while (iter.next()) |node| {
            if (node.enabled and node.healthy) count += 1;
        }
        return count;
    }

    /// Cleanup stale entries (nodes not seen in threshold seconds).
    pub fn cleanup(nr: *NodeRegistry, threshold_secs: i64) void {
        const now = std.time.timestamp();
        const cutoff = now - threshold_secs;

        var to_remove = nr.allocator.alloc([]const u8, nr.nodes.count()) catch return;
        defer nr.allocator.free(to_remove);

        var remove_count: usize = 0;
        var iter = nr.nodes.iterator();
        while (iter.next()) |entry| {
            const node = entry.value_ptr;
            if (node.last_health_check > 0 and node.last_health_check < cutoff) {
                to_remove[remove_count] = entry.key_ptr.*;
                remove_count += 1;
            }
        }

        for (to_remove[0..remove_count]) |id| {
            nr.unregisterNode(id);
        }

        nr.last_cleanup = now;
    }
};

// ── Tests ───────────────────────────────────────────────────────────

test "NodeRegistry init and deinit" {
    const allocator = std.testing.allocator;
    var nr = try NodeRegistry.init(allocator);
    defer nr.deinit();

    try std.testing.expectEqual(@as(usize, 0), nr.nodes.count());
}

test "NodeRegistry register and unregister" {
    const allocator = std.testing.allocator;
    var nr = try NodeRegistry.init(allocator);
    defer nr.deinit();

    const config = NodeRegistry.NodeConfig{
        .id = "node-1",
        .endpoint = "http://localhost:9000",
        .api_key = "secret-key",
    };

    try nr.registerNode(config);
    try std.testing.expectEqual(@as(usize, 1), nr.nodes.count());

    nr.unregisterNode("node-1");
    try std.testing.expectEqual(@as(usize, 0), nr.nodes.count());
}

test "NodeRegistry update health" {
    const allocator = std.testing.allocator;
    var nr = try NodeRegistry.init(allocator);
    defer nr.deinit();

    try nr.registerNode(.{ .id = "node-1", .endpoint = "http://localhost:9000" });

    nr.updateHealth("node-1", true);
    const status = nr.getNodeStatus("node-1");
    try std.testing.expect(status != null);
    try std.testing.expect(status.?.healthy == true);

    nr.updateHealth("node-1", false);
    try std.testing.expect(nr.getNodeStatus("node-1").?.healthy == false);
}

test "NodeRegistry record request and error" {
    const allocator = std.testing.allocator;
    var nr = try NodeRegistry.init(allocator);
    defer nr.deinit();

    try nr.registerNode(.{ .id = "node-1", .endpoint = "http://localhost:9000" });

    nr.recordRequest("node-1");
    nr.recordRequest("node-1");
    nr.recordError("node-1");

    const status = nr.getNodeStatus("node-1");
    try std.testing.expectEqual(@as(u64, 2), status.?.request_count);
    try std.testing.expectEqual(@as(u64, 1), status.?.error_count);
}

test "NodeRegistry healthy node count" {
    const allocator = std.testing.allocator;
    var nr = try NodeRegistry.init(allocator);
    defer nr.deinit();

    try nr.registerNode(.{ .id = "node-1", .endpoint = "http://localhost:9001", .enabled = true });
    try nr.registerNode(.{ .id = "node-2", .endpoint = "http://localhost:9002", .enabled = true });
    try nr.registerNode(.{ .id = "node-3", .endpoint = "http://localhost:9003", .enabled = false });

    nr.updateHealth("node-1", true);
    nr.updateHealth("node-2", false);

    try std.testing.expectEqual(@as(usize, 1), nr.healthyNodeCount());
}

test "NodeRegistry cleanup" {
    const allocator = std.testing.allocator;
    var nr = try NodeRegistry.init(allocator);
    defer nr.deinit();

    try nr.registerNode(.{ .id = "node-1", .endpoint = "http://localhost:9000" });
    nr.updateHealth("node-1", true);

    // Cleanup should not remove healthy recent nodes
    nr.cleanup(3600);
    try std.testing.expectEqual(@as(usize, 1), nr.nodeCount());
}
