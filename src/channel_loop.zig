//! Channel Loop — extracted polling loops for daemon-supervised channels.
//!
//! Contains `ChannelRuntime` (shared dependencies for message processing)
//! and `runTelegramLoop` (the polling thread function spawned by the
//! daemon supervisor).

const std = @import("std");
const Config = @import("config.zig").Config;
const telegram = @import("channels/telegram.zig");
const webchat = @import("channels/webchat.zig");
const session_mod = @import("session.zig");
const providers = @import("providers/root.zig");
const agent_messaging = @import("agent/messaging.zig");
const agent_registry = @import("agent/registry.zig");
const AgentRegistry = agent_registry.AgentRegistry;
const memory_mod = @import("memory/root.zig");
const observability = @import("observability.zig");
const tools_mod = @import("tools/root.zig");
const mcp = @import("mcp.zig");
const voice = @import("voice.zig");
const health = @import("health.zig");
const daemon = @import("daemon.zig");
const hooks = @import("hooks/root.zig");
const HookContext = hooks.Context;
const HookExecutor = hooks.HookExecutor;
const HookName = hooks.HookName;
const HookRegistry = hooks.HookRegistry;

const log = std.log.scoped(.channel_loop);

const SendWithReplyFn = *const fn (sender_ctx: *anyopaque, target: []const u8, message: []const u8, reply_to: ?i64) anyerror!void;

// ════════════════════════════════════════════════════════════════════════════
// TelegramLoopState — shared state between supervisor and polling thread
// ════════════════════════════════════════════════════════════════════════════

pub const TelegramLoopState = struct {
    /// Updated after each pollUpdates() — epoch seconds.
    last_activity: std.atomic.Value(i64),
    /// Supervisor sets this to ask the polling thread to stop.
    stop_requested: std.atomic.Value(bool),
    /// Thread handle for join().
    thread: ?std.Thread = null,

    pub fn init() TelegramLoopState {
        return .{
            .last_activity = std.atomic.Value(i64).init(std.time.timestamp()),
            .stop_requested = std.atomic.Value(bool).init(false),
        };
    }
};

// ════════════════════════════════════════════════════════════════════════════
// WebchatCallbackContext — context for webchat message handling
// ════════════════════════════════════════════════════════════════════════════

/// Context passed to the webchat message callback.
/// Holds a pointer to ChannelRuntime for accessing SessionManager.
pub const WebchatCallbackContext = struct {
    runtime: *ChannelRuntime,
    webchat_channel: *webchat.WebChatChannel,
};

/// Handle an incoming webchat message.
/// This is the callback registered with WebChatChannel.setMessageCallback.
/// It processes the message through SessionManager and sends the response back.
pub fn handleWebchatMessage(
    ctx: *anyopaque,
    session_id: []const u8,
    content: []const u8,
) void {
    const cb_ctx: *WebchatCallbackContext = @ptrCast(@alignCast(ctx));
    const runtime = cb_ctx.runtime;
    const wc = cb_ctx.webchat_channel;

    log.debug("Webchat message from session={s}: {s}", .{ session_id, content });

    // Construct session key: webchat:<session_id>
    var key_buf: [128]u8 = undefined;
    const session_key = std.fmt.bufPrint(&key_buf, "webchat:{s}", .{session_id}) catch {
        wc.sendErrorToClient(session_id, "internal_error", "Session key too long") catch {};
        return;
    };

    // Process message through SessionManager
    const reply = runtime.session_mgr.processMessage("webchat", session_key, content) catch |err| {
        log.err("Webchat agent error: {}", .{err});
        const err_msg: []const u8 = switch (err) {
            error.OutOfMemory => "Out of memory.",
            else => "An error occurred processing your message.",
        };
        wc.sendErrorToClient(session_id, "agent_error", err_msg) catch {};
        return;
    };
    defer runtime.allocator.free(reply);

    // Send response back to client
    wc.sendMessage(session_id, reply) catch |err| {
        log.warn("Webchat send error: {}", .{err});
    };
}

// Re-export centralized ProviderHolder from providers module.
pub const ProviderHolder = providers.ProviderHolder;

