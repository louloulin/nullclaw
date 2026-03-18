//! Session Manager — persistent in-process Agent sessions.
//!
//! Replaces subprocess spawning with reusable Agent instances keyed by
//! session_key (e.g. "telegram:chat123"). Each session maintains its own
//! conversation history across turns.
//!
//! Thread safety: SessionManager.mutex guards the sessions map (short hold),
//! Session.mutex serializes turn() per session (may be long). Different
//! sessions are processed in parallel.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Config = @import("config.zig").Config;
const Agent = @import("agent/root.zig").Agent;
const agent_registry_mod = @import("agent/registry.zig");
const AgentFactory = agent_registry_mod.AgentFactory;
const AgentRegistry = agent_registry_mod.AgentRegistry;
const providers = @import("providers/root.zig");
const Provider = providers.Provider;
const memory_mod = @import("memory/root.zig");
const Memory = memory_mod.Memory;
const observability = @import("observability.zig");
const Observer = observability.Observer;
const tools_mod = @import("tools/root.zig");
const Tool = tools_mod.Tool;
const agent_messaging = @import("agent/messaging.zig");
const SecurityPolicy = @import("security/policy.zig").SecurityPolicy;
const hooks = @import("hooks/root.zig");
const HookContext = hooks.Context;
const HookExecutor = hooks.HookExecutor;
const HookName = hooks.HookName;
const HookRegistry = hooks.HookRegistry;
const skills_mod = @import("skills.zig");
const platform = @import("platform.zig");

// Hex encoding characters for session key generation
const hex_chars = "0123456789abcdef";

// ═══════════════════════════════════════════════════════════════════════════
// Session
// ═══════════════════════════════════════════════════════════════════════════

pub const Session = struct {
    agent: Agent,
    agent_id: []const u8, // ID of the agent factory this session uses
    created_at: i64,
    last_active: i64,
    last_consolidated: u64 = 0,
    session_key: []const u8, // owned copy
    turn_count: u64,
    owned_tools: ?[]const Tool = null,
    owned_tools_base_len: usize = 0,
    meta: SessionMeta = .{},
    mutex: std.Thread.Mutex,

    pub fn deinit(self: *Session, allocator: Allocator) void {
        self.agent.deinit();
        if (self.owned_tools) |tools| {
            freeOwnedSessionTools(allocator, tools, self.owned_tools_base_len);
        }
        self.meta.deinit(allocator);
        allocator.free(self.agent_id);
        allocator.free(self.session_key);
    }
};

pub const SessionMeta = struct {
    skills_snapshot_json: ?[]const u8 = null,
    system_prompt_report_json: ?[]const u8 = null,

    pub fn deinit(self: *SessionMeta, allocator: Allocator) void {
        if (self.skills_snapshot_json) |snapshot| {
            allocator.free(snapshot);
        }
        if (self.system_prompt_report_json) |report| {
            allocator.free(report);
        }
    }
};

pub const FrontendTurnOptions = struct {
    stream_callback: ?providers.StreamCallback = null,
    stream_ctx: ?*anyopaque = null,
};

pub const FrontendSessionState = struct {
    session_key: []const u8,
    agent_session_id: ?[]const u8 = null,
    parent_agent_session_id: ?[]const u8 = null,
    turn_count: u64,

    pub fn deinit(self: *FrontendSessionState, allocator: Allocator) void {
        allocator.free(self.session_key);
        if (self.agent_session_id) |sid| allocator.free(sid);
        if (self.parent_agent_session_id) |sid| allocator.free(sid);
    }
};

const session_help_text =
    \\Available commands:
    \\  /new - Clear conversation history and start fresh
    \\  /help - Show this help message
    \\  /status - Show current model, provider and session stats
    \\  /context - Show prompt context facts for this session
    \\  /context json - Show the same prompt context facts as JSON
    \\  /model <name> - Switch to a different model
    \\  exit, quit - Exit interactive mode
;

const context_help_text =
    \\Session context diagnostics:
    \\  /context - Show the latest prompt context facts for this session
    \\  /context json - Show the same prompt context facts as JSON
;

const SystemPromptReport = struct {
    provider: []const u8 = "",
    model: []const u8 = "",
    workspace_dir: []const u8 = "",
    tool_count: usize = 0,
    system_prompt_chars: usize = 0,
    skills_snapshot_present: bool = false,
    skills_snapshot_chars: usize = 0,
    built_at: i64 = 0,
};

const ContextReportEnvelope = struct {
    source: []const u8,
    session_key: []const u8,
    report: SystemPromptReport,
};

// ═══════════════════════════════════════════════════════════════════════════
// SessionManager
// ═══════════════════════════════════════════════════════════════════════════

