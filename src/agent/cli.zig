//! CLI entry point — single-message, TUI, and interactive REPL modes.
//!
//! Extracted from agent/root.zig. Contains `run()` (the main entry point
//! for `nullclaw agent`), the streaming stdout callback, and TUI mode.

const std = @import("std");
const log = std.log.scoped(.agent);
const Config = @import("../config.zig").Config;
const providers = @import("../providers/root.zig");
const Provider = providers.Provider;
const tools_mod = @import("../tools/root.zig");
const Tool = tools_mod.Tool;
const memory_mod = @import("../memory/root.zig");
const Memory = memory_mod.Memory;
const observability = @import("../observability.zig");
const Observer = observability.Observer;
const ObserverEvent = observability.ObserverEvent;
const cli_mod = @import("../channels/cli.zig");
const security = @import("../security/policy.zig");
const agent_messaging = @import("messaging.zig");
const session_mod = @import("../session.zig");
const agent_registry_mod = @import("registry.zig");

const Agent = @import("root.zig").Agent;
const live_agent_id = "default";
const local_channel_type = "local";

const LocalSessionMode = enum {
    single_message,
    repl,
    tui,
};

/// Streaming callback that writes chunks directly to stdout.
fn cliStreamCallback(_: *anyopaque, chunk: providers.StreamChunk) void {
    if (chunk.delta.len == 0) return;
    var buf: [4096]u8 = undefined;
    var bw = std.fs.File.stdout().writer(&buf);
    const wr = &bw.interface;
    wr.print("{s}", .{chunk.delta}) catch {};
    wr.flush() catch {};
}

fn initLiveMessenger(allocator: std.mem.Allocator, agent_id: []const u8) !agent_messaging.AgentMessenger {
    var messenger = try agent_messaging.AgentMessenger.init(allocator);
    errdefer messenger.deinit();
    try messenger.ensureRegistered(agent_id);
    return messenger;
}

fn createLocalSessionKey(
    allocator: std.mem.Allocator,
    mode: LocalSessionMode,
    session_label: ?[]const u8,
) ![]u8 {
    if (session_label) |label| {
        return std.fmt.allocPrint(allocator, "local:{s}", .{label});
    }

    const ts: u64 = @intCast(@max(0, std.time.nanoTimestamp()));
    const random_suffix = std.crypto.random.int(u64);
    const mode_tag = switch (mode) {
        .single_message => "message",
        .repl => "repl",
        .tui => "tui",
    };
    return std.fmt.allocPrint(allocator, "local:{s}:{x}-{x}", .{ mode_tag, ts, random_suffix });
}

fn formatFrontendSessionTree(
    allocator: std.mem.Allocator,
    state: session_mod.FrontendSessionState,
) ![]u8 {
    if (state.agent_session_id) |sid| {
        if (state.parent_agent_session_id) |psid| {
            return std.fmt.allocPrint(allocator, "Session Tree:\n├── Current: {s}\n└── Parent: {s}\n", .{ sid, psid });
        }
        return std.fmt.allocPrint(allocator, "Session Tree:\n├── Current: {s}\n└── (root session)\n", .{sid});
    }
    return allocator.dupe(u8, "No active session\n");
}

fn buildTuiSessionBanner(
    allocator: std.mem.Allocator,
    intro: []const u8,
    model_name: []const u8,
    tools_len: usize,
    state: *const session_mod.FrontendSessionState,
) ![]u8 {
    const branch_id = state.agent_session_id orelse "(uninitialized)";
    return std.fmt.allocPrint(allocator,
        \\{s}
        \\
        \\Session: {s}
        \\Branch: {s}
        \\Model: {s}
        \\Tools loaded: {d}
        \\
        \\Type your message and press Enter to send.
        \\Press Ctrl+C to exit.
        \\
        \\Commands:
        \\  /new - Reset the current session
        \\  /clear - Clear visible chat only
        \\  /context - Show prompt context facts for this session
        \\  /theme - Toggle dark/light theme
        \\  /tree - Display session tree
        \\  /fork - Create a new session branch
        \\  /help - Show this help
    , .{ intro, state.session_key, branch_id, model_name, tools_len });
}

