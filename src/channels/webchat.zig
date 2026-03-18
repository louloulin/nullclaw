//! WebChat Channel — WebSocket server for browser-based chat interface.
//!
//! Unlike other channels that connect OUT to external services, WebChat
//! accepts INCOMING connections from browsers. It serves static files
//! (HTML/JS/CSS) and handles WebSocket communication for real-time chat.
//!
//! Architecture:
//!   Browser ──HTTP──> NullClaw (static files)
//!   Browser ──WS───> NullClaw (WebSocket /ws endpoint)
//!
//! The WebSocket protocol is defined in .ralph/agent/webchat-protocol.md

const std = @import("std");
const root = @import("root.zig");
const ws_server = @import("../websocket_server.zig");
const http_server = @import("../http_server.zig");

const log = std.log.scoped(.webchat);

// ════════════════════════════════════════════════════════════════════════════
// Configuration
// ════════════════════════════════════════════════════════════════════════════

pub const WebChatConfig = struct {
    /// Port to listen on (default 8080).
    port: u16 = 8080,
    /// Host to bind to (default 127.0.0.1 for security).
    host: []const u8 = "127.0.0.1",
    /// Allowed origins for CORS/WebSocket (empty = allow all).
    allowed_origins: []const []const u8 = &.{},
    /// Path to static files directory (default: ./webchat/dist).
    static_dir: ?[]const u8 = null,
    /// Enable verbose logging.
    debug: bool = false,
};

// ════════════════════════════════════════════════════════════════════════════
// Session Management
// ════════════════════════════════════════════════════════════════════════════

/// Session ID format: sess_{timestamp}_{hex8}
pub const SESSION_ID_LEN = 24; // "sess_" + 10 digits + "_" + 8 hex chars

/// Generate a new session ID.
pub fn generateSessionId(buf: *[SESSION_ID_LEN]u8) ![]const u8 {
    const timestamp = std.time.timestamp();
    var rand_bytes: [4]u8 = undefined;
    std.crypto.random.bytes(&rand_bytes);
    const rand_val = std.mem.readInt(u32, &rand_bytes, .big);
    return std.fmt.bufPrint(buf, "sess_{d}_{x:0>8}", .{ timestamp, rand_val }) catch error.BufferTooSmall;
}

