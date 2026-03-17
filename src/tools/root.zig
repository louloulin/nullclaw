//! Tools module — agent tool integrations for LLM function calling.
//!
//! Provides a common Tool vtable, ToolResult/ToolSpec types, and implementations
//! for shell execution, file I/O, HTTP requests, git operations, memory tools,
//! scheduling, delegation, browser, and image tools.

const std = @import("std");
const Memory = @import("../memory/root.zig").Memory;

// ── JSON arg extraction helpers ─────────────────────────────────
// Used by all tool implementations to extract typed fields from
// the pre-parsed ObjectMap passed by the dispatcher.

pub const JsonObjectMap = std.json.ObjectMap;
pub const JsonValue = std.json.Value;
pub const hidden_session_key_arg = "__session_key";

pub fn getString(args: JsonObjectMap, key: []const u8) ?[]const u8 {
    const val = args.get(key) orelse return null;
    return switch (val) {
        .string => |s| s,
        else => null,
    };
}

pub fn getBool(args: JsonObjectMap, key: []const u8) ?bool {
    const val = args.get(key) orelse return null;
    return switch (val) {
        .bool => |b| b,
        else => null,
    };
}

pub fn getInt(args: JsonObjectMap, key: []const u8) ?i64 {
    const val = args.get(key) orelse return null;
    return switch (val) {
        .integer => |i| i,
        else => null,
    };
}

pub fn getFloat(args: JsonObjectMap, key: []const u8) ?f64 {
    const val = args.get(key) orelse return null;
    return switch (val) {
        .float => |f| f,
        .integer => |i| @floatFromInt(i),
        else => null,
    };
}

pub fn getValue(args: JsonObjectMap, key: []const u8) ?JsonValue {
    return args.get(key);
}

/// Test helper: parse a JSON string into a Parsed(Value) for use in tool tests.
/// The caller must `defer parsed.deinit()` and extract `.value.object` for the ObjectMap.
pub fn parseTestArgs(json_str: []const u8) !std.json.Parsed(JsonValue) {
    return std.json.parseFromSlice(JsonValue, std.testing.allocator, json_str, .{});
}

// Sub-modules
pub const shell = @import("shell.zig");
pub const file_read = @import("file_read.zig");
pub const file_write = @import("file_write.zig");
pub const file_edit = @import("file_edit.zig");
pub const http_request = @import("http_request.zig");
pub const git = @import("git.zig");
pub const memory_store = @import("memory_store.zig");
pub const memory_recall = @import("memory_recall.zig");
pub const memory_forget = @import("memory_forget.zig");
pub const schedule = @import("schedule.zig");
pub const delegate = @import("delegate.zig");
pub const browser = @import("browser.zig");
pub const image = @import("image.zig");
pub const composio = @import("composio.zig");
pub const screenshot = @import("screenshot.zig");
pub const camera = @import("camera.zig");
pub const screen_record = @import("screen_record.zig");
pub const tts = @import("tts.zig");
pub const whisper = @import("whisper.zig");
pub const wake_word = @import("wake_word.zig");
pub const talk_mode = @import("talk_mode.zig");
pub const browser_open = @import("browser_open.zig");
pub const plan_write = @import("plan_write.zig");
pub const hardware_info = @import("hardware_info.zig");
pub const hardware_memory = @import("hardware_memory.zig");
pub const cron_add = @import("cron_add.zig");
pub const cron_list = @import("cron_list.zig");
pub const cron_remove = @import("cron_remove.zig");
pub const cron_runs = @import("cron_runs.zig");
pub const cron_run = @import("cron_run.zig");
pub const cron_update = @import("cron_update.zig");
pub const message = @import("message.zig");
pub const agent_message = @import("agent_message.zig");
pub const pushover = @import("pushover.zig");
pub const schema = @import("schema.zig");
pub const web_search = @import("web_search.zig");
pub const web_fetch = @import("web_fetch.zig");
pub const file_append = @import("file_append.zig");
pub const spawn = @import("spawn.zig");
pub const i2c = @import("i2c.zig");
pub const spi = @import("spi.zig");
pub const path_security = @import("path_security.zig");
pub const process_util = @import("process_util.zig");
pub const canvas = @import("canvas.zig");
pub const tailscale = @import("tailscale.zig");
pub const location = @import("location.zig");

