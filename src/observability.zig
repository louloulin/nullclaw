const std = @import("std");

/// Events the observer can record.
/// Based on pi-mono AgentEvent design with comprehensive lifecycle tracking.
pub const ObserverEvent = union(enum) {
    // Agent lifecycle
    agent_start: struct { provider: []const u8, model: []const u8 },
    agent_end: struct { duration_ms: u64, tokens_used: ?u64, messages: []const AgentMessage },

    // Turn lifecycle - one response + any tool calls/results
    turn_start: void,
    turn_end: struct { message: AgentMessage, tool_results: []const ToolResultMessage },

    // Message lifecycle - for user, assistant, and tool result messages
    message_start: struct { message: AgentMessage },
    message_update: struct { message: AgentMessage, assistant_event: AssistantMessageEvent },
    message_end: struct { message: AgentMessage },

    // LLM requests/responses (existing for backward compatibility)
    llm_request: struct { provider: []const u8, model: []const u8, messages_count: usize },
    llm_response: struct { provider: []const u8, model: []const u8, duration_ms: u64, success: bool, error_message: ?[]const u8 },

    // Tool execution lifecycle (extended from pi-mono)
    tool_execution_start: struct { tool_call_id: []const u8, tool_name: []const u8, args: ?[]const u8 },
    tool_execution_update: struct { tool_call_id: []const u8, tool_name: []const u8, args: ?[]const u8, partial_result: ?[]const u8 },
    tool_execution_end: struct { tool_call_id: []const u8, tool_name: []const u8, result: ?[]const u8, is_error: bool },

    // Legacy tool events (for backward compatibility)
    tool_call_start: struct { tool: []const u8 },
    tool_call: struct { tool: []const u8, duration_ms: u64, success: bool },
    tool_iterations_exhausted: struct { iterations: u32 },

    // Other events
    turn_complete: void,
    channel_message: struct { channel: []const u8, direction: []const u8 },
    heartbeat_tick: void,
    err: struct { component: []const u8, message: []const u8 },
};

/// Minimal AgentMessage representation for event payloads.
pub const AgentMessage = struct {
    role: []const u8,
    content: []const u8,
};

/// Tool result message representation.
pub const ToolResultMessage = struct {
    tool_call_id: []const u8,
    result: []const u8,
    is_error: bool,
};

/// Assistant message event for streaming updates (from pi-mono).
pub const AssistantMessageEvent = union(enum) {
    metadata: struct { model: ?[]const u8, finish_reason: ?[]const u8 },
    content_delta: struct { delta: []const u8 },
    content_done: void,
    tool_call_start: struct { tool_call_id: []const u8, tool_name: []const u8 },
    tool_call_delta: struct { tool_call_id: []const u8, delta: []const u8 },
    tool_call_done: struct { tool_call_id: []const u8 },
};

/// Numeric metrics.
pub const ObserverMetric = union(enum) {
    request_latency_ms: u64,
    tokens_used: u64,
    active_sessions: u64,
    queue_depth: u64,
};

// ── EventEmitter ────────────────────────────────────────────────────────

/// Event callback function type.
/// Called when an event is emitted to subscribers.
pub const EventCallback = *const fn (event: *const ObserverEvent) void;

/// Event subscription entry.
const Subscription = struct {
    callback: EventCallback,
    // Optional filter: if set, only events matching this tag trigger the callback
    filter: ?ObserverEventTag = null,
    // Active flag for removed subscriptions
    active: bool = true,
};

/// Event tag for filtering subscriptions (matches ObserverEvent variants).
pub const ObserverEventTag = enum {
    agent_start,
    agent_end,
    turn_start,
    turn_end,
    message_start,
    message_update,
    message_end,
    llm_request,
    llm_response,
    tool_execution_start,
    tool_execution_update,
    tool_execution_end,
    tool_call_start,
    tool_call,
    tool_iterations_exhausted,
    turn_complete,
    channel_message,
    heartbeat_tick,
    err,
};

/// EventEmitter - Observer pattern implementation for event-driven architecture.
/// Based on pi-mono design with thread-safe subscriber management.
///
/// Features:
/// - Subscribe/unsubscribe to events with optional filtering
/// - Thread-safe subscriber list (mutex protected)
/// - Efficient emit with callback invocation
/// - Memory-safe with allocator-backed subscriber list
pub const EventEmitter = struct {
    allocator: std.mem.Allocator,
    mutex: std.Thread.Mutex,
    subscribers: std.ArrayList(Subscription),

    /// Initialize a new EventEmitter.
    pub fn init(allocator: std.mem.Allocator) EventEmitter {
        return .{
            .allocator = allocator,
            .mutex = std.Thread.Mutex{},
            .subscribers = .empty,
        };
    }

    /// Clean up subscriber list.
    pub fn deinit(self: *EventEmitter) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.subscribers.deinit(self.allocator);
    }

    /// Subscribe to all events.
    /// Returns a subscription ID (currently just the index).
    pub fn subscribe(self: *EventEmitter, callback: EventCallback) !usize {
        self.mutex.lock();
        defer self.mutex.unlock();

        try self.subscribers.append(self.allocator, .{ .callback = callback, .filter = null, .active = true });
        return self.subscribers.items.len - 1;
    }

    /// Subscribe to specific event type (filtered).
    /// Only events matching the tag will trigger the callback.
    pub fn subscribeFiltered(self: *EventEmitter, callback: EventCallback, tag: ObserverEventTag) !usize {
        self.mutex.lock();
        defer self.mutex.unlock();

        try self.subscribers.append(self.allocator, .{ .callback = callback, .filter = tag, .active = true });
        return self.subscribers.items.len - 1;
    }

    /// Unsubscribe by index.
    /// Safe to call with invalid indices (no-ops).
    pub fn unsubscribe(self: *EventEmitter, index: usize) void {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (index < self.subscribers.items.len) {
            // Mark as removed
            self.subscribers.items[index].active = false;
        }
    }

    /// Emit an event to all matching subscribers.
    /// Thread-safe: copies subscriber list under lock, then invokes callbacks.
    pub fn emit(self: *EventEmitter, event: *const ObserverEvent) void {
        // Get event tag for filtering
        const tag = getEventTag(event);

        // Copy subscriber list under lock (minimal critical section)
        self.mutex.lock();
        const subscribers_copy = self.allocator.dupe(Subscription, self.subscribers.items) catch return;
        self.mutex.unlock();
        defer self.allocator.free(subscribers_copy);

        // Invoke callbacks outside lock (prevents deadlocks)
        for (subscribers_copy) |sub| {
            // Skip removed subscriptions
            if (!sub.active) continue;

            // Check filter
            if (sub.filter) |filter_tag| {
                if (filter_tag != tag) continue;
            }

            // Invoke callback
            sub.callback(event);
        }
    }

    /// Get current subscriber count (for monitoring/testing).
    pub fn getSubscriberCount(self: *EventEmitter) usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.subscribers.items.len;
    }
};

/// Extract event tag from ObserverEvent for filtering.
fn getEventTag(event: *const ObserverEvent) ObserverEventTag {
    return switch (event.*) {
        .agent_start => .agent_start,
        .agent_end => .agent_end,
        .turn_start => .turn_start,
        .turn_end => .turn_end,
        .message_start => .message_start,
        .message_update => .message_update,
        .message_end => .message_end,
        .llm_request => .llm_request,
        .llm_response => .llm_response,
        .tool_execution_start => .tool_execution_start,
        .tool_execution_update => .tool_execution_update,
        .tool_execution_end => .tool_execution_end,
        .tool_call_start => .tool_call_start,
        .tool_call => .tool_call,
        .tool_iterations_exhausted => .tool_iterations_exhausted,
        .turn_complete => .turn_complete,
        .channel_message => .channel_message,
        .heartbeat_tick => .heartbeat_tick,
        .err => .err,
    };
}