fn forkLocalSession(
    allocator: std.mem.Allocator,
    session_mgr: *session_mod.SessionManager,
    session_key: []const u8,
) !session_mod.FrontendSessionState {
    const session = try session_mgr.getOrCreate(local_channel_type, session_key);

    session.mutex.lock();
    defer session.mutex.unlock();

    try session.agent.ensureSessionId();

    const forked_agent = try session.agent.fork();
    errdefer {
        forked_agent.deinit();
        allocator.destroy(forked_agent);
    }

    session.agent.deinit();
    session.agent = forked_agent.*;
    allocator.destroy(forked_agent);
    session.last_active = std.time.timestamp();

    const info = session.agent.getSessionInfo();
    var state = session_mod.FrontendSessionState{
        .session_key = try allocator.dupe(u8, session.session_key),
        .turn_count = session.turn_count,
    };
    errdefer state.deinit(allocator);

    if (info.session_id) |sid| {
        state.agent_session_id = try allocator.dupe(u8, sid);
    }
    if (info.parent_session_id) |sid| {
        state.parent_agent_session_id = try allocator.dupe(u8, sid);
    }

    return state;
}

/// Run the agent in single-message or interactive REPL mode.
/// This is the main entry point called by `nullclaw agent`.
pub fn run(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    var cfg = Config.load(allocator) catch {
        log.err("No config found. Run `nullclaw onboard` first.", .{});
        return;
    };
    defer cfg.deinit();

    var out_buf: [4096]u8 = undefined;
    var bw = std.fs.File.stdout().writer(&out_buf);
    const w = &bw.interface;

    // Parse agent-specific flags
    var message_arg: ?[]const u8 = null;
    var session_id: ?[]const u8 = null;
    var tui_mode = false;
    {
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const arg: []const u8 = args[i];
            if ((std.mem.eql(u8, arg, "-m") or std.mem.eql(u8, arg, "--message")) and i + 1 < args.len) {
                i += 1;
                message_arg = args[i];
            } else if ((std.mem.eql(u8, arg, "-s") or std.mem.eql(u8, arg, "--session")) and i + 1 < args.len) {
                i += 1;
                session_id = args[i];
            } else if (std.mem.eql(u8, arg, "--tui")) {
                tui_mode = true;
            }
        }
    }
    if (tui_mode) {
        return runTuiMode(allocator, session_id);
    }

    // Create a noop observer
    var noop = observability.NoopObserver{};
    const obs = noop.observer();

    // Record agent start
    const start_event = ObserverEvent{ .agent_start = .{
        .provider = cfg.default_provider,
        .model = cfg.default_model orelse "(default)",
    } };
    obs.recordEvent(&start_event);

    // Initialize MCP tools from config
    const mcp_mod = @import("../mcp.zig");
    const mcp_tools: ?[]const tools_mod.Tool = if (cfg.mcp_servers.len > 0)
        mcp_mod.initMcpTools(allocator, cfg.mcp_servers) catch |err| blk: {
            log.warn("MCP: init failed: {}", .{err});
            break :blk null;
        }
    else
        null;

    // Build security policy from config
    var tracker = security.RateTracker.init(allocator, cfg.autonomy.max_actions_per_hour);
    defer tracker.deinit();

    var policy = security.SecurityPolicy{
        .autonomy = cfg.autonomy.level,
        .workspace_dir = cfg.workspace_dir,
        .workspace_only = cfg.autonomy.workspace_only,
        .allowed_commands = if (cfg.autonomy.allowed_commands.len > 0) cfg.autonomy.allowed_commands else &security.default_allowed_commands,
        .max_actions_per_hour = cfg.autonomy.max_actions_per_hour,
        .require_approval_for_medium_risk = cfg.autonomy.require_approval_for_medium_risk,
        .block_high_risk_commands = cfg.autonomy.block_high_risk_commands,
        .tracker = &tracker,
    };

    // Resolve API key: config providers first, then env vars (ANTHROPIC_API_KEY, etc.)
    const resolved_api_key = providers.resolveApiKeyFromConfig(
        allocator,
        cfg.default_provider,
        cfg.providers,
    ) catch null;
    defer if (resolved_api_key) |k| allocator.free(k);

    var agent_messenger = try initLiveMessenger(allocator, live_agent_id);
    defer agent_messenger.deinit();

    // Create memory (optional — don't fail if it can't init)
    var mem_opt: ?Memory = null;
    defer if (mem_opt) |*m| m.destroy(allocator);
    const db_path = try std.fs.path.joinZ(allocator, &.{ cfg.workspace_dir, "memory.db" });
    defer allocator.free(db_path);
    if (memory_mod.createMemory(allocator, cfg.memory.backend, db_path)) |mem| {
        mem_opt = mem;
    } else |_| {}

    // Create tools (with agents config for delegate depth enforcement)
    const tools = try tools_mod.allTools(allocator, cfg.workspace_dir, .{
        .http_enabled = cfg.http_request.enabled,
        .browser_enabled = cfg.browser.enabled,
        .tailscale_enabled = true,
        .location_enabled = true,
        .mcp_tools = mcp_tools,
        .agents = cfg.agents,
        .fallback_api_key = resolved_api_key,
        .tools_config = cfg.tools,
        .allowed_paths = cfg.autonomy.allowed_paths,
        .policy = &policy,
        .agent_messenger = &agent_messenger,
        .agent_id = live_agent_id,
        .memory = mem_opt,
    });
    defer tools_mod.freeTools(allocator, tools);

    // Create provider via centralized ProviderHolder (concrete struct lives on the stack)
    var holder = providers.ProviderHolder.fromConfig(allocator, cfg.default_provider, resolved_api_key);
    const provider_i: Provider = holder.provider();

    const supports_streaming = provider_i.supportsStreaming();

    const agent_reg = try allocator.create(agent_registry_mod.AgentRegistry);
    agent_reg.* = try agent_registry_mod.AgentRegistry.fromConfig(allocator, cfg.multi_agent, &holder);
    defer {
        agent_reg.deinit();
        allocator.destroy(agent_reg);
    }

    var session_mgr = session_mod.SessionManager.init(allocator, &cfg, agent_reg, tools, mem_opt, obs);
    session_mgr.policy = &policy;
    session_mgr.agent_messenger = &agent_messenger;
    defer session_mgr.deinit();

    // Single message mode: nullclaw agent -m "hello"
    if (message_arg) |message| {
        const local_session_key = try createLocalSessionKey(allocator, .single_message, session_id);
        defer allocator.free(local_session_key);

        try w.print("Sending to {s}...\n", .{cfg.default_provider});
        if (session_id) |sid| {
            try w.print("Session: {s}\n", .{sid});
        }
        try w.flush();

        var stream_ctx: u8 = 0;
        const frontend_opts: session_mod.FrontendTurnOptions = if (supports_streaming)
            .{
                .stream_callback = cliStreamCallback,
                .stream_ctx = @ptrCast(&stream_ctx),
            }
        else
            .{};

        const response = try session_mgr.processFrontendTurn(local_channel_type, local_session_key, message, frontend_opts);
        defer allocator.free(response);

        // Check response content to handle both streaming and blocking modes
        // Agent may use blocking mode even when streaming is supported (e.g., when tools are available)
        if (response.len > 0) {
            // Blocking mode: response contains full text
            try w.print("{s}\n", .{response});
        } else if (supports_streaming) {
            // Streaming mode: content already printed via callback, just add newline
            try w.print("\n", .{});
        }
        try w.flush();
        return;
    }

    // Interactive REPL mode
    try w.print("nullclaw Agent -- Interactive Mode\n", .{});
    try w.print("Provider: {s} | Model: {s}\n", .{
        cfg.default_provider,
        cfg.default_model orelse "(default)",
    });
    if (session_id) |sid| {
        try w.print("Session: {s}\n", .{sid});
    }
    if (supports_streaming) {
        try w.print("Streaming: enabled\n", .{});
    }
    try w.print("Type your message (Ctrl+D or 'exit' to quit):\n\n", .{});
    try w.flush();

    // Load command history
    const history_path = cli_mod.defaultHistoryPath(allocator) catch null;
    defer if (history_path) |hp| allocator.free(hp);

    var repl_history: std.ArrayListUnmanaged([]const u8) = .empty;
    defer {
        // Save history on exit
        if (history_path) |hp| {
            cli_mod.saveHistory(repl_history.items, hp) catch {};
        }
        for (repl_history.items) |entry| allocator.free(entry);
        repl_history.deinit(allocator);
    }

    // Seed history from file
    if (history_path) |hp| {
        const loaded = cli_mod.loadHistory(allocator, hp) catch null;
        if (loaded) |entries| {
            defer allocator.free(entries);
            for (entries) |entry| {
                repl_history.append(allocator, entry) catch {
                    allocator.free(entry);
                };
            }
        }
    }

    if (repl_history.items.len > 0) {
        try w.print("[History: {d} entries loaded]\n", .{repl_history.items.len});
        try w.flush();
    }

    const local_session_key = try createLocalSessionKey(allocator, .repl, session_id);
    defer allocator.free(local_session_key);

    var init_state = try session_mgr.getFrontendSessionState(local_channel_type, local_session_key);
    defer init_state.deinit(allocator);
    if (init_state.agent_session_id) |sid| {
        try w.print("[Session: {s}]\n", .{sid});
    }

    var stream_ctx: u8 = 0;
    const frontend_opts: session_mod.FrontendTurnOptions = if (supports_streaming)
        .{
            .stream_callback = cliStreamCallback,
            .stream_ctx = @ptrCast(&stream_ctx),
        }
    else
        .{};

    const stdin = std.fs.File.stdin();
    var line_buf: [4096]u8 = undefined;

    while (true) {
        try w.print("> ", .{});
        try w.flush();

        // Read a line from stdin byte-by-byte
        var pos: usize = 0;
        while (pos < line_buf.len) {
            const n = stdin.read(line_buf[pos .. pos + 1]) catch return;
            if (n == 0) return; // EOF (Ctrl+D)
            if (line_buf[pos] == '\n') break;
            pos += 1;
        }
        const line = line_buf[0..pos];

        if (line.len == 0) continue;
        if (cli_mod.CliChannel.isQuitCommand(line)) return;

        // Handle /tree command - display session tree
        if (std.mem.startsWith(u8, line, "/tree")) {
            var state = session_mgr.getFrontendSessionState(local_channel_type, local_session_key) catch {
                try w.print("Error: Failed to load session state\n", .{});
                try w.flush();
                continue;
            };
            defer state.deinit(allocator);

            const tree_str = formatFrontendSessionTree(allocator, state) catch {
                try w.print("Error: Failed to format session tree\n", .{});
                try w.flush();
                continue;
            };
            defer allocator.free(tree_str);
            try w.print("\n{s}\n\n", .{tree_str});
            try w.flush();
            continue;
        }

        // Handle /fork command - create a new branch
        if (std.mem.startsWith(u8, line, "/fork")) {
            try w.print("\nForking session...\n", .{});
            try w.flush();

            // Keep the existing local branch affordance until the durable
            // session-level fork helper lands in a follow-up task.
            var forked_state = forkLocalSession(allocator, &session_mgr, local_session_key) catch |err| {
                try w.print("Error: Failed to fork session: {}\n", .{err});
                try w.flush();
                continue;
            };
            defer forked_state.deinit(allocator);

            if (forked_state.agent_session_id) |sid| {
                try w.print("Created new branch: {s}\n", .{sid});
            }
            if (forked_state.parent_agent_session_id) |psid| {
                try w.print("Parent session: {s}\n", .{psid});
            }
            try w.print("\n", .{});
            try w.flush();
            continue;
        }

        // Handle /plan command - display or create plan file
        if (std.mem.startsWith(u8, line, "/plan")) {
            // Default plan file path
            const plan_path = "PLAN.md";

            // Check if plan exists
            const plan_file = std.fs.openFileAbsolute(
                try std.fs.path.join(allocator, &.{ cfg.workspace_dir, plan_path }),
                .{},
            ) catch |err| {
                if (err == error.FileNotFound) {
                    try w.print("\nNo plan file found at: {s}\n", .{plan_path});
                    try w.print("To create a plan, use the plan_write tool:\n", .{});
                    try w.print("  path: \"{s}\"\n", .{plan_path});
                    try w.print("  title: \"Your Plan Title\"\n", .{});
                    try w.print("  steps: [\"Step 1\", \"Step 2\", ...]\n", .{});
                    try w.print("  status: \"draft\" | \"in-progress\" | \"complete\"\n\n", .{});
                } else {
                    try w.print("Error: Failed to open plan file: {}\n", .{err});
                }
                try w.flush();
                continue;
            };
            defer plan_file.close();

            // Read and display plan content
            const plan_content = plan_file.readToEndAlloc(allocator, 1024 * 1024) catch |err| {
                try w.print("Error: Failed to read plan file: {}\n", .{err});
                try w.flush();
                continue;
            };
            defer allocator.free(plan_content);

            try w.print("\n{s}\n\n", .{plan_content});
            try w.flush();
            continue;
        }

        // Append to history
        repl_history.append(allocator, allocator.dupe(u8, line) catch continue) catch {};

        const response = session_mgr.processFrontendTurn(local_channel_type, local_session_key, line, frontend_opts) catch |err| {
            try w.print("Error: {}\n", .{err});
            try w.flush();
            continue;
        };
        defer allocator.free(response);

        // Check response content to handle both streaming and blocking modes
        // Agent may use blocking mode even when streaming is supported (e.g., when tools are available)
        if (response.len > 0) {
            // Blocking mode: response contains full text
            try w.print("\n{s}\n\n", .{response});
        } else if (supports_streaming) {
            // Streaming mode: content already printed via callback, just add newlines
            try w.print("\n\n", .{});
        }
        try w.flush();
    }
}