// Tool policy system
pub const policy = @import("policy.zig");

// ── Core types ──────────────────────────────────────────────────────

/// Result of a tool execution.
///
/// Ownership: `output` may be heap-allocated or a static literal.
/// Use `owned` field to determine if memory should be freed.
/// When `owned` is true, caller MUST free `output` with `allocator.free()`.
/// When `owned` is false, `output` is a static/literal and must NOT be freed.
/// Exception: `error_msg` follows the same rules (always owned if non-null).
pub const ToolResult = struct {
    success: bool,
    /// Output string. May be heap-allocated (owned=true) or static literal (owned=false).
    /// Caller MUST free with allocator.free() when owned=true.
    output: []const u8,
    /// Whether output is heap-allocated and owned by caller.
    /// When true, caller MUST free output. When false, output is a static literal.
    owned: bool = false,
    /// Heap-allocated error message owned by caller if non-null. Free with allocator.free().
    error_msg: ?[]const u8 = null,

    /// Create a success result with a static/literal output (do NOT free).
    pub fn ok(output: []const u8) ToolResult {
        return .{ .success = true, .output = output, .owned = false };
    }

    /// Create a success result with an owned/allocated output (MUST free).
    pub fn okOwned(output: []const u8) ToolResult {
        return .{ .success = true, .output = output, .owned = true };
    }

    /// Create a failure result with a static/literal error message (do NOT free).
    pub fn fail(err: []const u8) ToolResult {
        return .{ .success = false, .output = "", .error_msg = err, .owned = false };
    }

    /// Create a failure result with an owned/allocated error message (MUST free).
    pub fn failOwned(err: []const u8) ToolResult {
        return .{ .success = false, .output = "", .error_msg = err, .owned = true };
    }

    /// Free owned memory (output and error_msg).
    /// Should be called by the caller after processing the result.
    pub fn deinit(self: *const ToolResult, allocator: std.mem.Allocator) void {
        if (self.owned and self.output.len > 0) {
            allocator.free(@constCast(self.output));
        }
        if (self.error_msg) |msg| {
            allocator.free(@constCast(msg));
        }
    }
};

/// Description of a tool for the LLM (function calling schema)
pub const ToolSpec = struct {
    name: []const u8,
    description: []const u8,
    parameters_json: []const u8,
};

/// Tool vtable — implement for any capability.
/// Uses Zig's type-erased interface pattern.
pub const Tool = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        execute: *const fn (ptr: *anyopaque, allocator: std.mem.Allocator, args: JsonObjectMap) anyerror!ToolResult,
        name: *const fn (ptr: *anyopaque) []const u8,
        description: *const fn (ptr: *anyopaque) []const u8,
        parameters_json: *const fn (ptr: *anyopaque) []const u8,
        deinit: *const fn (ptr: *anyopaque, allocator: std.mem.Allocator) void,
    };

    pub fn execute(self: Tool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        return self.vtable.execute(self.ptr, allocator, args);
    }

    pub fn name(self: Tool) []const u8 {
        return self.vtable.name(self.ptr);
    }

    pub fn description(self: Tool) []const u8 {
        return self.vtable.description(self.ptr);
    }

    pub fn parametersJson(self: Tool) []const u8 {
        return self.vtable.parameters_json(self.ptr);
    }

    pub fn deinit(self: Tool, allocator: std.mem.Allocator) void {
        self.vtable.deinit(self.ptr, allocator);
    }

    pub fn spec(self: Tool) ToolSpec {
        return .{
            .name = self.name(),
            .description = self.description(),
            .parameters_json = self.parametersJson(),
        };
    }
};