/// Core observability interface — Zig vtable pattern.
pub const Observer = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        record_event: *const fn (ptr: *anyopaque, event: *const ObserverEvent) void,
        record_metric: *const fn (ptr: *anyopaque, metric: *const ObserverMetric) void,
        flush: *const fn (ptr: *anyopaque) void,
        name: *const fn (ptr: *anyopaque) []const u8,
    };

    pub fn recordEvent(self: Observer, event: *const ObserverEvent) void {
        self.vtable.record_event(self.ptr, event);
    }

    pub fn recordMetric(self: Observer, metric: *const ObserverMetric) void {
        self.vtable.record_metric(self.ptr, metric);
    }

    pub fn flush(self: Observer) void {
        self.vtable.flush(self.ptr);
    }

    pub fn getName(self: Observer) []const u8 {
        return self.vtable.name(self.ptr);
    }
};

// ── NoopObserver ─────────────────────────────────────────────────────

/// Zero-overhead observer — all methods are no-ops.
pub const NoopObserver = struct {
    const vtable = Observer.VTable{
        .record_event = noopRecordEvent,
        .record_metric = noopRecordMetric,
        .flush = noopFlush,
        .name = noopName,
    };

    pub fn observer(self: *NoopObserver) Observer {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    fn noopRecordEvent(_: *anyopaque, _: *const ObserverEvent) void {}
    fn noopRecordMetric(_: *anyopaque, _: *const ObserverMetric) void {}
    fn noopFlush(_: *anyopaque) void {}
    fn noopName(_: *anyopaque) []const u8 {
        return "noop";
    }
};

// ── LogObserver ──────────────────────────────────────────────────────

/// Log-based observer — uses std.log for all output.
pub const LogObserver = struct {
    const vtable = Observer.VTable{
        .record_event = logRecordEvent,
        .record_metric = logRecordMetric,
        .flush = logFlush,
        .name = logName,
    };

    pub fn observer(self: *LogObserver) Observer {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    fn logRecordEvent(_: *anyopaque, event: *const ObserverEvent) void {
        switch (event.*) {
            // Agent lifecycle
            .agent_start => |e| std.log.info("agent.start provider={s} model={s}", .{ e.provider, e.model }),
            .agent_end => |e| std.log.info("agent.end duration_ms={d} messages_count={d}", .{ e.duration_ms, e.messages.len }),

            // Turn lifecycle
            .turn_start => std.log.info("turn.start", .{}),
            .turn_end => |e| std.log.info("turn.end role={s} tool_results_count={d}", .{ e.message.role, e.tool_results.len }),

            // Message lifecycle
            .message_start => |e| std.log.info("message.start role={s}", .{e.message.role}),
            .message_update => |e| std.log.info("message.update role={s} event_type={d}", .{ e.message.role, @intFromEnum(e.assistant_event) }),
            .message_end => |e| std.log.info("message.end role={s}", .{e.message.role}),

            // LLM requests/responses
            .llm_request => |e| std.log.info("llm.request provider={s} model={s} messages={d}", .{ e.provider, e.model, e.messages_count }),
            .llm_response => |e| std.log.info("llm.response provider={s} model={s} duration_ms={d} success={}", .{ e.provider, e.model, e.duration_ms, e.success }),

            // Tool execution lifecycle
            .tool_execution_start => |e| std.log.info("tool_execution.start tool_call_id={s} tool_name={s}", .{ e.tool_call_id, e.tool_name }),
            .tool_execution_update => |e| std.log.info("tool_execution.update tool_call_id={s} tool_name={s}", .{ e.tool_call_id, e.tool_name }),
            .tool_execution_end => |e| std.log.info("tool_execution.end tool_call_id={s} tool_name={s} is_error={}", .{ e.tool_call_id, e.tool_name, e.is_error }),

            // Legacy tool events
            .tool_call_start => |e| std.log.info("tool.start tool={s}", .{e.tool}),
            .tool_call => |e| std.log.info("tool.call tool={s} duration_ms={d} success={}", .{ e.tool, e.duration_ms, e.success }),
            .tool_iterations_exhausted => |e| std.log.info("tool.iterations_exhausted iterations={d}", .{e.iterations}),

            // Other events
            .turn_complete => std.log.info("turn.complete", .{}),
            .channel_message => |e| std.log.info("channel.message channel={s} direction={s}", .{ e.channel, e.direction }),
            .heartbeat_tick => std.log.info("heartbeat.tick", .{}),
            .err => |e| std.log.info("error component={s} message={s}", .{ e.component, e.message }),
        }
    }

    fn logRecordMetric(_: *anyopaque, metric: *const ObserverMetric) void {
        switch (metric.*) {
            .request_latency_ms => |v| std.log.info("metric.request_latency latency_ms={d}", .{v}),
            .tokens_used => |v| std.log.info("metric.tokens_used tokens={d}", .{v}),
            .active_sessions => |v| std.log.info("metric.active_sessions sessions={d}", .{v}),
            .queue_depth => |v| std.log.info("metric.queue_depth depth={d}", .{v}),
        }
    }

    fn logFlush(_: *anyopaque) void {}
    fn logName(_: *anyopaque) []const u8 {
        return "log";
    }
};

// ── VerboseObserver ──────────────────────────────────────────────────

/// Human-readable progress observer for interactive CLI sessions.
pub const VerboseObserver = struct {
    const vtable = Observer.VTable{
        .record_event = verboseRecordEvent,
        .record_metric = verboseRecordMetric,
        .flush = verboseFlush,
        .name = verboseName,
    };

    pub fn observer(self: *VerboseObserver) Observer {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    fn verboseRecordEvent(_: *anyopaque, event: *const ObserverEvent) void {
        var buf: [4096]u8 = undefined;
        var bw = std.fs.File.stderr().writer(&buf);
        const stderr = &bw.interface;
        switch (event.*) {
            .llm_request => |e| {
                stderr.print("> Thinking\n", .{}) catch {};
                stderr.print("> Send (provider={s}, model={s}, messages={d})\n", .{ e.provider, e.model, e.messages_count }) catch {};
            },
            .llm_response => |e| {
                stderr.print("< Receive (success={}, duration_ms={d})\n", .{ e.success, e.duration_ms }) catch {};
            },
            .tool_call_start => |e| {
                stderr.print("> Tool {s}\n", .{e.tool}) catch {};
            },
            .tool_call => |e| {
                stderr.print("< Tool {s} (success={}, duration_ms={d})\n", .{ e.tool, e.success, e.duration_ms }) catch {};
            },
            .turn_complete => {
                stderr.print("< Complete\n", .{}) catch {};
            },
            else => {},
        }
    }

    fn verboseRecordMetric(_: *anyopaque, _: *const ObserverMetric) void {}
    fn verboseFlush(_: *anyopaque) void {}
    fn verboseName(_: *anyopaque) []const u8 {
        return "verbose";
    }
};

// ── MultiObserver ────────────────────────────────────────────────────

/// Fan-out observer — distributes events to multiple backends.
pub const MultiObserver = struct {
    observers: []Observer,

    const vtable = Observer.VTable{
        .record_event = multiRecordEvent,
        .record_metric = multiRecordMetric,
        .flush = multiFlush,
        .name = multiName,
    };

    pub fn observer(s: *MultiObserver) Observer {
        return .{
            .ptr = @ptrCast(s),
            .vtable = &vtable,
        };
    }

    fn resolve(ptr: *anyopaque) *MultiObserver {
        return @ptrCast(@alignCast(ptr));
    }

    fn multiRecordEvent(ptr: *anyopaque, event: *const ObserverEvent) void {
        for (resolve(ptr).observers) |obs| {
            obs.vtable.record_event(obs.ptr, event);
        }
    }

    fn multiRecordMetric(ptr: *anyopaque, metric: *const ObserverMetric) void {
        for (resolve(ptr).observers) |obs| {
            obs.vtable.record_metric(obs.ptr, metric);
        }
    }

    fn multiFlush(ptr: *anyopaque) void {
        for (resolve(ptr).observers) |obs| {
            obs.vtable.flush(obs.ptr);
        }
    }

    fn multiName(_: *anyopaque) []const u8 {
        return "multi";
    }
};

// ── FileObserver ─────────────────────────────────────────────────────

/// Appends events as JSONL to a log file.
pub const FileObserver = struct {
    path: []const u8,

    const vtable_impl = Observer.VTable{
        .record_event = fileRecordEvent,
        .record_metric = fileRecordMetric,
        .flush = fileFlush,
        .name = fileName,
    };

    pub fn observer(self: *FileObserver) Observer {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable_impl,
        };
    }

    fn resolve(ptr: *anyopaque) *FileObserver {
        return @ptrCast(@alignCast(ptr));
    }

    fn appendToFile(self: *FileObserver, line: []const u8) void {
        const file = std.fs.cwd().openFile(self.path, .{ .mode = .write_only }) catch {
            // Try creating the file if it doesn't exist
            const new_file = std.fs.cwd().createFile(self.path, .{ .truncate = false }) catch return;
            defer new_file.close();
            new_file.seekFromEnd(0) catch return;
            new_file.writeAll(line) catch {};
            new_file.writeAll("\n") catch {};
            return;
        };
        defer file.close();
        file.seekFromEnd(0) catch return;
        file.writeAll(line) catch {};
        file.writeAll("\n") catch {};
    }

    fn fileRecordEvent(ptr: *anyopaque, event: *const ObserverEvent) void {
        const self = resolve(ptr);
        var buf: [2048]u8 = undefined;
        const line = switch (event.*) {
            // Agent lifecycle
            .agent_start => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"agent_start\",\"provider\":\"{s}\",\"model\":\"{s}\"}}", .{ e.provider, e.model }) catch return,
            .agent_end => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"agent_end\",\"duration_ms\":{d},\"messages_count\":{d}}}", .{ e.duration_ms, e.messages.len }) catch return,

            // Turn lifecycle
            .turn_start => std.fmt.bufPrint(&buf, "{{\"event\":\"turn_start\"}}", .{}) catch return,
            .turn_end => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"turn_end\",\"role\":\"{s}\",\"tool_results_count\":{d}}}", .{ e.message.role, e.tool_results.len }) catch return,

            // Message lifecycle
            .message_start => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"message_start\",\"role\":\"{s}\"}}", .{e.message.role}) catch return,
            .message_update => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"message_update\",\"role\":\"{s}\"}}", .{e.message.role}) catch return,
            .message_end => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"message_end\",\"role\":\"{s}\"}}", .{e.message.role}) catch return,

            // LLM requests/responses
            .llm_request => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"llm_request\",\"provider\":\"{s}\",\"model\":\"{s}\",\"messages_count\":{d}}}", .{ e.provider, e.model, e.messages_count }) catch return,
            .llm_response => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"llm_response\",\"provider\":\"{s}\",\"model\":\"{s}\",\"duration_ms\":{d},\"success\":{}}}", .{ e.provider, e.model, e.duration_ms, e.success }) catch return,

            // Tool execution lifecycle
            .tool_execution_start => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"tool_execution_start\",\"tool_call_id\":\"{s}\",\"tool_name\":\"{s}\"}}", .{ e.tool_call_id, e.tool_name }) catch return,
            .tool_execution_update => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"tool_execution_update\",\"tool_call_id\":\"{s}\",\"tool_name\":\"{s}\"}}", .{ e.tool_call_id, e.tool_name }) catch return,
            .tool_execution_end => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"tool_execution_end\",\"tool_call_id\":\"{s}\",\"tool_name\":\"{s}\",\"is_error\":{}}}", .{ e.tool_call_id, e.tool_name, e.is_error }) catch return,

            // Legacy tool events
            .tool_call_start => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"tool_call_start\",\"tool\":\"{s}\"}}", .{e.tool}) catch return,
            .tool_call => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"tool_call\",\"tool\":\"{s}\",\"duration_ms\":{d},\"success\":{}}}", .{ e.tool, e.duration_ms, e.success }) catch return,
            .tool_iterations_exhausted => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"tool_iterations_exhausted\",\"iterations\":{d}}}", .{e.iterations}) catch return,

            // Other events
            .turn_complete => std.fmt.bufPrint(&buf, "{{\"event\":\"turn_complete\"}}", .{}) catch return,
            .channel_message => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"channel_message\",\"channel\":\"{s}\",\"direction\":\"{s}\"}}", .{ e.channel, e.direction }) catch return,
            .heartbeat_tick => std.fmt.bufPrint(&buf, "{{\"event\":\"heartbeat_tick\"}}", .{}) catch return,
            .err => |e| std.fmt.bufPrint(&buf, "{{\"event\":\"error\",\"component\":\"{s}\",\"message\":\"{s}\"}}", .{ e.component, e.message }) catch return,
        };
        self.appendToFile(line);
    }

    fn fileRecordMetric(ptr: *anyopaque, metric: *const ObserverMetric) void {
        const self = resolve(ptr);
        var buf: [512]u8 = undefined;
        const line = switch (metric.*) {
            .request_latency_ms => |v| std.fmt.bufPrint(&buf, "{{\"metric\":\"request_latency_ms\",\"value\":{d}}}", .{v}) catch return,
            .tokens_used => |v| std.fmt.bufPrint(&buf, "{{\"metric\":\"tokens_used\",\"value\":{d}}}", .{v}) catch return,
            .active_sessions => |v| std.fmt.bufPrint(&buf, "{{\"metric\":\"active_sessions\",\"value\":{d}}}", .{v}) catch return,
            .queue_depth => |v| std.fmt.bufPrint(&buf, "{{\"metric\":\"queue_depth\",\"value\":{d}}}", .{v}) catch return,
        };
        self.appendToFile(line);
    }

    fn fileFlush(_: *anyopaque) void {
        // File writes are unbuffered (each event appends directly)
    }

    fn fileName(_: *anyopaque) []const u8 {
        return "file";
    }
};