pub const SessionManager = struct {
    allocator: Allocator,
    config: *const Config,
    agent_registry: *AgentRegistry, // Multi-agent registry
    tools: []const Tool,
    mem: ?Memory,
    observer: Observer,
    policy: ?*const SecurityPolicy = null,
    agent_messenger: ?*agent_messaging.AgentMessenger = null,
    hook_registry: ?*HookRegistry = null,

    mutex: std.Thread.Mutex,
    sessions: std.StringHashMapUnmanaged(*Session),

    pub fn init(
        allocator: Allocator,
        config: *const Config,
        agent_registry: *AgentRegistry, // Changed from Provider to AgentRegistry
        tools: []const Tool,
        mem: ?Memory,
        observer_i: Observer,
    ) SessionManager {
        return .{
            .allocator = allocator,
            .config = config,
            .agent_registry = agent_registry,
            .tools = tools,
            .mem = mem,
            .observer = observer_i,
            .mutex = .{},
            .sessions = .{},
        };
    }

    pub fn deinit(self: *SessionManager) void {
        var it = self.sessions.iterator();
        while (it.next()) |entry| {
            entry.value_ptr.*.deinit(self.allocator);
            self.allocator.destroy(entry.value_ptr.*);
        }
        self.sessions.deinit(self.allocator);
    }

    /// Find or create a session for the given key. Thread-safe.
    pub fn getOrCreate(self: *SessionManager, channel_type: []const u8, session_key: []const u8) !*Session {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.sessions.get(session_key)) |session| {
            session.last_active = std.time.timestamp();
            session.agent.hook_registry = self.hook_registry;
            if (session.meta.skills_snapshot_json == null or session.meta.system_prompt_report_json == null) {
                self.loadSessionMeta(session, session_key) catch {};
            }
            return session;
        }

        // Create new session
        const owned_key = try self.allocator.dupe(u8, session_key);
        var owned_key_active = true;
        errdefer if (owned_key_active) self.allocator.free(owned_key);

        // Select agent factory based on routing strategy
        const agent_factory = try self.agent_registry.selectAgent(channel_type, session_key);

        const owned_agent_id = try self.allocator.dupe(u8, agent_factory.id);
        var owned_agent_id_active = true;
        errdefer if (owned_agent_id_active) self.allocator.free(owned_agent_id);

        const session = try self.allocator.create(Session);
        errdefer self.allocator.destroy(session);

        const agent_toolset = try self.buildAgentTools(owned_agent_id);
        errdefer if (agent_toolset.owned) {
            freeOwnedSessionTools(self.allocator, agent_toolset.tools, self.tools.len);
        };

        var agent = try agent_factory.createAgent(
            agent_toolset.tools,
            self.mem,
            self.observer,
        );
        agent.policy = self.policy;
        agent.hook_registry = self.hook_registry;
        agent.runtime_session_key = owned_key;
        agent.skills_snapshot_json = null;

        session.* = .{
            .agent = agent,
            .agent_id = owned_agent_id,
            .created_at = std.time.timestamp(),
            .last_active = std.time.timestamp(),
            .last_consolidated = 0,
            .session_key = owned_key,
            .turn_count = 0,
            .owned_tools = if (agent_toolset.owned) agent_toolset.tools else null,
            .owned_tools_base_len = if (agent_toolset.owned) self.tools.len else 0,
            .meta = .{},
            .mutex = .{},
        };
        owned_key_active = false;
        owned_agent_id_active = false;
        errdefer session.deinit(self.allocator);

        try self.loadSessionMeta(session, owned_key);
        if (session.meta.skills_snapshot_json == null) {
            try self.persistSkillsSnapshot(session, owned_key);
        }
        session.agent.skills_snapshot_json = session.meta.skills_snapshot_json;

        // Restore persisted conversation history from SQLite
        if (self.mem) |mem| {
            if (mem.asSqlite()) |sqlite_mem| {
                const entries = sqlite_mem.loadMessages(self.allocator, session_key) catch &.{};
                if (entries.len > 0) {
                    session.agent.loadHistory(entries) catch {};
                    for (entries) |entry| {
                        self.allocator.free(entry.role);
                        self.allocator.free(entry.content);
                    }
                    self.allocator.free(entries);
                }
            }
        }

        try self.sessions.put(self.allocator, owned_key, session);

        // Emit session_start hook for new sessions
        self.emitSessionStartHook(owned_key, owned_agent_id, channel_type);

        // Emit agent_start hook for the new agent
        self.emitAgentStartHook(owned_agent_id, owned_key);

        return session;
    }

    /// Process a message within a session context.
    /// Finds or creates the session, locks it, runs agent.turn(), returns owned response.
    pub fn processMessage(self: *SessionManager, channel_type: []const u8, session_key: []const u8, content: []const u8) ![]const u8 {
        return self.processMessageInternal(channel_type, session_key, content, null);
    }

    /// Process a frontend turn while temporarily overriding the session agent's
    /// streaming callback for just this turn.
    pub fn processFrontendTurn(
        self: *SessionManager,
        channel_type: []const u8,
        session_key: []const u8,
        content: []const u8,
        opts: FrontendTurnOptions,
    ) ![]const u8 {
        if (opts.stream_callback != null and opts.stream_ctx == null) {
            return error.InvalidStreamContext;
        }
        return self.processMessageInternal(channel_type, session_key, content, opts);
    }

    /// Return the durable session key together with the current agent lineage
    /// metadata used by local frontends for headers and tree/fork affordances.
    pub fn getFrontendSessionState(
        self: *SessionManager,
        channel_type: []const u8,
        session_key: []const u8,
    ) !FrontendSessionState {
        const session = try self.getOrCreate(channel_type, session_key);

        session.mutex.lock();
        defer session.mutex.unlock();

        try session.agent.ensureSessionId();
        const info = session.agent.getSessionInfo();

        var state = FrontendSessionState{
            .session_key = try self.allocator.dupe(u8, session.session_key),
            .turn_count = session.turn_count,
        };
        errdefer state.deinit(self.allocator);

        if (info.session_id) |sid| {
            state.agent_session_id = try self.allocator.dupe(u8, sid);
        }
        if (info.parent_session_id) |sid| {
            state.parent_agent_session_id = try self.allocator.dupe(u8, sid);
        }

        return state;
    }

    /// Fork the current session to create a new branch with a new session_key.
    /// The forked session inherits the current history but has a new session_id
    /// and parent_session_id linkage for tree/fork UI affordances.
    /// Returns the new session_key of the forked session.
    pub fn forkSession(
        self: *SessionManager,
        channel_type: []const u8,
        session_key: []const u8,
    ) ![]const u8 {
        // Get or create the source session
        const source_session = try self.getOrCreate(channel_type, session_key);

        source_session.mutex.lock();
        defer source_session.mutex.unlock();

        // Ensure source session has a session_id for parent linkage
        try source_session.agent.ensureSessionId();
        const source_info = source_session.agent.getSessionInfo();
        const parent_id = source_info.session_id orelse return error.NoSessionId;

        // Generate new session_key for the fork
        const ts = std.time.timestamp();
        const random_bytes = std.crypto.random.bytes();
        var new_key_buf: [32]u8 = undefined;
        for (0..16) |i| {
            new_key_buf[i] = hex_chars[(ts >> (60 - i * 4)) & 0xf];
        }
        for (0..16) |i| {
            new_key_buf[16 + i] = hex_chars[random_bytes[i] >> 4];
            new_key_buf[32 + i] = hex_chars[random_bytes[i] & 0xf];
        }
        const new_session_key = try self.allocator.dupe(u8, new_key_buf[0..64]);
        errdefer self.allocator.free(new_session_key);

        // Fork the agent
        const forked_agent = try source_session.agent.fork();
        errdefer forked_agent.deinit();

        // Create new session with forked agent
        const new_session = try self.allocator.create(Session);
        errdefer self.allocator.destroy(new_session);

        new_session.* = .{
            .agent = forked_agent.*,
            .agent_id = try self.allocator.dupe(u8, source_session.agent_id),
            .created_at = std.time.timestamp(),
            .last_active = std.time.timestamp(),
            .last_consolidated = 0,
            .session_key = new_session_key,
            .turn_count = 0,
            .owned_tools = null,
            .owned_tools_base_len = 0,
            .meta = .{},
            .mutex = .{},
        };

        // Set runtime session key on forked agent
        forked_agent.runtime_session_key = new_session_key;
        forked_agent.parent_session_id = parent_id;

        // Load session meta from source if available
        if (source_session.meta.skills_snapshot_json) |snapshot| {
            new_session.meta.skills_snapshot_json = try self.allocator.dupe(u8, snapshot);
        }
        if (source_session.meta.system_prompt_report_json) |report| {
            new_session.meta.system_prompt_report_json = try self.allocator.dupe(u8, report);
        }
        new_session.agent.skills_snapshot_json = new_session.meta.skills_snapshot_json;

        // Register the new session
        try self.sessions.put(self.allocator, new_session_key, new_session);

        // Emit fork hook
        self.emitSessionStartHook(new_session_key, source_session.agent_id, channel_type);

        return new_session_key;
    }

    /// Reset a session by clearing its history, autosaves, messages, and metadata.
    /// This is a session-scoped reset that only affects the specified session.
    pub fn resetSession(
        self: *SessionManager,
        channel_type: []const u8,
        session_key: []const u8,
    ) !void {
        const session = try self.getOrCreate(channel_type, session_key);

        session.mutex.lock();
        defer session.mutex.unlock();

        // Clear agent history
        session.agent.clearHistory();

        // Clear session metadata
        self.clearSystemPromptReport(session, session_key) catch {};

        // Clear autosaved memories for this session
        if (self.mem) |mem| {
            if (mem.asSqlite()) |sqlite_mem| {
                try sqlite_mem.clearAutoSavedForSession(session_key);
            }
        }

        // Clear persisted messages for this session
        if (self.mem) |mem| {
            if (mem.asSqlite()) |sqlite_mem| {
                try sqlite_mem.clearMessages(session_key);
            }
        }

        // Reset turn count
        session.turn_count = 0;
    }

    fn processMessageInternal(
        self: *SessionManager,
        channel_type: []const u8,
        session_key: []const u8,
        content: []const u8,
        frontend_opts: ?FrontendTurnOptions,
    ) ![]const u8 {
        const session = try self.getOrCreate(channel_type, session_key);

        session.mutex.lock();
        defer session.mutex.unlock();

        if (frontend_opts) |opts| {
            const previous_stream_callback = session.agent.stream_callback;
            const previous_stream_ctx = session.agent.stream_ctx;
            session.agent.stream_callback = opts.stream_callback;
            session.agent.stream_ctx = opts.stream_ctx;
            defer {
                session.agent.stream_callback = previous_stream_callback;
                session.agent.stream_ctx = previous_stream_ctx;
            }
        }

        session.agent.runtime_session_key = session.session_key;
        session.agent.skills_snapshot_json = session.meta.skills_snapshot_json;

        const trimmed = std.mem.trim(u8, content, " \t\r\n");

        self.emitMessageReceivedHook(channel_type, session_key, content);
        if (try self.handleSessionCommand(session, session_key, trimmed)) |response| {
            session.turn_count += 1;
            session.last_active = std.time.timestamp();
            return response;
        }

        const response = try session.agent.turn(content);
        session.turn_count += 1;
        session.last_active = std.time.timestamp();

        // Track consolidation timestamp
        if (session.agent.last_turn_compacted) {
            session.last_consolidated = @intCast(@max(0, std.time.timestamp()));
        }

        if (std.mem.eql(u8, trimmed, "/new")) {
            self.clearSystemPromptReport(session, session_key) catch {};
        } else if (!std.mem.startsWith(u8, trimmed, "/") and session.meta.system_prompt_report_json == null) {
            self.persistSystemPromptReport(session, session_key) catch {};
        }

        // Persist messages to SQLite
        if (self.mem) |mem| {
            if (mem.asSqlite()) |sqlite_mem| {
                if (std.mem.eql(u8, trimmed, "/new")) {
                    // Clear persisted messages on session reset
                    sqlite_mem.clearMessages(session_key) catch {};
                } else if (!std.mem.startsWith(u8, trimmed, "/")) {
                    // Persist user + assistant messages (skip slash commands)
                    sqlite_mem.saveMessage(session_key, "user", content) catch {};
                    sqlite_mem.saveMessage(session_key, "assistant", response) catch {};
                }
            }
        }

        return response;
    }

    const AgentToolset = struct {
        tools: []const Tool,
        owned: bool,
    };

    fn buildAgentTools(self: *SessionManager, agent_id: []const u8) !AgentToolset {
        const messenger = self.agent_messenger orelse return .{ .tools = self.tools, .owned = false };

        try messenger.ensureRegistered(agent_id);

        const combined_tools = try self.allocator.alloc(Tool, self.tools.len + 2);
        errdefer self.allocator.free(combined_tools);
        @memcpy(combined_tools[0..self.tools.len], self.tools);

        const send_tool = try self.allocator.create(tools_mod.agent_message.AgentMessageTool);
        errdefer self.allocator.destroy(send_tool);
        send_tool.* = .{
            .messenger = messenger,
            .self_agent_id = agent_id,
        };

        const receive_tool = try self.allocator.create(tools_mod.agent_message.AgentReceiveTool);
        errdefer self.allocator.destroy(receive_tool);
        receive_tool.* = .{
            .messenger = messenger,
            .self_agent_id = agent_id,
        };

        combined_tools[self.tools.len] = send_tool.tool();
        combined_tools[self.tools.len + 1] = receive_tool.tool();
        return .{ .tools = combined_tools, .owned = true };
    }

    fn emitHookSync(self: *SessionManager, event: HookName, ctx: *HookContext) void {
        const hook_registry = self.hook_registry orelse return;
        if (!hook_registry.hasHooks(event)) return;

        var executor = HookExecutor.init(self.allocator, hook_registry);
        executor.executeSyncOnly(event, ctx);
    }

    fn emitMessageReceivedHook(self: *SessionManager, channel_type: []const u8, session_key: []const u8, content: []const u8) void {
        var ctx = HookContext.init(self.allocator);
        defer ctx.deinit();

        ctx.setEventData(.{ .string = content }) catch return;
        ctx.setMeta("channel", channel_type) catch return;
        ctx.setMeta("session_key", session_key) catch return;
        setUnsignedHookMeta(&ctx, "message_chars", content.len) catch return;

        self.emitHookSync(.message_received, &ctx);
    }

    fn emitSessionStartHook(self: *SessionManager, session_key: []const u8, agent_id: []const u8, channel_type: []const u8) void {
        var ctx = HookContext.init(self.allocator);
        defer ctx.deinit();

        ctx.setEventData(.{ .string = session_key }) catch return;
        ctx.setMeta("session_key", session_key) catch return;
        ctx.setMeta("agent_id", agent_id) catch return;
        ctx.setMeta("channel", channel_type) catch return;
        ctx.setMeta("action", "start") catch return;

        self.emitHookSync(.session_start, &ctx);
    }

    fn emitSessionEndHook(self: *SessionManager, session_key: []const u8, agent_id: []const u8, duration_secs: u64) void {
        var ctx = HookContext.init(self.allocator);
        defer ctx.deinit();

        ctx.setEventData(.{ .string = session_key }) catch return;
        ctx.setMeta("session_key", session_key) catch return;
        ctx.setMeta("agent_id", agent_id) catch return;
        ctx.setMeta("action", "end") catch return;
        setUnsignedHookMeta(&ctx, "duration_secs", duration_secs) catch return;

        self.emitHookSync(.session_end, &ctx);
    }

    /// Build and persist skills snapshot for a new session.
    fn persistSkillsSnapshot(self: *SessionManager, session: *Session, session_key: []const u8) !void {
        // Only persist if we have memory backend
        if (self.mem == null) return;

        const mem = self.mem.?;

        // Get workspace directory from config
        const workspace_dir = self.config.workspace_dir;

        // Build skills snapshot
        const snapshot = skills_mod.buildSkillsSnapshot(self.allocator, null, workspace_dir) catch return;
        defer snapshot.deinit(self.allocator);

        // Store in session
        session.meta.skills_snapshot_json = try self.allocator.dupe(u8, snapshot.skills_json);

        // Persist to SQLite
        if (mem.asSqlite()) |sqlite_mem| {
            sqlite_mem.saveSkillsSnapshot(session_key, snapshot.skills_json) catch {};
        }
    }

    fn loadSessionMeta(self: *SessionManager, session: *Session, session_key: []const u8) !void {
        try self.loadSkillsSnapshot(session, session_key);
        try self.loadSystemPromptReport(session, session_key);
    }

    /// Load skills snapshot from SQLite for an existing session.
    fn loadSkillsSnapshot(self: *SessionManager, session: *Session, session_key: []const u8) !void {
        // Only load if we have memory backend
        if (self.mem == null) return;
        if (session.meta.skills_snapshot_json != null) return;

        const mem = self.mem.?;

        if (mem.asSqlite()) |sqlite_mem| {
            const snapshot_json = sqlite_mem.loadSkillsSnapshot(self.allocator, session_key) catch null;
            if (snapshot_json) |json| {
                session.meta.skills_snapshot_json = json;
            }
        }
    }

    fn loadSystemPromptReport(self: *SessionManager, session: *Session, session_key: []const u8) !void {
        if (self.mem == null) return;
        if (session.meta.system_prompt_report_json != null) return;

        const mem = self.mem.?;
        if (mem.asSqlite()) |sqlite_mem| {
            const report_json = sqlite_mem.loadSystemPromptReport(self.allocator, session_key) catch null;
            if (report_json) |json| {
                session.meta.system_prompt_report_json = json;
            }
        }
    }

    fn buildSystemPromptReport(self: *SessionManager, session: *Session) ![]const u8 {
        const prompt_chars = if (session.agent.history.items.len > 0 and session.agent.history.items[0].role == .system)
            session.agent.history.items[0].content.len
        else
            0;
        const skills_snapshot_chars = if (session.meta.skills_snapshot_json) |snapshot|
            snapshot.len
        else
            0;

        const report = .{
            .provider = session.agent.provider.getName(),
            .model = session.agent.model_name,
            .workspace_dir = self.config.workspace_dir,
            .tool_count = session.agent.tools.len,
            .system_prompt_chars = prompt_chars,
            .skills_snapshot_present = session.meta.skills_snapshot_json != null,
            .skills_snapshot_chars = skills_snapshot_chars,
            .built_at = std.time.timestamp(),
        };
        return try std.json.Stringify.valueAlloc(self.allocator, report, .{});
    }

    fn handleSessionCommand(
        self: *SessionManager,
        session: *Session,
        session_key: []const u8,
        trimmed: []const u8,
    ) !?[]const u8 {
        if (!std.mem.startsWith(u8, trimmed, "/")) return null;

        if (std.mem.eql(u8, trimmed, "/help")) {
            return try self.allocator.dupe(u8, session_help_text);
        }

        if (std.mem.eql(u8, trimmed, "/context") or std.mem.eql(u8, trimmed, "/context list")) {
            return try self.buildContextResponse(session, session_key, false);
        }

        if (std.mem.eql(u8, trimmed, "/context json")) {
            return try self.buildContextResponse(session, session_key, true);
        }

        if (std.mem.eql(u8, trimmed, "/context help")) {
            return try self.allocator.dupe(u8, context_help_text);
        }

        if (std.mem.startsWith(u8, trimmed, "/context ")) {
            return try self.allocator.dupe(u8, "Unknown /context mode. Use /context or /context json.");
        }

        return null;
    }

    fn buildContextResponse(
        self: *SessionManager,
        session: *Session,
        session_key: []const u8,
        json_output: bool,
    ) ![]const u8 {
        if (session.meta.system_prompt_report_json) |report_json| {
            return try self.formatContextReport(session_key, "persisted", report_json, json_output);
        }

        const estimated_report = try self.buildSystemPromptReport(session);
        defer self.allocator.free(estimated_report);
        return try self.formatContextReport(session_key, "estimate", estimated_report, json_output);
    }

    fn formatContextReport(
        self: *SessionManager,
        session_key: []const u8,
        source: []const u8,
        report_json: []const u8,
        json_output: bool,
    ) ![]const u8 {
        var parsed = try std.json.parseFromSlice(SystemPromptReport, self.allocator, report_json, .{
            .ignore_unknown_fields = true,
        });
        defer parsed.deinit();

        const report = parsed.value;
        const workspace_dir = if (report.workspace_dir.len > 0)
            report.workspace_dir
        else
            self.config.workspace_dir;

        if (json_output) {
            return try std.json.Stringify.valueAlloc(self.allocator, ContextReportEnvelope{
                .source = source,
                .session_key = session_key,
                .report = .{
                    .provider = report.provider,
                    .model = report.model,
                    .workspace_dir = workspace_dir,
                    .tool_count = report.tool_count,
                    .system_prompt_chars = report.system_prompt_chars,
                    .skills_snapshot_present = report.skills_snapshot_present,
                    .skills_snapshot_chars = report.skills_snapshot_chars,
                    .built_at = report.built_at,
                },
            }, .{
                .whitespace = .indent_2,
            });
        }

        const source_line = if (std.mem.eql(u8, source, "persisted"))
            "persisted"
        else
            "estimate (no persisted run report yet)";
        const skills_line = if (report.skills_snapshot_present)
            try std.fmt.allocPrint(self.allocator, "present ({d} chars)", .{report.skills_snapshot_chars})
        else
            try self.allocator.dupe(u8, "absent");
        defer self.allocator.free(skills_line);

        return try std.fmt.allocPrint(
            self.allocator,
            "Context report\nSource: {s}\nSession: {s}\nProvider: {s}\nModel: {s}\nWorkspace: {s}\nSystem prompt: {d} chars\nTools loaded: {d}\nSkills snapshot: {s}\nBuilt at (unix): {d}\nUse /context json for machine-readable output.",
            .{
                source_line,
                session_key,
                report.provider,
                report.model,
                workspace_dir,
                report.system_prompt_chars,
                report.tool_count,
                skills_line,
                report.built_at,
            },
        );
    }

    fn persistSystemPromptReport(self: *SessionManager, session: *Session, session_key: []const u8) !void {
        if (!session.agent.has_system_prompt) return;
        if (session.agent.history.items.len == 0 or session.agent.history.items[0].role != .system) return;

        const report_json = try self.buildSystemPromptReport(session);
        defer self.allocator.free(report_json);

        session.meta.system_prompt_report_json = try self.allocator.dupe(u8, report_json);

        if (self.mem) |mem| {
            if (mem.asSqlite()) |sqlite_mem| {
                sqlite_mem.saveSystemPromptReport(
                    session_key,
                    session.agent.provider.getName(),
                    session.agent.model_name,
                    report_json,
                ) catch {};
            }
        }
    }

    fn clearSystemPromptReport(self: *SessionManager, session: *Session, session_key: []const u8) !void {
        if (session.meta.system_prompt_report_json) |report| {
            self.allocator.free(report);
            session.meta.system_prompt_report_json = null;
        }

        if (self.mem) |mem| {
            if (mem.asSqlite()) |sqlite_mem| {
                sqlite_mem.clearSystemPromptReport(session_key) catch {};
            }
        }
    }

    fn emitAgentStartHook(self: *SessionManager, agent_id: []const u8, session_key: []const u8) void {
        var ctx = HookContext.init(self.allocator);
        defer ctx.deinit();

        ctx.setEventData(.{ .string = agent_id }) catch return;
        ctx.setMeta("agent_id", agent_id) catch return;
        ctx.setMeta("session_key", session_key) catch return;
        ctx.setMeta("action", "start") catch return;

        self.emitHookSync(.agent_start, &ctx);
    }

    fn emitAgentEndHook(self: *SessionManager, agent_id: []const u8, session_key: []const u8, duration_secs: u64) void {
        var ctx = HookContext.init(self.allocator);
        defer ctx.deinit();

        ctx.setEventData(.{ .string = agent_id }) catch return;
        ctx.setMeta("agent_id", agent_id) catch return;
        ctx.setMeta("session_key", session_key) catch return;
        ctx.setMeta("action", "end") catch return;
        setUnsignedHookMeta(&ctx, "duration_secs", duration_secs) catch return;

        self.emitHookSync(.agent_end, &ctx);
    }

    /// Number of active sessions.
    pub fn sessionCount(self: *SessionManager) usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.sessions.count();
    }

    /// Evict sessions idle longer than max_idle_secs. Returns number evicted.
    pub fn evictIdle(self: *SessionManager, max_idle_secs: u64) usize {
        self.mutex.lock();
        defer self.mutex.unlock();

        const now = std.time.timestamp();
        var evicted: usize = 0;

        // Collect keys to remove (can't modify map while iterating)
        var to_remove: std.ArrayListUnmanaged([]const u8) = .{};
        defer to_remove.deinit(self.allocator);

        var it = self.sessions.iterator();
        while (it.next()) |entry| {
            const session = entry.value_ptr.*;
            const idle_secs: u64 = @intCast(@max(0, now - session.last_active));
            if (idle_secs > max_idle_secs) {
                to_remove.append(self.allocator, entry.key_ptr.*) catch continue;
            }
        }

        for (to_remove.items) |key| {
            if (self.sessions.fetchRemove(key)) |kv| {
                const session = kv.value;
                // Emit session_end hook before destroying the session
                const duration_secs: u64 = @intCast(@max(0, now - session.created_at));
                self.emitSessionEndHook(session.session_key, session.agent_id, duration_secs);

                // Emit agent_end hook before destroying the agent
                self.emitAgentEndHook(session.agent_id, session.session_key, duration_secs);

                session.deinit(self.allocator);
                self.allocator.destroy(session);
                evicted += 1;
            }
        }

        return evicted;
    }
};