/// Generate a Tool.VTable from a tool struct type at comptime.
///
/// The type T must declare:
///   - `pub const tool_name: []const u8`
///   - `pub const tool_description: []const u8`
///   - `pub const tool_params: []const u8`
///   - `fn execute(self: *T, allocator: Allocator, args: JsonObjectMap) anyerror!ToolResult`
pub fn ToolVTable(comptime T: type) Tool.VTable {
    return .{
        .execute = &struct {
            fn f(ptr: *anyopaque, allocator: std.mem.Allocator, args: JsonObjectMap) anyerror!ToolResult {
                const self: *T = @ptrCast(@alignCast(ptr));
                return self.execute(allocator, args);
            }
        }.f,
        .name = &struct {
            fn f(_: *anyopaque) []const u8 {
                return T.tool_name;
            }
        }.f,
        .description = &struct {
            fn f(_: *anyopaque) []const u8 {
                return T.tool_description;
            }
        }.f,
        .parameters_json = &struct {
            fn f(_: *anyopaque) []const u8 {
                return T.tool_params;
            }
        }.f,
        .deinit = &struct {
            fn f(ptr: *anyopaque, allocator: std.mem.Allocator) void {
                const self: *T = @ptrCast(@alignCast(ptr));
                // Check if the type has a custom deinit method
                if (@hasDecl(T, "deinit")) {
                    self.deinit();
                }
                allocator.destroy(self);
            }
        }.f,
    };
}

/// Comptime check that a type correctly implements the Tool interface.
pub fn assertToolInterface(comptime T: type) void {
    if (!@hasDecl(T, "tool")) @compileError(@typeName(T) ++ " missing tool() method");
    if (!@hasDecl(T, "vtable")) @compileError(@typeName(T) ++ " missing vtable constant");
    const vt = T.vtable;
    _ = vt.execute;
    _ = vt.name;
    _ = vt.description;
    _ = vt.parameters_json;
    _ = vt.deinit;
}

/// Create the default tool set (shell, file_read, file_write).
pub fn defaultTools(
    allocator: std.mem.Allocator,
    workspace_dir: []const u8,
) ![]Tool {
    return defaultToolsWithPaths(allocator, workspace_dir, &.{});
}

/// Create the default tool set with additional allowed paths.
pub fn defaultToolsWithPaths(
    allocator: std.mem.Allocator,
    workspace_dir: []const u8,
    allowed_paths: []const []const u8,
) ![]Tool {
    var list: std.ArrayList(Tool) = .{};
    errdefer list.deinit(allocator);

    const st = try allocator.create(shell.ShellTool);
    st.* = .{ .workspace_dir = workspace_dir, .allowed_paths = allowed_paths };
    try list.append(allocator, st.tool());

    const ft = try allocator.create(file_read.FileReadTool);
    ft.* = .{ .workspace_dir = workspace_dir, .allowed_paths = allowed_paths };
    try list.append(allocator, ft.tool());

    const wt = try allocator.create(file_write.FileWriteTool);
    wt.* = .{ .workspace_dir = workspace_dir, .allowed_paths = allowed_paths };
    try list.append(allocator, wt.tool());

    const et = try allocator.create(file_edit.FileEditTool);
    et.* = .{ .workspace_dir = workspace_dir, .allowed_paths = allowed_paths };
    try list.append(allocator, et.tool());

    return list.toOwnedSlice(allocator);
}