/// Factory: create observer from config backend string.
fn createObserver(backend: []const u8) []const u8 {
    if (std.mem.eql(u8, backend, "log")) return "log";
    if (std.mem.eql(u8, backend, "verbose")) return "verbose";
    if (std.mem.eql(u8, backend, "file")) return "file";
    if (std.mem.eql(u8, backend, "multi")) return "multi";
    if (std.mem.eql(u8, backend, "otel") or std.mem.eql(u8, backend, "otlp")) return "otel";
    if (std.mem.eql(u8, backend, "none") or std.mem.eql(u8, backend, "noop")) return "noop";
    return "noop"; // fallback
}

// ── OtelObserver ─────────────────────────────────────────────────────

/// OpenTelemetry key-value attribute.
pub const OtelAttribute = struct {
    key: []const u8,
    value: []const u8,
};

/// A single OTLP span with timing and attributes.
pub const OtelSpan = struct {
    trace_id: [32]u8,
    span_id: [16]u8,
    name: []const u8,
    start_ns: u64,
    end_ns: u64,
    attributes: std.ArrayListUnmanaged(OtelAttribute),

    pub fn deinit(self: *OtelSpan, allocator: std.mem.Allocator) void {
        self.attributes.deinit(allocator);
    }
};

const http_util = @import("http_util.zig");

