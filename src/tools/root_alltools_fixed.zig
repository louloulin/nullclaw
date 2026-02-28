// This is the updated allTools function for src/tools/root.zig
// It tracks allocations to fix memory leaks

/// Create all tools including optional ones.
/// Returns AllocatedTools struct for proper cleanup (call .deinit() when done)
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
        allowed_paths: []const []const u8 = &.{},
        tools_config: @import("../config.zig").ToolsConfig = .{},
        policy: ?*const @import("../security/policy.zig").SecurityPolicy = null,
        /// Event bus for canvas tools (optional, enables canvas_push/canvas_clear)
        event_bus: ?*@import("../bus.zig").Bus = null,
        /// Enable Tailscale serve/funnel tools
        tailscale_enabled: bool = false,
        /// Enable location services (IP-based geolocation, device location)
        location_enabled: bool = true,
    },
) !AllocatedTools {
    var tool_allocations = std.ArrayList(anyopaque).init(allocator);
    errdefer {
        for (tool_allocations.items) |alloc| {
            allocator.destroy(@as(*anyopaque, @ptrCast(@alignCast(alloc))));
        }
        tool_allocations.deinit();
    }

    var list: std.ArrayList(Tool) = .{};
    errdefer list.deinit(allocator);

    // Helper inline function to create and track tool allocation
    inline fn createTrack(comptime T: type, allocator: std.mem.Allocator, init: T, allocations: *std.ArrayList(anyopaque)) !*T {
        const ptr = try allocator.create(T);
        ptr.* = init;
        try allocations.append(@ptrCast(ptr));
        return ptr;
    }

    // Core tools with workspace_dir + allowed_paths + tools_config limits
    const tc = opts.tools_config;

    {
        const st = try createTrack(shell.ShellTool, allocator, .{
            .workspace_dir = workspace_dir,
            .allowed_paths = opts.allowed_paths,
            .timeout_ns = tc.shell_timeout_secs * std.time.ns_per_s,
            .max_output_bytes = tc.shell_max_output_bytes,
            .policy = opts.policy,
        }, &tool_allocations);
        try list.append(allocator, st.tool());
    }

    {
        const ft = try createTrack(file_read.FileReadTool, allocator, .{
            .workspace_dir = workspace_dir,
            .allowed_paths = opts.allowed_paths,
            .max_file_size = tc.max_file_size_bytes
        }, &tool_allocations);
        try list.append(allocator, ft.tool());
    }

    {
        const wt = try createTrack(file_write.FileWriteTool, allocator, .{
            .workspace_dir = workspace_dir,
            .allowed_paths = opts.allowed_paths
        }, &tool_allocations);
        try list.append(allocator, wt.tool());
    }

    {
        const et2 = try createTrack(file_edit.FileEditTool, allocator, .{
            .workspace_dir = workspace_dir,
            .allowed_paths = opts.allowed_paths,
            .max_file_size = tc.max_file_size_bytes
        }, &tool_allocations);
        try list.append(allocator, et2.tool());
    }

    // Planning tool (Phase 3.3.1 - pi-mono philosophy: write plans to files)
    {
        const pwt = try createTrack(plan_write.PlanWriterTool, allocator, .{
            .workspace_dir = workspace_dir
        }, &tool_allocations);
        try list.append(allocator, pwt.tool());
    }

    {
        const gt = try createTrack(git.GitTool, allocator, .{
            .workspace_dir = workspace_dir
        }, &tool_allocations);
        try list.append(allocator, gt.tool());
    }

    // Tools without workspace_dir
    {
        const it = try createTrack(image.ImageInfoTool, allocator, .{}, &tool_allocations);
        try list.append(allocator, it.tool());
    }

    // Memory tools (work gracefully without a backend)
    {
        const mst = try createTrack(memory_store.MemoryStoreTool, allocator, .{}, &tool_allocations);
        try list.append(allocator, mst.tool());
    }

    {
        const mrt = try createTrack(memory_recall.MemoryRecallTool, allocator, .{}, &tool_allocations);
        try list.append(allocator, mrt.tool());
    }

    {
        const mft = try createTrack(memory_forget.MemoryForgetTool, allocator, .{}, &tool_allocations);
        try list.append(allocator, mft.tool());
    }

    // Delegate and schedule tools
    {
        const dlt = try createTrack(delegate.DelegateTool, allocator, .{
            .agents = opts.agents orelse &.{},
            .fallback_api_key = opts.fallback_api_key,
            .depth = opts.delegate_depth,
        }, &tool_allocations);
        try list.append(allocator, dlt.tool());
    }

    {
        const scht = try createTrack(schedule.ScheduleTool, allocator, .{}, &tool_allocations);
        try list.append(allocator, scht.tool());
    }

    // Spawn tool (async subagent)
    {
        const sp = try createTrack(spawn.SpawnTool, allocator, .{
            .manager = opts.subagent_manager
        }, &tool_allocations);
        try list.append(allocator, sp.tool());
    }

    if (opts.http_enabled) {
        const ht = try createTrack(http_request.HttpRequestTool, allocator, .{}, &tool_allocations);
        try list.append(allocator, ht.tool());
    }

    if (opts.browser_enabled) {
        const bt = try createTrack(browser.BrowserTool, allocator, .{}, &tool_allocations);
        try list.append(allocator, bt.tool());
    }

    if (opts.screenshot_enabled) {
        const sst = try createTrack(screenshot.ScreenshotTool, allocator, .{
            .workspace_dir = workspace_dir
        }, &tool_allocations);
        try list.append(allocator, sst.tool());
    }

    if (opts.camera_enabled) {
        const camt = try createTrack(camera.CameraTool, allocator, .{
            .workspace_dir = workspace_dir
        }, &tool_allocations);
        try list.append(allocator, camt.tool());
    }

    if (opts.screen_record_enabled) {
        const srt = try createTrack(screen_record.ScreenRecordTool, allocator, .{
            .workspace_dir = workspace_dir
        }, &tool_allocations);
        try list.append(allocator, srt.tool());
    }

    if (opts.tts_enabled) {
        const ttst = try createTrack(tts.TtsTool, allocator, .{
            .workspace_dir = workspace_dir,
            .api_key = opts.tts_api_key
        }, &tool_allocations);
        try list.append(allocator, ttst.tool());
    }

    if (opts.whisper_enabled) {
        const wht = try createTrack(whisper.WhisperTool, allocator, .{
            .workspace_dir = workspace_dir,
            .api_key = opts.whisper_api_key
        }, &tool_allocations);
        try list.append(allocator, wht.tool());
    }

    if (opts.wake_word_enabled) {
        const wwt = try createTrack(wake_word.WakeWordTool, allocator, .{
            .workspace_dir = workspace_dir,
            .access_key = opts.wake_word_access_key
        }, &tool_allocations);
        try list.append(allocator, wwt.tool());
    }

    if (opts.talk_mode_enabled) {
        const tmt = try createTrack(talk_mode.TalkModeTool, allocator, .{
            .workspace_dir = workspace_dir,
            .openai_api_key = opts.talk_mode_openai_key,
            .elevenlabs_api_key = opts.talk_mode_elevenlabs_key,
            .porcupine_access_key = opts.talk_mode_porcupine_key,
        }, &tool_allocations);
        try list.append(allocator, tmt.tool());
    }

    if (opts.composio_api_key) |api_key| {
        const ct = try createTrack(composio.ComposioTool, allocator, .{
            .api_key = api_key,
            .entity_id = "default"
        }, &tool_allocations);
        try list.append(allocator, ct.tool());
    }

    if (opts.browser_open_domains) |domains| {
        const bot = try createTrack(browser_open.BrowserOpenTool, allocator, .{
            .allowed_domains = domains
        }, &tool_allocations);
        try list.append(allocator, bot.tool());
    }

    if (opts.hardware_boards) |boards| {
        const hbi = try createTrack(hardware_info.HardwareBoardInfoTool, allocator, .{
            .boards = boards
        }, &tool_allocations);
        try list.append(allocator, hbi.tool());

        const hmt = try createTrack(hardware_memory.HardwareMemoryTool, allocator, .{
            .boards = boards
        }, &tool_allocations);
        try list.append(allocator, hmt.tool());

        const i2ct = try createTrack(i2c.I2cTool, allocator, .{}, &tool_allocations);
        try list.append(allocator, i2ct.tool());
    }

    // Canvas tools (for A2UI protocol)
    if (opts.event_bus) |event_bus| {
        const cpt = try createTrack(canvas.CanvasTool, allocator, .{
            .event_bus = event_bus
        }, &tool_allocations);
        try list.append(allocator, cpt.tool());

        const cct = try createTrack(canvas.CanvasClearTool, allocator, .{
            .event_bus = event_bus
        }, &tool_allocations);
        try list.append(allocator, cct.tool());
    }

    // Tailscale tunnel tools
    if (opts.tailscale_enabled) {
        const tst = try createTrack(tailscale.TailscaleTool, allocator, .{
            .workspace_dir = workspace_dir
        }, &tool_allocations);
        try list.append(allocator, tst.tool());
    }

    // Location services (IP geolocation, device GPS)
    if (opts.location_enabled) {
        const lt = try createTrack(location.LocationTool, allocator, .{}, &tool_allocations);
        try list.append(allocator, lt.tool());

        const devloc = try createTrack(location.DeviceLocationTool, allocator, .{}, &tool_allocations);
        try list.append(allocator, devloc.tool());
    }

    // MCP tools (pre-initialized externally)
    if (opts.mcp_tools) |mt| {
        for (mt) |t| {
            try list.append(allocator, t);
        }
    }

    return .{
        .tools = try list.toOwnedSlice(allocator),
        .allocations = try tool_allocations.toOwnedSlice(allocator),
    };
}