/// Create all tools including optional ones.
pub fn allTools(
    allocator: std.mem.Allocator,
    workspace_dir: []const u8,
    opts: struct {
        http_enabled: bool = false,
        browser_enabled: bool = false,
        screenshot_enabled: bool = false,
        camera_enabled: bool = false,
        screen_record_enabled: bool = false,
        tts_enabled: bool = false,
        tts_api_key: ?[]const u8 = null,
        whisper_enabled: bool = false,
        whisper_api_key: ?[]const u8 = null,
        wake_word_enabled: bool = false,
        wake_word_access_key: ?[]const u8 = null,
        talk_mode_enabled: bool = false,
        talk_mode_openai_key: ?[]const u8 = null,
        talk_mode_elevenlabs_key: ?[]const u8 = null,
        talk_mode_porcupine_key: ?[]const u8 = null,
        composio_api_key: ?[]const u8 = null,
        browser_open_domains: ?[]const []const u8 = null,
        hardware_boards: ?[]const []const u8 = null,
        mcp_tools: ?[]const Tool = null,
        agents: ?[]const @import("../config.zig").NamedAgentConfig = null,
        fallback_api_key: ?[]const u8 = null,
        delegate_depth: u32 = 0,
        subagent_manager: ?*@import("../subagent.zig").SubagentManager = null,
        /// Agent messenger for inter-agent communication
        agent_messenger: ?*@import("../agent/messaging.zig").AgentMessenger = null,
        /// Agent ID for this agent (used for inter-agent messaging)
        agent_id: ?[]const u8 = null,
        allowed_paths: []const []const u8 = &.{},
        tools_config: @import("../config.zig").ToolsConfig = .{},
        policy: ?*const @import("../security/policy.zig").SecurityPolicy = null,
        /// Event bus for canvas tools (optional, enables canvas_push/canvas_clear)
        event_bus: ?*@import("../bus.zig").Bus = null,
        /// Enable Tailscale serve/funnel tools
        tailscale_enabled: bool = false,
        /// Enable location services (IP-based geolocation, device location)
        location_enabled: bool = true,
        /// Optional live memory backend for memory_* tool wiring
        memory: ?Memory = null,
    },
) ![]Tool {
    var list: std.ArrayList(Tool) = .{};
    errdefer list.deinit(allocator);

    // Core tools with workspace_dir + allowed_paths + tools_config limits
    const tc = opts.tools_config;

    const st = try allocator.create(shell.ShellTool);
    st.* = .{
        .workspace_dir = workspace_dir,
        .allowed_paths = opts.allowed_paths,
        .timeout_ns = tc.shell_timeout_secs * std.time.ns_per_s,
        .max_output_bytes = tc.shell_max_output_bytes,
        .policy = opts.policy,
    };
    try list.append(allocator, st.tool());

    const ft = try allocator.create(file_read.FileReadTool);
    ft.* = .{ .workspace_dir = workspace_dir, .allowed_paths = opts.allowed_paths, .max_file_size = tc.max_file_size_bytes };
    try list.append(allocator, ft.tool());

    const wt = try allocator.create(file_write.FileWriteTool);
    wt.* = .{ .workspace_dir = workspace_dir, .allowed_paths = opts.allowed_paths };
    try list.append(allocator, wt.tool());

    const et2 = try allocator.create(file_edit.FileEditTool);
    et2.* = .{ .workspace_dir = workspace_dir, .allowed_paths = opts.allowed_paths, .max_file_size = tc.max_file_size_bytes };
    try list.append(allocator, et2.tool());

    // Planning tool (Phase 3.3.1 - pi-mono philosophy: write plans to files)
    const pwt = try allocator.create(plan_write.PlanWriterTool);
    pwt.* = .{ .workspace_dir = workspace_dir };
    try list.append(allocator, pwt.tool());

    const gt = try allocator.create(git.GitTool);
    gt.* = .{ .workspace_dir = workspace_dir };
    try list.append(allocator, gt.tool());

    // Tools without workspace_dir
    const it = try allocator.create(image.ImageInfoTool);
    it.* = .{};
    try list.append(allocator, it.tool());

    // Memory tools (work gracefully without a backend)
    const mst = try allocator.create(memory_store.MemoryStoreTool);
    mst.* = .{ .memory = opts.memory };
    try list.append(allocator, mst.tool());

    const mrt = try allocator.create(memory_recall.MemoryRecallTool);
    mrt.* = .{ .memory = opts.memory };
    try list.append(allocator, mrt.tool());

    const mft = try allocator.create(memory_forget.MemoryForgetTool);
    mft.* = .{ .memory = opts.memory };
    try list.append(allocator, mft.tool());

    // Delegate and schedule tools
    const dlt = try allocator.create(delegate.DelegateTool);
    dlt.* = .{
        .agents = opts.agents orelse &.{},
        .fallback_api_key = opts.fallback_api_key,
        .depth = opts.delegate_depth,
    };
    try list.append(allocator, dlt.tool());

    const scht = try allocator.create(schedule.ScheduleTool);
    scht.* = .{};
    try list.append(allocator, scht.tool());

    // Spawn tool (async subagent)
    const sp = try allocator.create(spawn.SpawnTool);
    sp.* = .{ .manager = opts.subagent_manager };
    try list.append(allocator, sp.tool());

    // Spawn batch tool (parallel subagents)
    const sbt = try allocator.create(spawn.SpawnBatchTool);
    sbt.* = .{ .manager = opts.subagent_manager };
    try list.append(allocator, sbt.tool());

    // Wait for batch tool
    const wft = try allocator.create(spawn.WaitForBatchTool);
    wft.* = .{ .manager = opts.subagent_manager };
    try list.append(allocator, wft.tool());

    // Batch status tool
    const bst = try allocator.create(spawn.GetBatchStatusTool);
    bst.* = .{ .manager = opts.subagent_manager };
    try list.append(allocator, bst.tool());

    // Agent messaging tools (inter-agent communication)
    if (opts.agent_messenger != null and opts.agent_id != null) {
        const amt = try allocator.create(agent_message.AgentMessageTool);
        amt.* = .{
            .messenger = opts.agent_messenger,
            .self_agent_id = opts.agent_id,
        };
        try list.append(allocator, amt.tool());

        const art = try allocator.create(agent_message.AgentReceiveTool);
        art.* = .{
            .messenger = opts.agent_messenger,
            .self_agent_id = opts.agent_id,
        };
        try list.append(allocator, art.tool());
    }

    if (opts.http_enabled) {
        const ht = try allocator.create(http_request.HttpRequestTool);
        ht.* = .{};
        try list.append(allocator, ht.tool());
    }

    if (opts.browser_enabled) {
        const bt = try allocator.create(browser.BrowserTool);
        bt.* = .{};
        try list.append(allocator, bt.tool());
    }

    if (opts.screenshot_enabled) {
        const sst = try allocator.create(screenshot.ScreenshotTool);
        sst.* = .{ .workspace_dir = workspace_dir };
        try list.append(allocator, sst.tool());
    }

    if (opts.camera_enabled) {
        const camt = try allocator.create(camera.CameraTool);
        camt.* = .{ .workspace_dir = workspace_dir };
        try list.append(allocator, camt.tool());
    }

    if (opts.screen_record_enabled) {
        const srt = try allocator.create(screen_record.ScreenRecordTool);
        srt.* = .{ .workspace_dir = workspace_dir };
        try list.append(allocator, srt.tool());
    }

    if (opts.tts_enabled) {
        const ttst = try allocator.create(tts.TtsTool);
        ttst.* = .{ .workspace_dir = workspace_dir, .api_key = opts.tts_api_key };
        try list.append(allocator, ttst.tool());
    }

    if (opts.whisper_enabled) {
        const wht = try allocator.create(whisper.WhisperTool);
        wht.* = .{ .workspace_dir = workspace_dir, .api_key = opts.whisper_api_key };
        try list.append(allocator, wht.tool());
    }

    if (opts.wake_word_enabled) {
        const wwt = try allocator.create(wake_word.WakeWordTool);
        wwt.* = .{ .workspace_dir = workspace_dir, .access_key = opts.wake_word_access_key };
        try list.append(allocator, wwt.tool());
    }

    if (opts.talk_mode_enabled) {
        const tmt = try allocator.create(talk_mode.TalkModeTool);
        tmt.* = .{
            .workspace_dir = workspace_dir,
            .openai_api_key = opts.talk_mode_openai_key,
            .elevenlabs_api_key = opts.talk_mode_elevenlabs_key,
            .porcupine_access_key = opts.talk_mode_porcupine_key,
        };
        try list.append(allocator, tmt.tool());
    }

    if (opts.composio_api_key) |api_key| {
        const ct = try allocator.create(composio.ComposioTool);
        ct.* = .{ .api_key = api_key, .entity_id = "default" };
        try list.append(allocator, ct.tool());
    }

    if (opts.browser_open_domains) |domains| {
        const bot = try allocator.create(browser_open.BrowserOpenTool);
        bot.* = .{ .allowed_domains = domains };
        try list.append(allocator, bot.tool());
    }

    if (opts.hardware_boards) |boards| {
        const hbi = try allocator.create(hardware_info.HardwareBoardInfoTool);
        hbi.* = .{ .boards = boards };
        try list.append(allocator, hbi.tool());

        const hmt = try allocator.create(hardware_memory.HardwareMemoryTool);
        hmt.* = .{ .boards = boards };
        try list.append(allocator, hmt.tool());

        const i2ct = try allocator.create(i2c.I2cTool);
        i2ct.* = .{};
        try list.append(allocator, i2ct.tool());
    }

    // Canvas tools (for A2UI protocol)
    if (opts.event_bus) |event_bus| {
        const cpt = try allocator.create(canvas.CanvasTool);
        cpt.* = .{ .event_bus = event_bus };
        try list.append(allocator, cpt.tool());

        const cct = try allocator.create(canvas.CanvasClearTool);
        cct.* = .{ .event_bus = event_bus };
        try list.append(allocator, cct.tool());
    }

    // Tailscale tunnel tools
    if (opts.tailscale_enabled) {
        const tst = try allocator.create(tailscale.TailscaleTool);
        tst.* = .{ .workspace_dir = workspace_dir };
        try list.append(allocator, tst.tool());
    }

    // Location services (IP geolocation, device GPS)
    if (opts.location_enabled) {
        const lt = try allocator.create(location.LocationTool);
        lt.* = .{};
        try list.append(allocator, lt.tool());

        const devloc = try allocator.create(location.DeviceLocationTool);
        devloc.* = .{};
        try list.append(allocator, devloc.tool());
    }

    // MCP tools (pre-initialized externally)
    if (opts.mcp_tools) |mt| {
        for (mt) |t| {
            try list.append(allocator, t);
        }
    }

    return list.toOwnedSlice(allocator);
}