/// OpenTelemetry OTLP/HTTP observer — batches spans and exports via JSON.
pub const OtelObserver = struct {
    allocator: std.mem.Allocator,
    endpoint: []const u8,
    service_name: []const u8,
    spans: std.ArrayListUnmanaged(OtelSpan),
    mutex: std.Thread.Mutex,
    current_trace_id: [32]u8,
    current_start_ns: u64,
    requests_total: std.atomic.Value(u64),
    errors_total: std.atomic.Value(u64),

    const max_batch_size: usize = 10;

    const vtable_impl = Observer.VTable{
        .record_event = otelRecordEvent,
        .record_metric = otelRecordMetric,
        .flush = otelFlush,
        .name = otelName,
    };

    pub fn init(allocator: std.mem.Allocator, endpoint: ?[]const u8, service_name: ?[]const u8) OtelObserver {
        return .{
            .allocator = allocator,
            .endpoint = endpoint orelse "http://localhost:4318",
            .service_name = service_name orelse "nullclaw",
            .spans = .empty,
            .mutex = .{},
            .current_trace_id = .{0} ** 32,
            .current_start_ns = 0,
            .requests_total = std.atomic.Value(u64).init(0),
            .errors_total = std.atomic.Value(u64).init(0),
        };
    }

    pub fn observer(self: *OtelObserver) Observer {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable_impl,
        };
    }

    pub fn deinit(self: *OtelObserver) void {
        for (self.spans.items) |*span| {
            span.deinit(self.allocator);
        }
        self.spans.deinit(self.allocator);
    }

    fn resolve(ptr: *anyopaque) *OtelObserver {
        return @ptrCast(@alignCast(ptr));
    }

    /// Generate random hex ID into a buffer.
    fn randomHex(buf: []u8) void {
        var raw: [16]u8 = undefined;
        const needed = buf.len / 2;
        std.crypto.random.bytes(raw[0..needed]);
        const hex = "0123456789abcdef";
        for (0..needed) |i| {
            buf[i * 2] = hex[raw[i] >> 4];
            buf[i * 2 + 1] = hex[raw[i] & 0x0f];
        }
    }

    fn nowNs() u64 {
        return @intCast(std.time.nanoTimestamp());
    }

    fn addSpan(self: *OtelObserver, name: []const u8, start_ns: u64, end_ns: u64, attrs: []const OtelAttribute) void {
        var span_id: [16]u8 = undefined;
        randomHex(&span_id);

        var attributes: std.ArrayListUnmanaged(OtelAttribute) = .empty;
        for (attrs) |attr| {
            attributes.append(self.allocator, attr) catch break;
        }

        self.spans.append(self.allocator, .{
            .trace_id = self.current_trace_id,
            .span_id = span_id,
            .name = name,
            .start_ns = start_ns,
            .end_ns = end_ns,
            .attributes = attributes,
        }) catch return;

        if (self.spans.items.len >= max_batch_size) {
            self.flushLocked();
        }
    }

    fn otelRecordEvent(ptr: *anyopaque, event: *const ObserverEvent) void {
        const self = resolve(ptr);
        self.mutex.lock();
        defer self.mutex.unlock();

        const now = nowNs();

        switch (event.*) {
            // Agent lifecycle
            .agent_start => |e| {
                randomHex(&self.current_trace_id);
                self.current_start_ns = now;
                self.addSpan("agent.start", now, now, &.{
                    .{ .key = "provider", .value = e.provider },
                    .{ .key = "model", .value = e.model },
                });
            },
            .agent_end => |e| {
                const start = if (self.current_start_ns > 0) self.current_start_ns else now;
                var dur_buf: [20]u8 = undefined;
                var msg_buf: [20]u8 = undefined;
                const dur_str = std.fmt.bufPrint(&dur_buf, "{d}", .{e.duration_ms}) catch "0";
                const msg_str = std.fmt.bufPrint(&msg_buf, "{d}", .{e.messages.len}) catch "0";
                self.addSpan("agent.end", start, now, &.{
                    .{ .key = "duration_ms", .value = dur_str },
                    .{ .key = "messages_count", .value = msg_str },
                });
            },

            // Turn lifecycle
            .turn_start => {
                self.addSpan("turn.start", now, now, &.{});
            },
            .turn_end => |e| {
                var buf: [20]u8 = undefined;
                const tool_str = std.fmt.bufPrint(&buf, "{d}", .{e.tool_results.len}) catch "0";
                self.addSpan("turn.end", now, now, &.{
                    .{ .key = "role", .value = e.message.role },
                    .{ .key = "tool_results_count", .value = tool_str },
                });
            },

            // Message lifecycle
            .message_start => |e| {
                self.addSpan("message.start", now, now, &.{
                    .{ .key = "role", .value = e.message.role },
                });
            },
            .message_update => |e| {
                self.addSpan("message.update", now, now, &.{
                    .{ .key = "role", .value = e.message.role },
                });
            },
            .message_end => |e| {
                self.addSpan("message.end", now, now, &.{
                    .{ .key = "role", .value = e.message.role },
                });
            },

            // LLM requests/responses
            .llm_request => |e| {
                _ = self.requests_total.fetchAdd(1, .monotonic);
                self.addSpan("llm.request", now, now, &.{
                    .{ .key = "provider", .value = e.provider },
                    .{ .key = "model", .value = e.model },
                });
            },
            .llm_response => |e| {
                if (!e.success) {
                    _ = self.errors_total.fetchAdd(1, .monotonic);
                }
                var dur_buf: [20]u8 = undefined;
                const dur_str = std.fmt.bufPrint(&dur_buf, "{d}", .{e.duration_ms}) catch "0";
                self.addSpan("llm.response", now -| (e.duration_ms * 1_000_000), now, &.{
                    .{ .key = "provider", .value = e.provider },
                    .{ .key = "model", .value = e.model },
                    .{ .key = "duration_ms", .value = dur_str },
                    .{ .key = "success", .value = if (e.success) "true" else "false" },
                });
            },

            // Tool execution lifecycle
            .tool_execution_start => |e| {
                self.addSpan("tool_execution.start", now, now, &.{
                    .{ .key = "tool_call_id", .value = e.tool_call_id },
                    .{ .key = "tool_name", .value = e.tool_name },
                });
            },
            .tool_execution_update => |e| {
                self.addSpan("tool_execution.update", now, now, &.{
                    .{ .key = "tool_call_id", .value = e.tool_call_id },
                    .{ .key = "tool_name", .value = e.tool_name },
                });
            },
            .tool_execution_end => |e| {
                self.addSpan("tool_execution.end", now, now, &.{
                    .{ .key = "tool_call_id", .value = e.tool_call_id },
                    .{ .key = "tool_name", .value = e.tool_name },
                    .{ .key = "is_error", .value = if (e.is_error) "true" else "false" },
                });
            },

            // Legacy tool events
            .tool_call_start => |e| {
                self.addSpan("tool.start", now, now, &.{
                    .{ .key = "tool", .value = e.tool },
                });
            },
            .tool_call => |e| {
                var dur_buf: [20]u8 = undefined;
                const dur_str = std.fmt.bufPrint(&dur_buf, "{d}", .{e.duration_ms}) catch "0";
                self.addSpan("tool.call", now -| (e.duration_ms * 1_000_000), now, &.{
                    .{ .key = "tool", .value = e.tool },
                    .{ .key = "duration_ms", .value = dur_str },
                    .{ .key = "success", .value = if (e.success) "true" else "false" },
                });
            },
            .tool_iterations_exhausted => |e| {
                var iter_buf: [20]u8 = undefined;
                const iter_str = std.fmt.bufPrint(&iter_buf, "{d}", .{e.iterations}) catch "0";
                self.addSpan("tool.iterations_exhausted", now, now, &.{
                    .{ .key = "iterations", .value = iter_str },
                });
            },

            // Other events
            .turn_complete => {
                self.addSpan("turn.complete", now, now, &.{});
            },
            .channel_message => |e| {
                self.addSpan("channel.message", now, now, &.{
                    .{ .key = "channel", .value = e.channel },
                    .{ .key = "direction", .value = e.direction },
                });
            },
            .heartbeat_tick => {
                self.addSpan("heartbeat.tick", now, now, &.{});
            },
            .err => |e| {
                _ = self.errors_total.fetchAdd(1, .monotonic);
                self.addSpan("error", now, now, &.{
                    .{ .key = "component", .value = e.component },
                    .{ .key = "message", .value = e.message },
                });
            },
        }
    }

    fn otelRecordMetric(ptr: *anyopaque, metric: *const ObserverMetric) void {
        const self = resolve(ptr);
        self.mutex.lock();
        defer self.mutex.unlock();

        const now = nowNs();

        switch (metric.*) {
            .request_latency_ms => |v| {
                var buf: [20]u8 = undefined;
                const s = std.fmt.bufPrint(&buf, "{d}", .{v}) catch return;
                self.addSpan("metric.request_latency_ms", now, now, &.{
                    .{ .key = "value", .value = s },
                });
            },
            .tokens_used => |v| {
                var buf: [20]u8 = undefined;
                const s = std.fmt.bufPrint(&buf, "{d}", .{v}) catch return;
                self.addSpan("metric.tokens_used", now, now, &.{
                    .{ .key = "value", .value = s },
                });
            },
            .active_sessions => |v| {
                var buf: [20]u8 = undefined;
                const s = std.fmt.bufPrint(&buf, "{d}", .{v}) catch return;
                self.addSpan("metric.active_sessions", now, now, &.{
                    .{ .key = "value", .value = s },
                });
            },
            .queue_depth => |v| {
                var buf: [20]u8 = undefined;
                const s = std.fmt.bufPrint(&buf, "{d}", .{v}) catch return;
                self.addSpan("metric.queue_depth", now, now, &.{
                    .{ .key = "value", .value = s },
                });
            },
        }
    }

    /// Serialize all pending spans as OTLP/HTTP JSON payload.
    pub fn serializeSpans(self: *OtelObserver) ![]u8 {
        var buf: std.ArrayListUnmanaged(u8) = .empty;
        errdefer buf.deinit(self.allocator);
        const w = buf.writer(self.allocator);

        try w.writeAll("{\"resourceSpans\":[{\"resource\":{\"attributes\":[{\"key\":\"service.name\",\"value\":{\"stringValue\":\"");
        try w.writeAll(self.service_name);
        try w.writeAll("\"}}]},\"scopeSpans\":[{\"spans\":[");

        for (self.spans.items, 0..) |span, i| {
            if (i > 0) try w.writeByte(',');
            try w.writeAll("{\"traceId\":\"");
            try w.writeAll(&span.trace_id);
            try w.writeAll("\",\"spanId\":\"");
            try w.writeAll(&span.span_id);
            try w.writeAll("\",\"name\":\"");
            try w.writeAll(span.name);
            try w.writeAll("\",\"startTimeUnixNano\":\"");
            try w.print("{d}", .{span.start_ns});
            try w.writeAll("\",\"endTimeUnixNano\":\"");
            try w.print("{d}", .{span.end_ns});
            try w.writeAll("\",\"attributes\":[");

            for (span.attributes.items, 0..) |attr, j| {
                if (j > 0) try w.writeByte(',');
                try w.writeAll("{\"key\":\"");
                try w.writeAll(attr.key);
                try w.writeAll("\",\"value\":{\"stringValue\":\"");
                try w.writeAll(attr.value);
                try w.writeAll("\"}}");
            }

            try w.writeAll("],\"status\":{\"code\":1}}");
        }

        try w.writeAll("]}]}]}");

        return buf.toOwnedSlice(self.allocator);
    }

    /// Flush pending spans to the OTLP endpoint. Caller must hold the mutex.
    fn flushLocked(self: *OtelObserver) void {
        if (self.spans.items.len == 0) return;

        const payload = self.serializeSpans() catch return;
        defer self.allocator.free(payload);

        const url_buf = std.fmt.allocPrint(self.allocator, "{s}/v1/traces", .{self.endpoint}) catch return;
        defer self.allocator.free(url_buf);

        // Best-effort send; free response if successful
        if (http_util.curlPost(self.allocator, url_buf, payload, &.{})) |curl_resp| {
            self.allocator.free(curl_resp);
        } else |_| {}

        // Clear spans regardless of delivery success to prevent unbounded growth
        for (self.spans.items) |*span| {
            span.deinit(self.allocator);
        }
        self.spans.clearRetainingCapacity();
    }

    fn otelFlush(ptr: *anyopaque) void {
        const self = resolve(ptr);
        self.mutex.lock();
        defer self.mutex.unlock();
        self.flushLocked();
    }

    fn otelName(_: *anyopaque) []const u8 {
        return "otel";
    }
};