fn freeOwnedSessionTools(allocator: Allocator, tools: []const Tool, base_len: usize) void {
    for (tools[base_len..]) |tool| {
        tool.deinit(allocator);
    }
    allocator.free(@constCast(tools));
}

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

const testing = std.testing;

const SessionHookRecord = struct {
    event: ?HookName = null,
    channel: [16]u8 = [_]u8{0} ** 16,
    channel_len: usize = 0,
    session_key: [64]u8 = [_]u8{0} ** 64,
    session_key_len: usize = 0,
    agent_id: [32]u8 = [_]u8{0} ** 32,
    agent_id_len: usize = 0,
    action: [16]u8 = [_]u8{0} ** 16,
    action_len: usize = 0,
    duration_secs: [16]u8 = [_]u8{0} ** 16,
    duration_secs_len: usize = 0,
    message: [64]u8 = [_]u8{0} ** 64,
    message_len: usize = 0,
    provider: [16]u8 = [_]u8{0} ** 16,
    provider_len: usize = 0,
    request_kind: [16]u8 = [_]u8{0} ** 16,
    request_kind_len: usize = 0,
    success: [8]u8 = [_]u8{0} ** 8,
    success_len: usize = 0,
};

var session_hook_count: usize = 0;
var session_hook_records: [4]SessionHookRecord = [_]SessionHookRecord{.{}} ** 4;