/// Create restricted tool set for subagents.
/// Includes: shell, file_read, file_write, file_edit, git, http (if enabled).
/// Excludes: message, spawn, delegate, schedule, memory, composio, browser —
/// to prevent infinite loops and cross-channel side effects.
pub fn subagentTools(
    allocator: std.mem.Allocator,
    workspace_dir: []const u8,
    opts: struct {
        http_enabled: bool = false,
        allowed_paths: []const []const u8 = &.{},
        policy: ?*const @import("../security/policy.zig").SecurityPolicy = null,
    },
) ![]Tool {
    var list: std.ArrayList(Tool) = .{};
    errdefer list.deinit(allocator);

    const st = try allocator.create(shell.ShellTool);
    st.* = .{ .workspace_dir = workspace_dir, .allowed_paths = opts.allowed_paths, .policy = opts.policy };
    try list.append(allocator, st.tool());

    const ft = try allocator.create(file_read.FileReadTool);
    ft.* = .{ .workspace_dir = workspace_dir, .allowed_paths = opts.allowed_paths };
    try list.append(allocator, ft.tool());

    const wt = try allocator.create(file_write.FileWriteTool);
    wt.* = .{ .workspace_dir = workspace_dir, .allowed_paths = opts.allowed_paths };
    try list.append(allocator, wt.tool());

    const et = try allocator.create(file_edit.FileEditTool);
    et.* = .{ .workspace_dir = workspace_dir, .allowed_paths = opts.allowed_paths };
    try list.append(allocator, et.tool());

    const gt = try allocator.create(git.GitTool);
    gt.* = .{ .workspace_dir = workspace_dir };
    try list.append(allocator, gt.tool());

    if (opts.http_enabled) {
        const ht = try allocator.create(http_request.HttpRequestTool);
        ht.* = .{};
        try list.append(allocator, ht.tool());
    }

    return list.toOwnedSlice(allocator);
}