// ── Tests ────────────────────────────────────────────────────────────

test "NoopObserver name" {
    var noop = NoopObserver{};
    const obs = noop.observer();
    try std.testing.expectEqualStrings("noop", obs.getName());
}

test "NoopObserver does not panic on events" {
    var noop = NoopObserver{};
    const obs = noop.observer();
    const event = ObserverEvent{ .heartbeat_tick = {} };
    obs.recordEvent(&event);
    const metric = ObserverMetric{ .tokens_used = 42 };
    obs.recordMetric(&metric);
    obs.flush();
}

test "LogObserver name" {
    var log_obs = LogObserver{};
    const obs = log_obs.observer();
    try std.testing.expectEqualStrings("log", obs.getName());
}

test "LogObserver does not panic on events" {
    var log_obs = LogObserver{};
    const obs = log_obs.observer();

    const events = [_]ObserverEvent{
        .{ .agent_start = .{ .provider = "openrouter", .model = "claude" } },
        .{ .llm_request = .{ .provider = "openrouter", .model = "claude", .messages_count = 2 } },
        .{ .llm_response = .{ .provider = "openrouter", .model = "claude", .duration_ms = 250, .success = true, .error_message = null } },
        .{ .agent_end = .{ .duration_ms = 500, .tokens_used = 100, .messages = &.{} } },
        .{ .tool_call_start = .{ .tool = "shell" } },
        .{ .tool_call = .{ .tool = "shell", .duration_ms = 10, .success = false } },
        .{ .turn_complete = {} },
        .{ .channel_message = .{ .channel = "telegram", .direction = "outbound" } },
        .{ .heartbeat_tick = {} },
        .{ .err = .{ .component = "provider", .message = "timeout" } },
    };

    for (&events) |*event| {
        obs.recordEvent(event);
    }

    const metrics = [_]ObserverMetric{
        .{ .request_latency_ms = 2000 },
        .{ .tokens_used = 0 },
        .{ .active_sessions = 1 },
        .{ .queue_depth = 999 },
    };
    for (&metrics) |*metric| {
        obs.recordMetric(metric);
    }
}

test "VerboseObserver name" {
    var verbose = VerboseObserver{};
    const obs = verbose.observer();
    try std.testing.expectEqualStrings("verbose", obs.getName());
}

test "MultiObserver name" {
    var multi = MultiObserver{ .observers = &.{} };
    const obs = multi.observer();
    try std.testing.expectEqualStrings("multi", obs.getName());
}

test "MultiObserver empty does not panic" {
    var multi = MultiObserver{ .observers = @constCast(&[_]Observer{}) };
    const obs = multi.observer();
    const event = ObserverEvent{ .heartbeat_tick = {} };
    obs.recordEvent(&event);
    const metric = ObserverMetric{ .tokens_used = 10 };
    obs.recordMetric(&metric);
    obs.flush();
}

test "MultiObserver fans out events" {
    var noop1 = NoopObserver{};
    var noop2 = NoopObserver{};
    var observers_arr = [_]Observer{ noop1.observer(), noop2.observer() };
    var multi = MultiObserver{ .observers = &observers_arr };
    const obs = multi.observer();

    const event = ObserverEvent{ .heartbeat_tick = {} };
    obs.recordEvent(&event);
    obs.recordEvent(&event);
    obs.recordEvent(&event);
    // No panic = success (NoopObserver doesn't count but we verify fan-out doesn't crash)
}

test "createObserver factory" {
    try std.testing.expectEqualStrings("log", createObserver("log"));
    try std.testing.expectEqualStrings("verbose", createObserver("verbose"));
    try std.testing.expectEqualStrings("file", createObserver("file"));
    try std.testing.expectEqualStrings("multi", createObserver("multi"));
    try std.testing.expectEqualStrings("otel", createObserver("otel"));
    try std.testing.expectEqualStrings("otel", createObserver("otlp"));
    try std.testing.expectEqualStrings("noop", createObserver("none"));
    try std.testing.expectEqualStrings("noop", createObserver("noop"));
    try std.testing.expectEqualStrings("noop", createObserver("unknown_backend"));
    try std.testing.expectEqualStrings("noop", createObserver(""));
}

test "FileObserver name" {
    var file_obs = FileObserver{ .path = "/tmp/nullclaw_test_obs.jsonl" };
    const obs = file_obs.observer();
    try std.testing.expectEqualStrings("file", obs.getName());
}

test "FileObserver does not panic on events" {
    var file_obs = FileObserver{ .path = "/tmp/nullclaw_test_obs.jsonl" };
    const obs = file_obs.observer();
    const event = ObserverEvent{ .heartbeat_tick = {} };
    obs.recordEvent(&event);
    const metric = ObserverMetric{ .tokens_used = 42 };
    obs.recordMetric(&metric);
    obs.flush();
}

