const std = @import("std");
const Config = @import("config.zig").Config;
const version = @import("version.zig");

pub fn run(allocator: std.mem.Allocator) !void {
    const stdout = std.fs.File.stdout();
    var buf: [4096]u8 = undefined;
    var w = stdout.writer(&buf);
    const writer = &w.interface;

    var cfg = Config.load(allocator) catch {
        try writer.print("nullclaw Status (no config found -- run `nullclaw onboard` first)\n", .{});
        try writer.print("\nVersion: {s}\n", .{version.string});
        return;
    };
    defer cfg.deinit();

    try writer.print("nullclaw Status\n\n", .{});
    try writer.print("Version:     {s}\n", .{version.string});
    try writer.print("Workspace:   {s}\n", .{cfg.workspace_dir});
    try writer.print("Config:      {s}\n", .{cfg.config_path});
    try writer.print("\n", .{});
    try writer.print("Provider:    {s}\n", .{cfg.default_provider});
    try writer.print("Model:       {s}\n", .{cfg.default_model orelse "(default)"});
    try writer.print("Temperature: {d:.1}\n", .{cfg.temperature});
    try writer.print("\n", .{});
    try writer.print("Memory:      {s} (auto-save: {s})\n", .{
        cfg.memory_backend,
        if (cfg.memory_auto_save) "on" else "off",
    });
    try writer.print("Heartbeat:   {s}\n", .{
        if (cfg.heartbeat_enabled) "enabled" else "disabled",
    });
    try writer.print("Security:    workspace_only={s}, max_actions/hr={d}\n", .{
        if (cfg.workspace_only) "yes" else "no",
        cfg.max_actions_per_hour,
    });
    try writer.print("\n", .{});

    // Diagnostics
    try writer.print("Diagnostics:   {s}\n", .{cfg.diagnostics.backend});

    // Runtime
    try writer.print("Runtime:     {s}\n", .{cfg.runtime.kind});

    // Gateway
    try writer.print("Gateway:     {s}:{d}\n", .{ cfg.gateway_host, cfg.gateway_port });

    // Scheduler
    try writer.print("Scheduler:   {s} (max_tasks={d}, max_concurrent={d})\n", .{
        if (cfg.scheduler.enabled) "enabled" else "disabled",
        cfg.scheduler.max_tasks,
        cfg.scheduler.max_concurrent,
    });

    // Cost tracking
    try writer.print("Cost:        {s}\n", .{
        if (cfg.cost.enabled) "tracking enabled" else "disabled",
    });

    // Hardware
    try writer.print("Hardware:    {s}\n", .{
        if (cfg.hardware.enabled) "enabled" else "disabled",
    });

    // Peripherals
    try writer.print("Peripherals: {s} ({d} boards)\n", .{
        if (cfg.peripherals.enabled) "enabled" else "disabled",
        cfg.peripherals.boards.len,
    });

    // Sandbox
    try writer.print("Sandbox:     {s}\n", .{
        if (cfg.security.sandbox.enabled orelse false) "enabled" else "disabled",
    });

    // Audit
    try writer.print("Audit:       {s}\n", .{
        if (cfg.security.audit.enabled) "enabled" else "disabled",
    });

    try writer.print("\n", .{});

    // Channels
    try writer.print("Channels:\n", .{});
    try writer.print("  CLI:       always\n", .{});
    try writer.print("  Telegram:  {s}\n", .{if (cfg.channels.telegram != null) "configured" else "not configured"});
    try writer.print("  Discord:   {s}\n", .{if (cfg.channels.discord != null) "configured" else "not configured"});
    try writer.print("  Slack:     {s}\n", .{if (cfg.channels.slack != null) "configured" else "not configured"});
    try writer.print("  Webhook:   {s}\n", .{if (cfg.channels.webhook != null) "configured" else "not configured"});
    try writer.print("  Matrix:    {s}\n", .{if (cfg.channels.matrix != null) "configured" else "not configured"});
    try writer.print("  IRC:       {s}\n", .{if (cfg.channels.irc != null) "configured" else "not configured"});
}
