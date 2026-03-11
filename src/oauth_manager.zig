//! OAuth Manager — PKCE-based OAuth 2.0 authentication for AI providers.
//!
//! Supports OpenAI ChatGPT Plus/Pro subscription authentication.
//!
//! NOTE: Anthropic OAuth is NOT supported due to ToS restrictions.
//! Anthropic limits OAuth tokens to "claude-code-only" scope since Jan 2025.
//! Third-party tools cannot use Claude Pro/Max subscriptions via OAuth.
//! Use Anthropic API keys instead.
//!
//! See .ralph/agent/oauth-architecture.md for details.

const std = @import("std");
const crypto = std.crypto;
const http = std.http;
const json = std.json;

const log = std.log.scoped(.oauth);

/// OAuth token data stored for each provider.
pub const OAuthToken = struct {
    access_token: []const u8,
    refresh_token: []const u8,
    expires_at: i64, // Unix timestamp
    token_type: []const u8,
    scope: []const u8,

    const Self = @This();

    /// Check if the token is expired or about to expire (within 5 minutes).
    pub fn isExpired(self: Self) bool {
        const now = std.time.timestamp();
        const buffer_seconds = 300; // 5 minutes
        return now >= (self.expires_at - buffer_seconds);
    }

    /// Free all allocated strings.
    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        allocator.free(self.access_token);
        allocator.free(self.refresh_token);
        allocator.free(self.token_type);
        allocator.free(self.scope);
    }

    /// Parse from JSON string.
    pub fn parse(allocator: std.mem.Allocator, json_str: []const u8) !OAuthToken {
        var parsed = try json.parseFromSlice(json.Value, allocator, json_str, .{
            .ignore_unknown_fields = true,
        });
        defer parsed.deinit();

        const value = parsed.value;

        if (value != .object) return error.InvalidTokenFormat;
        const obj = value.object;

        const access_token = obj.get("access_token") orelse return error.MissingAccessToken;
        const refresh_token = obj.get("refresh_token") orelse return error.MissingRefreshToken;

        const access_str = switch (access_token) {
            .string => |s| try allocator.dupe(u8, s),
            else => return error.InvalidAccessToken,
        };
        errdefer allocator.free(access_str);

        const refresh_str = switch (refresh_token) {
            .string => |s| try allocator.dupe(u8, s),
            else => {
                allocator.free(access_str);
                return error.InvalidRefreshToken;
            },
        };
        errdefer allocator.free(refresh_str);

        // Support both expires_in (relative seconds) and expires_at (absolute timestamp)
        const expires_at: i64 = if (obj.get("expires_at")) |ea| switch (ea) {
            .integer => |i| i,
            .float => |f| @as(i64, @intFromFloat(f)),
            else => return error.InvalidExpiresIn,
        } else if (obj.get("expires_in")) |ei| switch (ei) {
            .integer => |i| std.time.timestamp() + i,
            .float => |f| std.time.timestamp() + @as(i64, @intFromFloat(f)),
            else => return error.InvalidExpiresIn,
        } else {
            return error.MissingExpiresIn;
        };

        const token_type = if (obj.get("token_type")) |tt| switch (tt) {
            .string => |s| try allocator.dupe(u8, s),
            else => try allocator.dupe(u8, "Bearer"),
        } else try allocator.dupe(u8, "Bearer");
        errdefer allocator.free(token_type);

        const scope = if (obj.get("scope")) |sc| switch (sc) {
            .string => |s| try allocator.dupe(u8, s),
            else => try allocator.dupe(u8, ""),
        } else try allocator.dupe(u8, "");

        return .{
            .access_token = access_str,
            .refresh_token = refresh_str,
            .expires_at = expires_at,
            .token_type = token_type,
            .scope = scope,
        };
    }

    /// Serialize to JSON string.
    pub fn toJson(self: Self, allocator: std.mem.Allocator) ![]const u8 {
        return std.fmt.allocPrint(allocator,
            \\{{"access_token":"{s}","refresh_token":"{s}","expires_at":{d},"token_type":"{s}","scope":"{s}"}}
        , .{
            self.access_token,
            self.refresh_token,
            self.expires_at,
            self.token_type,
            self.scope,
        });
    }
};