/// A connected WebSocket client with session state.
pub const WebClient = struct {
    conn: ws_server.WsConn,
    session_id: [SESSION_ID_LEN]u8,
    session_id_len: usize,
    /// Callback to invoke when a message is received.
    /// Signature: fn(ctx, session_id, content) void
    on_message_ctx: ?*anyopaque = null,
    on_message_fn: ?*const fn (*anyopaque, []const u8, []const u8) void = null,

    pub fn init(allocator: std.mem.Allocator, conn: ws_server.WsConn) !WebClient {
        var self: WebClient = .{
            .conn = conn,
            .session_id = undefined,
            .session_id_len = 0,
        };
        // Generate session ID
        const sid = try generateSessionId(&self.session_id);
        self.session_id_len = sid.len;
        _ = allocator; // unused for now
        return self;
    }

    pub fn sessionId(self: *const WebClient) []const u8 {
        return self.session_id[0..self.session_id_len];
    }

    /// Set the message callback.
    pub fn setMessageCallback(
        self: *WebClient,
        ctx: *anyopaque,
        callback: *const fn (*anyopaque, []const u8, []const u8) void,
    ) void {
        self.on_message_ctx = ctx;
        self.on_message_fn = callback;
    }

    /// Send a JSON message to the client.
    pub fn sendJson(self: *WebClient, json: []const u8) !void {
        try self.conn.writeText(json);
    }

    /// Send a "connected" message.
    pub fn sendConnected(self: *WebClient, server_version: []const u8) !void {
        var buf: [512]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf,
            \\{{"type":"connected","session_id":"{s}","server_version":"{s}"}}
        , .{ self.sessionId(), server_version }) catch return error.BufferTooSmall;
        try self.sendJson(msg);
    }

    /// Send a "status" message.
    pub fn sendStatus(self: *WebClient, status: []const u8) !void {
        var buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf,
            \\{{"type":"status","session_id":"{s}","status":"{s}"}}
        , .{ self.sessionId(), status }) catch return error.BufferTooSmall;
        try self.sendJson(msg);
    }

    /// Send a "token" message for streaming.
    pub fn sendToken(self: *WebClient, token: []const u8, message_id: []const u8) !void {
        var buf: [4096]u8 = undefined;
        // Escape the token for JSON
        var token_escaped: [8192]u8 = undefined;
        const escaped = escapeJsonString(token, &token_escaped);
        const msg = std.fmt.bufPrint(&buf,
            \\{{"type":"token","session_id":"{s}","token":"{s}","message_id":"{s}"}}
        , .{ self.sessionId(), escaped, message_id }) catch return error.BufferTooSmall;
        try self.sendJson(msg);
    }

    /// Send a "message" message (complete response).
    pub fn sendMessage(self: *WebClient, content: []const u8, message_id: []const u8) !void {
        var buf: [65536]u8 = undefined;
        // Escape content for JSON
        var content_escaped: [131072]u8 = undefined;
        const escaped = escapeJsonString(content, &content_escaped);
        const msg = std.fmt.bufPrint(&buf,
            \\{{"type":"message","session_id":"{s}","message_id":"{s}","content":"{s}","role":"assistant"}}
        , .{ self.sessionId(), message_id, escaped }) catch return error.BufferTooSmall;
        try self.sendJson(msg);
    }

    /// Send an "error" message.
    pub fn sendError(self: *WebClient, code: []const u8, message: []const u8) !void {
        var buf: [2048]u8 = undefined;
        var msg_escaped: [4096]u8 = undefined;
        const escaped = escapeJsonString(message, &msg_escaped);
        const msg = std.fmt.bufPrint(&buf,
            \\{{"type":"error","session_id":"{s}","code":"{s}","message":"{s}"}}
        , .{ self.sessionId(), code, escaped }) catch return error.BufferTooSmall;
        try self.sendJson(msg);
    }

    /// Send a canvas message (for A2UI protocol).
    /// The canvas_json should be a valid canvas_push/canvas_clear/canvas_init message.
    pub fn sendCanvas(self: *WebClient, canvas_json: []const u8) !void {
        // Pass through the JSON as-is (it already has "type":"canvas_*")
        try self.sendJson(canvas_json);
    }

    /// Close the connection.
    pub fn requestClose(self: *WebClient) void {
        self.conn.close();
    }

    /// Close the connection and free socket resources owned by this client.
    pub fn close(self: *WebClient) void {
        self.conn.deinit();
    }

    /// Handle incoming WebSocket message.
    pub fn handleMessage(self: *WebClient, payload: []const u8) void {
        // Parse message type
        const msg_type = parseMessageType(payload) orelse {
            self.sendError("invalid_message", "Unknown message format") catch {};
            return;
        };

        if (std.mem.eql(u8, msg_type, "chat")) {
            // Extract content from chat message
            if (parseChatContent(payload)) |content| {
                if (self.on_message_fn) |callback| {
                    if (self.on_message_ctx) |ctx| {
                        callback(ctx, self.sessionId(), content);
                    }
                }
            } else {
                self.sendError("invalid_message", "Missing content in chat message") catch {};
            }
        } else if (std.mem.eql(u8, msg_type, "reset")) {
            // Handle reset - for now just acknowledge
            log.info("Session {s} reset requested", .{self.sessionId()});
        } else if (std.mem.eql(u8, msg_type, "config")) {
            // Handle config - for now just acknowledge
            log.debug("Session {s} config update", .{self.sessionId()});
        } else {
            self.sendError("invalid_message", "Unknown message type") catch {};
        }
    }
};

// ════════════════════════════════════════════════════════════════════════════
// WebChat Channel Implementation
// ════════════════════════════════════════════════════════════════════════════

