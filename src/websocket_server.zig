//! WebSocket Server (RFC 6455) for WebChat channel.
//! Accepts browser connections, performs HTTP upgrade handshake,
//! and provides bidirectional message framing.
//!
//! Unlike the existing websocket.zig (client), this is a SERVER implementation:
//! - Listens for incoming TCP connections
//! - Performs HTTP upgrade handshake (server-side)
//! - Sends UNMASKED frames (server → client)
//! - Receives MASKED frames (client → server)

const std = @import("std");

const log = std.log.scoped(.ws_server);

/// RFC 6455 handshake magic string.
pub const WS_MAGIC = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

fn buildUpgradeResponse(buf: []u8, accept_key: []const u8) ![]const u8 {
    return std.fmt.bufPrint(
        buf,
        "HTTP/1.1 101 Switching Protocols\r\n" ++
            "Upgrade: websocket\r\n" ++
            "Connection: Upgrade\r\n" ++
            "Sec-WebSocket-Accept: {s}\r\n" ++
            "\r\n",
        .{accept_key},
    );
}

/// WebSocket opcodes (RFC 6455 §5.2).
pub const Opcode = enum(u4) {
    continuation = 0,
    text = 1,
    binary = 2,
    close = 8,
    ping = 9,
    pong = 10,
    _,
};

/// Close codes (RFC 6455 §7.4).
pub const CloseCode = enum(u16) {
    normal = 1000,
    going_away = 1001,
    protocol_error = 1002,
    unsupported_data = 1003,
    no_status = 1005,
    abnormal_closure = 1006,
    invalid_payload = 1007,
    policy_violation = 1008,
    message_too_big = 1009,
    mandatory_extension = 1010,
    internal_error = 1011,
    service_restart = 1012,
    try_again_later = 1013,
    _,
};

/// A parsed WebSocket frame from client.
pub const Frame = struct {
    opcode: Opcode,
    fin: bool,
    payload: []const u8, // Points into internal buffer; valid until next readFrame call
};

/// Connection type detected during accept.
pub const ConnType = enum {
    websocket, // WebSocket upgrade request
    http, // Regular HTTP request
};

/// Result of accepting a connection.
pub const AcceptedConn = union(ConnType) {
    websocket: WsConn,
    http: HttpConn,

    pub fn deinit(self: *AcceptedConn) void {
        switch (self.*) {
            .websocket => |*ws| ws.deinit(),
            .http => |*http| http.deinit(),
        }
    }
};

/// HTTP connection state for serving static files.
pub const HttpConn = struct {
    allocator: std.mem.Allocator,
    stream: std.net.Stream,
    addr: std.net.Address,
    read_buf: []u8,
    read_pos: usize,

    const READ_BUF_SIZE: usize = 64 * 1024; // 64KB read buffer

    /// Accept an HTTP connection (non-WebSocket).
    pub fn init(
        allocator: std.mem.Allocator,
        stream: std.net.Stream,
        addr: std.net.Address,
        initial_data: []const u8,
    ) !HttpConn {
        var read_buf = try allocator.alloc(u8, READ_BUF_SIZE);
        errdefer allocator.free(read_buf);

        // Copy initial data
        if (initial_data.len > read_buf.len) {
            allocator.free(read_buf);
            return error.RequestTooLarge;
        }
        @memcpy(read_buf[0..initial_data.len], initial_data);

        return HttpConn{
            .allocator = allocator,
            .stream = stream,
            .addr = addr,
            .read_buf = read_buf,
            .read_pos = initial_data.len,
        };
    }

    /// Read the complete HTTP request.
    pub fn readRequest(self: *HttpConn) ![]const u8 {
        // Read until we get \r\n\r\n
        while (true) {
            // Check if we have complete headers
            if (std.mem.indexOf(u8, self.read_buf[0..self.read_pos], "\r\n\r\n")) |header_end| {
                // Check for Content-Length to read body
                const header_section = self.read_buf[0..header_end];
                if (extractContentLength(header_section)) |content_length| {
                    const total_needed = header_end + 4 + content_length;
                    if (self.read_pos >= total_needed) {
                        return self.read_buf[0..total_needed];
                    }
                    // Need to read more
                    const n = self.stream.read(self.read_buf[self.read_pos..]) catch |err| {
                        return err;
                    };
                    if (n == 0) return error.ConnectionClosed;
                    self.read_pos += n;
                } else {
                    // No body, headers are complete
                    return self.read_buf[0 .. header_end + 4];
                }
            } else {
                // Need more data
                if (self.read_pos >= self.read_buf.len) return error.RequestTooLarge;
                const n = self.stream.read(self.read_buf[self.read_pos..]) catch |err| {
                    return err;
                };
                if (n == 0) return error.ConnectionClosed;
                self.read_pos += n;
            }
        }
    }

    /// Send a response and close connection.
    pub fn sendResponse(self: *HttpConn, response: []const u8) !void {
        try self.stream.writeAll(response);
    }

    /// Close the connection.
    pub fn close(self: *HttpConn) void {
        self.stream.close();
    }

    /// Free resources.
    pub fn deinit(self: *HttpConn) void {
        self.close();
        self.allocator.free(self.read_buf);
    }
};