/// PKCE code verifier and challenge.
pub const PKCE = struct {
    code_verifier: [43]u8,
    code_challenge: [43]u8,

    const Self = @This();

    /// Generate a new PKCE challenge pair.
    /// Uses SHA256 for the challenge (S256 method).
    pub fn generate() PKCE {
        var verifier: [43]u8 = undefined;
        crypto.random.bytes(&verifier);

        // Convert to base64url (no padding)
        const b64_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
        for (&verifier) |*byte| {
            byte.* = b64_chars[byte.* % b64_chars.len];
        }

        // Generate SHA256 challenge
        var hash: [32]u8 = undefined;
        crypto.hash.sha2.Sha256.hash(&verifier, &hash, .{});

        // Convert hash to base64url (43 chars, no padding)
        var challenge: [43]u8 = undefined;
        _ = std.base64.url_safe_no_pad.Encoder.encode(&challenge, &hash);

        return .{
            .code_verifier = verifier,
            .code_challenge = challenge,
        };
    }

    /// Get code_verifier as slice.
    pub fn verifierSlice(self: Self) []const u8 {
        return &self.code_verifier;
    }

    /// Get code_challenge as slice.
    pub fn challengeSlice(self: Self) []const u8 {
        return &self.code_challenge;
    }
};

/// OpenAI OAuth configuration.
pub const OpenAIOAuthProvider = struct {
    const CLIENT_ID = "pdlDIXlKWWEjby6xT3l8rf3pCQ7vF3Ll"; // OpenAI's public client ID for third-party tools
    const REDIRECT_URI = "http://localhost:1455/callback";
    const AUTH_URL = "https://auth.openai.com/authorize";
    const TOKEN_URL = "https://auth.openai.com/oauth/token";
    const SCOPE = "chatgptapi";

    allocator: std.mem.Allocator,
    token: ?OAuthToken = null,
    token_path: []const u8,

    const Self = @This();

    /// Initialize the OpenAI OAuth provider.
    /// Tokens are stored in ~/.nullclaw/oauth/openai.json.
    pub fn init(allocator: std.mem.Allocator, config_dir: []const u8) !Self {
        // Create oauth directory if needed
        var oauth_dir: std.ArrayList(u8) = .{};
        defer oauth_dir.deinit(allocator);
        try oauth_dir.appendSlice(allocator, config_dir);
        try oauth_dir.appendSlice(allocator, "/oauth");
        try std.fs.cwd().makePath(oauth_dir.items);

        // Token file path
        var token_path: std.ArrayList(u8) = .{};
        try token_path.appendSlice(allocator, oauth_dir.items);
        try token_path.appendSlice(allocator, "/openai.json");

        const path = try allocator.dupe(u8, token_path.items);
        token_path.deinit(allocator);

        var self = Self{
            .allocator = allocator,
            .token_path = path,
        };

        // Try to load existing token
        self.loadToken() catch |err| {
            log.debug("No existing OpenAI token found: {}", .{err});
        };

        return self;
    }

    pub fn deinit(self: *Self) void {
        if (self.token) |*t| {
            t.deinit(self.allocator);
        }
        self.allocator.free(self.token_path);
    }

    /// Load token from disk.
    fn loadToken(self: *Self) !void {
        const file = std.fs.cwd().openFile(self.token_path, .{}) catch |err| {
            return err;
        };
        defer file.close();

        const contents = file.readToEndAlloc(self.allocator, 4096) catch |err| {
            return err;
        };
        defer self.allocator.free(contents);

        if (self.token) |*t| {
            t.deinit(self.allocator);
        }
        self.token = try OAuthToken.parse(self.allocator, contents);
    }

    /// Save token to disk.
    fn saveToken(self: Self) !void {
        const token = self.token orelse return error.NoToken;

        const json_str = try token.toJson(self.allocator);
        defer self.allocator.free(json_str);

        const file = try std.fs.cwd().createFile(self.token_path, .{ .truncate = true });
        defer file.close();

        try file.writeAll(json_str);
    }

    /// Get the authorization URL for the OAuth flow.
    /// Returns the URL and stores the PKCE challenge internally.
    pub fn getAuthorizationUrl(self: *Self, pkce: PKCE, state: []const u8) ![]const u8 {
        return std.fmt.allocPrint(self.allocator,
            \\{s}?client_id={s}&redirect_uri={s}&response_type=code&scope={s}&code_challenge={s}&code_challenge_method=S256&state={s}
        , .{
            AUTH_URL,
            CLIENT_ID,
            REDIRECT_URI,
            SCOPE,
            pkce.challengeSlice(),
            state,
        });
    }

    /// URL-encode a string for form data.
    fn urlEncodeAlloc(self: Self, input: []const u8) ![]const u8 {
        var buf: std.ArrayList(u8) = .{};
        errdefer buf.deinit(self.allocator);
        for (input) |c| {
            if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~') {
                try buf.append(self.allocator, c);
            } else {
                try buf.writer(self.allocator).print("%{X:0>2}", .{c});
            }
        }
        return buf.toOwnedSlice(self.allocator);
    }

    /// Exchange authorization code for tokens.
    pub fn exchangeCode(self: *Self, code: []const u8, pkce: PKCE) !void {
        // Build form-encoded body
        const code_enc = try self.urlEncodeAlloc(code);
        defer self.allocator.free(code_enc);
        const verifier_enc = try self.urlEncodeAlloc(pkce.verifierSlice());
        defer self.allocator.free(verifier_enc);
        const redirect_enc = try self.urlEncodeAlloc(REDIRECT_URI);
        defer self.allocator.free(redirect_enc);

        const body = try std.fmt.allocPrint(self.allocator,
            "grant_type=authorization_code&code={s}&redirect_uri={s}&code_verifier={s}&client_id={s}",
            .{ code_enc, redirect_enc, verifier_enc, CLIENT_ID },
        );
        defer self.allocator.free(body);

        // Parse TOKEN_URL
        const uri = try std.Uri.parse(TOKEN_URL);

        // Create HTTP client
        var client: std.http.Client = .{ .allocator = self.allocator };
        defer client.deinit();

        // Build headers
        const headers = [_]std.http.Header{
            .{ .name = "Content-Type", .value = "application/x-www-form-urlencoded" },
        };

        // Make POST request
        var req = try client.request(.POST, uri, .{
            .extra_headers = &headers,
        });
        defer req.deinit();

        try req.sendBodyComplete(body);

        // Receive response
        var redirect_buf: [4096]u8 = undefined;
        var response = try req.receiveHead(&redirect_buf);

        // Check status
        const status = @intFromEnum(response.head.status);
        if (status < 200 or status >= 300) {
            log.err("OAuth token exchange failed with status {d}", .{status});
            return error.TokenExchangeFailed;
        }

        // Read response body
        var transfer_buf: [8192]u8 = undefined;
        const reader = response.reader(&transfer_buf);
        const response_body = try reader.readAlloc(self.allocator, 4096);
        defer self.allocator.free(response_body);

        // Parse token from response
        if (self.token) |*t| {
            t.deinit(self.allocator);
        }
        self.token = try OAuthToken.parse(self.allocator, response_body);

        // Save to disk
        try self.saveToken();
        log.info("OAuth token exchange successful", .{});
    }

    /// Refresh the access token.
    pub fn refresh(self: *Self) !void {
        const token = self.token orelse return error.NoToken;

        // Build form-encoded body
        const refresh_enc = try self.urlEncodeAlloc(token.refresh_token);
        defer self.allocator.free(refresh_enc);

        const body = try std.fmt.allocPrint(self.allocator,
            "grant_type=refresh_token&refresh_token={s}&client_id={s}",
            .{ refresh_enc, CLIENT_ID },
        );
        defer self.allocator.free(body);

        // Parse TOKEN_URL
        const uri = try std.Uri.parse(TOKEN_URL);

        // Create HTTP client
        var client: std.http.Client = .{ .allocator = self.allocator };
        defer client.deinit();

        // Build headers
        const headers = [_]std.http.Header{
            .{ .name = "Content-Type", .value = "application/x-www-form-urlencoded" },
        };

        // Make POST request
        var req = try client.request(.POST, uri, .{
            .extra_headers = &headers,
        });
        defer req.deinit();

        try req.sendBodyComplete(body);

        // Receive response
        var redirect_buf: [4096]u8 = undefined;
        var response = try req.receiveHead(&redirect_buf);

        // Check status
        const status = @intFromEnum(response.head.status);
        if (status < 200 or status >= 300) {
            log.err("OAuth token refresh failed with status {d}", .{status});
            return error.TokenRefreshFailed;
        }

        // Read response body
        var transfer_buf: [8192]u8 = undefined;
        const reader = response.reader(&transfer_buf);
        const response_body = try reader.readAlloc(self.allocator, 4096);
        defer self.allocator.free(response_body);

        // Parse new token from response
        if (self.token) |*t| {
            t.deinit(self.allocator);
        }
        self.token = try OAuthToken.parse(self.allocator, response_body);

        // Save to disk
        try self.saveToken();
        log.info("OAuth token refresh successful", .{});
    }

    /// Get the current access token, refreshing if necessary.
    pub fn getAccessToken(self: *Self) !?[]const u8 {
        if (self.token == null) return null;

        if (self.token.?.isExpired()) {
            try self.refresh();
        }

        return self.token.?.access_token;
    }

    /// Check if we have a valid token.
    pub fn isAuthenticated(self: Self) bool {
        if (self.token == null) return false;
        return !self.token.?.isExpired();
    }

    /// Remove stored token (logout).
    pub fn logout(self: *Self) !void {
        if (self.token) |*t| {
            t.deinit(self.allocator);
            self.token = null;
        }

        // Delete token file
        std.fs.cwd().deleteFile(self.token_path) catch |err| {
            if (err != error.FileNotFound) return err;
        };
    }
};