// ════════════════════════════════════════════════════════════════════════════
// ChannelRuntime — container for polling-thread dependencies
// ════════════════════════════════════════════════════════════════════════════

pub const ChannelRuntime = struct {
    allocator: std.mem.Allocator,
    session_mgr: session_mod.SessionManager,
    agent_registry: *AgentRegistry, // Changed from ProviderHolder
    provider_holder: *ProviderHolder, // Keep for backward compatibility with legacy mode
    tools: []const tools_mod.Tool,
    mem: ?memory_mod.Memory,
    noop_obs: *observability.NoopObserver,
    resolved_api_key: ?[]const u8, // Track API key for cleanup
    agent_messenger: *agent_messaging.AgentMessenger,

    /// Initialize the runtime from config — mirrors main.zig:702-786 setup.
    pub fn init(allocator: std.mem.Allocator, config: *const Config) !*ChannelRuntime {
        // Resolve API key: config providers first, then env vars
        const resolved_key = providers.resolveApiKeyFromConfig(
            allocator,
            config.default_provider,
            config.providers,
        ) catch null;

        // Provider — heap-allocated for vtable pointer stability
        const holder = try allocator.create(ProviderHolder);
        errdefer allocator.destroy(holder);

        holder.* = ProviderHolder.fromConfig(allocator, config.default_provider, resolved_key);

        // Agent Registry — creates multi-agent routing or legacy single-agent mode
        const registry_ptr = try allocator.create(AgentRegistry);
        errdefer allocator.destroy(registry_ptr);
        registry_ptr.* = try AgentRegistry.fromConfig(
            allocator,
            config.multi_agent,
            holder,
        );

        // MCP tools
        const mcp_tools: ?[]const tools_mod.Tool = if (config.mcp_servers.len > 0)
            mcp.initMcpTools(allocator, config.mcp_servers) catch |err| blk: {
                log.warn("MCP init failed: {}", .{err});
                break :blk null;
            }
        else
            null;

        // Optional memory backend
        var mem_opt: ?memory_mod.Memory = null;
        const db_path = std.fs.path.joinZ(allocator, &.{ config.workspace_dir, "memory.db" }) catch null;
        defer if (db_path) |p| allocator.free(p);
        if (db_path) |p| {
            if (memory_mod.createMemory(allocator, config.memory.backend, p)) |mem| {
                mem_opt = mem;
            } else |_| {}
        }

        // Tools
        const tools = tools_mod.allTools(allocator, config.workspace_dir, .{
            .http_enabled = config.http_request.enabled,
            .browser_enabled = config.browser.enabled,
            .screenshot_enabled = true,
            .camera_enabled = true,
            .screen_record_enabled = true,
            .tts_enabled = true,
            .whisper_enabled = true,
            .wake_word_enabled = true,
            .tailscale_enabled = true,
            .location_enabled = true,
            .mcp_tools = mcp_tools,
            .agents = config.agents,
            .fallback_api_key = resolved_key,
            .tools_config = config.tools,
            .memory = mem_opt,
        }) catch &.{};
        errdefer if (tools.len > 0) tools_mod.freeTools(allocator, tools);

        // Noop observer (heap for vtable stability)
        const noop_obs = try allocator.create(observability.NoopObserver);
        errdefer allocator.destroy(noop_obs);
        noop_obs.* = .{};
        const obs = noop_obs.observer();

        const messenger = try allocator.create(agent_messaging.AgentMessenger);
        errdefer allocator.destroy(messenger);
        messenger.* = try agent_messaging.AgentMessenger.init(allocator);
        errdefer messenger.deinit();

        // Session manager — now uses AgentRegistry instead of single Provider
        var session_mgr = session_mod.SessionManager.init(allocator, config, registry_ptr, tools, mem_opt, obs);
        session_mgr.agent_messenger = messenger;

        // Self — heap-allocated so pointers remain stable
        const self = try allocator.create(ChannelRuntime);
        self.* = .{
            .allocator = allocator,
            .session_mgr = session_mgr,
            .agent_registry = registry_ptr,
            .provider_holder = holder,
            .tools = tools,
            .mem = mem_opt,
            .noop_obs = noop_obs,
            .resolved_api_key = resolved_key, // Store for cleanup
            .agent_messenger = messenger,
        };
        return self;
    }

    pub fn deinit(self: *ChannelRuntime) void {
        const alloc = self.allocator;
        self.session_mgr.deinit();
        self.agent_messenger.deinit();
        alloc.destroy(self.agent_messenger);
        if (self.tools.len > 0) alloc.free(self.tools);
        if (self.mem) |*m| m.destroy(alloc);
        alloc.destroy(self.noop_obs);
        self.agent_registry.deinit();
        alloc.destroy(self.agent_registry);
        alloc.destroy(self.provider_holder);
        if (self.resolved_api_key) |k| alloc.free(k);
        alloc.destroy(self);
    }
};