/// Accept a TCP connection and determine if it's WebSocket or HTTP.
/// Returns the appropriate connection type.
pub fn acceptConnection(
    allocator: std.mem.Allocator,
    stream: std.net.Stream,
    addr: std.net.Address,
    allowed_origins: []const []const u8,
) !AcceptedConn {
    var read_buf: [1024]u8 = undefined;

    // Read initial data
    const req_len = stream.read(&read_buf) catch |err| {
        return err;
    };
    if (req_len == 0) return error.ConnectionClosed;
    const req = read_buf[0..req_len];

    // Debug: log the request
    log.info("Received {} bytes: {s}", .{ req_len, req[0..@min(req_len, 200)] });

    // Check if this is a WebSocket upgrade request
    if (isWebSocketUpgrade(req)) {
        // Parse the upgrade request
        const key = parseUpgradeRequest(req) catch |err| {
            log.warn("Invalid WebSocket upgrade request: {}", .{err});
            sendHttpError(stream, 400, "Bad Request");
            return err;
        };

        // Validate Origin if restrictions are configured
        if (allowed_origins.len > 0) {
            const origin = extractHeader(req, "Origin") orelse "";
            if (!isOriginAllowed(origin, allowed_origins)) {
                log.warn("Rejected WebSocket connection from origin: {s}", .{origin});
                sendHttpError(stream, 403, "Forbidden");
                return error.OriginNotAllowed;
            }
        }

        // Compute Sec-WebSocket-Accept
        const accept_key = computeAcceptKey(key);

        // Send 101 Switching Protocols response
        var resp_buf: [512]u8 = undefined;
        const resp = buildUpgradeResponse(&resp_buf, &accept_key) catch return error.BufferTooSmall;

        stream.writeAll(resp) catch |err| {
            return err;
        };

        log.info("WebSocket connection accepted from {any}", .{addr});

        // Create WsConn
        const ws_read_buf = try allocator.alloc(u8, WsConn.READ_BUF_SIZE);
        errdefer allocator.free(ws_read_buf);

        return AcceptedConn{
            .websocket = WsConn{
                .allocator = allocator,
                .stream = stream,
                .addr = addr,
                .read_buf = ws_read_buf,
                .read_pos = 0,
                .closed = false,
            },
        };
    } else {
        // Regular HTTP request
        return AcceptedConn{
            .http = try HttpConn.init(allocator, stream, addr, req),
        };
    }
}

/// Check if request is a WebSocket upgrade.
fn isWebSocketUpgrade(req: []const u8) bool {
    return containsHeader(req, "Upgrade", "websocket");
}

