//! Gateway Server — enhanced async HTTP/WebSocket server.
//!
//! This module provides the core gateway components:
//!   - GatewayServer: Main server orchestration (std.net.Server based)
//!   - TokamakGateway: Main server orchestration (Tokamak/httpz based)
//!   - ChannelManager: Channel lifecycle management
//!   - NodeRegistry: Remote node registration and health tracking
//!   - HealthMonitor: System health checks and monitoring
//!
//! Architecture designed for compatibility with Zap+Tokamak when dependencies become available.

const std = @import("std");

// Re-export core types for convenience
pub const GatewayServer = @import("server.zig").GatewayServer;
pub const TokamakGateway = @import("tokamak_server.zig").TokamakGateway;
pub const ChannelManager = @import("channel_manager.zig").ChannelManager;
pub const NodeRegistry = @import("node_registry.zig").NodeRegistry;
pub const HealthMonitor = @import("health_monitor.zig").HealthMonitor;

pub const GatewayConfig = GatewayServer.GatewayConfig;