// ══════════════════════════════════════════════════════════════════
// Tests
// ══════════════════════════════════════════════════════════════════

const testing = std.testing;

test "PKCE generation" {
    const pkce = PKCE.generate();

    // Verifier should be 43 characters
    try testing.expectEqual(@as(usize, 43), pkce.verifierSlice().len);

    // Challenge should be 43 characters (base64url of SHA256)
    try testing.expectEqual(@as(usize, 43), pkce.challengeSlice().len);

    // Should only contain valid base64url characters
    for (pkce.verifierSlice()) |c| {
        const valid = (c >= 'A' and c <= 'Z') or
            (c >= 'a' and c <= 'z') or
            (c >= '0' and c <= '9') or
            c == '-' or c == '_';
        try testing.expect(valid);
    }
}

test "OAuthToken isExpired" {
    const now = std.time.timestamp();

    // Token expiring in 10 minutes - should not be expired
    const valid_token: OAuthToken = .{
        .access_token = "test",
        .refresh_token = "test",
        .expires_at = now + 600,
        .token_type = "Bearer",
        .scope = "test",
    };
    try testing.expect(!valid_token.isExpired());

    // Token expiring in 3 minutes - should be expired (5 min buffer)
    const expiring_token: OAuthToken = .{
        .access_token = "test",
        .refresh_token = "test",
        .expires_at = now + 180,
        .token_type = "Bearer",
        .scope = "test",
    };
    try testing.expect(expiring_token.isExpired());
}

test "OAuthToken JSON roundtrip" {
    const allocator = testing.allocator;

    const original: OAuthToken = .{
        .access_token = "access123",
        .refresh_token = "refresh456",
        .expires_at = 1234567890,
        .token_type = "Bearer",
        .scope = "chatgptapi",
    };

    const json_str = try original.toJson(allocator);
    defer allocator.free(json_str);

    var parsed = try OAuthToken.parse(allocator, json_str);
    defer parsed.deinit(allocator);

    try testing.expectEqualStrings(original.access_token, parsed.access_token);
    try testing.expectEqualStrings(original.refresh_token, parsed.refresh_token);
    try testing.expectEqual(original.expires_at, parsed.expires_at);
}