test "FileObserver handles all event types" {
    var file_obs = FileObserver{ .path = "/tmp/nullclaw_test_obs2.jsonl" };
    const obs = file_obs.observer();
    const events = [_]ObserverEvent{
        .{ .agent_start = .{ .provider = "test", .model = "test" } },
        .{ .llm_request = .{ .provider = "test", .model = "test", .messages_count = 1 } },
        .{ .llm_response = .{ .provider = "test", .model = "test", .duration_ms = 100, .success = true, .error_message = null } },
        .{ .agent_end = .{ .duration_ms = 1000, .tokens_used = 500, .messages = &.{} } },
        .{ .tool_call_start = .{ .tool = "shell" } },
        .{ .tool_call = .{ .tool = "shell", .duration_ms = 50, .success = true } },
        .{ .turn_complete = {} },
        .{ .channel_message = .{ .channel = "cli", .direction = "inbound" } },
        .{ .heartbeat_tick = {} },
        .{ .err = .{ .component = "test", .message = "error" } },
    };
    for (&events) |*event| {
        obs.recordEvent(event);
    }
}

// ── Additional observability tests ──────────────────────────────

test "VerboseObserver does not panic on events" {
    var verbose = VerboseObserver{};
    const obs = verbose.observer();
    const event = ObserverEvent{ .heartbeat_tick = {} };
    obs.recordEvent(&event);
    const metric = ObserverMetric{ .tokens_used = 42 };
    obs.recordMetric(&metric);
    obs.flush();
}

test "VerboseObserver handles all event types" {
    var verbose = VerboseObserver{};
    const obs = verbose.observer();
    const events = [_]ObserverEvent{
        .{ .llm_request = .{ .provider = "test", .model = "test", .messages_count = 1 } },
        .{ .llm_response = .{ .provider = "test", .model = "test", .duration_ms = 100, .success = true, .error_message = null } },
        .{ .tool_call_start = .{ .tool = "shell" } },
        .{ .tool_call = .{ .tool = "shell", .duration_ms = 50, .success = true } },
        .{ .turn_complete = {} },
        .{ .agent_start = .{ .provider = "test", .model = "test" } },
        .{ .agent_end = .{ .duration_ms = 1000, .tokens_used = 500, .messages = &.{} } },
        .{ .channel_message = .{ .channel = "cli", .direction = "inbound" } },
        .{ .heartbeat_tick = {} },
        .{ .err = .{ .component = "test", .message = "error" } },
    };
    for (&events) |*event| {
        obs.recordEvent(event);
    }
}

test "MultiObserver fans out metrics" {
    var noop1 = NoopObserver{};
    var noop2 = NoopObserver{};
    var observers_arr = [_]Observer{ noop1.observer(), noop2.observer() };
    var multi = MultiObserver{ .observers = &observers_arr };
    const obs = multi.observer();

    const metric = ObserverMetric{ .request_latency_ms = 500 };
    obs.recordMetric(&metric);
    obs.recordMetric(&metric);
    // No panic = success
}

test "MultiObserver fans out flush" {
    var noop1 = NoopObserver{};
    var noop2 = NoopObserver{};
    var observers_arr = [_]Observer{ noop1.observer(), noop2.observer() };
    var multi = MultiObserver{ .observers = &observers_arr };
    const obs = multi.observer();

    obs.flush();
    obs.flush();
    // No panic = success
}

test "ObserverEvent agent_start fields" {
    const event = ObserverEvent{ .agent_start = .{ .provider = "openrouter", .model = "claude-sonnet" } };
    switch (event) {
        .agent_start => |e| {
            try std.testing.expectEqualStrings("openrouter", e.provider);
            try std.testing.expectEqualStrings("claude-sonnet", e.model);
        },
        else => unreachable,
    }
}

test "ObserverEvent agent_end fields" {
    const event = ObserverEvent{ .agent_end = .{ .duration_ms = 1500, .tokens_used = 250, .messages = &.{} } };
    switch (event) {
        .agent_end => |e| {
            try std.testing.expectEqual(@as(u64, 1500), e.duration_ms);
            try std.testing.expectEqual(@as(?u64, 250), e.tokens_used);
        },
        else => unreachable,
    }
}

test "ObserverEvent err fields" {
    const event = ObserverEvent{ .err = .{ .component = "gateway", .message = "connection refused" } };
    switch (event) {
        .err => |e| {
            try std.testing.expectEqualStrings("gateway", e.component);
            try std.testing.expectEqualStrings("connection refused", e.message);
        },
        else => unreachable,
    }
}

test "ObserverMetric variants" {
    const m1 = ObserverMetric{ .request_latency_ms = 100 };
    const m2 = ObserverMetric{ .tokens_used = 50 };
    const m3 = ObserverMetric{ .active_sessions = 3 };
    const m4 = ObserverMetric{ .queue_depth = 10 };
    switch (m1) {
        .request_latency_ms => |v| try std.testing.expectEqual(@as(u64, 100), v),
        else => unreachable,
    }
    switch (m2) {
        .tokens_used => |v| try std.testing.expectEqual(@as(u64, 50), v),
        else => unreachable,
    }
    switch (m3) {
        .active_sessions => |v| try std.testing.expectEqual(@as(u64, 3), v),
        else => unreachable,
    }
    switch (m4) {
        .queue_depth => |v| try std.testing.expectEqual(@as(u64, 10), v),
        else => unreachable,
    }
}

test "LogObserver handles failed llm_response" {
    var log_obs = LogObserver{};
    const obs = log_obs.observer();
    const event = ObserverEvent{ .llm_response = .{
        .provider = "test",
        .model = "test",
        .duration_ms = 0,
        .success = false,
        .error_message = "timeout",
    } };
    obs.recordEvent(&event);
    // No panic = success
}

test "NoopObserver all metrics no-op" {
    var noop = NoopObserver{};
    const obs = noop.observer();
    const metrics = [_]ObserverMetric{
        .{ .request_latency_ms = 0 },
        .{ .tokens_used = std.math.maxInt(u64) },
        .{ .active_sessions = 0 },
        .{ .queue_depth = 0 },
    };
    for (&metrics) |*metric| {
        obs.recordMetric(metric);
    }
}

test "MultiObserver with single observer" {
    var noop = NoopObserver{};
    var observers_arr = [_]Observer{noop.observer()};
    var multi = MultiObserver{ .observers = &observers_arr };
    const obs = multi.observer();
    try std.testing.expectEqualStrings("multi", obs.getName());
    const event = ObserverEvent{ .turn_complete = {} };
    obs.recordEvent(&event);
}

test "createObserver case sensitive" {
    try std.testing.expectEqualStrings("noop", createObserver("Log"));
    try std.testing.expectEqualStrings("noop", createObserver("VERBOSE"));
    try std.testing.expectEqualStrings("noop", createObserver("NONE"));
    try std.testing.expectEqualStrings("noop", createObserver("FILE"));
}

test "Observer interface dispatches correctly" {
    // Verify the vtable pattern works through the Observer interface
    var noop = NoopObserver{};
    var log_obs = LogObserver{};
    var verbose = VerboseObserver{};
    var file_obs = FileObserver{ .path = "/tmp/nullclaw_dispatch_test.jsonl" };

    const observers = [_]Observer{ noop.observer(), log_obs.observer(), verbose.observer(), file_obs.observer() };
    const expected_names = [_][]const u8{ "noop", "log", "verbose", "file" };

    for (observers, expected_names) |obs, name| {
        try std.testing.expectEqualStrings(name, obs.getName());
    }
}

// ── OtelObserver tests ──────────────────────────────────────────

test "OtelObserver name" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();
    try std.testing.expectEqualStrings("otel", obs.getName());
}

test "OtelObserver init defaults" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    try std.testing.expectEqualStrings("http://localhost:4318", otel.endpoint);
    try std.testing.expectEqualStrings("nullclaw", otel.service_name);
    try std.testing.expectEqual(@as(usize, 0), otel.spans.items.len);
}

test "OtelObserver init custom endpoint" {
    var otel = OtelObserver.init(std.testing.allocator, "http://otel:4318", "myservice");
    defer otel.deinit();
    try std.testing.expectEqualStrings("http://otel:4318", otel.endpoint);
    try std.testing.expectEqualStrings("myservice", otel.service_name);
}