fn setUnsignedHookMeta(ctx: *HookContext, key: []const u8, value: usize) !void {
    var value_buf: [32]u8 = undefined;
    const value_str = try std.fmt.bufPrint(&value_buf, "{d}", .{value});
    try ctx.setMeta(key, value_str);
}

fn setSignedHookMeta(ctx: *HookContext, key: []const u8, value: i64) !void {
    var value_buf: [32]u8 = undefined;
    const value_str = try std.fmt.bufPrint(&value_buf, "{d}", .{value});
    try ctx.setMeta(key, value_str);
}

fn emitMessageHookSync(
    allocator: std.mem.Allocator,
    hook_registry: ?*HookRegistry,
    event: HookName,
    channel: []const u8,
    session_key: []const u8,
    target: []const u8,
    message: []const u8,
    reply_to: ?i64,
) void {
    const registry = hook_registry orelse return;
    if (!registry.hasHooks(event)) return;

    var ctx = HookContext.init(allocator);
    defer ctx.deinit();

    ctx.setEventData(.{ .string = message }) catch return;
    ctx.setMeta("channel", channel) catch return;
    ctx.setMeta("session_key", session_key) catch return;
    ctx.setMeta("target", target) catch return;
    setUnsignedHookMeta(&ctx, "message_chars", message.len) catch return;
    if (reply_to) |reply_to_id| {
        setSignedHookMeta(&ctx, "reply_to_message_id", reply_to_id) catch return;
    }

    var executor = HookExecutor.init(allocator, registry);
    executor.executeSyncOnly(event, &ctx);
}

fn sendMessageWithHooks(
    allocator: std.mem.Allocator,
    hook_registry: ?*HookRegistry,
    channel: []const u8,
    session_key: []const u8,
    target: []const u8,
    message: []const u8,
    reply_to: ?i64,
    sender_ctx: *anyopaque,
    send_fn: SendWithReplyFn,
) !void {
    emitMessageHookSync(allocator, hook_registry, .message_sending, channel, session_key, target, message, reply_to);
    try send_fn(sender_ctx, target, message, reply_to);
    emitMessageHookSync(allocator, hook_registry, .message_sent, channel, session_key, target, message, reply_to);
}

fn telegramSendWithReply(sender_ctx: *anyopaque, target: []const u8, message: []const u8, reply_to: ?i64) !void {
    const tg: *telegram.TelegramChannel = @ptrCast(@alignCast(sender_ctx));
    try tg.sendMessageWithReply(target, message, reply_to);
}

// ════════════════════════════════════════════════════════════════════════════
// runTelegramLoop — polling thread function
// ════════════════════════════════════════════════════════════════════════════