fn resetSessionHookRecords() void {
    session_hook_count = 0;
    session_hook_records = [_]SessionHookRecord{.{}} ** 4;
}

fn copyHookField(dest: []u8, src: []const u8) usize {
    const len = @min(dest.len, src.len);
    @memcpy(dest[0..len], src[0..len]);
    return len;
}

fn recordSessionHook(_: Allocator, event: HookName, context: *const hooks.Context) anyerror!void {
    if (session_hook_count < session_hook_records.len) {
        var record = &session_hook_records[session_hook_count];
        record.event = event;
        if (context.getMeta("channel")) |channel| {
            record.channel_len = copyHookField(record.channel[0..], channel);
        }
        if (context.getMeta("session_key")) |session_key| {
            record.session_key_len = copyHookField(record.session_key[0..], session_key);
        }
        if (context.getMeta("agent_id")) |agent_id| {
            record.agent_id_len = copyHookField(record.agent_id[0..], agent_id);
        }
        if (context.getMeta("action")) |action| {
            record.action_len = copyHookField(record.action[0..], action);
        }
        if (context.getMeta("duration_secs")) |duration_secs| {
            record.duration_secs_len = copyHookField(record.duration_secs[0..], duration_secs);
        }
        if (context.getMeta("provider")) |provider| {
            record.provider_len = copyHookField(record.provider[0..], provider);
        }
        if (context.getMeta("request_kind")) |request_kind| {
            record.request_kind_len = copyHookField(record.request_kind[0..], request_kind);
        }
        if (context.getMeta("success")) |success| {
            record.success_len = copyHookField(record.success[0..], success);
        }
        switch (context.event_data) {
            .string => |message| {
                record.message_len = copyHookField(record.message[0..], message);
            },
            else => {},
        }
    }
    session_hook_count += 1;
}

fn setUnsignedHookMeta(ctx: *HookContext, key: []const u8, value: usize) !void {
    var value_buf: [32]u8 = undefined;
    const value_str = try std.fmt.bufPrint(&value_buf, "{d}", .{value});
    try ctx.setMeta(key, value_str);
}

fn findToolByName(tools: []const Tool, name: []const u8) ?Tool {
    for (tools) |tool| {
        if (std.mem.eql(u8, tool.name(), name)) return tool;
    }
    return null;
}

fn failingSessionHook(_: Allocator, _: HookName, _: *const hooks.Context) anyerror!void {
    return error.TestHookFailure;
}

fn frontendStreamCallbackOne(_: *anyopaque, _: providers.StreamChunk) void {}

fn frontendStreamCallbackTwo(_: *anyopaque, _: providers.StreamChunk) void {}

// ---------------------------------------------------------------------------
// MockProvider — returns a fixed response, no network calls
// ---------------------------------------------------------------------------

const MockProvider = struct {
    response: []const u8,
    fail: bool = false,

    const vtable = Provider.VTable{
        .chatWithSystem = mockChatWithSystem,
        .chat = mockChat,
        .supportsNativeTools = mockSupportsNativeTools,
        .getName = mockGetName,
        .deinit = mockDeinit,
    };

    fn provider(self: *MockProvider) Provider {
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }

    fn mockChatWithSystem(
        ptr: *anyopaque,
        _: Allocator,
        _: ?[]const u8,
        _: []const u8,
        _: []const u8,
        _: f64,
    ) anyerror![]const u8 {
        const self: *MockProvider = @ptrCast(@alignCast(ptr));
        if (self.fail) return error.MockFailure;
        return self.response;
    }

    fn mockChat(
        ptr: *anyopaque,
        allocator: Allocator,
        _: providers.ChatRequest,
        _: []const u8,
        _: f64,
    ) anyerror!providers.ChatResponse {
        const self: *MockProvider = @ptrCast(@alignCast(ptr));
        if (self.fail) return error.MockFailure;
        return .{ .content = try allocator.dupe(u8, self.response) };
    }

    fn mockSupportsNativeTools(_: *anyopaque) bool {
        return false;
    }

    fn mockGetName(_: *anyopaque) []const u8 {
        return "mock";
    }

    fn mockDeinit(_: *anyopaque) void {}
};

/// Test context that owns allocated resources
const TestContext = struct {
    mock_factory: *AgentFactory,
    registry: *AgentRegistry,
    sm: SessionManager,
    sqlite_mem: ?*memory_mod.SqliteMemory = null,

    fn deinit(self: *TestContext, allocator: Allocator) void {
        self.sm.deinit();
        if (self.sqlite_mem) |mem| {
            mem.deinit();
            allocator.destroy(mem);
        }
        self.registry.factories.deinit(allocator);
        allocator.destroy(self.registry);
        allocator.destroy(self.mock_factory);
    }
};

/// Create a test SessionManager with mock registry.
fn testSessionManager(allocator: Allocator, mock: *MockProvider, cfg: *const Config) error{OutOfMemory}!TestContext {
    var noop = observability.NoopObserver{};

    // Create a minimal AgentFactory for the mock - use the simple MockProvider
    const model_name_dup = "mock_model"; // Use a static string to simplify

    const mock_factory = try allocator.create(AgentFactory);
    mock_factory.* = AgentFactory{
        .alloc = allocator,
        .id = "mock_agent",
        .provider = mock.provider(),
        .model_name = model_name_dup,
        .temperature = 0.7,
        .max_tokens = null,
        .system_prompt_override = null,
        .reasoning_effort = null,
    };

    // Create a real AgentRegistry with one factory
    const registry = try allocator.create(AgentRegistry);
    registry.* = .{
        .alloc = allocator,
        .factories = .{},
        .routing = &[_]agent_registry_mod.ChannelAgentRouting{},
        .round_robin_counters = .{},
    };

    // Try to add factory (ignore errors in tests)
    _ = registry.factories.put(allocator, "mock_agent", mock_factory.*) catch {};

    return .{
        .mock_factory = mock_factory,
        .registry = registry,
        .sm = SessionManager.init(
            allocator,
            cfg,
            registry,
            &.{},
            null,
            noop.observer(),
        ),
    };
}

fn testSessionManagerWithSqliteMemory(allocator: Allocator, mock: *MockProvider, cfg: *const Config) !TestContext {
    var ctx = try testSessionManager(allocator, mock, cfg);
    errdefer ctx.deinit(allocator);

    const sqlite_mem = try allocator.create(memory_mod.SqliteMemory);
    errdefer allocator.destroy(sqlite_mem);
    sqlite_mem.* = try memory_mod.SqliteMemory.init(allocator, ":memory:");

    ctx.sm.mem = sqlite_mem.memory();
    ctx.sqlite_mem = sqlite_mem;
    return ctx;
}