// ═══════════════════════════════════════════════════════════════════════════
// TUI Mode Implementation
// ═══════════════════════════════════════════════════════════════════════════

const tui_mod = @import("../tui/root.zig");
const tui_input = @import("../tui/input.zig");
const tui_screen = @import("../tui/screen.zig");
const tui_theme = @import("../tui/theme.zig");

/// TUI Stream Context - holds state for streaming responses
const TuiStreamContext = struct {
    app: *tui_mod.App,
    allocator: std.mem.Allocator,
    message_buffer: std.ArrayList(u8),
    streaming_started: bool = false,

    fn init(app: *tui_mod.App, allocator: std.mem.Allocator) TuiStreamContext {
        return .{
            .app = app,
            .allocator = allocator,
            .message_buffer = .{},
            .streaming_started = false,
        };
    }

    fn deinit(self: *TuiStreamContext) void {
        self.message_buffer.deinit(self.allocator);
    }
};

/// TUI streaming callback - updates ChatView with streaming tokens
fn tuiStreamCallback(ctx: *anyopaque, chunk: providers.StreamChunk) void {
    const context = @as(*TuiStreamContext, @ptrCast(@alignCast(ctx)));
    if (chunk.delta.len == 0 and !chunk.is_final) return;

    // Start streaming on first non-empty chunk
    if (!context.streaming_started and chunk.delta.len > 0) {
        context.app.chat_view.startStreaming(.assistant) catch return;
        context.streaming_started = true;
    }

    // Append tokens to chat view
    if (chunk.delta.len > 0) {
        context.app.chat_view.appendToken(chunk.delta) catch return;
        // Accumulate message
        context.message_buffer.appendSlice(context.allocator, chunk.delta) catch return;
    }

    // Update app token count using actual token count from chunk
    context.app.updateTokens(context.app.token_count + chunk.token_count);
    context.app.setStreaming(true);

    // Finalize streaming when is_final flag is set
    if (chunk.is_final) {
        context.app.chat_view.finalizeStreaming() catch {};
        context.streaming_started = false;
    }

    // Render current state
    context.app.render();
}