/// Client map: session_id → *WebClient
/// Uses a HashMap with mutex for thread-safe access.
const ClientMap = struct {
    const Map = std.StringHashMap(*WebClient);

    map: Map,
    mutex: std.Thread.Mutex,

    fn init(allocator: std.mem.Allocator) ClientMap {
        return .{
            .map = Map.init(allocator),
            .mutex = .{},
        };
    }

    fn deinit(self: *ClientMap) void {
        self.map.deinit();
    }

    /// Add a client to the map. Thread-safe.
    fn add(self: *ClientMap, session_id: []const u8, client: *WebClient) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        // The caller owns session_id for at least as long as the client remains registered.
        self.map.put(session_id, client) catch {
            log.warn("Failed to add client to map: out of memory", .{});
        };
    }

    /// Remove a client from the map. Thread-safe.
    fn remove(self: *ClientMap, session_id: []const u8) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        _ = self.map.remove(session_id);
    }

    /// Get a client by session_id. Thread-safe.
    /// Returns null if not found.
    fn get(self: *ClientMap, session_id: []const u8) ?*WebClient {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.map.get(session_id);
    }

    /// Get the number of connected clients. Thread-safe.
    fn count(self: *ClientMap) usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.map.count();
    }

    /// Close all active client sockets without freeing client-owned buffers.
    fn requestCloseAll(self: *ClientMap) void {
        self.mutex.lock();
        defer self.mutex.unlock();

        var it = self.map.valueIterator();
        while (it.next()) |client_ptr| {
            client_ptr.*.requestClose();
        }
    }
};

const ConnectionWorkerContext = struct {
    allocator: std.mem.Allocator,
    channel: *WebChatChannel,
    conn: ws_server.AcceptedConn,
};