fn testSessionManagerWithSqlitePath(allocator: Allocator, mock: *MockProvider, cfg: *const Config, db_path: []const u8) !TestContext {
    var ctx = try testSessionManager(allocator, mock, cfg);
    errdefer ctx.deinit(allocator);

    const sqlite_mem = try allocator.create(memory_mod.SqliteMemory);
    errdefer allocator.destroy(sqlite_mem);

    const db_path_z = try allocator.dupeZ(u8, db_path);
    defer allocator.free(db_path_z);
    sqlite_mem.* = try memory_mod.SqliteMemory.init(allocator, db_path_z);

    ctx.sm.mem = sqlite_mem.memory();
    ctx.sqlite_mem = sqlite_mem;
    return ctx;
}

fn testConfig() Config {
    return .{
        .workspace_dir = "/tmp/yc_test",
        .config_path = "/tmp/yc_test/config.json",
        .allocator = testing.allocator,
    };
}

// ---------------------------------------------------------------------------
// 1. Struct tests
// ---------------------------------------------------------------------------

test "SessionManager init/deinit — no leaks" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);
}

test "getOrCreate creates new session for unknown key" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const session = try ctx.sm.getOrCreate("telegram", "telegram:chat1");
    try testing.expect(session.turn_count == 0);
    try testing.expectEqualStrings("telegram:chat1", session.session_key);
    try testing.expectEqualStrings("mock_agent", session.agent_id);
}

test "getOrCreate returns same session for same key" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const s1 = try ctx.sm.getOrCreate("telegram", "key1");
    const s2 = try ctx.sm.getOrCreate("telegram", "key1");
    try testing.expect(s1 == s2); // pointer equality
}

test "getOrCreate creates separate sessions for different keys" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const s1 = try ctx.sm.getOrCreate("telegram", "telegram:a");
    const s2 = try ctx.sm.getOrCreate("discord", "discord:b");
    try testing.expect(s1 != s2);
}

test "sessionCount reflects active sessions" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 0), ctx.sm.sessionCount());
    _ = try ctx.sm.getOrCreate("telegram", "a");
    try testing.expectEqual(@as(usize, 1), ctx.sm.sessionCount());
    _ = try ctx.sm.getOrCreate("telegram", "b");
    try testing.expectEqual(@as(usize, 2), ctx.sm.sessionCount());
    _ = try ctx.sm.getOrCreate("telegram", "a"); // existing
    try testing.expectEqual(@as(usize, 2), ctx.sm.sessionCount());
}

test "session has correct initial state" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const s = try ctx.sm.getOrCreate("telegram", "test:init");
    try testing.expectEqual(@as(u64, 0), s.turn_count);
    try testing.expect(!s.agent.has_system_prompt);
    try testing.expectEqual(@as(usize, 0), s.agent.historyLen());
    try testing.expectEqualStrings("mock_agent", s.agent_id);
}

test "getOrCreate injects agent messaging tools when messenger is configured" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var messenger = try agent_messaging.AgentMessenger.init(testing.allocator);
    defer messenger.deinit();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);
    ctx.sm.agent_messenger = &messenger;

    const first = try ctx.sm.getOrCreate("telegram", "messaging:first");
    _ = try ctx.sm.getOrCreate("telegram", "messaging:second");

    try testing.expectEqual(@as(u32, 1), messenger.getStats().registered_agents);
    try testing.expect(findToolByName(first.agent.tools, tools_mod.agent_message.AgentMessageTool.tool_name) != null);
    try testing.expect(findToolByName(first.agent.tools, tools_mod.agent_message.AgentReceiveTool.tool_name) != null);
}

test "session-managed agent messaging tools send and drain routed messages" {
    var sender_provider = MockProvider{ .response = "sender ok" };
    var receiver_provider = MockProvider{ .response = "receiver ok" };
    const cfg = testConfig();
    var messenger = try agent_messaging.AgentMessenger.init(testing.allocator);
    defer messenger.deinit();
    var noop = observability.NoopObserver{};

    var registry = AgentRegistry{
        .alloc = testing.allocator,
        .factories = .{},
        .routing = @constCast(&[_]agent_registry_mod.ChannelAgentRouting{
            .{
                .channel_type = "telegram",
                .mode = "round_robin",
                .agent_ids = &[_][]const u8{ "agent-a", "agent-b" },
            },
        }),
        .round_robin_counters = .{},
    };
    defer registry.factories.deinit(testing.allocator);
    defer {
        var counter_iter = registry.round_robin_counters.iterator();
        while (counter_iter.next()) |entry| {
            testing.allocator.free(entry.key_ptr.*);
        }
        registry.round_robin_counters.deinit(testing.allocator);
    }
    try registry.factories.put(testing.allocator, "agent-a", .{
        .alloc = testing.allocator,
        .id = "agent-a",
        .provider = sender_provider.provider(),
        .model_name = "mock_model",
        .temperature = 0.7,
        .max_tokens = null,
        .system_prompt_override = null,
        .reasoning_effort = null,
    });
    try registry.factories.put(testing.allocator, "agent-b", .{
        .alloc = testing.allocator,
        .id = "agent-b",
        .provider = receiver_provider.provider(),
        .model_name = "mock_model",
        .temperature = 0.7,
        .max_tokens = null,
        .system_prompt_override = null,
        .reasoning_effort = null,
    });

    var session_manager = SessionManager.init(
        testing.allocator,
        &cfg,
        &registry,
        &.{},
        null,
        noop.observer(),
    );
    defer session_manager.deinit();
    session_manager.agent_messenger = &messenger;

    const sender = try session_manager.getOrCreate("telegram", "route:one");
    const receiver = try session_manager.getOrCreate("telegram", "route:two");
    try testing.expectEqualStrings("agent-a", sender.agent_id);
    try testing.expectEqualStrings("agent-b", receiver.agent_id);

    const send_tool = findToolByName(sender.agent.tools, tools_mod.agent_message.AgentMessageTool.tool_name).?;
    const send_args = try tools_mod.parseTestArgs("{\"to\":\"agent-b\",\"content\":\"hello routed agent\"}");
    defer send_args.deinit();
    const send_result = try send_tool.execute(testing.allocator, send_args.value.object);
    defer send_result.deinit(testing.allocator);
    try testing.expect(send_result.success);
    try testing.expectEqual(@as(usize, 1), messenger.getInboxCount("agent-b"));

    const receive_tool = findToolByName(receiver.agent.tools, tools_mod.agent_message.AgentReceiveTool.tool_name).?;
    const receive_args = try tools_mod.parseTestArgs("{}");
    defer receive_args.deinit();
    const receive_result = try receive_tool.execute(testing.allocator, receive_args.value.object);
    defer receive_result.deinit(testing.allocator);
    try testing.expect(receive_result.success);
    try testing.expect(std.mem.indexOf(u8, receive_result.output, "hello routed agent") != null);
    try testing.expectEqual(@as(usize, 0), messenger.getInboxCount("agent-b"));

    const drained_result = try receive_tool.execute(testing.allocator, receive_args.value.object);
    defer drained_result.deinit(testing.allocator);
    try testing.expect(drained_result.success);
    try testing.expectEqualStrings("No messages waiting", drained_result.output);
}

// ---------------------------------------------------------------------------
// 2. processMessage tests
// ---------------------------------------------------------------------------

test "processMessage returns mock response" {
    var mock = MockProvider{ .response = "Hello from mock" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const resp = try ctx.sm.processMessage("telegram", "user:1", "hi");
    defer testing.allocator.free(resp);
    try testing.expectEqualStrings("Hello from mock", resp);
}

test "processMessage updates last_active" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const session = try ctx.sm.getOrCreate("telegram", "user:2");
    const before = session.last_active;

    // Small sleep so timestamp changes
    std.Thread.sleep(10 * std.time.ns_per_ms);

    const resp = try ctx.sm.processMessage("telegram", "user:2", "hello");
    defer testing.allocator.free(resp);

    try testing.expect(session.last_active >= before);
}

test "processMessage increments turn_count" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const resp1 = try ctx.sm.processMessage("telegram", "user:3", "msg1");
    defer testing.allocator.free(resp1);

    const session = try ctx.sm.getOrCreate("telegram", "user:3");
    try testing.expectEqual(@as(u64, 1), session.turn_count);

    const resp2 = try ctx.sm.processMessage("telegram", "user:3", "msg2");
    defer testing.allocator.free(resp2);
    try testing.expectEqual(@as(u64, 2), session.turn_count);
}

test "processMessage preserves session across calls" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const resp1 = try ctx.sm.processMessage("telegram", "persist:1", "first");
    defer testing.allocator.free(resp1);

    const session = try ctx.sm.getOrCreate("telegram", "persist:1");
    // After first processMessage: system prompt + user msg + assistant response
    try testing.expect(session.agent.historyLen() > 0);

    const history_before = session.agent.historyLen();

    const resp2 = try ctx.sm.processMessage("telegram", "persist:1", "second");
    defer testing.allocator.free(resp2);

    // History should have grown (user msg + assistant response added)
    try testing.expect(session.agent.historyLen() > history_before);
}

test "processMessage different keys — independent sessions" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const resp_a = try ctx.sm.processMessage("telegram", "user:a", "hello a");
    defer testing.allocator.free(resp_a);

    const resp_b = try ctx.sm.processMessage("discord", "user:b", "hello b");
    defer testing.allocator.free(resp_b);

    const sa = try ctx.sm.getOrCreate("telegram", "user:a");
    const sb = try ctx.sm.getOrCreate("discord", "user:b");
    try testing.expect(sa != sb);
    try testing.expectEqual(@as(u64, 1), sa.turn_count);
    try testing.expectEqual(@as(u64, 1), sb.turn_count);
}