/// Run the agent in full TUI mode
pub fn runTuiMode(allocator: std.mem.Allocator, session_id: ?[]const u8) !void {
    var out_buf: [4096]u8 = undefined;
    var bw = std.fs.File.stdout().writer(&out_buf);
    const w = &bw.interface;

    // Check config exists
    var cfg = Config.load(allocator) catch {
        try w.print("Error: No config found. Run `nullclaw onboard` first.\n", .{});
        return;
    };
    defer cfg.deinit();

    const resolved_api_key = providers.resolveApiKeyFromConfig(
        allocator,
        cfg.default_provider,
        cfg.providers,
    ) catch null;
    defer if (resolved_api_key) |k| allocator.free(k);

    // Create provider via centralized ProviderHolder (concrete struct lives on the stack)
    var provider_holder = providers.ProviderHolder.fromConfig(allocator, cfg.default_provider, resolved_api_key);
    const provider_i: providers.Provider = provider_holder.provider();

    // Build security policy from config
    var tracker = security.RateTracker.init(allocator, cfg.autonomy.max_actions_per_hour);
    defer tracker.deinit();

    var policy = security.SecurityPolicy{
        .autonomy = cfg.autonomy.level,
        .workspace_dir = cfg.workspace_dir,
        .workspace_only = cfg.autonomy.workspace_only,
        .allowed_commands = if (cfg.autonomy.allowed_commands.len > 0) cfg.autonomy.allowed_commands else &security.default_allowed_commands,
        .max_actions_per_hour = cfg.autonomy.max_actions_per_hour,
        .require_approval_for_medium_risk = cfg.autonomy.require_approval_for_medium_risk,
        .block_high_risk_commands = cfg.autonomy.block_high_risk_commands,
        .tracker = &tracker,
    };

    // Initialize MCP tools from config
    const mcp_mod = @import("../mcp.zig");
    const mcp_tools = if (cfg.mcp_servers.len > 0)
        mcp_mod.initMcpTools(allocator, cfg.mcp_servers) catch |err| blk: {
            log.warn("MCP: init failed: {}", .{err});
            break :blk null;
        }
    else
        null;

    var agent_messenger = try initLiveMessenger(allocator, live_agent_id);
    defer agent_messenger.deinit();

    var mem_opt: ?Memory = null;
    defer if (mem_opt) |*m| m.destroy(allocator);
    const db_path = try std.fs.path.joinZ(allocator, &.{ cfg.workspace_dir, "memory.db" });
    defer allocator.free(db_path);
    if (memory_mod.createMemory(allocator, cfg.memory.backend, db_path)) |mem| {
        mem_opt = mem;
    } else |_| {}

    // Create tools (with agents config for delegate depth enforcement)
    const tools = try tools_mod.allTools(allocator, cfg.workspace_dir, .{
        .http_enabled = cfg.http_request.enabled,
        .browser_enabled = cfg.browser.enabled,
        .tailscale_enabled = true,
        .location_enabled = true,
        .mcp_tools = mcp_tools,
        .agents = cfg.agents,
        .fallback_api_key = resolved_api_key,
        .tools_config = cfg.tools,
        .allowed_paths = cfg.autonomy.allowed_paths,
        .policy = &policy,
        .agent_messenger = &agent_messenger,
        .agent_id = live_agent_id,
        .memory = mem_opt,
    });
    defer tools_mod.freeTools(allocator, tools);

    // Create observer
    var noop = observability.NoopObserver{};
    const obs = noop.observer();

    // Check if provider supports streaming
    const supports_streaming = provider_i.supportsStreaming();

    const agent_reg = try allocator.create(agent_registry_mod.AgentRegistry);
    agent_reg.* = try agent_registry_mod.AgentRegistry.fromConfig(allocator, cfg.multi_agent, &provider_holder);
    defer {
        agent_reg.deinit();
        allocator.destroy(agent_reg);
    }

    var session_mgr = session_mod.SessionManager.init(allocator, &cfg, agent_reg, tools, mem_opt, obs);
    session_mgr.policy = &policy;
    session_mgr.agent_messenger = &agent_messenger;
    defer session_mgr.deinit();

    // Initialize terminal for TUI mode
    try tui_mod.initTty();
    defer tui_mod.deinitTty();

    // Create TUI App
    var app = try tui_mod.App.init(allocator);
    defer app.deinit();

    // Setup TUI stream context
    var tui_stream_ctx = TuiStreamContext.init(&app, allocator);
    defer tui_stream_ctx.deinit();

    const frontend_opts: session_mod.FrontendTurnOptions = if (supports_streaming)
        .{
            .stream_callback = tuiStreamCallback,
            .stream_ctx = @ptrCast(&tui_stream_ctx),
        }
    else
        .{};

    const local_session_key = try createLocalSessionKey(allocator, .tui, session_id);
    defer allocator.free(local_session_key);

    var init_state = try session_mgr.getFrontendSessionState(local_channel_type, local_session_key);
    defer init_state.deinit(allocator);

    const welcome_msg = try buildTuiSessionBanner(
        allocator,
        "Welcome to NullClaw TUI Mode!",
        cfg.default_model orelse "(default)",
        tools.len,
        &init_state,
    );
    defer allocator.free(welcome_msg);
    try app.chat_view.addMessage(.assistant, welcome_msg);

    // Initial render
    app.render();

    // Main TUI event loop
    while (app.running) {
        // Read key input (blocking)
        const key = tui_input.readKey() catch |err| {
            // Handle read errors gracefully
            if (err == error.Closed) {
                break;
            }
            continue;
        };

        // Handle key input - use App.handleKey for UI features
        try app.handleKey(key);

        // Handle message submission separately (after handleKey processes Enter)
        // Check if Enter was pressed (special.enter)
        const is_enter = switch (key) {
            .special => |sp| sp == .enter,
            else => false,
        };
        if (is_enter) {
            const text = app.editor.getText();
            if (text.len > 0) {
                // Handle slash commands
                if (std.mem.startsWith(u8, text, "/")) {
                    try handleTuiSlashCommand(
                        &app,
                        &session_mgr,
                        allocator,
                        local_session_key,
                        cfg.default_model orelse "(default)",
                        tools.len,
                        text,
                    );
                } else {
                    // Add user message to chat
                    try app.chat_view.addMessage(.user, text);
                    app.render();

                    // Process with Agent
                    app.setStreaming(true);
                    app.updateTool("processing");

                    const response = session_mgr.processFrontendTurn(local_channel_type, local_session_key, text, frontend_opts) catch |err| {
                        try addTuiAssistantFormattedMessage(&app, allocator, "Error: {}", .{err});
                        app.setStreaming(false);
                        app.updateTool(null);
                        continue;
                    };
                    defer allocator.free(response);

                    app.setStreaming(false);
                    app.updateTool(null);

                    // Check response content to handle both streaming and blocking modes
                    // Agent may use blocking mode even when streaming is supported (e.g., when tools are available)
                    if (response.len > 0) {
                        // Blocking mode: response contains full text
                        try app.chat_view.addMessage(.assistant, response);
                    }
                    // If response is empty and streaming is supported, content was already added via tuiStreamCallback
                }
                app.editor.clear();
            }
        }

        // Handle Ctrl+C for exit (also handled in app.handleKey)
        const is_ctrl_c = switch (key) {
            .ctrl => |c| c == 'c',
            else => false,
        };
        if (is_ctrl_c) {
            app.running = false;
        }

        // Re-render after each input
        app.render();
    }

    // Show exit message
    tui_screen.clearScreen();
    try w.print("\nGoodbye! Thanks for using NullClaw TUI.\n\n", .{});
}