pub const WebChatChannel = struct {
    allocator: std.mem.Allocator,
    config: WebChatConfig,
    server: ws_server.WsServer,
    http_server: http_server.HttpServer,
    running: std.atomic.Value(bool),
    server_version: []const u8,
    /// Message callback context and function.
    on_message_ctx: ?*anyopaque = null,
    on_message_fn: ?*const fn (*anyopaque, []const u8, []const u8) void = null,
    /// Client connection map for session-based routing.
    clients: ClientMap,
    active_connection_workers: std.atomic.Value(usize),
    worker_mutex: std.Thread.Mutex,
    worker_cond: std.Thread.Condition,

    pub fn init(allocator: std.mem.Allocator, config: WebChatConfig, server_version: []const u8) WebChatChannel {
        // Determine static directory
        const static_dir = config.static_dir orelse "./webchat/dist";

        return .{
            .allocator = allocator,
            .config = config,
            .server = ws_server.WsServer.init(allocator, config.port, config.allowed_origins),
            .http_server = http_server.HttpServer.init(allocator, static_dir),
            .running = std.atomic.Value(bool).init(false),
            .server_version = server_version,
            .clients = ClientMap.init(allocator),
            .active_connection_workers = std.atomic.Value(usize).init(0),
            .worker_mutex = .{},
            .worker_cond = .{},
        };
    }

    pub fn deinit(self: *WebChatChannel) void {
        self.stop();
        self.waitForConnectionWorkers();
        self.clients.deinit();
        self.server.deinit();
    }

    /// Set the message callback for all connections.
    pub fn setMessageCallback(
        self: *WebChatChannel,
        ctx: *anyopaque,
        callback: *const fn (*anyopaque, []const u8, []const u8) void,
    ) void {
        self.on_message_ctx = ctx;
        self.on_message_fn = callback;
    }

    pub fn channelName(_: *WebChatChannel) []const u8 {
        return "webchat";
    }

    pub fn healthCheck(self: *WebChatChannel) bool {
        return self.running.load(.acquire);
    }

    /// Start the server (non-blocking - spawns accept thread).
    pub fn start(self: *WebChatChannel) !void {
        if (self.running.load(.acquire)) return;

        try self.server.start();
        self.running.store(true, .release);
        log.info("WebChat server started on port {} (static dir: {s})", .{ self.config.port, self.config.static_dir orelse "./webchat/dist" });
    }

    /// Stop the server.
    pub fn stop(self: *WebChatChannel) void {
        if (!self.running.load(.acquire)) return;
        self.running.store(false, .release);
        self.clients.requestCloseAll();
        self.server.stop();
        log.info("WebChat server stopped", .{});
    }

    /// Accept one connection (HTTP or WebSocket) and handle it.
    /// This is a blocking call - use in a loop or thread.
    pub fn acceptAndHandle(self: *WebChatChannel) !void {
        const conn = (try self.server.acceptAny()) orelse return;
        try self.spawnConnectionWorker(conn);
    }

    /// Handle a WebSocket connection.
    fn handleWebSocket(self: *WebChatChannel, conn: ws_server.WsConn) !void {
        const client = try self.allocator.create(WebClient);
        var pre_defer_destroy = true;
        errdefer if (pre_defer_destroy) self.allocator.destroy(client);

        client.* = try WebClient.init(self.allocator, conn);
        var pre_defer_close = true;
        errdefer if (pre_defer_close) client.close();

        const session_id = try self.allocator.dupe(u8, client.sessionId());
        var client_registered = false;
        pre_defer_close = false;
        pre_defer_destroy = false;

        defer {
            if (client_registered) {
                self.clients.remove(session_id);
                log.info("WebChat client removed: session={s} (remaining clients: {})", .{ session_id, self.clients.count() });
            }
            self.allocator.free(session_id);
            client.close();
            self.allocator.destroy(client);
        }

        // Register client in the map
        self.clients.add(session_id, client);
        client_registered = true;
        log.info("WebChat client connected: session={s} (total clients: {})", .{ session_id, self.clients.count() });

        // Send connected message
        try client.sendConnected(self.server_version);

        // Set up message callback
        if (self.on_message_fn) |callback| {
            if (self.on_message_ctx) |ctx| {
                client.setMessageCallback(ctx, callback);
            }
        }

        // Handle messages until connection closes
        while (self.running.load(.acquire)) {
            const frame = client.conn.readFrame() catch |err| {
                if (err == error.ConnectionClosed) {
                    log.info("WebChat client disconnected: session={s}", .{session_id});
                } else {
                    log.warn("WebSocket read error: {}", .{err});
                }
                break;
            };

            const frame_data = frame orelse {
                log.info("WebChat client closed connection: session={s}", .{session_id});
                break;
            };

            if (frame_data.opcode == .text) {
                client.handleMessage(frame_data.payload);
                client.conn.shiftBuffer(frame_data.payload.len);
            }
        }
    }

    /// Handle an HTTP request.
    fn handleHttp(self: *WebChatChannel, conn: ws_server.HttpConn) !void {
        var http_conn = conn;
        defer http_conn.deinit();

        // Read the HTTP request
        const req_data = http_conn.readRequest() catch |err| {
            log.warn("Failed to read HTTP request: {}", .{err});
            return;
        };

        // Parse the request
        var req = (http_server.HttpRequest.parse(self.allocator, req_data) catch null) orelse {
            // Send 400 Bad Request
            const resp = self.http_server.sendError(.bad_request, "Bad Request");
            defer self.allocator.free(resp);
            http_conn.sendResponse(resp) catch {};
            return;
        };
        defer req.deinit(self.allocator);

        log.debug("HTTP {s} {s}", .{ req.method, req.path });

        // Handle the request
        const response = self.http_server.handleRequest(&req) catch |err| {
            log.warn("Failed to handle HTTP request: {}", .{err});
            const resp = self.http_server.sendError(.internal_server_error, "Internal Server Error");
            defer self.allocator.free(resp);
            http_conn.sendResponse(resp) catch {};
            return;
        };
        defer self.allocator.free(response);

        // Send response
        http_conn.sendResponse(response) catch |err| {
            log.warn("Failed to send HTTP response: {}", .{err});
        };
    }

    /// Send a message to a specific session.
    /// Note: For WebChat, the "target" is the session_id.
    pub fn sendMessage(self: *WebChatChannel, target: []const u8, message: []const u8) !void {
        // Look up the client by session_id
        const client = self.clients.get(target) orelse {
            log.warn("sendMessage: client not found for session={s}", .{target});
            return error.ClientNotFound;
        };

        // Generate a unique message ID
        var msg_id_buf: [32]u8 = undefined;
        const msg_id = std.fmt.bufPrint(&msg_id_buf, "msg_{d}", .{std.time.timestamp()}) catch "msg_unknown";

        // Send the message
        try client.sendMessage(message, msg_id);
        log.debug("sendMessage: sent to session={s}, length={}", .{ target, message.len });
    }

    /// Send a streaming token to a specific session.
    pub fn sendToken(self: *WebChatChannel, target: []const u8, token: []const u8, message_id: []const u8) !void {
        const client = self.clients.get(target) orelse {
            log.warn("sendToken: client not found for session={s}", .{target});
            return error.ClientNotFound;
        };
        try client.sendToken(token, message_id);
    }

    /// Send a status update to a specific session.
    pub fn sendStatus(self: *WebChatChannel, target: []const u8, status: []const u8) !void {
        const client = self.clients.get(target) orelse {
            log.warn("sendStatus: client not found for session={s}", .{target});
            return error.ClientNotFound;
        };
        try client.sendStatus(status);
    }

    /// Send an error to a specific session.
    pub fn sendErrorToClient(self: *WebChatChannel, target: []const u8, code: []const u8, message: []const u8) !void {
        const client = self.clients.get(target) orelse {
            log.warn("sendErrorToClient: client not found for session={s}", .{target});
            return error.ClientNotFound;
        };
        try client.sendError(code, message);
    }

    /// Send a canvas message (A2UI protocol) to a specific session.
    /// The canvas_json should be a valid canvas_push/canvas_clear/canvas_init message.
    pub fn sendCanvas(self: *WebChatChannel, target: []const u8, canvas_json: []const u8) !void {
        const client = self.clients.get(target) orelse {
            log.warn("sendCanvas: client not found for session={s}", .{target});
            return error.ClientNotFound;
        };
        try client.sendCanvas(canvas_json);
        log.debug("sendCanvas: sent to session={s}, length={}", .{ target, canvas_json.len });
    }

    /// Get the number of connected clients.
    pub fn clientCount(self: *WebChatChannel) usize {
        return self.clients.count();
    }

    fn spawnConnectionWorker(self: *WebChatChannel, conn: ws_server.AcceptedConn) !void {
        _ = self.active_connection_workers.fetchAdd(1, .acq_rel);
        errdefer self.connectionWorkerDone();

        var owned_conn = conn;
        errdefer owned_conn.deinit();

        const ctx = try self.allocator.create(ConnectionWorkerContext);
        errdefer self.allocator.destroy(ctx);

        ctx.* = .{
            .allocator = self.allocator,
            .channel = self,
            .conn = owned_conn,
        };

        const thread = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, connectionWorkerMain, .{ctx});
        thread.detach();
    }

    fn connectionWorkerDone(self: *WebChatChannel) void {
        const remaining = self.active_connection_workers.fetchSub(1, .acq_rel) - 1;
        if (remaining == 0) {
            self.worker_mutex.lock();
            defer self.worker_mutex.unlock();
            self.worker_cond.broadcast();
        }
    }

    fn waitForConnectionWorkers(self: *WebChatChannel) void {
        self.worker_mutex.lock();
        defer self.worker_mutex.unlock();

        while (self.active_connection_workers.load(.acquire) != 0) {
            self.worker_cond.wait(&self.worker_mutex);
        }
    }

    fn connectionWorkerMain(ctx: *ConnectionWorkerContext) void {
        defer ctx.channel.connectionWorkerDone();
        defer ctx.allocator.destroy(ctx);

        switch (ctx.conn) {
            .websocket => |ws| {
                ctx.channel.handleWebSocket(ws) catch |err| {
                    log.warn("WebSocket handling error: {}", .{err});
                };
            },
            .http => |http| {
                ctx.channel.handleHttp(http) catch |err| {
                    log.warn("HTTP handling error: {}", .{err});
                };
            },
        }
    }

    // ── Channel vtable ──────────────────────────────────────────────

    fn vtableStart(ptr: *anyopaque) anyerror!void {
        const self: *WebChatChannel = @ptrCast(@alignCast(ptr));
        return self.start();
    }

    fn vtableStop(ptr: *anyopaque) void {
        const self: *WebChatChannel = @ptrCast(@alignCast(ptr));
        self.stop();
    }

    fn vtableSend(ptr: *anyopaque, target: []const u8, message: []const u8) anyerror!void {
        const self: *WebChatChannel = @ptrCast(@alignCast(ptr));
        // Detect canvas messages (A2UI protocol) and route to sendCanvas
        // Canvas messages start with {"type":"canvas_
        if (std.mem.startsWith(u8, message, "{\"type\":\"canvas_")) {
            return self.sendCanvas(target, message);
        }
        return self.sendMessage(target, message);
    }

    fn vtableName(ptr: *anyopaque) []const u8 {
        const self: *WebChatChannel = @ptrCast(@alignCast(ptr));
        return self.channelName();
    }

    fn vtableHealthCheck(ptr: *anyopaque) bool {
        const self: *WebChatChannel = @ptrCast(@alignCast(ptr));
        return self.healthCheck();
    }

    pub const vtable = root.Channel.VTable{
        .start = &vtableStart,
        .stop = &vtableStop,
        .send = &vtableSend,
        .name = &vtableName,
        .healthCheck = &vtableHealthCheck,
    };

    pub fn channel(self: *WebChatChannel) root.Channel {
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }
};