test "processMessage passes session key into memory recall enrichment" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManagerWithSqliteMemory(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const mem = ctx.sqlite_mem.?.memory();
    try mem.store("sess-a-seed", "session-a-only lore quartz-111", .core, "session:a");
    try mem.store("sess-b-seed", "session-b-only lore quartz-111", .core, "session:b");

    const resp = try ctx.sm.processMessage("telegram", "session:a", "What do you know about quartz-111?");
    defer testing.allocator.free(resp);

    const session = try ctx.sm.getOrCreate("telegram", "session:a");
    var latest_user: ?[]const u8 = null;
    var i = session.agent.history.items.len;
    while (i > 0) {
        i -= 1;
        if (session.agent.history.items[i].role == .user) {
            latest_user = session.agent.history.items[i].content;
            break;
        }
    }

    try testing.expect(latest_user != null);
    try testing.expect(std.mem.indexOf(u8, latest_user.?, "session-a-only lore quartz-111") != null);
    try testing.expect(std.mem.indexOf(u8, latest_user.?, "session-b-only lore quartz-111") == null);
}

test "processMessage stores autosaves under the active session key" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManagerWithSqliteMemory(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    {
        const resp = try ctx.sm.processMessage("telegram", "session:a", "Remember alpha clue marlin-901.");
        defer testing.allocator.free(resp);
    }
    {
        const resp = try ctx.sm.processMessage("telegram", "session:b", "Remember beta clue heron-902.");
        defer testing.allocator.free(resp);
    }

    const mem = ctx.sqlite_mem.?.memory();

    const a_entries = try mem.list(testing.allocator, null, "session:a");
    defer memory_mod.freeEntries(testing.allocator, a_entries);
    const b_entries = try mem.list(testing.allocator, null, "session:b");
    defer memory_mod.freeEntries(testing.allocator, b_entries);

    var saw_a = false;
    for (a_entries) |entry| {
        if (std.mem.indexOf(u8, entry.content, "marlin-901") != null) saw_a = true;
        try testing.expect(std.mem.indexOf(u8, entry.content, "heron-902") == null);
    }

    var saw_b = false;
    for (b_entries) |entry| {
        if (std.mem.indexOf(u8, entry.content, "heron-902") != null) saw_b = true;
        try testing.expect(std.mem.indexOf(u8, entry.content, "marlin-901") == null);
    }

    try testing.expect(saw_a);
    try testing.expect(saw_b);
}

test "processMessage /new clears autosaves only for the active session" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManagerWithSqliteMemory(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    {
        const resp = try ctx.sm.processMessage("telegram", "reset:a", "Remember alpha clue marlin-901.");
        defer testing.allocator.free(resp);
    }
    {
        const resp = try ctx.sm.processMessage("telegram", "reset:b", "Remember beta clue heron-902.");
        defer testing.allocator.free(resp);
    }
    {
        const resp = try ctx.sm.processMessage("telegram", "reset:a", "/new");
        defer testing.allocator.free(resp);
        try testing.expectEqualStrings("Session cleared.", resp);
    }

    const mem = ctx.sqlite_mem.?.memory();
    const a_entries = try mem.recall(testing.allocator, "marlin-901", 10, "reset:a");
    defer memory_mod.freeEntries(testing.allocator, a_entries);
    const b_entries = try mem.recall(testing.allocator, "heron-902", 10, "reset:b");
    defer memory_mod.freeEntries(testing.allocator, b_entries);

    try testing.expectEqual(@as(usize, 0), a_entries.len);
    try testing.expect(b_entries.len > 0);

    const sqlite_mem = ctx.sqlite_mem.?;
    const reset_a_messages = try sqlite_mem.loadMessages(testing.allocator, "reset:a");
    defer {
        for (reset_a_messages) |entry| {
            testing.allocator.free(entry.role);
            testing.allocator.free(entry.content);
        }
        testing.allocator.free(reset_a_messages);
    }
    const reset_b_messages = try sqlite_mem.loadMessages(testing.allocator, "reset:b");
    defer {
        for (reset_b_messages) |entry| {
            testing.allocator.free(entry.role);
            testing.allocator.free(entry.content);
        }
        testing.allocator.free(reset_b_messages);
    }

    try testing.expectEqual(@as(usize, 0), reset_a_messages.len);
    try testing.expect(reset_b_messages.len > 0);
}

test "processMessage persists system prompt report into session meta and sqlite" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManagerWithSqliteMemory(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const resp = try ctx.sm.processMessage("telegram", "prompt:report", "hello report");
    defer testing.allocator.free(resp);

    const session = try ctx.sm.getOrCreate("telegram", "prompt:report");
    try testing.expect(session.meta.system_prompt_report_json != null);
    try testing.expect(std.mem.indexOf(u8, session.meta.system_prompt_report_json.?, "\"provider\":\"mock\"") != null);
    try testing.expect(std.mem.indexOf(u8, session.meta.system_prompt_report_json.?, "\"model\":\"mock_model\"") != null);

    const persisted = try ctx.sqlite_mem.?.loadSystemPromptReport(testing.allocator, "prompt:report");
    defer if (persisted) |json| testing.allocator.free(json);

    try testing.expect(persisted != null);
    try testing.expect(std.mem.indexOf(u8, persisted.?, "\"workspace_dir\":\"/tmp/yc_test\"") != null);
}

test "processMessage /context returns persisted report facts" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManagerWithSqliteMemory(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    {
        const resp = try ctx.sm.processMessage("telegram", "prompt:context", "hello report");
        defer testing.allocator.free(resp);
    }

    const context_resp = try ctx.sm.processMessage("telegram", "prompt:context", "/context");
    defer testing.allocator.free(context_resp);

    try testing.expect(std.mem.indexOf(u8, context_resp, "Source: persisted") != null);
    try testing.expect(std.mem.indexOf(u8, context_resp, "Provider: mock") != null);
    try testing.expect(std.mem.indexOf(u8, context_resp, "Model: mock_model") != null);
    try testing.expect(std.mem.indexOf(u8, context_resp, "Session: prompt:context") != null);
}

test "processMessage /context json falls back to estimate without persisting" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManagerWithSqliteMemory(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const context_resp = try ctx.sm.processMessage("telegram", "prompt:estimate", "/context json");
    defer testing.allocator.free(context_resp);

    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, context_resp, .{});
    defer parsed.deinit();

    const root = parsed.value;
    try testing.expectEqualStrings("estimate", root.object.get("source").?.string);
    try testing.expectEqualStrings("prompt:estimate", root.object.get("session_key").?.string);

    const report = root.object.get("report").?.object;
    try testing.expectEqualStrings("mock", report.get("provider").?.string);
    try testing.expectEqualStrings("mock_model", report.get("model").?.string);
    try testing.expectEqual(@as(i64, 0), report.get("system_prompt_chars").?.integer);

    const session = try ctx.sm.getOrCreate("telegram", "prompt:estimate");
    try testing.expect(session.meta.system_prompt_report_json == null);
}

test "processMessage /help advertises /context" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const response = try ctx.sm.processMessage("telegram", "help:context", "/help");
    defer testing.allocator.free(response);

    try testing.expect(std.mem.indexOf(u8, response, "/context - Show prompt context facts for this session") != null);
}

test "processMessage /new clears persisted system prompt report" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManagerWithSqliteMemory(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    {
        const resp = try ctx.sm.processMessage("telegram", "prompt:reset", "hello report");
        defer testing.allocator.free(resp);
    }

    const session = try ctx.sm.getOrCreate("telegram", "prompt:reset");
    try testing.expect(session.meta.system_prompt_report_json != null);

    {
        const resp = try ctx.sm.processMessage("telegram", "prompt:reset", "/new");
        defer testing.allocator.free(resp);
        try testing.expectEqualStrings("Session cleared.", resp);
    }

    try testing.expect(session.meta.system_prompt_report_json == null);
    const cleared = try ctx.sqlite_mem.?.loadSystemPromptReport(testing.allocator, "prompt:reset");
    defer if (cleared) |json| testing.allocator.free(json);
    try testing.expect(cleared == null);
}

test "getOrCreate reloads persisted session meta after manager restart" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const workspace_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(workspace_dir);
    const db_path = try std.fs.path.join(testing.allocator, &.{ workspace_dir, "session-meta.db" });
    defer testing.allocator.free(db_path);

    var cfg = testConfig();
    cfg.workspace_dir = workspace_dir;

    {
        var mock = MockProvider{ .response = "ok" };
        var ctx = try testSessionManagerWithSqlitePath(testing.allocator, &mock, &cfg, db_path);
        defer ctx.deinit(testing.allocator);

        const resp = try ctx.sm.processMessage("telegram", "resume:meta", "first turn");
        defer testing.allocator.free(resp);
    }

    {
        var mock = MockProvider{ .response = "ok" };
        var ctx = try testSessionManagerWithSqlitePath(testing.allocator, &mock, &cfg, db_path);
        defer ctx.deinit(testing.allocator);

        const session = try ctx.sm.getOrCreate("telegram", "resume:meta");
        try testing.expect(session.meta.skills_snapshot_json != null);
        try testing.expect(session.meta.system_prompt_report_json != null);
        try testing.expect(std.mem.indexOf(u8, session.meta.system_prompt_report_json.?, "\"provider\":\"mock\"") != null);
    }
}