/// Handle slash commands in TUI mode
fn handleTuiSlashCommand(
    app: *tui_mod.App,
    session_mgr: *session_mod.SessionManager,
    allocator: std.mem.Allocator,
    session_key: []const u8,
    model_name: []const u8,
    tools_len: usize,
    command: []const u8,
) !void {
    if (std.mem.eql(u8, command, "/clear")) {
        app.chat_view.clear();
    } else if (std.mem.eql(u8, command, "/theme")) {
        try toggleTuiThemeCommand(&app.chat_view, &app.needs_full_redraw);
    } else if (std.mem.eql(u8, command, "/new")) {
        const response = session_mgr.processFrontendTurn(local_channel_type, session_key, command, .{}) catch |err| {
            try addTuiAssistantFormattedMessage(app, allocator, "Error: Failed to reset session: {}", .{err});
            return;
        };
        defer allocator.free(response);

        var state = session_mgr.getFrontendSessionState(local_channel_type, session_key) catch |err| {
            try addTuiAssistantFormattedMessage(app, allocator, "Error: Failed to refresh session state: {}", .{err});
            return;
        };
        defer state.deinit(allocator);

        app.chat_view.clear();
        const banner = try buildTuiSessionBanner(allocator, response, model_name, tools_len, &state);
        defer allocator.free(banner);
        try app.chat_view.addMessage(.assistant, banner);
    } else if (std.mem.eql(u8, command, "/help")) {
        try app.chat_view.addMessage(.assistant,
            \\Available commands:
            \\  /new - Reset the current session
            \\  /clear - Clear visible chat only
            \\  /context - Show prompt context facts for this session
            \\  /theme - Toggle dark/light theme
            \\  /help - Show this help
            \\  /tree - Display session tree
            \\  /fork - Create a new session branch
        );
    } else if (std.mem.eql(u8, command, "/context") or std.mem.eql(u8, command, "/context json")) {
        const response = session_mgr.processFrontendTurn(local_channel_type, session_key, command, .{}) catch |err| {
            try addTuiAssistantFormattedMessage(app, allocator, "Error: Failed to inspect context: {}", .{err});
            return;
        };
        defer allocator.free(response);

        try app.chat_view.addMessage(.assistant, response);
    } else if (std.mem.startsWith(u8, command, "/tree")) {
        // Display session tree
        var state = session_mgr.getFrontendSessionState(local_channel_type, session_key) catch {
            try app.chat_view.addMessage(.assistant, "Error: Failed to initialize session");
            return;
        };
        defer state.deinit(allocator);

        const tree_str = formatFrontendSessionTree(allocator, state) catch {
            try app.chat_view.addMessage(.assistant, "Error: Failed to format session tree");
            return;
        };
        defer allocator.free(tree_str);

        try app.chat_view.addMessage(.assistant, tree_str);
    } else if (std.mem.startsWith(u8, command, "/fork")) {
        // Fork session
        var forked_state = forkLocalSession(allocator, session_mgr, session_key) catch |err| {
            try addTuiAssistantFormattedMessage(app, allocator, "Error: Failed to fork session: {}", .{err});
            return;
        };
        defer forked_state.deinit(allocator);

        if (forked_state.agent_session_id) |sid| {
            try addTuiAssistantFormattedMessage(app, allocator, "Created new branch: {s}", .{sid});
        } else {
            try app.chat_view.addMessage(.assistant, "Created new session branch");
        }
    } else {
        try app.chat_view.addMessage(.assistant, "Unknown command. Type /help for available commands.");
    }
}