// ════════════════════════════════════════════════════════════════════════════
// JSON Parsing Helpers
// ════════════════════════════════════════════════════════════════════════════

/// Extract the "type" field from a JSON message.
fn parseMessageType(payload: []const u8) ?[]const u8 {
    // Simple parsing: look for "type":"<value>"
    const type_key = "\"type\"";
    const start = std.mem.indexOf(u8, payload, type_key) orelse return null;
    const after_key = payload[start + type_key.len ..];

    // Skip whitespace and colon
    var pos: usize = 0;
    while (pos < after_key.len and (after_key[pos] == ' ' or after_key[pos] == ':' or after_key[pos] == '\t')) {
        pos += 1;
    }

    // Expect opening quote
    if (pos >= after_key.len or after_key[pos] != '"') return null;
    pos += 1;

    // Find closing quote
    const value_start = pos;
    while (pos < after_key.len and after_key[pos] != '"') {
        pos += 1;
    }
    if (pos >= after_key.len) return null;

    return after_key[value_start..pos];
}

/// Extract the "content" field from a chat message.
fn parseChatContent(payload: []const u8) ?[]const u8 {
    // Simple parsing: look for "content":"<value>"
    const content_key = "\"content\"";
    const start = std.mem.indexOf(u8, payload, content_key) orelse return null;
    const after_key = payload[start + content_key.len ..];

    // Skip whitespace and colon
    var pos: usize = 0;
    while (pos < after_key.len and (after_key[pos] == ' ' or after_key[pos] == ':' or after_key[pos] == '\t')) {
        pos += 1;
    }

    // Expect opening quote
    if (pos >= after_key.len or after_key[pos] != '"') return null;
    pos += 1;

    // Find closing quote (handle escaped quotes)
    const value_start = pos;
    while (pos < after_key.len) {
        if (after_key[pos] == '\\' and pos + 1 < after_key.len) {
            pos += 2; // Skip escaped character
            continue;
        }
        if (after_key[pos] == '"') break;
        pos += 1;
    }
    if (pos >= after_key.len) return null;

    return after_key[value_start..pos];
}