test "OtelObserver span building on agent_start" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();

    const event = ObserverEvent{ .agent_start = .{ .provider = "openrouter", .model = "claude" } };
    obs.recordEvent(&event);

    try std.testing.expectEqual(@as(usize, 1), otel.spans.items.len);
    try std.testing.expectEqualStrings("agent.start", otel.spans.items[0].name);
    // trace_id should be set (not all zeros)
    var all_zero = true;
    for (otel.current_trace_id) |b| {
        if (b != 0) {
            all_zero = false;
            break;
        }
    }
    try std.testing.expect(!all_zero);
}

test "OtelObserver span building on all event types" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();

    // Record 9 events (under batch threshold of 10) to verify all types produce spans
    const events = [_]ObserverEvent{
        .{ .agent_start = .{ .provider = "test", .model = "test" } },
        .{ .llm_request = .{ .provider = "test", .model = "test", .messages_count = 1 } },
        .{ .llm_response = .{ .provider = "test", .model = "test", .duration_ms = 100, .success = true, .error_message = null } },
        .{ .tool_call_start = .{ .tool = "shell" } },
        .{ .tool_call = .{ .tool = "shell", .duration_ms = 50, .success = true } },
        .{ .turn_complete = {} },
        .{ .channel_message = .{ .channel = "cli", .direction = "inbound" } },
        .{ .heartbeat_tick = {} },
        .{ .err = .{ .component = "test", .message = "oops" } },
    };
    for (&events) |*event| {
        obs.recordEvent(event);
    }

    try std.testing.expectEqual(@as(usize, 9), otel.spans.items.len);
    try std.testing.expectEqualStrings("agent.start", otel.spans.items[0].name);
    try std.testing.expectEqualStrings("llm.request", otel.spans.items[1].name);
    try std.testing.expectEqualStrings("llm.response", otel.spans.items[2].name);
    try std.testing.expectEqualStrings("tool.start", otel.spans.items[3].name);
    try std.testing.expectEqualStrings("tool.call", otel.spans.items[4].name);
    try std.testing.expectEqualStrings("turn.complete", otel.spans.items[5].name);
    try std.testing.expectEqualStrings("channel.message", otel.spans.items[6].name);
    try std.testing.expectEqualStrings("heartbeat.tick", otel.spans.items[7].name);
    try std.testing.expectEqualStrings("error", otel.spans.items[8].name);

    // Verify agent_end works too (10th event triggers batch flush)
    const end_event = ObserverEvent{ .agent_end = .{ .duration_ms = 1000, .tokens_used = 500, .messages = &.{} } };
    obs.recordEvent(&end_event);
    // After flush, spans are cleared
    try std.testing.expect(otel.spans.items.len < 10);
}

test "OtelObserver span attributes" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();

    const event = ObserverEvent{ .agent_start = .{ .provider = "openrouter", .model = "claude" } };
    obs.recordEvent(&event);

    const span = otel.spans.items[0];
    try std.testing.expectEqual(@as(usize, 2), span.attributes.items.len);
    try std.testing.expectEqualStrings("provider", span.attributes.items[0].key);
    try std.testing.expectEqualStrings("openrouter", span.attributes.items[0].value);
    try std.testing.expectEqualStrings("model", span.attributes.items[1].key);
    try std.testing.expectEqualStrings("claude", span.attributes.items[1].value);
}

test "OtelObserver JSON serialization" {
    var otel = OtelObserver.init(std.testing.allocator, null, "test-svc");
    defer otel.deinit();
    const obs = otel.observer();

    const event = ObserverEvent{ .agent_start = .{ .provider = "test", .model = "m1" } };
    obs.recordEvent(&event);

    const json = try otel.serializeSpans();
    defer std.testing.allocator.free(json);

    // Verify overall structure
    try std.testing.expect(std.mem.startsWith(u8, json, "{\"resourceSpans\":[{\"resource\":{\"attributes\":[{\"key\":\"service.name\",\"value\":{\"stringValue\":\"test-svc\"}}]}"));
    try std.testing.expect(std.mem.indexOf(u8, json, "\"name\":\"agent.start\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"traceId\":\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"spanId\":\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"startTimeUnixNano\":\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"endTimeUnixNano\":\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"key\":\"provider\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"stringValue\":\"test\"") != null);
    try std.testing.expect(std.mem.endsWith(u8, json, "]}]}]}"));
}

test "OtelObserver JSON multiple spans" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();

    const e1 = ObserverEvent{ .agent_start = .{ .provider = "a", .model = "b" } };
    obs.recordEvent(&e1);
    const e2 = ObserverEvent{ .turn_complete = {} };
    obs.recordEvent(&e2);

    const json = try otel.serializeSpans();
    defer std.testing.allocator.free(json);

    // Two spans separated by comma
    try std.testing.expect(std.mem.indexOf(u8, json, "\"name\":\"agent.start\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"name\":\"turn.complete\"") != null);
}

test "OtelObserver batch flush at 10 spans" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();

    // Record 9 events — should not flush
    for (0..9) |_| {
        const event = ObserverEvent{ .heartbeat_tick = {} };
        obs.recordEvent(&event);
    }
    try std.testing.expectEqual(@as(usize, 9), otel.spans.items.len);

    // 10th event triggers flush attempt (curl fails, spans get cleared anyway)
    const event = ObserverEvent{ .heartbeat_tick = {} };
    obs.recordEvent(&event);
    // After flush attempt (curl fails), spans are cleared
    try std.testing.expect(otel.spans.items.len < 10);
}

test "OtelObserver metrics create spans" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();

    const m1 = ObserverMetric{ .request_latency_ms = 42 };
    obs.recordMetric(&m1);
    const m2 = ObserverMetric{ .tokens_used = 100 };
    obs.recordMetric(&m2);
    const m3 = ObserverMetric{ .active_sessions = 3 };
    obs.recordMetric(&m3);
    const m4 = ObserverMetric{ .queue_depth = 7 };
    obs.recordMetric(&m4);

    try std.testing.expectEqual(@as(usize, 4), otel.spans.items.len);
    try std.testing.expectEqualStrings("metric.request_latency_ms", otel.spans.items[0].name);
    try std.testing.expectEqualStrings("metric.tokens_used", otel.spans.items[1].name);
    try std.testing.expectEqualStrings("metric.active_sessions", otel.spans.items[2].name);
    try std.testing.expectEqualStrings("metric.queue_depth", otel.spans.items[3].name);
}

test "OtelObserver flush empty is noop" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();
    // Flush with no spans should not panic or leak
    obs.flush();
}

test "OtelObserver randomHex produces valid hex" {
    var buf: [32]u8 = undefined;
    OtelObserver.randomHex(&buf);
    for (buf) |c| {
        try std.testing.expect((c >= '0' and c <= '9') or (c >= 'a' and c <= 'f'));
    }
}

test "OtelObserver span timing" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();

    const event = ObserverEvent{ .heartbeat_tick = {} };
    obs.recordEvent(&event);

    const span = otel.spans.items[0];
    try std.testing.expect(span.start_ns > 0);
    try std.testing.expect(span.end_ns >= span.start_ns);
}

test "OtelObserver llm_response has duration-adjusted start" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();

    const event = ObserverEvent{ .llm_response = .{
        .provider = "p",
        .model = "m",
        .duration_ms = 100,
        .success = true,
        .error_message = null,
    } };
    obs.recordEvent(&event);

    const span = otel.spans.items[0];
    // start should be earlier than end by ~100ms
    try std.testing.expect(span.end_ns >= span.start_ns);
    try std.testing.expect(span.end_ns - span.start_ns >= 50_000_000); // at least 50ms delta
}

test "OtelObserver vtable through Observer interface" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();

    // Verify it works through the generic Observer interface
    try std.testing.expectEqualStrings("otel", obs.getName());
    const event = ObserverEvent{ .heartbeat_tick = {} };
    obs.recordEvent(&event);
    const metric = ObserverMetric{ .tokens_used = 10 };
    obs.recordMetric(&metric);
    obs.flush(); // flush attempt (curl fails silently)
}