/// Filter tools based on a policy pipeline.
///
/// Returns a list of tools that pass policy checks (not hidden/denied).
/// The caller is responsible for freeing the returned slice and its tool names.
pub fn filterToolsByPolicy(
    allocator: std.mem.Allocator,
    tools: []const Tool,
    policy_pipeline: *policy.ToolPolicyPipeline,
    ctx: *policy.Context,
) ![]Tool {
    var filtered: std.ArrayList(Tool) = .{};

    for (tools) |tool| {
        const decision = try policy_pipeline.check(tool.name(), ctx);

        // Skip hidden or denied tools
        if (decision == .hide or decision == .deny) {
            continue;
        }

        try filtered.append(allocator, tool);
    }

    return filtered.toOwnedSlice(allocator);
}

/// Free all tools in a slice.
///
/// Calls each tool's deinit method and then frees the tool allocation.
/// After calling this, the tools slice should not be used.
pub fn freeTools(allocator: std.mem.Allocator, tools: []const Tool) void {
    for (tools) |tool| {
        tool.deinit(allocator);
    }
    if (tools.len > 0) {
        allocator.free(@constCast(tools));
    }
}

// ── Tests ───────────────────────────────────────────────────────────

test "getString returns unescaped newlines and tabs" {
    const parsed = try parseTestArgs("{\"content\":\"line1\\nline2\\ttab\"}");
    defer parsed.deinit();
    const val = getString(parsed.value.object, "content").?;
    try std.testing.expectEqualStrings("line1\nline2\ttab", val);
}