/// Extract Content-Length from headers.
fn extractContentLength(headers: []const u8) ?usize {
    const len_str = extractHeader(headers, "Content-Length") orelse return null;
    return std.fmt.parseInt(usize, len_str, 10) catch null;
}

/// Connection state for a single WebSocket client.
pub const WsConn = struct {
    allocator: std.mem.Allocator,
    stream: std.net.Stream,
    addr: std.net.Address,
    read_buf: []u8,
    read_pos: usize,
    closed: bool,

    const READ_BUF_SIZE: usize = 64 * 1024; // 64KB read buffer

    /// Read one WebSocket frame from the client.
    /// Returns null on graceful close (opcode=close from client).
    /// The returned payload is valid until the next readFrame or deinit.
    pub fn readFrame(self: *WsConn) !?Frame {
        if (self.closed) return error.ConnectionClosed;

        // Ensure we have at least 2 bytes for the header
        if (self.read_pos < 2) {
            const n = self.stream.read(self.read_buf[self.read_pos..]) catch |err| {
                self.closed = true;
                return err;
            };
            if (n == 0) {
                self.closed = true;
                return error.ConnectionClosed;
            }
            self.read_pos += n;
        }

        // Parse frame header
        const fin = (self.read_buf[0] & 0x80) != 0;
        const opcode: Opcode = @enumFromInt(self.read_buf[0] & 0x0F);
        const masked = (self.read_buf[1] & 0x80) != 0;
        var payload_len: u64 = self.read_buf[1] & 0x7F;
        var header_len: usize = 2;

        // Extended payload length
        if (payload_len == 126) {
            // Need 2 more bytes
            while (self.read_pos < 4) {
                const n = self.stream.read(self.read_buf[self.read_pos..]) catch |err| {
                    self.closed = true;
                    return err;
                };
                if (n == 0) {
                    self.closed = true;
                    return error.ConnectionClosed;
                }
                self.read_pos += n;
            }
            payload_len = (@as(u64, self.read_buf[2]) << 8) | self.read_buf[3];
            header_len = 4;
        } else if (payload_len == 127) {
            // Need 8 more bytes
            while (self.read_pos < 10) {
                const n = self.stream.read(self.read_buf[self.read_pos..]) catch |err| {
                    self.closed = true;
                    return err;
                };
                if (n == 0) {
                    self.closed = true;
                    return error.ConnectionClosed;
                }
                self.read_pos += n;
            }
            payload_len = 0;
            for (self.read_buf[2..10]) |b| payload_len = (payload_len << 8) | b;
            header_len = 10;
        }

        // Clients MUST mask frames (RFC 6455 §5.1)
        var mask_key: [4]u8 = .{ 0, 0, 0, 0 };
        if (masked) {
            while (self.read_pos < header_len + 4) {
                const n = self.stream.read(self.read_buf[self.read_pos..]) catch |err| {
                    self.closed = true;
                    return err;
                };
                if (n == 0) {
                    self.closed = true;
                    return error.ConnectionClosed;
                }
                self.read_pos += n;
            }
            @memcpy(&mask_key, self.read_buf[header_len..][0..4]);
            header_len += 4;
        }

        // Sanity check on payload size
        if (payload_len > 4 * 1024 * 1024) { // 4MB max
            self.closed = true;
            return error.FrameTooLarge;
        }

        const plen: usize = @intCast(payload_len);

        // Read complete payload into buffer
        // We need to handle the case where payload + header exceeds our buffer
        const total_needed = header_len + plen;
        if (total_needed > self.read_buf.len) {
            // For large payloads, we need to handle differently
            // For now, reject frames larger than our buffer
            self.closed = true;
            return error.FrameTooLarge;
        }

        while (self.read_pos < total_needed) {
            const n = self.stream.read(self.read_buf[self.read_pos..]) catch |err| {
                self.closed = true;
                return err;
            };
            if (n == 0) {
                self.closed = true;
                return error.ConnectionClosed;
            }
            self.read_pos += n;
        }

        // Extract and unmask payload
        const payload_start = header_len;
        const payload_end = header_len + plen;
        const payload = self.read_buf[payload_start..payload_end];

        if (masked) {
            for (payload, 0..) |*b, i| b.* ^= mask_key[i % 4];
        }

        // Handle control frames
        switch (opcode) {
            .ping => {
                // Auto-reply with pong
                self.writeFrame(.pong, payload) catch |err| {
                    log.warn("Pong send failed: {}", .{err});
                };
                // Shift buffer and recurse for next frame
                self.shiftBuffer(payload_end);
                return self.readFrame();
            },
            .close => {
                // Send close frame back and close connection
                self.writeCloseFrame(.normal) catch {};
                self.closed = true;
                return null;
            },
            else => {},
        }

        // For non-final frames in a fragmented message, we need to accumulate
        // For simplicity, we just return the frame and let caller handle fragmentation

        return Frame{
            .opcode = opcode,
            .fin = fin,
            .payload = payload,
        };
    }

    /// Shift processed bytes out of the read buffer.
    /// Call this after you're done with a frame's payload.
    pub fn shiftBuffer(self: *WsConn, consumed: usize) void {
        if (consumed >= self.read_pos) {
            self.read_pos = 0;
            return;
        }
        const remaining = self.read_pos - consumed;
        if (remaining > 0) {
            std.mem.copyForwards(u8, self.read_buf[0..remaining], self.read_buf[consumed..self.read_pos]);
        }
        self.read_pos = remaining;
    }

    /// Send a text message to the client.
    pub fn writeText(self: *WsConn, text: []const u8) !void {
        return self.writeFrame(.text, text);
    }

    /// Send a binary message to the client.
    pub fn writeBinary(self: *WsConn, data: []const u8) !void {
        return self.writeFrame(.binary, data);
    }

    /// Send a close frame with the given close code.
    pub fn writeCloseFrame(self: *WsConn, code: CloseCode) !void {
        var payload: [2]u8 = undefined;
        std.mem.writeInt(u16, &payload, @intFromEnum(code), .big);
        try self.writeFrame(.close, &payload);
        self.closed = true;
    }

    /// Send a WebSocket frame (server → client, unmasked).
    fn writeFrame(self: *WsConn, opcode: Opcode, payload: []const u8) !void {
        var header: [10]u8 = undefined;
        var hlen: usize = 0;

        // Byte 0: FIN=1, RSV=0, opcode
        header[0] = 0x80 | @as(u8, @intFromEnum(opcode));
        hlen = 1;

        // Byte 1+: payload length (server does NOT mask)
        const plen = payload.len;
        if (plen <= 125) {
            header[1] = @as(u8, @intCast(plen));
            hlen = 2;
        } else if (plen <= 65535) {
            header[1] = 126;
            header[2] = @as(u8, @intCast((plen >> 8) & 0xFF));
            header[3] = @as(u8, @intCast(plen & 0xFF));
            hlen = 4;
        } else {
            header[1] = 127;
            const p64: u64 = plen;
            header[2] = @as(u8, @intCast((p64 >> 56) & 0xFF));
            header[3] = @as(u8, @intCast((p64 >> 48) & 0xFF));
            header[4] = @as(u8, @intCast((p64 >> 40) & 0xFF));
            header[5] = @as(u8, @intCast((p64 >> 32) & 0xFF));
            header[6] = @as(u8, @intCast((p64 >> 24) & 0xFF));
            header[7] = @as(u8, @intCast((p64 >> 16) & 0xFF));
            header[8] = @as(u8, @intCast((p64 >> 8) & 0xFF));
            header[9] = @as(u8, @intCast(p64 & 0xFF));
            hlen = 10;
        }

        try self.stream.writeAll(header[0..hlen]);
        if (payload.len > 0) {
            try self.stream.writeAll(payload);
        }
    }

    /// Close the connection.
    pub fn close(self: *WsConn) void {
        if (!self.closed) {
            self.writeCloseFrame(.normal) catch {};
        }
        self.stream.close();
        self.closed = true;
    }

    /// Free resources.
    pub fn deinit(self: *WsConn) void {
        self.close();
        self.allocator.free(self.read_buf);
    }

    /// Check if connection is still open.
    pub fn isOpen(self: *const WsConn) bool {
        return !self.closed;
    }
};