/// Thread-entry function for the Telegram polling loop.
/// Mirrors main.zig:793-866 but checks `loop_state.stop_requested` and
/// `daemon.isShutdownRequested()` for graceful shutdown.
pub fn runTelegramLoop(
    allocator: std.mem.Allocator,
    config: *const Config,
    runtime: *ChannelRuntime,
    loop_state: *TelegramLoopState,
) void {
    const telegram_config = config.channels.telegram orelse return;

    // Heap-alloc TelegramChannel for vtable pointer stability
    const tg_ptr = allocator.create(telegram.TelegramChannel) catch return;
    defer allocator.destroy(tg_ptr);
    tg_ptr.* = telegram.TelegramChannel.init(allocator, telegram_config.bot_token, telegram_config.allow_from);
    tg_ptr.proxy = telegram_config.proxy;

    // Set up transcription — key comes from providers.{audio_media.provider}
    const trans = config.audio_media;
    if (config.getProviderKey(trans.provider)) |key| {
        const wt = allocator.create(voice.WhisperTranscriber) catch {
            log.warn("Failed to allocate WhisperTranscriber", .{});
            return;
        };
        wt.* = .{
            .endpoint = voice.resolveTranscriptionEndpoint(trans.provider, trans.base_url),
            .api_key = key,
            .model = trans.model,
            .language = trans.language,
        };
        tg_ptr.transcriber = wt.transcriber();
    }

    // Register bot commands and skip stale messages
    tg_ptr.setMyCommands();
    tg_ptr.dropPendingUpdates();

    var typing = telegram.TypingIndicator.init(tg_ptr);
    var evict_counter: u32 = 0;

    const model = config.default_model orelse "anthropic/claude-sonnet-4";

    // Update activity timestamp at start
    loop_state.last_activity.store(std.time.timestamp(), .release);

    while (!loop_state.stop_requested.load(.acquire) and !daemon.isShutdownRequested()) {
        const messages = tg_ptr.pollUpdates(allocator) catch |err| {
            log.warn("Telegram poll error: {}", .{err});
            loop_state.last_activity.store(std.time.timestamp(), .release);
            std.Thread.sleep(5 * std.time.ns_per_s);
            continue;
        };

        // Update activity after each poll (even if no messages)
        loop_state.last_activity.store(std.time.timestamp(), .release);

        for (messages) |msg| {
            var key_buf: [128]u8 = undefined;
            const session_key = std.fmt.bufPrint(&key_buf, "telegram:{s}", .{msg.sender}) catch msg.sender;

            // Handle /start command
            const trimmed = std.mem.trim(u8, msg.content, " \t\r\n");
            if (std.mem.eql(u8, trimmed, "/start")) {
                var greeting_buf: [512]u8 = undefined;
                const name = msg.first_name orelse msg.id;
                const greeting = std.fmt.bufPrint(&greeting_buf, "Hello, {s}! I'm nullClaw.\n\nModel: {s}\nType /help for available commands.", .{ name, model }) catch "Hello! I'm nullClaw. Type /help for commands.";
                sendMessageWithHooks(
                    allocator,
                    runtime.session_mgr.hook_registry,
                    "telegram",
                    session_key,
                    msg.sender,
                    greeting,
                    msg.message_id,
                    tg_ptr,
                    telegramSendWithReply,
                ) catch |err| log.err("failed to send /start reply: {}", .{err});
                continue;
            }

            // Reply-to logic
            const use_reply_to = msg.is_group or telegram_config.reply_in_private;
            const reply_to_id: ?i64 = if (use_reply_to) msg.message_id else null;

            // Typing indicator
            typing.start(msg.sender);

            const reply = runtime.session_mgr.processMessage("telegram", session_key, msg.content) catch |err| {
                typing.stop();
                log.err("Agent error: {}", .{err});
                const err_msg: []const u8 = switch (err) {
                    error.CurlFailed, error.CurlReadError, error.CurlWaitError => "Network error. Please try again.",
                    error.OutOfMemory => "Out of memory.",
                    else => "An error occurred. Try again or /new for a fresh session.",
                };
                sendMessageWithHooks(
                    allocator,
                    runtime.session_mgr.hook_registry,
                    "telegram",
                    session_key,
                    msg.sender,
                    err_msg,
                    reply_to_id,
                    tg_ptr,
                    telegramSendWithReply,
                ) catch |send_err| log.err("failed to send error reply: {}", .{send_err});
                continue;
            };
            defer allocator.free(reply);

            typing.stop();

            sendMessageWithHooks(
                allocator,
                runtime.session_mgr.hook_registry,
                "telegram",
                session_key,
                msg.sender,
                reply,
                reply_to_id,
                tg_ptr,
                telegramSendWithReply,
            ) catch |err| {
                log.warn("Send error: {}", .{err});
            };
        }

        if (messages.len > 0) {
            for (messages) |msg| {
                msg.deinit(allocator);
            }
            allocator.free(messages);
        }

        // Periodic session eviction
        evict_counter += 1;
        if (evict_counter >= 100) {
            evict_counter = 0;
            _ = runtime.session_mgr.evictIdle(config.agent.session_idle_timeout_secs);
        }

        health.markComponentOk("telegram");
    }
}