test "getString returns unescaped quotes and backslashes" {
    const parsed = try parseTestArgs("{\"s\":\"say \\\"hello\\\" path\\\\dir\"}");
    defer parsed.deinit();
    const val = getString(parsed.value.object, "s").?;
    try std.testing.expectEqualStrings("say \"hello\" path\\dir", val);
}

test "getString returns unescaped unicode" {
    // \u0041 = A, \u00c9 = É
    const parsed = try parseTestArgs("{\"s\":\"\\u0041BC \\u00c9\\u00f6\\u00fc\\u00e4\\u00e8\"}");
    defer parsed.deinit();
    const val = getString(parsed.value.object, "s").?;
    try std.testing.expectEqualStrings("ABC Éöüäè", val);
}

test "getString returns unescaped shell script content" {
    const parsed = try parseTestArgs("{\"content\":\"#!/bin/bash\\necho \\\"hello\\\"\\nexit 0\"}");
    defer parsed.deinit();
    const val = getString(parsed.value.object, "content").?;
    try std.testing.expectEqualStrings("#!/bin/bash\necho \"hello\"\nexit 0", val);
}

test "getString returns null for missing key" {
    const parsed = try parseTestArgs("{\"other\":\"val\"}");
    defer parsed.deinit();
    try std.testing.expect(getString(parsed.value.object, "content") == null);
}

test "getString returns null for non-string value" {
    const parsed = try parseTestArgs("{\"count\":42}");
    defer parsed.deinit();
    try std.testing.expect(getString(parsed.value.object, "count") == null);
}

test "getBool extracts boolean values" {
    const parsed = try parseTestArgs("{\"a\":true,\"b\":false}");
    defer parsed.deinit();
    try std.testing.expectEqual(@as(?bool, true), getBool(parsed.value.object, "a"));
    try std.testing.expectEqual(@as(?bool, false), getBool(parsed.value.object, "b"));
    try std.testing.expect(getBool(parsed.value.object, "missing") == null);
}

test "getInt extracts integer values" {
    const parsed = try parseTestArgs("{\"n\":42,\"neg\":-5}");
    defer parsed.deinit();
    try std.testing.expectEqual(@as(?i64, 42), getInt(parsed.value.object, "n"));
    try std.testing.expectEqual(@as(?i64, -5), getInt(parsed.value.object, "neg"));
    try std.testing.expect(getInt(parsed.value.object, "missing") == null);
}

test "getFloat extracts float values" {
    const parsed = try parseTestArgs("{\"x\":3.14,\"y\":0.5,\"z\":-2.5}");
    defer parsed.deinit();
    try std.testing.expectEqual(@as(?f64, 3.14), getFloat(parsed.value.object, "x"));
    try std.testing.expectEqual(@as(?f64, 0.5), getFloat(parsed.value.object, "y"));
    try std.testing.expectEqual(@as(?f64, -2.5), getFloat(parsed.value.object, "z"));
    try std.testing.expect(getFloat(parsed.value.object, "missing") == null);
}

test "getFloat converts integer to float" {
    const parsed = try parseTestArgs("{\"int_val\":42}");
    defer parsed.deinit();
    try std.testing.expectEqual(@as(?f64, 42.0), getFloat(parsed.value.object, "int_val"));
}

test "tool result ok" {
    const r = ToolResult.ok("hello");
    try std.testing.expect(r.success);
    try std.testing.expectEqualStrings("hello", r.output);
    try std.testing.expect(r.error_msg == null);
}

test "tool result fail" {
    const r = ToolResult.fail("boom");
    try std.testing.expect(!r.success);
    try std.testing.expectEqualStrings("", r.output);
    try std.testing.expectEqualStrings("boom", r.error_msg.?);
}

test "default tools returns four" {
    const tools = try defaultTools(std.testing.allocator, "/tmp/yc_test");
    defer freeTools(std.testing.allocator, tools);
    try std.testing.expectEqual(@as(usize, 4), tools.len);

    // Verify names
    try std.testing.expectEqualStrings("shell", tools[0].name());
    try std.testing.expectEqualStrings("file_read", tools[1].name());
    try std.testing.expectEqualStrings("file_write", tools[2].name());
    try std.testing.expectEqualStrings("file_edit", tools[3].name());
}