/// WebSocket server that listens for connections.
pub const WsServer = struct {
    allocator: std.mem.Allocator,
    listener: ?std.net.Server,
    port: u16,
    allowed_origins: []const []const u8,
    running: std.atomic.Value(bool),

    pub fn init(allocator: std.mem.Allocator, port: u16, allowed_origins: []const []const u8) WsServer {
        return .{
            .allocator = allocator,
            .listener = null,
            .port = port,
            .allowed_origins = allowed_origins,
            .running = std.atomic.Value(bool).init(false),
        };
    }

    /// Start listening for connections.
    pub fn start(self: *WsServer) !void {
        if (self.listener != null) return error.AlreadyRunning;

        const addr = std.net.Address.parseIp("0.0.0.0", self.port) catch |err| {
            log.err("Invalid address/port: {}", .{err});
            return err;
        };

        const listener = addr.listen(.{
            .reuse_address = true,
            .kernel_backlog = 32,
        }) catch |err| {
            log.err("Failed to listen on port {}: {}", .{ self.port, err });
            return err;
        };

        self.listener = listener;
        self.running.store(true, .seq_cst);
        log.info("WebSocket server listening on port {}", .{self.port});
    }

    /// Accept one WebSocket connection. Returns null if server is stopping.
    /// DEPRECATED: Use acceptAny for HTTP + WebSocket support.
    pub fn accept(self: *WsServer) !?WsConn {
        const conn = (try self.acceptAny()) orelse return null;
        switch (conn) {
            .websocket => |ws| return ws,
            .http => |http| {
                http.deinit();
                return error.NotWebSocketRequest;
            },
        }
    }

    /// Accept one connection (WebSocket or HTTP). Returns null if server is stopping.
    pub fn acceptAny(self: *WsServer) !?AcceptedConn {
        if (self.listener) |*listener| {
            const conn = listener.accept() catch |err| {
                if (!self.running.load(.seq_cst)) return null;
                return err;
            };

            return acceptConnection(self.allocator, conn.stream, conn.address, self.allowed_origins) catch |err| {
                conn.stream.close();
                log.warn("Connection accept failed from {any}: {any}", .{ conn.address, err });
                return err;
            };
        }
        return error.NotRunning;
    }

    /// Stop the server.
    pub fn stop(self: *WsServer) void {
        self.running.store(false, .seq_cst);
        if (self.listener) |*l| {
            l.deinit();
            self.listener = null;
        }
    }

    pub fn deinit(self: *WsServer) void {
        self.stop();
    }
};