// ════════════════════════════════════════════════════════════════════════════
// Tests
// ════════════════════════════════════════════════════════════════════════════

const testing = std.testing;

const ChannelLoopHookRecord = struct {
    event: ?HookName = null,
    channel: [16]u8 = [_]u8{0} ** 16,
    channel_len: usize = 0,
    session_key: [64]u8 = [_]u8{0} ** 64,
    session_key_len: usize = 0,
    target: [32]u8 = [_]u8{0} ** 32,
    target_len: usize = 0,
    message: [64]u8 = [_]u8{0} ** 64,
    message_len: usize = 0,
    reply_to_message_id: [32]u8 = [_]u8{0} ** 32,
    reply_to_message_id_len: usize = 0,
};

var channel_loop_hook_count: usize = 0;
var channel_loop_hook_records: [4]ChannelLoopHookRecord = [_]ChannelLoopHookRecord{.{}} ** 4;

fn resetChannelLoopHookRecords() void {
    channel_loop_hook_count = 0;
    channel_loop_hook_records = [_]ChannelLoopHookRecord{.{}} ** 4;
}

fn copyHookField(dest: []u8, src: []const u8) usize {
    const len = @min(dest.len, src.len);
    @memcpy(dest[0..len], src[0..len]);
    return len;
}

fn recordChannelLoopHook(_: std.mem.Allocator, event: HookName, context: *const HookContext) anyerror!void {
    if (channel_loop_hook_count < channel_loop_hook_records.len) {
        var record = &channel_loop_hook_records[channel_loop_hook_count];
        record.event = event;
        if (context.getMeta("channel")) |channel| {
            record.channel_len = copyHookField(record.channel[0..], channel);
        }
        if (context.getMeta("session_key")) |session_key| {
            record.session_key_len = copyHookField(record.session_key[0..], session_key);
        }
        if (context.getMeta("target")) |target| {
            record.target_len = copyHookField(record.target[0..], target);
        }
        if (context.getMeta("reply_to_message_id")) |reply_to_message_id| {
            record.reply_to_message_id_len = copyHookField(record.reply_to_message_id[0..], reply_to_message_id);
        }
        switch (context.event_data) {
            .string => |message| {
                record.message_len = copyHookField(record.message[0..], message);
            },
            else => {},
        }
    }
    channel_loop_hook_count += 1;
}

fn failingChannelLoopHook(_: std.mem.Allocator, _: HookName, _: *const HookContext) anyerror!void {
    return error.TestHookFailure;
}

const SendRecorder = struct {
    calls: usize = 0,
    last_target: [32]u8 = [_]u8{0} ** 32,
    last_target_len: usize = 0,
    last_message: [64]u8 = [_]u8{0} ** 64,
    last_message_len: usize = 0,
    last_reply_to: ?i64 = null,

    fn send(sender_ctx: *anyopaque, target: []const u8, message: []const u8, reply_to: ?i64) !void {
        const self: *SendRecorder = @ptrCast(@alignCast(sender_ctx));
        self.calls += 1;
        self.last_target_len = copyHookField(self.last_target[0..], target);
        self.last_message_len = copyHookField(self.last_message[0..], message);
        self.last_reply_to = reply_to;
    }
};

test "TelegramLoopState init defaults" {
    const state = TelegramLoopState.init();
    try testing.expect(!state.stop_requested.load(.acquire));
    try testing.expect(state.thread == null);
    try testing.expect(state.last_activity.load(.acquire) > 0);
}

test "TelegramLoopState stop_requested toggle" {
    var state = TelegramLoopState.init();
    try testing.expect(!state.stop_requested.load(.acquire));
    state.stop_requested.store(true, .release);
    try testing.expect(state.stop_requested.load(.acquire));
}