test "all tools has descriptions" {
    const tools = try defaultTools(std.testing.allocator, "/tmp/yc_test");
    defer freeTools(std.testing.allocator, tools);
    for (tools) |t| {
        try std.testing.expect(t.description().len > 0);
    }
}

test "all tools have parameter schemas" {
    const tools = try defaultTools(std.testing.allocator, "/tmp/yc_test");
    defer freeTools(std.testing.allocator, tools);
    for (tools) |t| {
        const json = t.parametersJson();
        try std.testing.expect(json.len > 0);
        // Should be valid JSON object
        try std.testing.expect(json[0] == '{');
    }
}

test "tool spec generation" {
    const tools = try defaultTools(std.testing.allocator, "/tmp/yc_test");
    defer freeTools(std.testing.allocator, tools);
    for (tools) |t| {
        const s = t.spec();
        try std.testing.expectEqualStrings(t.name(), s.name);
        try std.testing.expectEqualStrings(t.description(), s.description);
        try std.testing.expect(s.parameters_json.len > 0);
    }
}

test "all tools includes extras when enabled" {
    const tools = try allTools(std.testing.allocator, "/tmp/yc_test", .{
        .http_enabled = true,
        .browser_enabled = true,
    });
    defer freeTools(std.testing.allocator, tools);
    // shell + file_read + file_write + file_edit + plan_write + git + image_info
    // + memory_store + memory_recall + memory_forget + delegate + schedule
    // + spawn + spawn_batch + wait_for_batch + batch_status
    // + http_request + browser + location + device_location = 20
    try std.testing.expectEqual(@as(usize, 20), tools.len);
}

test "all tools excludes extras when disabled" {
    const tools = try allTools(std.testing.allocator, "/tmp/yc_test", .{});
    defer freeTools(std.testing.allocator, tools);
    // shell + file_read + file_write + file_edit + plan_write + git + image_info
    // + memory_store + memory_recall + memory_forget + delegate + schedule
    // + spawn + spawn_batch + wait_for_batch + batch_status
    // + location + device_location = 18
    try std.testing.expectEqual(@as(usize, 18), tools.len);
}

test "all tools includes agent messaging tools only when messenger and agent id are set" {
    var messenger = try @import("../agent/messaging.zig").AgentMessenger.init(std.testing.allocator);
    defer messenger.deinit();

    const without_agent_id = try allTools(std.testing.allocator, "/tmp/yc_test", .{
        .agent_messenger = &messenger,
    });
    defer freeTools(std.testing.allocator, without_agent_id);
    try std.testing.expectEqual(@as(usize, 18), without_agent_id.len);

    const with_agent_id = try allTools(std.testing.allocator, "/tmp/yc_test", .{
        .agent_messenger = &messenger,
        .agent_id = "agent-1",
    });
    defer freeTools(std.testing.allocator, with_agent_id);
    try std.testing.expectEqual(@as(usize, 20), with_agent_id.len);

    var saw_send = false;
    var saw_receive = false;
    for (with_agent_id) |tool| {
        if (std.mem.eql(u8, tool.name(), "agent_message")) saw_send = true;
        if (std.mem.eql(u8, tool.name(), "agent_receive")) saw_receive = true;
    }
    try std.testing.expect(saw_send);
    try std.testing.expect(saw_receive);
}

test "all tools wires provided backend into memory tools" {
    var backend = @import("../memory/root.zig").NoneMemory.init();
    defer backend.deinit();

    const tools = try allTools(std.testing.allocator, "/tmp/yc_test", .{
        .memory = backend.memory(),
    });
    defer freeTools(std.testing.allocator, tools);

    var saw_configured_recall = false;
    for (tools) |tool| {
        if (!std.mem.eql(u8, tool.name(), "memory_recall")) continue;

        const parsed = try parseTestArgs("{\"query\":\"session test\"}");
        defer parsed.deinit();

        const result = try tool.execute(std.testing.allocator, parsed.value.object);
        defer result.deinit(std.testing.allocator);

        try std.testing.expect(result.success);
        try std.testing.expect(std.mem.indexOf(u8, result.output, "not configured") == null);
        try std.testing.expect(std.mem.indexOf(u8, result.output, "No memories found") != null);
        saw_configured_recall = true;
    }

    try std.testing.expect(saw_configured_recall);
}

test {
    @import("std").testing.refAllDecls(@This());
}