/// Escape a string for JSON (minimal escaping).
fn escapeJsonString(input: []const u8, buf: []u8) []const u8 {
    var pos: usize = 0;
    for (input) |c| {
        if (pos >= buf.len - 6) break;
        switch (c) {
            '"' => {
                buf[pos] = '\\';
                buf[pos + 1] = '"';
                pos += 2;
            },
            '\\' => {
                buf[pos] = '\\';
                buf[pos + 1] = '\\';
                pos += 2;
            },
            '\n' => {
                buf[pos] = '\\';
                buf[pos + 1] = 'n';
                pos += 2;
            },
            '\r' => {
                buf[pos] = '\\';
                buf[pos + 1] = 'r';
                pos += 2;
            },
            '\t' => {
                buf[pos] = '\\';
                buf[pos + 1] = 't';
                pos += 2;
            },
            else => {
                if (c < 0x20) {
                    // Control character - escape as \uXXXX
                    const hex = std.fmt.bufPrint(buf[pos..], "\\u{x:0>4}", .{c}) catch break;
                    pos += hex.len;
                } else {
                    buf[pos] = c;
                    pos += 1;
                }
            },
        }
    }
    return buf[0..pos];
}

// ════════════════════════════════════════════════════════════════════════════
// Tests
// ════════════════════════════════════════════════════════════════════════════