// ════════════════════════════════════════════════════════════════════════════
// Helper Functions
// ════════════════════════════════════════════════════════════════════════════

/// Parse HTTP upgrade request and extract Sec-WebSocket-Key.
fn parseUpgradeRequest(req: []const u8) ![]const u8 {
    // Must start with GET
    if (!std.mem.startsWith(u8, req, "GET ")) return error.NotGetRequest;

    // Must contain Upgrade: websocket
    if (!containsHeader(req, "Upgrade", "websocket")) return error.NoUpgradeHeader;

    // Must contain Connection: Upgrade
    if (!containsHeader(req, "Connection", "Upgrade")) return error.NoConnectionUpgrade;

    // Extract Sec-WebSocket-Key
    const key = extractHeader(req, "Sec-WebSocket-Key") orelse return error.NoWebSocketKey;

    // Key must be 24 bytes (base64 of 16 random bytes)
    if (key.len != 24) return error.InvalidWebSocketKey;

    return key;
}

/// Check if a header exists with a specific value (case-insensitive).
fn containsHeader(req: []const u8, name: []const u8, value: []const u8) bool {
    const hdr = extractHeader(req, name) orelse return false;
    return std.ascii.eqlIgnoreCase(hdr, value);
}

/// Extract a header value (case-insensitive name lookup).
fn extractHeader(req: []const u8, name: []const u8) ?[]const u8 {
    var lines = std.mem.splitSequence(u8, req, "\r\n");
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, ":")) |colon| {
            const hdr_name = std.mem.trim(u8, line[0..colon], " \t");
            if (std.ascii.eqlIgnoreCase(hdr_name, name)) {
                const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
                return value;
            }
        }
    }
    return null;
}