test "OtelObserver requests_total counter" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();

    try std.testing.expectEqual(@as(u64, 0), otel.requests_total.load(.monotonic));

    const e1 = ObserverEvent{ .llm_request = .{ .provider = "p", .model = "m", .messages_count = 1 } };
    obs.recordEvent(&e1);
    try std.testing.expectEqual(@as(u64, 1), otel.requests_total.load(.monotonic));

    obs.recordEvent(&e1);
    obs.recordEvent(&e1);
    try std.testing.expectEqual(@as(u64, 3), otel.requests_total.load(.monotonic));

    // Non-request events should not increment requests_total
    const e2 = ObserverEvent{ .heartbeat_tick = {} };
    obs.recordEvent(&e2);
    try std.testing.expectEqual(@as(u64, 3), otel.requests_total.load(.monotonic));
}

test "OtelObserver errors_total counter on failed response" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();

    try std.testing.expectEqual(@as(u64, 0), otel.errors_total.load(.monotonic));

    // Successful response should not increment errors
    const ok = ObserverEvent{ .llm_response = .{ .provider = "p", .model = "m", .duration_ms = 50, .success = true, .error_message = null } };
    obs.recordEvent(&ok);
    try std.testing.expectEqual(@as(u64, 0), otel.errors_total.load(.monotonic));

    // Failed response should increment errors
    const fail = ObserverEvent{ .llm_response = .{ .provider = "p", .model = "m", .duration_ms = 50, .success = false, .error_message = "timeout" } };
    obs.recordEvent(&fail);
    try std.testing.expectEqual(@as(u64, 1), otel.errors_total.load(.monotonic));
}

test "OtelObserver errors_total counter on error event" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();

    const e1 = ObserverEvent{ .err = .{ .component = "provider", .message = "connection refused" } };
    obs.recordEvent(&e1);
    obs.recordEvent(&e1);
    try std.testing.expectEqual(@as(u64, 2), otel.errors_total.load(.monotonic));
}

test "OtelObserver JSON includes status code" {
    var otel = OtelObserver.init(std.testing.allocator, null, "svc");
    defer otel.deinit();
    const obs = otel.observer();

    const event = ObserverEvent{ .heartbeat_tick = {} };
    obs.recordEvent(&event);

    const json = try otel.serializeSpans();
    defer std.testing.allocator.free(json);

    // Each span should have status code 1 (OK)
    try std.testing.expect(std.mem.indexOf(u8, json, "\"status\":{\"code\":1}") != null);
}

test "OtelObserver counters combined scenario" {
    var otel = OtelObserver.init(std.testing.allocator, null, null);
    defer otel.deinit();
    const obs = otel.observer();

    // 3 requests, 1 failed response, 2 errors
    const req = ObserverEvent{ .llm_request = .{ .provider = "p", .model = "m", .messages_count = 1 } };
    obs.recordEvent(&req);
    obs.recordEvent(&req);
    obs.recordEvent(&req);

    const fail = ObserverEvent{ .llm_response = .{ .provider = "p", .model = "m", .duration_ms = 10, .success = false, .error_message = "err" } };
    obs.recordEvent(&fail);

    const err_evt = ObserverEvent{ .err = .{ .component = "net", .message = "dns" } };
    obs.recordEvent(&err_evt);
    obs.recordEvent(&err_evt);

    try std.testing.expectEqual(@as(u64, 3), otel.requests_total.load(.monotonic));
    try std.testing.expectEqual(@as(u64, 3), otel.errors_total.load(.monotonic)); // 1 failed response + 2 error events
}

// ── EventEmitter Tests ────────────────────────────────────────────────────

threadlocal var test_call_count: u32 = 0;
threadlocal var test_agent_count: u32 = 0;
threadlocal var test_turn_count: u32 = 0;
threadlocal var test_ctx1: u32 = 0;
threadlocal var test_ctx2: u32 = 0;
threadlocal var test_ctx3: u32 = 0;

test "EventEmitter init and deinit" {
    var emitter = EventEmitter.init(std.testing.allocator);
    defer emitter.deinit();

    try std.testing.expectEqual(@as(usize, 0), emitter.getSubscriberCount());
}

test "EventEmitter subscribe and emit" {
    var emitter = EventEmitter.init(std.testing.allocator);
    defer emitter.deinit();

    test_call_count = 0;

    const callback = struct {
        fn handler(event: *const ObserverEvent) void {
            _ = event;
            test_call_count += 1;
        }
    }.handler;

    _ = try emitter.subscribe(callback);

    const event = ObserverEvent{ .heartbeat_tick = {} };
    emitter.emit(&event);

    try std.testing.expectEqual(@as(u32, 1), test_call_count);
}

test "EventEmitter subscribeFiltered" {
    var emitter = EventEmitter.init(std.testing.allocator);
    defer emitter.deinit();

    test_agent_count = 0;
    test_turn_count = 0;

    const agentCallback = struct {
        fn handler(event: *const ObserverEvent) void {
            _ = event;
            test_agent_count += 1;
        }
    }.handler;

    const turnCallback = struct {
        fn handler(event: *const ObserverEvent) void {
            _ = event;
            test_turn_count += 1;
        }
    }.handler;

    _ = try emitter.subscribeFiltered(agentCallback, .agent_start);
    _ = try emitter.subscribeFiltered(turnCallback, .turn_start);

    // Emit agent_start - should only trigger agentCallback
    const agent_event = ObserverEvent{ .agent_start = .{ .provider = "test", .model = "gpt-4" } };
    emitter.emit(&agent_event);

    try std.testing.expectEqual(@as(u32, 1), test_agent_count);
    try std.testing.expectEqual(@as(u32, 0), test_turn_count);

    // Emit turn_start - should only trigger turnCallback
    const turn_event = ObserverEvent{ .turn_start = {} };
    emitter.emit(&turn_event);

    try std.testing.expectEqual(@as(u32, 1), test_agent_count);
    try std.testing.expectEqual(@as(u32, 1), test_turn_count);
}

test "EventEmitter unsubscribe" {
    var emitter = EventEmitter.init(std.testing.allocator);
    defer emitter.deinit();

    test_call_count = 0;

    const callback = struct {
        fn handler(event: *const ObserverEvent) void {
            _ = event;
            test_call_count += 1;
        }
    }.handler;

    const sub_id = try emitter.subscribe(callback);

    // First emit - should call callback
    const event = ObserverEvent{ .heartbeat_tick = {} };
    emitter.emit(&event);
    try std.testing.expectEqual(@as(u32, 1), test_call_count);

    // Unsubscribe
    emitter.unsubscribe(sub_id);

    // Second emit - should not call callback
    emitter.emit(&event);
    try std.testing.expectEqual(@as(u32, 1), test_call_count); // Still 1
}

test "EventEmitter multiple subscribers" {
    var emitter = EventEmitter.init(std.testing.allocator);
    defer emitter.deinit();

    test_ctx1 = 0;
    test_ctx2 = 0;
    test_ctx3 = 0;

    const callback1 = struct {
        fn handler(event: *const ObserverEvent) void {
            _ = event;
            test_ctx1 += 1;
        }
    }.handler;

    const callback2 = struct {
        fn handler(event: *const ObserverEvent) void {
            _ = event;
            test_ctx2 += 1;
        }
    }.handler;

    const callback3 = struct {
        fn handler(event: *const ObserverEvent) void {
            _ = event;
            test_ctx3 += 1;
        }
    }.handler;

    _ = try emitter.subscribe(callback1);
    _ = try emitter.subscribe(callback2);
    _ = try emitter.subscribe(callback3);

    const event = ObserverEvent{ .heartbeat_tick = {} };
    emitter.emit(&event);

    try std.testing.expectEqual(@as(u32, 1), test_ctx1);
    try std.testing.expectEqual(@as(u32, 1), test_ctx2);
    try std.testing.expectEqual(@as(u32, 1), test_ctx3);
}

test "EventEmitter getSubscriberCount" {
    var emitter = EventEmitter.init(std.testing.allocator);
    defer emitter.deinit();

    const dummyCallback = struct {
        fn handler(event: *const ObserverEvent) void {
            _ = event;
        }
    }.handler;

    try std.testing.expectEqual(@as(usize, 0), emitter.getSubscriberCount());

    _ = try emitter.subscribe(dummyCallback);
    try std.testing.expectEqual(@as(usize, 1), emitter.getSubscriberCount());

    _ = try emitter.subscribe(dummyCallback);
    _ = try emitter.subscribe(dummyCallback);
    try std.testing.expectEqual(@as(usize, 3), emitter.getSubscriberCount());
}