fn addTuiAssistantFormattedMessage(
    app: *tui_mod.App,
    allocator: std.mem.Allocator,
    comptime fmt: []const u8,
    args: anytype,
) !void {
    const msg = try std.fmt.allocPrint(allocator, fmt, args);
    defer allocator.free(msg);
    try app.chat_view.addMessage(.assistant, msg);
}

fn toggleTuiThemeCommand(
    chat_view: *tui_mod.components.ChatView,
    needs_full_redraw: *bool,
) !void {
    const theme_name = tui_theme.toggleTheme();
    needs_full_redraw.* = true;
    const confirmation = if (std.mem.eql(u8, theme_name, "light"))
        "Switched to light theme."
    else
        "Switched to dark theme.";
    try chat_view.addMessage(.assistant, confirmation);
}

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

test "cliStreamCallback handles empty delta" {
    const chunk = providers.StreamChunk.finalChunk();
    cliStreamCallback(undefined, chunk);
}

test "cliStreamCallback text delta chunk" {
    const chunk = providers.StreamChunk.textDelta("hello");
    try std.testing.expectEqualStrings("hello", chunk.delta);
    try std.testing.expect(!chunk.is_final);
    try std.testing.expectEqual(@as(u32, 2), chunk.token_count);
}

test "createLocalSessionKey prefixes explicit label" {
    const key = try createLocalSessionKey(std.testing.allocator, .repl, "sticky");
    defer std.testing.allocator.free(key);

    try std.testing.expectEqualStrings("local:sticky", key);
}

