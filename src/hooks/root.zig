//! Hook System — lifecycle event framework for plugins and extensions.
//!
//! Provides a hook-based event system allowing plugins to register handlers
//! for specific lifecycle events (gateway start, message received, tool execution, etc.).
//!
//! ## Example
//!
//! ```zig
//! const hooks = @import("hooks");
//!
//! // Create registry and executor
//! var registry = hooks.HookRegistry.init(allocator);
//! defer registry.deinit();
//! var executor = hooks.HookExecutor.init(allocator, &registry);
//!
//! // Register a hook
//! try registry.register(hooks.Hook.init(.gateway_start, myHandler));
//!
//! // Execute hooks
//! var ctx = hooks.Context.init(allocator);
//! defer ctx.deinit();
//! executor.execute(.gateway_start, &ctx);
//! ```

pub const types = @import("types.zig");
pub const registry = @import("registry.zig");
pub const executor = @import("executor.zig");

// Re-export core types
pub const HookName = types.HookName;
pub const Hook = types.Hook;
pub const Context = types.Context;
pub const HookRegistry = registry.HookRegistry;
pub const HookExecutor = executor.HookExecutor;