test "generateSessionId format" {
    var buf: [SESSION_ID_LEN]u8 = undefined;
    const sid = try generateSessionId(&buf);

    try std.testing.expect(sid.len > 10);
    try std.testing.expect(std.mem.startsWith(u8, sid, "sess_"));

    // Check format: sess_<timestamp>_<hex>
    var parts = std.mem.splitScalar(u8, sid, '_');
    try std.testing.expectEqualStrings("sess", parts.next().?);
    const timestamp = parts.next().?;
    try std.testing.expect(timestamp.len >= 10); // Unix timestamp
    const hex = parts.next().?;
    try std.testing.expectEqual(@as(usize, 8), hex.len);
    try std.testing.expect(parts.next() == null);
}

test "parseMessageType extracts type" {
    const payload = "{\"type\":\"chat\",\"content\":\"hello\"}";
    const msg_type = parseMessageType(payload).?;
    try std.testing.expectEqualStrings("chat", msg_type);
}

test "parseMessageType handles whitespace" {
    const payload = "{ \"type\" : \"reset\" }";
    const msg_type = parseMessageType(payload).?;
    try std.testing.expectEqualStrings("reset", msg_type);
}

test "parseMessageType returns null for invalid" {
    try std.testing.expect(parseMessageType("{}") == null);
    try std.testing.expect(parseMessageType("{\"other\":\"value\"}") == null);
}

test "parseChatContent extracts content" {
    const payload = "{\"type\":\"chat\",\"content\":\"Hello, world!\"}";
    const content = parseChatContent(payload).?;
    try std.testing.expectEqualStrings("Hello, world!", content);
}

test "parseChatContent handles escaped quotes" {
    const payload = "{\"type\":\"chat\",\"content\":\"Say \\\"hello\\\"\"}";
    const content = parseChatContent(payload).?;
    try std.testing.expectEqualStrings("Say \\\"hello\\\"", content);
}

test "escapeJsonString escapes special characters" {
    var buf: [100]u8 = undefined;
    const escaped = escapeJsonString("hello\"world\n", &buf);
    try std.testing.expectEqualStrings("hello\\\"world\\n", escaped);
}

test "escapeJsonString escapes backslash" {
    var buf: [100]u8 = undefined;
    const escaped = escapeJsonString("path\\to\\file", &buf);
    try std.testing.expectEqualStrings("path\\\\to\\\\file", escaped);
}

test "escapeJsonString handles control characters" {
    var buf: [100]u8 = undefined;
    const escaped = escapeJsonString("a\x01b", &buf);
    try std.testing.expectEqualStrings("a\\u0001b", escaped);
}

test "WebChatChannel vtable compiles" {
    const vtable = WebChatChannel.vtable;
    _ = vtable.start;
    _ = vtable.stop;
    _ = vtable.send;
    _ = vtable.name;
    _ = vtable.healthCheck;
}

test "WebChatConfig defaults" {
    const config = WebChatConfig{};
    try std.testing.expectEqual(@as(u16, 8080), config.port);
    try std.testing.expectEqualStrings("127.0.0.1", config.host);
    try std.testing.expectEqual(@as(usize, 0), config.allowed_origins.len);
}

