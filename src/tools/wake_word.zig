const std = @import("std");
const builtin = @import("builtin");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;

/// Voice Wake Word Detection tool — detect wake words like "Hey Claw", "Computer", etc.
///
/// This tool provides wake word detection capabilities using external wake word engines:
/// - Porcupine (Picovoice) - cross-platform, high accuracy
/// - Vosk - offline, open source
/// - OpenWakeWord - Python-based, TensorFlow
///
/// The tool can operate in two modes:
/// 1. Daemon mode: Starts a background process that monitors for wake words
/// 2. Check mode: Returns the current wake word detection status
///
/// Requirements:
/// - Porcupine: Install pvporcupine (pip install pvporcupine) and get AccessKey from picovoice.ai
/// - Vosk: Install vosk (pip install vosk) and download model
/// - Or any other wake word detection library
///
/// Features:
/// - Multiple wake words support
/// - Sensitivity control (0.0-1.0)
/// - Background daemon mode
/// - Cross-platform audio capture
pub const WakeWordTool = struct {
    workspace_dir: []const u8,
    access_key: ?[]const u8 = null,
    engine_path: ?[]const u8 = null,

    pub const tool_name = "wake_word";
    pub const tool_description = "Voice wake word detection for hands-free activation. " ++
        "Starts/stops background wake word monitoring or checks detection status. " ++
        "Supports wake words like 'Hey Claw', 'Computer', 'Jarvis'. " ++
        "Requires Porcupine (pvporcupine) or Vosk installation.";
    pub const tool_params =
        \\{"type":"object","properties":{"action":{"type":"string","description":"Action: 'start' (begin monitoring), 'stop' (stop monitoring), 'status' (check status), 'detect' (single detection cycle)"},"wake_words":{"type":"array","items":{"type":"string"},"description":"Wake words to detect: 'hey_claw', 'computer', 'jarvis', 'alexa', 'hey_siri', 'ok_google', or custom keyword path"},"sensitivity":{"type":"number","description":"Detection sensitivity 0.0-1.0 (default: 0.5). Higher = more sensitive but more false positives."},"engine":{"type":"string","description":"Wake word engine: 'porcupine' (default), 'vosk', 'openwakeword'"},"access_key":{"type":"string","description":"Porcupine AccessKey from picovoice.ai (or set PORCUPINE_ACCESS_KEY env var)"},"model_path":{"type":"string","description":"Path to custom wake word model (.ppn for Porcupine, model dir for Vosk)"},"timeout_secs":{"type":"integer","description":"For 'detect' action: max seconds to listen (default: 30)"},"device_index":{"type":"integer","description":"Audio device index (default: -1 for auto)"}},"required":["action"]}
    ;

    const vtable = root.ToolVTable(@This());

    // Built-in Porcupine keywords (free with AccessKey)
    const builtin_keywords = std.StaticStringMap([]const u8).initComptime(.{
        .{ "hey_claw", "hey claw" }, // Custom - needs model
        .{ "computer", "computer" },
        .{ "jarvis", "jarvis" },
        .{ "alexa", "alexa" },
        .{ "hey_siri", "hey siri" },
        .{ "ok_google", "ok google" },
        .{ "hey_google", "hey google" },
        .{ "porcupine", "porcupine" },
        .{ "bumblebee", "bumblebee" },
        .{ "grasshopper", "grasshopper" },
        .{ "americano", "americano" },
        .{ "blueberry", "blueberry" },
        .{ "grapefruit", "grapefruit" },
        .{ "picovoice", "picovoice" },
    });

    // PID file for daemon mode
    const daemon_pid_file = "wakeword_daemon.pid";
    const daemon_status_file = "wakeword_status.json";

    pub fn tool(self: *WakeWordTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *WakeWordTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const action = root.getString(args, "action") orelse
            return ToolResult.fail("Missing 'action' parameter (start/stop/status/detect)");

        if (std.mem.eql(u8, action, "start")) {
            return self.startDaemon(allocator, args);
        } else if (std.mem.eql(u8, action, "stop")) {
            return self.stopDaemon(allocator);
        } else if (std.mem.eql(u8, action, "status")) {
            return self.checkStatus(allocator);
        } else if (std.mem.eql(u8, action, "detect")) {
            return self.singleDetect(allocator, args);
        } else {
            const msg = try std.fmt.allocPrint(allocator, "Unknown action: {s}. Use start/stop/status/detect.", .{action});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        }
    }

    /// Start the wake word daemon
    fn startDaemon(self: *WakeWordTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        // Check if already running
        if (self.isDaemonRunning(allocator)) {
            return ToolResult.fail("Wake word daemon is already running. Use 'stop' first.");
        }

        const wake_words = self.parseWakeWords(allocator, args) catch
            return ToolResult.fail("Failed to parse wake_words");

        const sensitivity = root.getFloat(args, "sensitivity") orelse 0.5;
        const engine = root.getString(args, "engine") orelse "porcupine";
        const access_key_from_args = root.getString(args, "access_key");
        const access_key_from_env = std.process.getEnvVarOwned(allocator, "PORCUPINE_ACCESS_KEY") catch null;
        const access_key = access_key_from_args orelse access_key_from_env;
        defer {
            // Only free if we got it from env (not from args which are borrowed)
            if (access_key_from_env != null and access_key_from_args == null) {
                allocator.free(access_key_from_env.?);
            }
        }
        const model_path = root.getString(args, "model_path");
        const device_index = root.getInt(args, "device_index") orelse -1;

        // Build daemon script
        const script_path = try std.fmt.allocPrint(allocator, "{s}/wakeword_daemon.py", .{self.workspace_dir});
        defer allocator.free(script_path);

        const status_file_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, daemon_status_file });
        defer allocator.free(status_file_path);
        const pid_file_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, daemon_pid_file });
        defer allocator.free(pid_file_path);

        const script_content = try self.buildDaemonScript(
            allocator,
            .{
                .wake_words = wake_words,
                .sensitivity = sensitivity,
                .engine = engine,
                .access_key = access_key,
                .model_path = model_path,
                .device_index = device_index,
                .status_file = status_file_path,
                .pid_file = pid_file_path,
            },
        );
        defer {
            allocator.free(script_content);
            allocator.free(wake_words);
        }

        // Write daemon script
        const file = std.fs.cwd().createFile(script_path, .{ .truncate = true }) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to create daemon script: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer file.close();
        file.writeAll(script_content) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to write daemon script: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };

        // In test mode, return success without starting daemon
        if (comptime builtin.is_test) {
            const msg = try std.fmt.allocPrint(allocator, "Wake word daemon started (test mode). Engine: {s}, Wake words: {s}", .{ engine, wake_words });
            return ToolResult{ .success = true, .output = msg };
        }

        // Start daemon in background
        const result = std.process.Child.run(.{
            .allocator = allocator,
            .argv = &.{ "python3", script_path, "--daemon" },
        }) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to start daemon: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer {
            allocator.free(result.stdout);
            allocator.free(result.stderr);
        }

        if (result.term.Exited != 0) {
            const msg = try std.fmt.allocPrint(allocator, "Daemon start failed: {s}", .{result.stderr});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        }

        const msg = try std.fmt.allocPrint(allocator, "Wake word daemon started. Engine: {s}, Wake words: {s}, Sensitivity: {d:.2}", .{ engine, wake_words, sensitivity });
        return ToolResult{ .success = true, .output = msg };
    }

    /// Stop the wake word daemon
    fn stopDaemon(self: *WakeWordTool, allocator: std.mem.Allocator) !ToolResult {
        if (comptime builtin.is_test) {
            return ToolResult.ok("Wake word daemon stopped (test mode).");
        }

        const pid_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, daemon_pid_file });
        defer allocator.free(pid_path);

        // Read PID
        const pid_data = std.fs.cwd().readFileAlloc(allocator, pid_path, 64) catch |err| {
            if (err == error.FileNotFound) {
                return ToolResult.fail("Wake word daemon is not running (no PID file).");
            }
            const msg = try std.fmt.allocPrint(allocator, "Failed to read PID file: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer allocator.free(pid_data);

        const pid = std.fmt.parseInt(i32, std.mem.trim(u8, pid_data, " \n\r"), 10) catch {
            return ToolResult.fail("Invalid PID in PID file.");
        };

        // Send SIGTERM to daemon
        const result = std.posix.kill(pid, std.posix.SIG.TERM);
        _ = result catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to stop daemon (PID {d}): {}", .{ pid, err });
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };

        // Clean up PID file
        std.fs.cwd().deleteFile(pid_path) catch {};

        return ToolResult.ok("Wake word daemon stopped.");
    }

    /// Check daemon status
    fn checkStatus(self: *WakeWordTool, allocator: std.mem.Allocator) !ToolResult {
        if (comptime builtin.is_test) {
            return ToolResult.ok("{\"running\": false, \"last_detection\": null}");
        }

        // Check if daemon is running via PID file
        const running = self.isDaemonRunning(allocator);

        // Read status file if exists
        const status_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, daemon_status_file });
        defer allocator.free(status_path);

        const status_data = std.fs.cwd().readFileAlloc(allocator, status_path, 4096) catch |err| {
            if (err == error.FileNotFound) {
                const msg = try std.fmt.allocPrint(allocator, "{{\"running\": {s}, \"status\": \"not_started\"}}", .{if (running) "true" else "false"});
                return ToolResult{ .success = true, .output = msg };
            }
            const msg = try std.fmt.allocPrint(allocator, "Failed to read status file: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer allocator.free(status_data);

        const msg = try std.fmt.allocPrint(allocator, "{{\"running\": {s}, \"details\": {s}}}", .{ if (running) "true" else "false", status_data });
        return ToolResult{ .success = true, .output = msg };
    }

    /// Single detection cycle (blocking)
    fn singleDetect(self: *WakeWordTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const wake_words = self.parseWakeWords(allocator, args) catch
            return ToolResult.fail("Failed to parse wake_words");

        const sensitivity = root.getFloat(args, "sensitivity") orelse 0.5;
        const engine = root.getString(args, "engine") orelse "porcupine";
        const timeout_secs = root.getInt(args, "timeout_secs") orelse 30;
        const access_key_from_args = root.getString(args, "access_key");
        const access_key_from_env = std.process.getEnvVarOwned(allocator, "PORCUPINE_ACCESS_KEY") catch null;
        const access_key = access_key_from_args orelse access_key_from_env;
        defer {
            // Only free if we got it from env (not from args which are borrowed)
            if (access_key_from_env != null and access_key_from_args == null) {
                allocator.free(access_key_from_env.?);
            }
            allocator.free(wake_words);
        }

        if (comptime builtin.is_test) {
            const msg = try std.fmt.allocPrint(allocator, "{{\"detected\": false, \"wake_word\": null, \"timeout_secs\": {d}}}", .{timeout_secs});
            return ToolResult{ .success = true, .output = msg };
        }

        // Build detection script
        const script_path = try std.fmt.allocPrint(allocator, "{s}/wakeword_detect.py", .{self.workspace_dir});
        defer allocator.free(script_path);

        const script_content = try self.buildDetectScript(
            allocator,
            .{
                .wake_words = wake_words,
                .sensitivity = sensitivity,
                .engine = engine,
                .access_key = access_key,
                .timeout_secs = timeout_secs,
            },
        );
        defer allocator.free(script_content);

        // Write script
        const file = std.fs.cwd().createFile(script_path, .{ .truncate = true }) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to create detect script: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer file.close();
        file.writeAll(script_content) catch {};

        // Run detection
        const result = std.process.Child.run(.{
            .allocator = allocator,
            .argv = &.{ "python3", script_path },
            .max_output_bytes = 4096,
        }) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Detection failed: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer {
            allocator.free(result.stdout);
            allocator.free(result.stderr);
        }

        if (result.term.Exited != 0) {
            const msg = try std.fmt.allocPrint(allocator, "Detection error: {s}", .{result.stderr});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        }

        const output = try allocator.dupe(u8, std.mem.trim(u8, result.stdout, " \n\r"));
        return ToolResult{ .success = true, .output = output };
    }

    /// Check if daemon is running
    fn isDaemonRunning(self: *WakeWordTool, allocator: std.mem.Allocator) bool {
        const pid_path = std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, daemon_pid_file }) catch return false;
        defer allocator.free(pid_path);

        const pid_data = std.fs.cwd().readFileAlloc(allocator, pid_path, 64) catch return false;
        defer allocator.free(pid_data);

        const pid = std.fmt.parseInt(i32, std.mem.trim(u8, pid_data, " \n\r"), 10) catch return false;

        // Check if process exists (send signal 0)
        std.posix.kill(pid, 0) catch return false;
        return true;
    }

    /// Parse wake words from args into comma-separated string
    fn parseWakeWords(self: *WakeWordTool, allocator: std.mem.Allocator, args: JsonObjectMap) ![]const u8 {
        _ = self;

        if (root.getValue(args, "wake_words")) |ww_val| {
            switch (ww_val) {
                .array => |arr| {
                    var list: std.ArrayList(u8) = .{};
                    errdefer list.deinit(allocator);

                    for (arr.items, 0..) |item, i| {
                        if (i > 0) try list.appendSlice(allocator, ",");
                        switch (item) {
                            .string => |s| try list.appendSlice(allocator, s),
                            else => {},
                        }
                    }
                    return list.toOwnedSlice(allocator);
                },
                .string => |s| return allocator.dupe(u8, s),
                else => {},
            }
        }

        // Default wake words
        return allocator.dupe(u8, "hey_claw,computer");
    }

    const DaemonParams = struct {
        wake_words: []const u8,
        sensitivity: f64,
        engine: []const u8,
        access_key: ?[]const u8,
        model_path: ?[]const u8,
        device_index: i64,
        status_file: []const u8,
        pid_file: []const u8,
    };

    /// Build Python daemon script
    fn buildDaemonScript(self: *WakeWordTool, allocator: std.mem.Allocator, params: DaemonParams) ![]const u8 {
        _ = self;
        return std.fmt.allocPrint(allocator,
            \\#!/usr/bin/env python3
            \\"""Wake Word Detection Daemon"""
            \\
            \\import os
            \\import sys
            \\import json
            \\import signal
            \\import time
            \\from datetime import datetime
            \\
            \\STATUS_FILE = "{s}"
            \\PID_FILE = "{s}"
            \\WAKE_WORDS = "{s}".split(',')
            \\SENSITIVITY = {d:.2}
            \\ENGINE = "{s}"
            \\DEVICE_INDEX = {d}
            \\
            \\running = True
            \\last_detection = None
            \\
            \\def signal_handler(sig, frame):
            \\    global running
            \\    running = False
            \\    if os.path.exists(PID_FILE):
            \\        os.remove(PID_FILE)
            \\    update_status({{"running": False, "stopped_at": datetime.now().isoformat()}})
            \\    sys.exit(0)
            \\
            \\def update_status(data):
            \\    data["updated_at"] = datetime.now().isoformat()
            \\    with open(STATUS_FILE, 'w') as f:
            \\        json.dump(data, f, indent=2)
            \\
            \\def detect_with_porcupine():
            \\    try:
            \\        import pvporcupine
            \\        from pvrecorder import PvRecorder
            \\    except ImportError:
            \\        return {{"error": "pvporcupine or pvrecorder not installed. Run: pip install pvporcupine pvrecorder"}}
            \\
            \\    access_key = os.environ.get('PORCUPINE_ACCESS_KEY', '{s}')
            \\    if not access_key:
            \\        return {{"error": "PORCUPINE_ACCESS_KEY not set"}}
            \\
            \\    # Map wake words to Porcupine built-in keywords
            \\    keyword_map = {{
            \\        'hey_claw': 'hey claw',
            \\        'computer': 'computer',
            \\        'jarvis': 'jarvis',
            \\        'alexa': 'alexa',
            \\        'hey_siri': 'hey siri',
            \\        'ok_google': 'ok google',
            \\        'porcupine': 'porcupine',
            \\        'bumblebee': 'bumblebee',
            \\        'grasshopper': 'grasshopper',
            \\    }}
            \\
            \\    keywords = []
            \\    for ww in WAKE_WORDS:
            \\        kw = keyword_map.get(ww.lower().strip(), ww.strip())
            \\        keywords.append(kw)
            \\
            \\    try:
            \\        porcupine = pvporcupine.create(
            \\            access_key=access_key,
            \\            keyword_paths=keywords if any(kw.endswith('.ppn') for kw in keywords) else None,
            \\            keywords=keywords if not any(kw.endswith('.ppn') for kw in keywords) else None,
            \\            sensitivities=[SENSITIVITY] * len(keywords)
            \\        )
            \\    except Exception as e:
            \\        return {{"error": f"Porcupine init failed: {{e}}"}}
            \\
            \\    recorder = PvRecorder(device_index=DEVICE_INDEX if DEVICE_INDEX >= 0 else -1,
            \\                          frame_length=porcupine.frame_length)
            \\    recorder.start()
            \\
            \\    update_status({{"running": True, "engine": "porcupine", "wake_words": keywords,
            \\                    "sensitivity": SENSITIVITY}})
            \\
            \\    global running, last_detection
            \\    while running:
            \\        pcm = recorder.read()
            \\        result = porcupine.process(pcm)
            \\        if result >= 0:
            \\            detected_keyword = keywords[result] if result < len(keywords) else f"index_{{result}}"
            \\            last_detection = {{
            \\                "wake_word": detected_keyword,
            \\                "timestamp": datetime.now().isoformat()
            \\            }}
            \\            update_status({{"running": True, "last_detection": last_detection}})
            \\            print(json.dumps(last_detection), flush=True)
            \\
            \\    recorder.stop()
            \\    porcupine.delete()
            \\    return {{"stopped": True}}
            \\
            \\def detect_with_vosk():
            \\    try:
            \\        from vosk import Model, KaldiRecognizer
            \\        import pyaudio
            \\    except ImportError:
            \\        return {{"error": "vosk or pyaudio not installed. Run: pip install vosk pyaudio"}}
            \\
            \\    model_path = os.environ.get('VOSK_MODEL_PATH', '{s}')
            \\    if not model_path or not os.path.exists(model_path):
            \\        return {{"error": "VOSK_MODEL_PATH not set or invalid"}}
            \\
            \\    try:
            \\        model = Model(model_path)
            \\        recognizer = KaldiRecognizer(model, 16000)
            \\    except Exception as e:
            \\        return {{"error": f"Vosk init failed: {{e}}"}}
            \\
            \\    p = pyaudio.PyAudio()
            \\    stream = p.open(format=pyaudio.paInt16, channels=1, rate=16000,
            \\                    input=True, frames_per_buffer=8000)
            \\
            \\    update_status({{"running": True, "engine": "vosk", "wake_words": WAKE_WORDS}})
            \\
            \\    global running, last_detection
            \\    wake_patterns = [w.lower().replace('_', ' ') for w in WAKE_WORDS]
            \\
            \\    while running:
            \\        data = stream.read(4000, exception_on_overflow=False)
            \\        if recognizer.AcceptWaveform(data):
            \\            result = json.loads(recognizer.Result())
            \\            text = result.get('text', '').lower()
            \\            for pattern in wake_patterns:
            \\                if pattern in text:
            \\                    last_detection = {{
            \\                        "wake_word": pattern,
            \\                        "timestamp": datetime.now().isoformat(),
            \\                        "text": text
            \\                    }}
            \\                    update_status({{"running": True, "last_detection": last_detection}})
            \\                    print(json.dumps(last_detection), flush=True)
            \\                    break
            \\
            \\    stream.stop_stream()
            \\    stream.close()
            \\    p.terminate()
            \\    return {{"stopped": True}}
            \\
            \\def main():
            \\    # Write PID file
            \\    with open(PID_FILE, 'w') as f:
            \\        f.write(str(os.getpid()))
            \\
            \\    signal.signal(signal.SIGTERM, signal_handler)
            \\    signal.signal(signal.SIGINT, signal_handler)
            \\
            \\    if ENGINE == 'porcupine':
            \\        result = detect_with_porcupine()
            \\    elif ENGINE == 'vosk':
            \\        result = detect_with_vosk()
            \\    else:
            \\        result = {{"error": f"Unknown engine: {{ENGINE}}"}}
            \\
            \\    if 'error' in result:
            \\        update_status(result)
            \\        print(json.dumps(result), file=sys.stderr, flush=True)
            \\        sys.exit(1)
            \\
            \\if __name__ == '__main__':
            \\    if '--daemon' in sys.argv:
            \\        import daemon
            \\        with daemon.DaemonContext():
            \\            main()
            \\    else:
            \\        main()
        , .{
            params.status_file,
            params.pid_file,
            params.wake_words,
            params.sensitivity,
            params.engine,
            params.device_index,
            params.access_key orelse "",
            params.model_path orelse "",
        });
    }

    const DetectParams = struct {
        wake_words: []const u8,
        sensitivity: f64,
        engine: []const u8,
        access_key: ?[]const u8,
        timeout_secs: i64,
    };

    /// Build single detection script
    fn buildDetectScript(self: *WakeWordTool, allocator: std.mem.Allocator, params: DetectParams) ![]const u8 {
        _ = self;
        return std.fmt.allocPrint(allocator,
            \\#!/usr/bin/env python3
            \\"""Single Wake Word Detection"""
            \\
            \\import os
            \\import sys
            \\import json
            \\import signal
            \\import time
            \\from datetime import datetime
            \\
            \\WAKE_WORDS = "{s}".split(',')
            \\SENSITIVITY = {d:.2}
            \\ENGINE = "{s}"
            \\TIMEOUT_SECS = {d}
            \\ACCESS_KEY = "{s}"
            \\
            \\def detect_once_porcupine():
            \\    try:
            \\        import pvporcupine
            \\        from pvrecorder import PvRecorder
            \\    except ImportError:
            \\        return {{"error": "pvporcupine not installed"}}
            \\
            \\    access_key = ACCESS_KEY or os.environ.get('PORCUPINE_ACCESS_KEY')
            \\    if not access_key:
            \\        return {{"error": "PORCUPINE_ACCESS_KEY not set"}}
            \\
            \\    keyword_map = {{
            \\        'hey_claw': 'hey claw', 'computer': 'computer', 'jarvis': 'jarvis',
            \\        'alexa': 'alexa', 'hey_siri': 'hey siri', 'ok_google': 'ok google',
            \\    }}
            \\    keywords = [keyword_map.get(w.lower().strip(), w.strip()) for w in WAKE_WORDS]
            \\
            \\    try:
            \\        porcupine = pvporcupine.create(
            \\            access_key=access_key,
            \\            keywords=keywords,
            \\            sensitivities=[SENSITIVITY] * len(keywords)
            \\        )
            \\        recorder = PvRecorder(device_index=-1, frame_length=porcupine.frame_length)
            \\        recorder.start()
            \\    except Exception as e:
            \\        return {{"error": str(e)}}
            \\
            \\    start_time = time.time()
            \\    while time.time() - start_time < TIMEOUT_SECS:
            \\        pcm = recorder.read()
            \\        result = porcupine.process(pcm)
            \\        if result >= 0:
            \\            recorder.stop()
            \\            porcupine.delete()
            \\            return {{
            \\                "detected": True,
            \\                "wake_word": keywords[result],
            \\                "timestamp": datetime.now().isoformat()
            \\            }}
            \\
            \\    recorder.stop()
            \\    porcupine.delete()
            \\    return {{"detected": False, "reason": "timeout"}}
            \\
            \\if __name__ == '__main__':
            \\    if ENGINE == 'porcupine':
            \\        result = detect_once_porcupine()
            \\    else:
            \\        result = {{"error": f"Engine {{ENGINE}} not supported for single detect"}}
            \\    print(json.dumps(result))
        , .{
            params.wake_words,
            params.sensitivity,
            params.engine,
            params.timeout_secs,
            params.access_key orelse "",
        });
    }
};