test "processFrontendTurn restores prior stream callback after success" {
    var mock = MockProvider{ .response = "frontend ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const session = try ctx.sm.getOrCreate("telegram", "frontend:stream");
    var previous_ctx: u8 = 1;
    var injected_ctx: u8 = 2;
    session.agent.stream_callback = frontendStreamCallbackOne;
    session.agent.stream_ctx = @ptrCast(&previous_ctx);

    const resp = try ctx.sm.processFrontendTurn("telegram", "frontend:stream", "hello", .{
        .stream_callback = frontendStreamCallbackTwo,
        .stream_ctx = @ptrCast(&injected_ctx),
    });
    defer testing.allocator.free(resp);

    try testing.expectEqualStrings("frontend ok", resp);
    try testing.expect(session.agent.stream_callback == frontendStreamCallbackOne);
    try testing.expect(session.agent.stream_ctx == @as(?*anyopaque, @ptrCast(&previous_ctx)));
}

test "processFrontendTurn rejects missing stream context and preserves callback" {
    var mock = MockProvider{ .response = "frontend ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const session = try ctx.sm.getOrCreate("telegram", "frontend:invalid-stream");
    var previous_ctx: u8 = 7;
    session.agent.stream_callback = frontendStreamCallbackOne;
    session.agent.stream_ctx = @ptrCast(&previous_ctx);

    try testing.expectError(error.InvalidStreamContext, ctx.sm.processFrontendTurn("telegram", "frontend:invalid-stream", "hello", .{
        .stream_callback = frontendStreamCallbackTwo,
        .stream_ctx = null,
    }));
    try testing.expect(session.agent.stream_callback == frontendStreamCallbackOne);
    try testing.expect(session.agent.stream_ctx == @as(?*anyopaque, @ptrCast(&previous_ctx)));
}

test "processFrontendTurn restores prior stream callback after provider error" {
    var mock = MockProvider{ .response = "unused", .fail = true };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const session = try ctx.sm.getOrCreate("telegram", "frontend:error");
    var previous_ctx: u8 = 3;
    var injected_ctx: u8 = 4;
    session.agent.stream_callback = frontendStreamCallbackOne;
    session.agent.stream_ctx = @ptrCast(&previous_ctx);

    try testing.expectError(error.MockFailure, ctx.sm.processFrontendTurn("telegram", "frontend:error", "hello", .{
        .stream_callback = frontendStreamCallbackTwo,
        .stream_ctx = @ptrCast(&injected_ctx),
    }));
    try testing.expect(session.agent.stream_callback == frontendStreamCallbackOne);
    try testing.expect(session.agent.stream_ctx == @as(?*anyopaque, @ptrCast(&previous_ctx)));
}

test "getFrontendSessionState returns durable key and agent lineage" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    var state = try ctx.sm.getFrontendSessionState("telegram", "frontend:state");
    defer state.deinit(testing.allocator);

    try testing.expectEqualStrings("frontend:state", state.session_key);
    try testing.expect(state.agent_session_id != null);
    try testing.expect(state.parent_agent_session_id == null);
    try testing.expectEqual(@as(u64, 0), state.turn_count);
}

test "processMessage emits message_received hook when session manager has hook registry" {
    var mock = MockProvider{ .response = "hooked response" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    var hook_reg = HookRegistry.init(testing.allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.message_received, recordSessionHook));
    ctx.sm.hook_registry = &hook_reg;
    resetSessionHookRecords();

    const resp = try ctx.sm.processMessage("telegram", "hooks:message", "hello inbound");
    defer testing.allocator.free(resp);

    try testing.expectEqualStrings("hooked response", resp);
    try testing.expectEqual(@as(usize, 1), session_hook_count);
    try testing.expectEqual(HookName.message_received, session_hook_records[0].event.?);
    try testing.expectEqualStrings("telegram", session_hook_records[0].channel[0..session_hook_records[0].channel_len]);
    try testing.expectEqualStrings("hooks:message", session_hook_records[0].session_key[0..session_hook_records[0].session_key_len]);
    try testing.expectEqualStrings("hello inbound", session_hook_records[0].message[0..session_hook_records[0].message_len]);
}

test "processMessage emits llm hooks when session manager has hook registry" {
    var mock = MockProvider{ .response = "hooked response" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    var hook_reg = HookRegistry.init(testing.allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.llm_input, recordSessionHook));
    try hook_reg.register(hooks.Hook.init(.llm_output, recordSessionHook));
    ctx.sm.hook_registry = &hook_reg;
    resetSessionHookRecords();

    const resp = try ctx.sm.processMessage("telegram", "hooks:user", "hello hooks");
    defer testing.allocator.free(resp);

    try testing.expectEqualStrings("hooked response", resp);
    try testing.expectEqual(@as(usize, 2), session_hook_count);
    try testing.expectEqual(HookName.llm_input, session_hook_records[0].event.?);
    try testing.expectEqualStrings("mock", session_hook_records[0].provider[0..session_hook_records[0].provider_len]);
    try testing.expectEqualStrings("turn", session_hook_records[0].request_kind[0..session_hook_records[0].request_kind_len]);
    try testing.expectEqual(HookName.llm_output, session_hook_records[1].event.?);
    try testing.expectEqualStrings("true", session_hook_records[1].success[0..session_hook_records[1].success_len]);
}

test "processMessage ignores failing llm hook when session manager has hook registry" {
    var mock = MockProvider{ .response = "still ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    var hook_reg = HookRegistry.init(testing.allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.llm_input, failingSessionHook));
    try hook_reg.register(hooks.Hook.init(.llm_output, recordSessionHook));
    ctx.sm.hook_registry = &hook_reg;
    resetSessionHookRecords();

    const resp = try ctx.sm.processMessage("telegram", "hooks:failing", "hello hooks");
    defer testing.allocator.free(resp);

    try testing.expectEqualStrings("still ok", resp);
    try testing.expectEqual(@as(usize, 1), session_hook_count);
    try testing.expectEqual(HookName.llm_output, session_hook_records[0].event.?);
    try testing.expectEqualStrings("true", session_hook_records[0].success[0..session_hook_records[0].success_len]);
}

// ---------------------------------------------------------------------------
// Session lifecycle hook tests
// ---------------------------------------------------------------------------

test "getOrCreate emits session_start hook when session manager has hook registry" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    var hook_reg = HookRegistry.init(testing.allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.session_start, recordSessionHook));
    ctx.sm.hook_registry = &hook_reg;
    resetSessionHookRecords();

    const session = try ctx.sm.getOrCreate("telegram", "hooks:session_start");
    try testing.expect(session.turn_count == 0);

    try testing.expectEqual(@as(usize, 1), session_hook_count);
    try testing.expectEqual(HookName.session_start, session_hook_records[0].event.?);
    try testing.expectEqualStrings("hooks:session_start", session_hook_records[0].session_key[0..session_hook_records[0].session_key_len]);
    try testing.expectEqualStrings("mock_agent", session_hook_records[0].agent_id[0..session_hook_records[0].agent_id_len]);
    try testing.expectEqualStrings("telegram", session_hook_records[0].channel[0..session_hook_records[0].channel_len]);
    try testing.expectEqualStrings("start", session_hook_records[0].action[0..session_hook_records[0].action_len]);
}

test "getOrCreate does not emit session_start for existing session" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    var hook_reg = HookRegistry.init(testing.allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.session_start, recordSessionHook));
    ctx.sm.hook_registry = &hook_reg;
    resetSessionHookRecords();

    // First call creates session and emits session_start
    _ = try ctx.sm.getOrCreate("telegram", "reuse:session");
    try testing.expectEqual(@as(usize, 1), session_hook_count);

    // Second call reuses session - should NOT emit session_start again
    resetSessionHookRecords();
    _ = try ctx.sm.getOrCreate("telegram", "reuse:session");
    try testing.expectEqual(@as(usize, 0), session_hook_count);
}

test "getOrCreate ignores failing session_start hook" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    var hook_reg = HookRegistry.init(testing.allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.session_start, failingSessionHook));
    ctx.sm.hook_registry = &hook_reg;
    resetSessionHookRecords();

    // Should succeed despite hook failure
    const session = try ctx.sm.getOrCreate("telegram", "hooks:failing_start");
    try testing.expect(session.turn_count == 0);
    try testing.expectEqual(@as(usize, 0), session_hook_count); // hook failed, not recorded
}

test "evictIdle emits session_end hook when session manager has hook registry" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    var hook_reg = HookRegistry.init(testing.allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.session_end, recordSessionHook));
    ctx.sm.hook_registry = &hook_reg;
    resetSessionHookRecords();

    const session = try ctx.sm.getOrCreate("telegram", "hooks:session_end");
    // Force session to be old enough to evict
    session.last_active = std.time.timestamp() - 1000;

    const evicted = ctx.sm.evictIdle(500);
    try testing.expectEqual(@as(usize, 1), evicted);
    try testing.expectEqual(@as(usize, 0), ctx.sm.sessionCount());

    try testing.expectEqual(@as(usize, 1), session_hook_count);
    try testing.expectEqual(HookName.session_end, session_hook_records[0].event.?);
    try testing.expectEqualStrings("hooks:session_end", session_hook_records[0].session_key[0..session_hook_records[0].session_key_len]);
    try testing.expectEqualStrings("mock_agent", session_hook_records[0].agent_id[0..session_hook_records[0].agent_id_len]);
    try testing.expectEqualStrings("end", session_hook_records[0].action[0..session_hook_records[0].action_len]);
    try testing.expect(session_hook_records[0].duration_secs_len > 0);
}

test "evictIdle ignores failing session_end hook" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    var hook_reg = HookRegistry.init(testing.allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.session_end, failingSessionHook));
    ctx.sm.hook_registry = &hook_reg;
    resetSessionHookRecords();

    const session = try ctx.sm.getOrCreate("telegram", "hooks:failing_end");
    // Force session to be old enough to evict
    session.last_active = std.time.timestamp() - 1000;

    // Should succeed and evict despite hook failure
    const evicted = ctx.sm.evictIdle(500);
    try testing.expectEqual(@as(usize, 1), evicted);
    try testing.expectEqual(@as(usize, 0), ctx.sm.sessionCount());
    try testing.expectEqual(@as(usize, 0), session_hook_count); // hook failed, not recorded
}