/// Check if origin is in allowed list.
fn isOriginAllowed(origin: []const u8, allowed: []const []const u8) bool {
    if (allowed.len == 0) return true;
    for (allowed) |a| {
        if (std.ascii.eqlIgnoreCase(a, origin)) return true;
        // Also allow if origin starts with allowed prefix (for subdomain matching)
        if (std.mem.startsWith(u8, origin, a)) return true;
    }
    return false;
}

/// Send an HTTP error response.
fn sendHttpError(stream: std.net.Stream, code: u16, message: []const u8) void {
    var buf: [256]u8 = undefined;
    const resp = std.fmt.bufPrint(&buf, "HTTP/1.1 {d} {s}\r\nContent-Length: 0\r\n\r\n", .{ code, message }) catch return;
    _ = stream.write(resp) catch {};
}

/// Compute Sec-WebSocket-Accept: base64(SHA1(key + WS_MAGIC)).
pub fn computeAcceptKey(key: []const u8) [28]u8 {
    var sha1 = std.crypto.hash.Sha1.init(.{});
    sha1.update(key);
    sha1.update(WS_MAGIC);
    var digest: [std.crypto.hash.Sha1.digest_length]u8 = undefined;
    sha1.final(&digest);
    var result: [28]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&result, &digest);
    return result;
}

// ════════════════════════════════════════════════════════════════════════════
// Tests
// ════════════════════════════════════════════════════════════════════════════

test "ws_server accept key matches RFC 6455 test vector" {
    // Same test vector as client
    const key = "dGhlIHNhbXBsZSBub25jZQ==";
    const accept = computeAcceptKey(key);
    try std.testing.expectEqualStrings("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", &accept);
}

test "ws_server upgrade response uses strict CRLF framing" {
    const accept = computeAcceptKey("dGhlIHNhbXBsZSBub25jZQ==");

    var resp_buf: [256]u8 = undefined;
    const resp = try buildUpgradeResponse(&resp_buf, &accept);

    try std.testing.expectEqualStrings(
        "HTTP/1.1 101 Switching Protocols\r\n" ++
            "Upgrade: websocket\r\n" ++
            "Connection: Upgrade\r\n" ++
            "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n" ++
            "\r\n",
        resp,
    );
}

test "ws_server extractHeader basic" {
    const req = "GET / HTTP/1.1\r\nHost: example.com\r\nX-Custom: value123\r\n\r\n";
    const host = extractHeader(req, "Host").?;
    try std.testing.expectEqualStrings("example.com", host);
    const custom = extractHeader(req, "X-Custom").?;
    try std.testing.expectEqualStrings("value123", custom);
    try std.testing.expect(extractHeader(req, "Nonexistent") == null);
}