// ── Tests ───────────────────────────────────────────────────────────

test "wake_word tool name" {
    var wt = WakeWordTool{ .workspace_dir = "/tmp" };
    const t = wt.tool();
    try std.testing.expectEqualStrings("wake_word", t.name());
}

test "wake_word tool description not empty" {
    var wt = WakeWordTool{ .workspace_dir = "/tmp" };
    const t = wt.tool();
    try std.testing.expect(t.description().len > 0);
}

test "wake_word tool schema has required fields" {
    var wt = WakeWordTool{ .workspace_dir = "/tmp" };
    const t = wt.tool();
    const schema = t.parametersJson();
    try std.testing.expect(std.mem.indexOf(u8, schema, "action") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "wake_words") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "sensitivity") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "engine") != null);
}

test "wake_word execute with missing action" {
    var wt = WakeWordTool{ .workspace_dir = "/tmp" };
    const t = wt.tool();
    const parsed = try root.parseTestArgs("{}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    // error_msg is a static string from ToolResult.fail(), don't free it
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "action") != null);
}

test "wake_word execute with invalid action" {
    var wt = WakeWordTool{ .workspace_dir = "/tmp" };
    const t = wt.tool();
    const parsed = try root.parseTestArgs("{\"action\":\"invalid\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    defer {
        if (result.error_msg) |msg| std.testing.allocator.free(msg);
    }
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "Unknown") != null);
}

test "wake_word status action" {
    var wt = WakeWordTool{ .workspace_dir = "/tmp" };
    const t = wt.tool();
    const parsed = try root.parseTestArgs("{\"action\":\"status\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    // output is a static string from ToolResult.ok(), don't free it
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "running") != null);
}

test "wake_word start action (test mode)" {
    var wt = WakeWordTool{ .workspace_dir = "/tmp" };
    const t = wt.tool();
    const parsed = try root.parseTestArgs("{\"action\":\"start\",\"wake_words\":[\"hey_claw\",\"computer\"]}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    defer std.testing.allocator.free(result.output);
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "started") != null);
}

test "wake_word stop action (test mode)" {
    var wt = WakeWordTool{ .workspace_dir = "/tmp" };
    const t = wt.tool();
    const parsed = try root.parseTestArgs("{\"action\":\"stop\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    // output is a static string from ToolResult.ok(), don't free it
    try std.testing.expect(result.success);
}

test "wake_word detect action (test mode)" {
    var wt = WakeWordTool{ .workspace_dir = "/tmp" };
    const t = wt.tool();
    const parsed = try root.parseTestArgs("{\"action\":\"detect\",\"timeout_secs\":5}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    defer std.testing.allocator.free(result.output);
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "detected") != null);
}