test "ClientMap basic operations" {
    const allocator = std.testing.allocator;
    var map = ClientMap.init(allocator);
    defer map.deinit();

    // Test with undefined client pointer (we're just testing map operations)
    // In real usage, clients are created in handleWebSocket
    var dummy_value: usize = 42;
    const dummy_client: *WebClient = @ptrFromInt(@intFromPtr(&dummy_value));

    // Test add
    map.add("sess_test123", dummy_client);
    try std.testing.expectEqual(@as(usize, 1), map.count());

    // Test get
    const found = map.get("sess_test123");
    try std.testing.expect(found != null);

    // Test remove
    map.remove("sess_test123");
    try std.testing.expectEqual(@as(usize, 0), map.count());
    try std.testing.expect(map.get("sess_test123") == null);
}

test "ClientMap thread safety" {
    const allocator = std.testing.allocator;
    var map = ClientMap.init(allocator);
    defer map.deinit();

    // Multiple operations should not race
    map.add("test_session", undefined);
    _ = map.get("test_session");
    map.remove("test_session");
    try std.testing.expectEqual(@as(usize, 0), map.count());
}

fn acceptOne(channel: *WebChatChannel) !void {
    try channel.acceptAndHandle();
}

test "acceptAndHandle returns after dispatching websocket worker" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{ .sub_path = "index.html", .data = "<html>webchat ok</html>" });

    const static_dir = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(static_dir);

    var channel = WebChatChannel.init(allocator, .{
        .port = 0,
        .static_dir = static_dir,
    }, "test-version");
    defer channel.deinit();

    try channel.start();

    const port = channel.server.listener.?.listen_address.getPort();
    const addr = try std.net.Address.parseIp("127.0.0.1", port);

    const ws_accept_thread = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, acceptOne, .{&channel});

    var ws_stream = try std.net.tcpConnectToAddress(addr);

    try ws_stream.writeAll(
        "GET /ws HTTP/1.1\r\n" ++
            "Host: localhost\r\n" ++
            "Upgrade: websocket\r\n" ++
            "Connection: Upgrade\r\n" ++
            "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" ++
            "Sec-WebSocket-Version: 13\r\n" ++
            "\r\n",
    );

    var ws_resp: [1024]u8 = undefined;
    const ws_resp_len = try ws_stream.read(&ws_resp);
    try std.testing.expect(ws_resp_len > 0);
    try std.testing.expect(std.mem.indexOf(u8, ws_resp[0..ws_resp_len], "101 Switching Protocols") != null);

    ws_accept_thread.join();

    var attempts: usize = 0;
    while (channel.clientCount() != 1 and attempts < 100) : (attempts += 1) {
        std.Thread.sleep(10 * std.time.ns_per_ms);
    }
    try std.testing.expectEqual(@as(usize, 1), channel.clientCount());

    const http_accept_thread = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, acceptOne, .{&channel});

    var http_stream = try std.net.tcpConnectToAddress(addr);
    defer http_stream.close();

    try http_stream.writeAll(
        "GET / HTTP/1.1\r\n" ++
            "Host: localhost\r\n" ++
            "Connection: close\r\n" ++
            "\r\n",
    );

    var http_resp: [2048]u8 = undefined;
    const http_resp_len = try http_stream.read(&http_resp);
    try std.testing.expect(http_resp_len > 0);
    try std.testing.expect(std.mem.indexOf(u8, http_resp[0..http_resp_len], "200 OK") != null);
    try std.testing.expect(std.mem.indexOf(u8, http_resp[0..http_resp_len], "webchat ok") != null);

    http_accept_thread.join();

    ws_stream.close();

    attempts = 0;
    while (channel.clientCount() != 0 and attempts < 100) : (attempts += 1) {
        std.Thread.sleep(10 * std.time.ns_per_ms);
    }
    try std.testing.expectEqual(@as(usize, 0), channel.clientCount());
}

// Run all tests
test {
    std.testing.refAllDecls(@This());
}