test "TelegramLoopState last_activity update" {
    var state = TelegramLoopState.init();
    const before = state.last_activity.load(.acquire);
    std.Thread.sleep(10 * std.time.ns_per_ms);
    state.last_activity.store(std.time.timestamp(), .release);
    const after = state.last_activity.load(.acquire);
    try testing.expect(after >= before);
}

test "sendMessageWithHooks emits message_sending and message_sent hooks" {
    var hook_registry = HookRegistry.init(testing.allocator);
    defer hook_registry.deinit();

    try hook_registry.register(hooks.Hook.init(.message_sending, recordChannelLoopHook));
    try hook_registry.register(hooks.Hook.init(.message_sent, recordChannelLoopHook));
    resetChannelLoopHookRecords();

    var sender = SendRecorder{};
    try sendMessageWithHooks(
        testing.allocator,
        &hook_registry,
        "telegram",
        "telegram:hook-user",
        "hook-user",
        "outbound hello",
        42,
        &sender,
        SendRecorder.send,
    );

    try testing.expectEqual(@as(usize, 1), sender.calls);
    try testing.expectEqualStrings("hook-user", sender.last_target[0..sender.last_target_len]);
    try testing.expectEqualStrings("outbound hello", sender.last_message[0..sender.last_message_len]);
    try testing.expectEqual(@as(?i64, 42), sender.last_reply_to);
    try testing.expectEqual(@as(usize, 2), channel_loop_hook_count);
    try testing.expectEqual(HookName.message_sending, channel_loop_hook_records[0].event.?);
    try testing.expectEqual(HookName.message_sent, channel_loop_hook_records[1].event.?);
    try testing.expectEqualStrings("telegram", channel_loop_hook_records[0].channel[0..channel_loop_hook_records[0].channel_len]);
    try testing.expectEqualStrings("telegram:hook-user", channel_loop_hook_records[0].session_key[0..channel_loop_hook_records[0].session_key_len]);
    try testing.expectEqualStrings("hook-user", channel_loop_hook_records[0].target[0..channel_loop_hook_records[0].target_len]);
    try testing.expectEqualStrings("outbound hello", channel_loop_hook_records[0].message[0..channel_loop_hook_records[0].message_len]);
    try testing.expectEqualStrings("42", channel_loop_hook_records[0].reply_to_message_id[0..channel_loop_hook_records[0].reply_to_message_id_len]);
}

test "sendMessageWithHooks ignores failing message hook and still sends reply" {
    var hook_registry = HookRegistry.init(testing.allocator);
    defer hook_registry.deinit();

    try hook_registry.register(hooks.Hook.init(.message_sending, failingChannelLoopHook));
    try hook_registry.register(hooks.Hook.init(.message_sent, recordChannelLoopHook));
    resetChannelLoopHookRecords();

    var sender = SendRecorder{};
    try sendMessageWithHooks(
        testing.allocator,
        &hook_registry,
        "telegram",
        "telegram:hook-user",
        "hook-user",
        "still sends",
        null,
        &sender,
        SendRecorder.send,
    );

    try testing.expectEqual(@as(usize, 1), sender.calls);
    try testing.expectEqualStrings("still sends", sender.last_message[0..sender.last_message_len]);
    try testing.expectEqual(@as(usize, 1), channel_loop_hook_count);
    try testing.expectEqual(HookName.message_sent, channel_loop_hook_records[0].event.?);
    try testing.expectEqualStrings("telegram:hook-user", channel_loop_hook_records[0].session_key[0..channel_loop_hook_records[0].session_key_len]);
    try testing.expectEqualStrings("still sends", channel_loop_hook_records[0].message[0..channel_loop_hook_records[0].message_len]);
}

test "ProviderHolder tagged union fields" {
    // Compile-time check that ProviderHolder has expected variants
    try testing.expect(@hasField(ProviderHolder, "openrouter"));
    try testing.expect(@hasField(ProviderHolder, "anthropic"));
    try testing.expect(@hasField(ProviderHolder, "openai"));
    try testing.expect(@hasField(ProviderHolder, "gemini"));
    try testing.expect(@hasField(ProviderHolder, "ollama"));
    try testing.expect(@hasField(ProviderHolder, "compatible"));
    try testing.expect(@hasField(ProviderHolder, "openai_codex"));
}