test "createLocalSessionKey generates repl-scoped fallback key" {
    const key = try createLocalSessionKey(std.testing.allocator, .repl, null);
    defer std.testing.allocator.free(key);

    try std.testing.expect(std.mem.startsWith(u8, key, "local:repl:"));
}

test "createLocalSessionKey generates tui-scoped fallback key" {
    const key = try createLocalSessionKey(std.testing.allocator, .tui, null);
    defer std.testing.allocator.free(key);

    try std.testing.expect(std.mem.startsWith(u8, key, "local:tui:"));
}

test "formatFrontendSessionTree renders parent lineage" {
    const allocator = std.testing.allocator;
    var state = session_mod.FrontendSessionState{
        .session_key = try allocator.dupe(u8, "local:demo"),
        .agent_session_id = try allocator.dupe(u8, "child"),
        .parent_agent_session_id = try allocator.dupe(u8, "parent"),
        .turn_count = 2,
    };
    defer state.deinit(allocator);

    const tree = try formatFrontendSessionTree(allocator, state);
    defer allocator.free(tree);

    try std.testing.expectEqualStrings("Session Tree:\n├── Current: child\n└── Parent: parent\n", tree);
}

test "buildTuiSessionBanner includes durable session key and branch" {
    const allocator = std.testing.allocator;
    var state = session_mod.FrontendSessionState{
        .session_key = try allocator.dupe(u8, "local:demo"),
        .agent_session_id = try allocator.dupe(u8, "branch-a"),
        .turn_count = 0,
    };
    defer state.deinit(allocator);

    const banner = try buildTuiSessionBanner(allocator, "Welcome", "demo-model", 7, &state);
    defer allocator.free(banner);

    try std.testing.expect(std.mem.indexOf(u8, banner, "Session: local:demo") != null);
    try std.testing.expect(std.mem.indexOf(u8, banner, "Branch: branch-a") != null);
    try std.testing.expect(std.mem.indexOf(u8, banner, "/new - Reset the current session") != null);
    try std.testing.expect(std.mem.indexOf(u8, banner, "/clear - Clear visible chat only") != null);
    try std.testing.expect(std.mem.indexOf(u8, banner, "/context - Show prompt context facts for this session") != null);
}