test "ws_server extractHeader case insensitive" {
    const req = "GET / HTTP/1.1\r\nHOST: example.com\r\nsec-websocket-key: abc123==\r\n\r\n";
    const host = extractHeader(req, "host").?;
    try std.testing.expectEqualStrings("example.com", host);
    const key = extractHeader(req, "Sec-WebSocket-Key").?;
    try std.testing.expectEqualStrings("abc123==", key);
}

test "ws_server containsHeader matches" {
    const req = "GET / HTTP/1.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n";
    try std.testing.expect(containsHeader(req, "Upgrade", "websocket"));
    try std.testing.expect(containsHeader(req, "Upgrade", "Websocket")); // case insensitive
    try std.testing.expect(containsHeader(req, "Connection", "Upgrade"));
    try std.testing.expect(!containsHeader(req, "Connection", "close"));
}

test "ws_server isOriginAllowed" {
    const allowed = [_][]const u8{ "http://localhost:8080", "http://127.0.0.1:8080" };
    try std.testing.expect(isOriginAllowed("http://localhost:8080", &allowed));
    try std.testing.expect(isOriginAllowed("HTTP://LOCALHOST:8080", &allowed));
    try std.testing.expect(!isOriginAllowed("http://evil.com", &allowed));

    const empty = [_][]const u8{};
    try std.testing.expect(isOriginAllowed("http://any.com", &empty));
}

test "ws_server parseUpgradeRequest valid" {
    const req = "GET /ws HTTP/1.1\r\n" ++
        "Host: localhost:8080\r\n" ++
        "Upgrade: websocket\r\n" ++
        "Connection: Upgrade\r\n" ++
        "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" ++
        "Sec-WebSocket-Version: 13\r\n" ++
        "\r\n";
    const key = try parseUpgradeRequest(req);
    try std.testing.expectEqualStrings("dGhlIHNhbXBsZSBub25jZQ==", key);
}

test "ws_server parseUpgradeRequest missing upgrade" {
    const req = "GET /ws HTTP/1.1\r\nHost: localhost\r\n\r\n";
    try std.testing.expectError(error.NoUpgradeHeader, parseUpgradeRequest(req));
}

test "ws_server parseUpgradeRequest not GET" {
    const req = "POST /ws HTTP/1.1\r\nUpgrade: websocket\r\n\r\n";
    try std.testing.expectError(error.NotGetRequest, parseUpgradeRequest(req));
}

test "ws_server parseUpgradeRequest invalid key length" {
    const req = "GET /ws HTTP/1.1\r\n" ++
        "Upgrade: websocket\r\n" ++
        "Connection: Upgrade\r\n" ++
        "Sec-WebSocket-Key: tooshort\r\n" ++
        "\r\n";
    try std.testing.expectError(error.InvalidWebSocketKey, parseUpgradeRequest(req));
}

test "ws_server opcode enum values" {
    try std.testing.expectEqual(@as(u4, 0), @intFromEnum(Opcode.continuation));
    try std.testing.expectEqual(@as(u4, 1), @intFromEnum(Opcode.text));
    try std.testing.expectEqual(@as(u4, 2), @intFromEnum(Opcode.binary));
    try std.testing.expectEqual(@as(u4, 8), @intFromEnum(Opcode.close));
    try std.testing.expectEqual(@as(u4, 9), @intFromEnum(Opcode.ping));
    try std.testing.expectEqual(@as(u4, 10), @intFromEnum(Opcode.pong));
}

test "ws_server close code enum values" {
    try std.testing.expectEqual(@as(u16, 1000), @intFromEnum(CloseCode.normal));
    try std.testing.expectEqual(@as(u16, 1001), @intFromEnum(CloseCode.going_away));
    try std.testing.expectEqual(@as(u16, 1008), @intFromEnum(CloseCode.policy_violation));
    try std.testing.expectEqual(@as(u16, 1011), @intFromEnum(CloseCode.internal_error));
}

// Run all tests
test {
    std.testing.refAllDecls(@This());
}