test "getOrCreate emits agent_start hook when session manager has hook registry" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    var hook_reg = HookRegistry.init(testing.allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.agent_start, recordSessionHook));
    ctx.sm.hook_registry = &hook_reg;
    resetSessionHookRecords();

    _ = try ctx.sm.getOrCreate("telegram", "hooks:agent_start");

    try testing.expectEqual(@as(usize, 1), session_hook_count);
    try testing.expectEqual(HookName.agent_start, session_hook_records[0].event.?);
    try testing.expectEqualStrings("hooks:agent_start", session_hook_records[0].session_key[0..session_hook_records[0].session_key_len]);
    try testing.expectEqualStrings("mock_agent", session_hook_records[0].agent_id[0..session_hook_records[0].agent_id_len]);
    try testing.expectEqualStrings("start", session_hook_records[0].action[0..session_hook_records[0].action_len]);
}

test "getOrCreate does not emit agent_start hook when session already exists" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    var hook_reg = HookRegistry.init(testing.allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.agent_start, recordSessionHook));
    ctx.sm.hook_registry = &hook_reg;

    // Create session first
    _ = try ctx.sm.getOrCreate("telegram", "hooks:agent_reuse");
    resetSessionHookRecords();

    // Reuse existing session - should NOT emit agent_start again
    _ = try ctx.sm.getOrCreate("telegram", "hooks:agent_reuse");

    try testing.expectEqual(@as(usize, 0), session_hook_count);
}

test "getOrCreate ignores failing agent_start hook" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    var hook_reg = HookRegistry.init(testing.allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.agent_start, failingSessionHook));
    ctx.sm.hook_registry = &hook_reg;
    resetSessionHookRecords();

    // Should succeed despite hook failure
    _ = try ctx.sm.getOrCreate("telegram", "hooks:failing_start");

    try testing.expectEqual(@as(usize, 0), session_hook_count); // hook failed, not recorded
}

test "evictIdle emits agent_end hook when session manager has hook registry" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    var hook_reg = HookRegistry.init(testing.allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.agent_end, recordSessionHook));
    ctx.sm.hook_registry = &hook_reg;
    resetSessionHookRecords();

    const session = try ctx.sm.getOrCreate("telegram", "hooks:agent_end");
    // Force session to be old enough to evict
    session.last_active = std.time.timestamp() - 1000;

    const evicted = ctx.sm.evictIdle(500);
    try testing.expectEqual(@as(usize, 1), evicted);
    try testing.expectEqual(@as(usize, 0), ctx.sm.sessionCount());

    try testing.expectEqual(@as(usize, 1), session_hook_count);
    try testing.expectEqual(HookName.agent_end, session_hook_records[0].event.?);
    try testing.expectEqualStrings("hooks:agent_end", session_hook_records[0].session_key[0..session_hook_records[0].session_key_len]);
    try testing.expectEqualStrings("mock_agent", session_hook_records[0].agent_id[0..session_hook_records[0].agent_id_len]);
    try testing.expectEqualStrings("end", session_hook_records[0].action[0..session_hook_records[0].action_len]);
    try testing.expect(session_hook_records[0].duration_secs_len > 0);
}

test "evictIdle ignores failing agent_end hook" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    var hook_reg = HookRegistry.init(testing.allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.agent_end, failingSessionHook));
    ctx.sm.hook_registry = &hook_reg;
    resetSessionHookRecords();

    const session = try ctx.sm.getOrCreate("telegram", "hooks:failing_agent_end");
    // Force session to be old enough to evict
    session.last_active = std.time.timestamp() - 1000;

    // Should succeed and evict despite hook failure
    const evicted = ctx.sm.evictIdle(500);
    try testing.expectEqual(@as(usize, 1), evicted);
    try testing.expectEqual(@as(usize, 0), ctx.sm.sessionCount());
    try testing.expectEqual(@as(usize, 0), session_hook_count); // hook failed, not recorded
}

// ---------------------------------------------------------------------------
// 3. evictIdle tests
// ---------------------------------------------------------------------------

test "evictIdle removes old sessions" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const session = try ctx.sm.getOrCreate("telegram", "old:1");
    // Force last_active to the past
    session.last_active = std.time.timestamp() - 1000;

    const evicted = ctx.sm.evictIdle(500);
    try testing.expectEqual(@as(usize, 1), evicted);
    try testing.expectEqual(@as(usize, 0), ctx.sm.sessionCount());
}

test "evictIdle preserves recent sessions" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    _ = try ctx.sm.getOrCreate("telegram", "recent:1");
    // This session was just created, last_active is now

    const evicted = ctx.sm.evictIdle(3600); // 1 hour threshold
    try testing.expectEqual(@as(usize, 0), evicted);
    try testing.expectEqual(@as(usize, 1), ctx.sm.sessionCount());
}

test "evictIdle returns correct count" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    // Create 3 sessions, make 2 old
    const s1 = try ctx.sm.getOrCreate("telegram", "s1");
    const s2 = try ctx.sm.getOrCreate("telegram", "s2");
    _ = try ctx.sm.getOrCreate("telegram", "s3");

    s1.last_active = std.time.timestamp() - 2000;
    s2.last_active = std.time.timestamp() - 2000;
    // s3 stays recent

    const evicted = ctx.sm.evictIdle(1000);
    try testing.expectEqual(@as(usize, 2), evicted);
    try testing.expectEqual(@as(usize, 1), ctx.sm.sessionCount());
}

test "evictIdle with no sessions returns 0" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 0), ctx.sm.evictIdle(60));
}

// ---------------------------------------------------------------------------
// 4. Thread safety tests
// ---------------------------------------------------------------------------

test "concurrent getOrCreate same key — single Session created" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const num_threads = 8;
    var sessions: [num_threads]*Session = undefined;
    var handles: [num_threads]std.Thread = undefined;

    for (0..num_threads) |t| {
        handles[t] = try std.Thread.spawn(.{ .stack_size = 64 * 1024 }, struct {
            fn run(mgr: *SessionManager, out: **Session) void {
                out.* = mgr.getOrCreate("telegram", "shared:key") catch @panic("getOrCreate failed");
            }
        }.run, .{ &ctx.sm, &sessions[t] });
    }

    for (handles) |h| h.join();

    // All threads should have gotten the same session pointer
    for (1..num_threads) |i| {
        try testing.expect(sessions[0] == sessions[i]);
    }
    try testing.expectEqual(@as(usize, 1), ctx.sm.sessionCount());
}

test "concurrent getOrCreate different keys — separate Sessions" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const num_threads = 8;
    var sessions: [num_threads]*Session = undefined;
    var handles: [num_threads]std.Thread = undefined;
    var key_bufs: [num_threads][16]u8 = undefined;
    var keys: [num_threads][]const u8 = undefined;

    for (0..num_threads) |t| {
        keys[t] = std.fmt.bufPrint(&key_bufs[t], "key:{d}", .{t}) catch "?";
        handles[t] = try std.Thread.spawn(.{ .stack_size = 64 * 1024 }, struct {
            fn run(mgr: *SessionManager, key: []const u8, out: **Session) void {
                out.* = mgr.getOrCreate("telegram", key) catch @panic("getOrCreate failed");
            }
        }.run, .{ &ctx.sm, keys[t], &sessions[t] });
    }

    for (handles) |h| h.join();

    // All sessions should be distinct
    for (0..num_threads) |i| {
        for (i + 1..num_threads) |j| {
            try testing.expect(sessions[i] != sessions[j]);
        }
    }
    try testing.expectEqual(@as(usize, num_threads), ctx.sm.sessionCount());
}

test "concurrent processMessage different keys — no crash" {
    var mock = MockProvider{ .response = "concurrent ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const num_threads = 4;
    var handles: [num_threads]std.Thread = undefined;
    var key_bufs: [num_threads][16]u8 = undefined;
    var keys: [num_threads][]const u8 = undefined;

    for (0..num_threads) |t| {
        keys[t] = std.fmt.bufPrint(&key_bufs[t], "conc:{d}", .{t}) catch "?";
        handles[t] = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, struct {
            fn run(mgr: *SessionManager, key: []const u8, alloc: Allocator) void {
                for (0..3) |_| {
                    const resp = mgr.processMessage("telegram", key, "hello") catch return;
                    alloc.free(resp);
                }
            }
        }.run, .{ &ctx.sm, keys[t], testing.allocator });
    }

    for (handles) |h| h.join();
    try testing.expectEqual(@as(usize, num_threads), ctx.sm.sessionCount());
}

// ---------------------------------------------------------------------------
// 5. Session consolidation tests
// ---------------------------------------------------------------------------

test "session last_consolidated defaults to zero" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const s = try ctx.sm.getOrCreate("telegram", "test:consolidation");
    try testing.expectEqual(@as(u64, 0), s.last_consolidated);
}

test "session initial state includes last_consolidated" {
    var mock = MockProvider{ .response = "ok" };
    const cfg = testConfig();
    var ctx = try testSessionManager(testing.allocator, &mock, &cfg);
    defer ctx.deinit(testing.allocator);

    const s = try ctx.sm.getOrCreate("telegram", "test:fields");
    try testing.expectEqual(@as(u64, 0), s.last_consolidated);
    try testing.expectEqual(@as(u64, 0), s.turn_count);
    try testing.expect(s.created_at > 0);
    try testing.expect(s.last_active > 0);
    try testing.expectEqualStrings("mock_agent", s.agent_id);
}