test "toggleTuiThemeCommand switches to light theme and marks redraw" {
    const allocator = std.testing.allocator;
    var chat_view = tui_mod.components.ChatView.init(allocator);
    defer chat_view.deinit();

    tui_theme.setTheme(&tui_theme.dark);
    defer tui_theme.setTheme(&tui_theme.dark);

    var needs_full_redraw = false;
    try toggleTuiThemeCommand(&chat_view, &needs_full_redraw);

    try std.testing.expectEqualStrings("light", tui_theme.currentThemeName());
    try std.testing.expect(needs_full_redraw);
    try std.testing.expectEqual(@as(usize, 1), chat_view.messages.items.len);
    try std.testing.expect(chat_view.messages.items[0].role == .assistant);
    try std.testing.expectEqualStrings("Switched to light theme.", chat_view.messages.items[0].content);
}

test "toggleTuiThemeCommand switches back to dark theme on repeated use" {
    const allocator = std.testing.allocator;
    var chat_view = tui_mod.components.ChatView.init(allocator);
    defer chat_view.deinit();

    tui_theme.setTheme(&tui_theme.dark);
    defer tui_theme.setTheme(&tui_theme.dark);

    var needs_full_redraw = false;
    try toggleTuiThemeCommand(&chat_view, &needs_full_redraw);
    needs_full_redraw = false;
    try toggleTuiThemeCommand(&chat_view, &needs_full_redraw);

    try std.testing.expectEqualStrings("dark", tui_theme.currentThemeName());
    try std.testing.expect(needs_full_redraw);
    try std.testing.expectEqual(@as(usize, 2), chat_view.messages.items.len);
    try std.testing.expectEqualStrings("Switched to dark theme.", chat_view.messages.items[1].content);
}
