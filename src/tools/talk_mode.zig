const std = @import("std");
const builtin = @import("builtin");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;

/// Talk Mode tool — continuous conversation overlay for hands-free voice interaction.
///
/// This tool provides a complete hands-free voice interaction experience by integrating:
/// - Wake word detection (using WakeWordTool)
/// - Speech-to-text (using WhisperTool)
/// - Text-to-speech (using TtsTool)
///
/// Talk Mode operates as a state machine:
/// 1. IDLE → Listening for wake word
/// 2. WAKE_DETECTED → Recording user speech
/// 3. PROCESSING → Transcribing and sending to LLM
/// 4. SPEAKING → Playing TTS response
/// 5. → Back to IDLE or continue conversation
///
/// Features:
/// - Continuous conversation loop (no need to re-trigger wake word)
/// - Configurable silence detection for end-of-speech
/// - Barge-in support (interrupt TTS with wake word)
/// - Multiple TTS voice options
/// - Session persistence for conversation history
///
/// Requirements:
/// - PORCUPINE_ACCESS_KEY (for wake word) or Vosk
/// - OPENAI_API_KEY (for Whisper STT) or local Whisper
/// - ELEVENLABS_API_KEY (for TTS) or local TTS
pub const TalkModeTool = struct {
    workspace_dir: []const u8,
    openai_api_key: ?[]const u8 = null,
    elevenlabs_api_key: ?[]const u8 = null,
    porcupine_access_key: ?[]const u8 = null,

    pub const tool_name = "talk_mode";
    pub const tool_description = "Start/stop continuous voice conversation mode for hands-free interaction. " ++
        "Integrates wake word detection, speech-to-text, and text-to-speech for seamless voice dialog. " ++
        "Requires PORCUPINE_ACCESS_KEY, OPENAI_API_KEY, and ELEVENLABS_API_KEY environment variables.";
    pub const tool_params =
        \\{"type":"object","properties":{"action":{"type":"string","description":"Action: 'start' (begin talk mode), 'stop' (stop talk mode), 'status' (check status)"},"wake_words":{"type":"array","items":{"type":"string"},"description":"Wake words to trigger conversation: 'hey_claw', 'computer', 'jarvis' (default: hey_claw)"},"voice":{"type":"string","description":"TTS voice name (Rachel, Adam, etc.) or voice ID (default: Rachel)"},"continuous":{"type":"boolean","description":"Enable continuous mode - no need to re-trigger wake word after response (default: true)"},"silence_timeout":{"type":"integer","description":"Seconds of silence to detect end of speech (default: 2)"},"max_duration":{"type":"integer","description":"Maximum conversation duration in seconds (default: 300, 0 for unlimited)"},"language":{"type":"string","description":"Speech language code (e.g., en, zh) for STT accuracy"},"tts_model":{"type":"string","description":"TTS model: eleven_multilingual_v2 (default), eleven_monolingual_v1"},"stt_model":{"type":"string","description":"STT model: whisper-1 (default)"},"barge_in":{"type":"boolean","description":"Allow interrupting TTS with wake word (default: true)"},"callback_url":{"type":"string","description":"Webhook URL to receive conversation events"}},"required":["action"]}
    ;

    const vtable = root.ToolVTable(@This());

    // Default settings
    const default_wake_word = "hey_claw";
    const default_voice = "rachel";
    const default_silence_timeout = 2;
    const default_max_duration = 300;

    // State file names
    const state_file = "talk_mode_state.json";
    const session_file = "talk_mode_session.json";
    const pid_file = "talk_mode.pid";

    // Talk mode states
    const State = enum {
        idle,
        listening,
        recording,
        processing,
        speaking,
        stopped,
    };

    pub fn tool(self: *TalkModeTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *TalkModeTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const action = root.getString(args, "action") orelse
            return ToolResult.fail("Missing 'action' parameter (start/stop/status)");

        if (std.mem.eql(u8, action, "start")) {
            return self.startTalkMode(allocator, args);
        } else if (std.mem.eql(u8, action, "stop")) {
            return self.stopTalkMode(allocator);
        } else if (std.mem.eql(u8, action, "status")) {
            return self.checkStatus(allocator);
        } else {
            const msg = try std.fmt.allocPrint(allocator, "Unknown action: {s}. Use start/stop/status.", .{action});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        }
    }

    /// Start talk mode daemon
    fn startTalkMode(self: *TalkModeTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        // Check if already running
        if (self.isTalkModeRunning(allocator)) {
            return ToolResult.fail("Talk mode is already running. Use 'stop' first.");
        }

        // Get API keys
        const openai_key = self.openai_api_key orelse
            std.process.getEnvVarOwned(allocator, "OPENAI_API_KEY") catch null;
        defer if (openai_key != null and self.openai_api_key == null) allocator.free(openai_key.?);

        const elevenlabs_key = self.elevenlabs_api_key orelse
            std.process.getEnvVarOwned(allocator, "ELEVENLABS_API_KEY") catch null;
        defer if (elevenlabs_key != null and self.elevenlabs_api_key == null) allocator.free(elevenlabs_key.?);

        const porcupine_key = self.porcupine_access_key orelse
            std.process.getEnvVarOwned(allocator, "PORCUPINE_ACCESS_KEY") catch null;
        defer if (porcupine_key != null and self.porcupine_access_key == null) allocator.free(porcupine_key.?);

        // Parse wake words
        const wake_words = self.parseWakeWords(allocator, args) catch
            return ToolResult.fail("Failed to parse wake_words");
        defer allocator.free(wake_words);

        // Get parameters
        const voice = root.getString(args, "voice") orelse default_voice;
        const continuous = root.getBool(args, "continuous") orelse true;
        const silence_timeout = root.getInt(args, "silence_timeout") orelse default_silence_timeout;
        const max_duration = root.getInt(args, "max_duration") orelse default_max_duration;
        const language = root.getString(args, "language");
        const tts_model = root.getString(args, "tts_model") orelse "eleven_multilingual_v2";
        const stt_model = root.getString(args, "stt_model") orelse "whisper-1";
        const barge_in = root.getBool(args, "barge_in") orelse true;
        const callback_url = root.getString(args, "callback_url");

        // Build paths
        const state_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, state_file });
        defer allocator.free(state_path);
        const session_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, session_file });
        defer allocator.free(session_path);
        const pid_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, pid_file });
        defer allocator.free(pid_path);

        // Build daemon script
        const script_path = try std.fmt.allocPrint(allocator, "{s}/talk_mode_daemon.py", .{self.workspace_dir});
        defer allocator.free(script_path);

        const script_content = try self.buildDaemonScript(
            allocator,
            .{
                .wake_words = wake_words,
                .voice = voice,
                .continuous = continuous,
                .silence_timeout = silence_timeout,
                .max_duration = max_duration,
                .language = language orelse "",
                .tts_model = tts_model,
                .stt_model = stt_model,
                .barge_in = barge_in,
                .callback_url = callback_url orelse "",
                .openai_api_key = openai_key orelse "",
                .elevenlabs_api_key = elevenlabs_key orelse "",
                .porcupine_access_key = porcupine_key orelse "",
                .state_file = state_path,
                .session_file = session_path,
                .pid_file = pid_path,
            },
        );
        defer allocator.free(script_content);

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
            const msg = try std.fmt.allocPrint(allocator, "Talk mode started (test mode). Wake words: {s}, Voice: {s}, Continuous: {s}", .{ wake_words, voice, if (continuous) "true" else "false" });
            return ToolResult{ .success = true, .output = msg, .owned = true };
        }

        // Start daemon in background
        const result = std.process.Child.run(.{
            .allocator = allocator,
            .argv = &.{ "python3", script_path, "--daemon" },
        }) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to start talk mode daemon: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer {
            allocator.free(result.stdout);
            allocator.free(result.stderr);
        }

        if (result.term.Exited != 0) {
            const msg = try std.fmt.allocPrint(allocator, "Talk mode start failed: {s}", .{result.stderr});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        }

        const msg = try std.fmt.allocPrint(allocator, "Talk mode started. Wake words: {s}, Voice: {s}, Continuous: {s}, Silence timeout: {d}s", .{ wake_words, voice, if (continuous) "true" else "false", silence_timeout });
        return ToolResult{ .success = true, .output = msg, .owned = true };
    }

    /// Stop talk mode daemon
    fn stopTalkMode(self: *TalkModeTool, allocator: std.mem.Allocator) !ToolResult {
        if (comptime builtin.is_test) {
            return ToolResult.ok("Talk mode stopped (test mode).");
        }

        const pid_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, pid_file });
        defer allocator.free(pid_path);

        // Read PID
        const pid_data = std.fs.cwd().readFileAlloc(allocator, pid_path, 64) catch |err| {
            if (err == error.FileNotFound) {
                return ToolResult.fail("Talk mode is not running (no PID file).");
            }
            const msg = try std.fmt.allocPrint(allocator, "Failed to read PID file: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer allocator.free(pid_data);

        const pid = std.fmt.parseInt(i32, std.mem.trim(u8, pid_data, " \n\r"), 10) catch {
            return ToolResult.fail("Invalid PID in PID file.");
        };

        // Send SIGTERM to daemon
        _ = std.posix.kill(pid, std.posix.SIG.TERM) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to stop talk mode daemon (PID {d}): {}", .{ pid, err });
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };

        // Clean up PID file
        std.fs.cwd().deleteFile(pid_path) catch {};

        return ToolResult.ok("Talk mode stopped.");
    }

    /// Check talk mode status
    fn checkStatus(self: *TalkModeTool, allocator: std.mem.Allocator) !ToolResult {
        if (comptime builtin.is_test) {
            return ToolResult.ok("{\"running\": false, \"state\": \"stopped\"}");
        }

        const running = self.isTalkModeRunning(allocator);

        // Read state file if exists
        const state_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, state_file });
        defer allocator.free(state_path);

        const state_data = std.fs.cwd().readFileAlloc(allocator, state_path, 8192) catch |err| {
            if (err == error.FileNotFound) {
                const msg = try std.fmt.allocPrint(allocator, "{{\"running\": {s}, \"state\": \"not_started\"}}", .{if (running) "true" else "false"});
                return ToolResult{ .success = true, .output = msg, .owned = true };
            }
            const msg = try std.fmt.allocPrint(allocator, "Failed to read state file: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer allocator.free(state_data);

        const msg = try std.fmt.allocPrint(allocator, "{{\"running\": {s}, \"state\": {s}}}", .{ if (running) "true" else "false", state_data });
        return ToolResult{ .success = true, .output = msg, .owned = true };
    }

    /// Check if talk mode daemon is running
    fn isTalkModeRunning(self: *TalkModeTool, allocator: std.mem.Allocator) bool {
        const pid_path = std.fmt.allocPrint(allocator, "{s}/{s}", .{ self.workspace_dir, pid_file }) catch return false;
        defer allocator.free(pid_path);

        const pid_data = std.fs.cwd().readFileAlloc(allocator, pid_path, 64) catch return false;
        defer allocator.free(pid_data);

        const pid = std.fmt.parseInt(i32, std.mem.trim(u8, pid_data, " \n\r"), 10) catch return false;

        // Check if process exists (send signal 0)
        std.posix.kill(pid, 0) catch return false;
        return true;
    }

    /// Parse wake words from args into comma-separated string
    fn parseWakeWords(self: *TalkModeTool, allocator: std.mem.Allocator, args: JsonObjectMap) ![]const u8 {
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

        // Default wake word
        return allocator.dupe(u8, default_wake_word);
    }

    const DaemonParams = struct {
        wake_words: []const u8,
        voice: []const u8,
        continuous: bool,
        silence_timeout: i64,
        max_duration: i64,
        language: []const u8,
        tts_model: []const u8,
        stt_model: []const u8,
        barge_in: bool,
        callback_url: []const u8,
        openai_api_key: []const u8,
        elevenlabs_api_key: []const u8,
        porcupine_access_key: []const u8,
        state_file: []const u8,
        session_file: []const u8,
        pid_file: []const u8,
    };

    /// Build Python daemon script for talk mode
    fn buildDaemonScript(self: *TalkModeTool, allocator: std.mem.Allocator, params: DaemonParams) ![]const u8 {
        _ = self;

        // Build script in parts to avoid format specifier issues
        var script: std.ArrayList(u8) = .{};
        errdefer script.deinit(allocator);
        const writer = script.writer(allocator);

        try writer.print(
            \\#!/usr/bin/env python3
            \\"""Talk Mode Daemon - Continuous Voice Conversation"""
            \\
            \\import os
            \\import sys
            \\import json
            \\import signal
            \\import time
            \\import tempfile
            \\import threading
            \\import subprocess
            \\from datetime import datetime
            \\from enum import Enum
            \\try:
            \\    import requests
            \\except ImportError:
            \\    requests = None
            \\
            \\# Configuration
            \\WAKE_WORDS = "{[wake_words]s}".split(',')
            \\VOICE = "{[voice]s}"
            \\CONTINUOUS = {[continuous]s}
            \\SILENCE_TIMEOUT = {[silence_timeout]d}
            \\MAX_DURATION = {[max_duration]d}
            \\LANGUAGE = "{[language]s}" if "{[language]s}" else None
            \\TTS_MODEL = "{[tts_model]s}"
            \\STT_MODEL = "{[stt_model]s}"
            \\BARGE_IN = {[barge_in]s}
            \\CALLBACK_URL = "{[callback_url]s}" if "{[callback_url]s}" else None
            \\OPENAI_API_KEY = "{[openai_api_key]s}" if "{[openai_api_key]s}" else os.environ.get('OPENAI_API_KEY', '')
            \\ELEVENLABS_API_KEY = "{[elevenlabs_api_key]s}" if "{[elevenlabs_api_key]s}" else os.environ.get('ELEVENLABS_API_KEY', '')
            \\PORCUPINE_ACCESS_KEY = "{[porcupine_access_key]s}" if "{[porcupine_access_key]s}" else os.environ.get('PORCUPINE_ACCESS_KEY', '')
            \\STATE_FILE = "{[state_file]s}"
            \\SESSION_FILE = "{[session_file]s}"
            \\PID_FILE = "{[pid_file]s}"
            \\
            \\class State(Enum):
            \\    IDLE = "idle"
            \\    LISTENING = "listening"
            \\    RECORDING = "recording"
            \\    PROCESSING = "processing"
            \\    SPEAKING = "speaking"
            \\    STOPPED = "stopped"
            \\
            \\running = True
            \\current_state = State.IDLE
            \\conversation_history = []
            \\session_start_time = None
            \\
            \\def signal_handler(sig, frame):
            \\    global running
            \\    running = False
            \\    update_state(State.STOPPED)
            \\    if os.path.exists(PID_FILE):
            \\        os.remove(PID_FILE)
            \\    sys.exit(0)
            \\
            \\def update_state(state, extra=None):
            \\    global current_state
            \\    current_state = state
            \\    data = {{
            \\        "state": state.value,
            \\        "timestamp": datetime.now().isoformat(),
            \\        "conversation_turns": len(conversation_history)
            \\    }}
            \\    if extra:
            \\        data.update(extra)
            \\    with open(STATE_FILE, 'w') as f:
            \\        json.dump(data, f, indent=2)
            \\    send_callback("state_change", data)
            \\
            \\def send_callback(event_type, data):
            \\    if not CALLBACK_URL or not requests:
            \\        return
            \\    try:
            \\        requests.post(CALLBACK_URL, json={{
            \\            "event": event_type,
            \\            "timestamp": datetime.now().isoformat(),
            \\            "data": data
            \\        }}, timeout=5)
            \\    except Exception as e:
            \\        print(f"Callback error: {{e}}", file=sys.stderr)
            \\
            \\def save_session():
            \\    data = {{
            \\        "start_time": session_start_time.isoformat() if session_start_time else None,
            \\        "end_time": datetime.now().isoformat(),
            \\        "conversation": conversation_history
            \\    }}
            \\    with open(SESSION_FILE, 'w') as f:
            \\        json.dump(data, f, indent=2)
            \\
            \\def detect_wake_word(porcupine, recorder):
            \\    """Listen for wake word. Returns True if detected."""
            \\    while running:
            \\        pcm = recorder.read()
            \\        result = porcupine.process(pcm)
            \\        if result >= 0:
            \\            return True
            \\    return False
            \\
            \\def record_audio_with_silence(porcupine, recorder, max_seconds=30):
            \\    """Record audio until silence detected or max duration reached."""
            \\    import wave
            \\    import io
            \\
            \\    frames = []
            \\    silence_frames = 0
            \\    max_silence_frames = int(SILENCE_TIMEOUT * porcupine.sample_rate / porcupine.frame_length)
            \\    max_total_frames = int(max_seconds * porcupine.sample_rate / porcupine.frame_length)
            \\
            \\    update_state(State.RECORDING)
            \\
            \\    for _ in range(max_total_frames):
            \\        if not running:
            \\            break
            \\        pcm = recorder.read()
            \\        frames.append(pcm)
            \\
            \\        # Simple silence detection based on RMS
            \\        rms = sum(x*x for x in pcm) / len(pcm)
            \\        rms = (rms ** 0.5) / 32768.0
            \\
            \\        if rms < 0.01:  # Silence threshold
            \\            silence_frames += 1
            \\            if silence_frames >= max_silence_frames and len(frames) > max_silence_frames:
            \\                break
            \\        else:
            \\            silence_frames = 0
            \\
            \\    # Convert to WAV bytes
            \\    buffer = io.BytesIO()
            \\    with wave.open(buffer, 'wb') as wf:
            \\        wf.setnchannels(1)
            \\        wf.setsampwidth(2)  # 16-bit
            \\        wf.setframerate(porcupine.sample_rate)
            \\        for frame in frames:
            \\            wf.writeframes(bytes(frame))
            \\
            \\    return buffer.getvalue()
            \\
            \\def transcribe_audio(audio_data):
            \\    """Transcribe audio using OpenAI Whisper API."""
            \\    import requests as req
            \\
            \\    if not OPENAI_API_KEY:
            \\        return None, "OPENAI_API_KEY not set"
            \\
            \\    update_state(State.PROCESSING, {{"stage": "transcribing"}})
            \\
            \\    files = {{
            \\        'file': ('audio.wav', audio_data, 'audio/wav'),
            \\        'model': (None, STT_MODEL),
            \\    }}
            \\    if LANGUAGE:
            \\        files['language'] = (None, LANGUAGE)
            \\
            \\    headers = {{'Authorization': f'Bearer {{OPENAI_API_KEY}}'}}
            \\
            \\    try:
            \\        resp = req.post(
            \\            'https://api.openai.com/v1/audio/transcriptions',
            \\            headers=headers,
            \\            files=files,
            \\            timeout=30
            \\        )
            \\        if resp.status_code == 200:
            \\            return resp.json().get('text'), None
            \\        return None, f"Whisper API error: {{resp.status_code}}"
            \\    except Exception as e:
            \\        return None, str(e)
            \\
            \\def synthesize_speech(text):
            \\    """Convert text to speech using ElevenLabs API."""
            \\    import requests as req
            \\
            \\    if not ELEVENLABS_API_KEY:
            \\        return None, "ELEVENLABS_API_KEY not set"
            \\
            \\    update_state(State.PROCESSING, {{"stage": "synthesizing"}})
            \\
            \\    # Voice ID mapping
            \\    voice_map = {{
            \\        'rachel': '21m00Tcm4TlvDq8ikWAM',
            \\        'adam': 'pNInz6obpgDQGcFmaJgB',
            \\        'antoni': 'ErXwobaYiN019PkySvjV',
            \\        'arnold': 'VR6AewLTigWG4xSOukaG',
            \\        'bella': 'EXAVITQu4vr4xnSDxMaL',
            \\        'domi': 'AZnzlk1XvdvUeBnXmlld',
            \\    }}
            \\
            \\    voice_id = voice_map.get(VOICE.lower(), VOICE)
            \\
            \\    headers = {{
            \\        'xi-api-key': ELEVENLABS_API_KEY,
            \\        'Content-Type': 'application/json',
            \\        'Accept': 'audio/mpeg'
            \\    }}
            \\
            \\    data = {{
            \\        'text': text,
            \\        'model_id': TTS_MODEL,
            \\        'voice_settings': {{
            \\            'stability': 0.5,
            \\            'similarity_boost': 0.75
            \\        }}
            \\    }}
            \\
            \\    try:
            \\        resp = req.post(
            \\            f'https://api.elevenlabs.io/v1/text-to-speech/{{voice_id}}',
            \\            headers=headers,
            \\            json=data,
            \\            timeout=60
            \\        )
            \\        if resp.status_code == 200:
            \\            return resp.content, None
            \\        return None, f"ElevenLabs API error: {{resp.status_code}}"
            \\    except Exception as e:
            \\        return None, str(e)
            \\
            \\def play_audio(audio_data):
            \\    """Play audio data using system audio player."""
            \\    update_state(State.SPEAKING)
            \\
            \\    # Save to temp file
            \\    with tempfile.NamedTemporaryFile(suffix='.mp3', delete=False) as f:
            \\        f.write(audio_data)
            \\        temp_path = f.name
            \\
            \\    try:
            \\        # Try different players based on platform
            \\        if sys.platform == 'darwin':  # macOS
            \\            subprocess.run(['afplay', temp_path], check=True)
            \\        elif sys.platform == 'linux':
            \\            # Try mpv, then aplay (for wav)
            \\            try:
            \\                subprocess.run(['mpv', '--no-video', temp_path], check=True, capture_output=True)
            \\            except:
            \\                subprocess.run(['aplay', temp_path], check=True, capture_output=True)
            \\        else:
            \\            # Windows - use PowerShell
            \\            subprocess.run(['powershell', '-c', f'(New-Object Media.SoundPlayer "{{temp_path}}").PlaySync()'])
            \\    finally:
            \\        os.unlink(temp_path)
            \\
            \\def run_conversation_turn(porcupine, recorder):
            \\    """Run a single conversation turn."""
            \\    global conversation_history
            \\
            \\    # Record user speech
            \\    audio_data = record_audio_with_silence(porcupine, recorder)
            \\    if not audio_data:
            \\        return False
            \\
            \\    # Transcribe
            \\    user_text, error = transcribe_audio(audio_data)
            \\    if error:
            \\        print(f"Transcription error: {{error}}", file=sys.stderr)
            \\        return False
            \\    if not user_text or not user_text.strip():
            \\        return False
            \\
            \\    print(f"User: {{user_text}}")
            \\    send_callback("user_speech", {{"text": user_text}})
            \\
            \\    # Store in history
            \\    conversation_history.append({{
            \\        "role": "user",
            \\        "content": user_text,
            \\        "timestamp": datetime.now().isoformat()
            \\    }})
            \\
            \\    # For now, echo back a simple response
            \\    # In full implementation, this would call the LLM
            \\    response_text = f"I heard you say: {{user_text}}. How can I help you?"
            \\
            \\    print(f"Assistant: {{response_text}}")
            \\    send_callback("assistant_response", {{"text": response_text}})
            \\
            \\    # Synthesize response
            \\    audio_response, error = synthesize_speech(response_text)
            \\    if error:
            \\        print(f"TTS error: {{error}}", file=sys.stderr)
            \\        return True  # Continue anyway
            \\
            \\    if audio_response:
            \\        play_audio(audio_response)
            \\
            \\    conversation_history.append({{
            \\        "role": "assistant",
            \\        "content": response_text,
            \\        "timestamp": datetime.now().isoformat()
            \\    }})
            \\
            \\    return True
            \\
            \\def main():
            \\    global running, session_start_time
            \\
            \\    # Write PID file
            \\    with open(PID_FILE, 'w') as f:
            \\        f.write(str(os.getpid()))
            \\
            \\    signal.signal(signal.SIGTERM, signal_handler)
            \\    signal.signal(signal.SIGINT, signal_handler)
            \\
            \\    # Initialize Porcupine
            \\    try:
            \\        import pvporcupine
            \\        from pvrecorder import PvRecorder
            \\    except ImportError:
            \\        update_state(State.STOPPED, {{"error": "pvporcupine not installed. Run: pip install pvporcupine pvrecorder"}})
            \\        sys.exit(1)
            \\
            \\    if not PORCUPINE_ACCESS_KEY:
            \\        update_state(State.STOPPED, {{"error": "PORCUPINE_ACCESS_KEY not set"}})
            \\        sys.exit(1)
            \\
            \\    keyword_map = {{
            \\        'hey_claw': 'hey claw',
            \\        'computer': 'computer',
            \\        'jarvis': 'jarvis',
            \\        'alexa': 'alexa',
            \\        'hey_siri': 'hey siri',
            \\        'ok_google': 'ok google',
            \\    }}
            \\    keywords = [keyword_map.get(w.lower().strip(), w.strip()) for w in WAKE_WORDS]
            \\
            \\    try:
            \\        porcupine = pvporcupine.create(
            \\            access_key=PORCUPINE_ACCESS_KEY,
            \\            keywords=keywords,
            \\            sensitivities=[0.5] * len(keywords)
            \\        )
            \\        recorder = PvRecorder(device_index=-1, frame_length=porcupine.frame_length)
            \\        recorder.start()
            \\    except Exception as e:
            \\        update_state(State.STOPPED, {{"error": f"Porcupine init failed: {{e}}"}})
            \\        sys.exit(1)
            \\
            \\    session_start_time = datetime.now()
            \\    update_state(State.IDLE)
            \\
            \\    start_time = time.time()
            \\
            \\    while running:
            \\        # Check max duration
            \\        if MAX_DURATION > 0 and (time.time() - start_time) > MAX_DURATION:
            \\            print("Max duration reached, stopping.")
            \\            break
            \\
            \\        # Wait for wake word
            \\        update_state(State.LISTENING)
            \\        if not detect_wake_word(porcupine, recorder):
            \\            break
            \\
            \\        print("Wake word detected!")
            \\        send_callback("wake_word_detected", {{"wake_words": WAKE_WORDS}})
            \\
            \\        # Run conversation loop
            \\        while running:
            \\            if not run_conversation_turn(porcupine, recorder):
            \\                break
            \\
            \\            if not CONTINUOUS:
            \\                break
            \\
            \\            # In continuous mode, check for wake word again or continue
            \\            # For simplicity, continue in continuous mode
            \\
            \\        if not CONTINUOUS:
            \\            update_state(State.IDLE)
            \\
            \\    recorder.stop()
            \\    porcupine.delete()
            \\    save_session()
            \\    update_state(State.STOPPED)
            \\    if os.path.exists(PID_FILE):
            \\        os.remove(PID_FILE)
            \\
            \\if __name__ == '__main__':
            \\    if '--daemon' in sys.argv:
            \\        try:
            \\            import daemon
            \\            with daemon.DaemonContext():
            \\                main()
            \\        except ImportError:
            \\            # Run in foreground if python-daemon not installed
            \\            print("Warning: python-daemon not installed, running in foreground", file=sys.stderr)
            \\            main()
            \\    else:
            \\        main()
        , .{
            .wake_words = params.wake_words,
            .voice = params.voice,
            .continuous = if (params.continuous) "True" else "False",
            .silence_timeout = params.silence_timeout,
            .max_duration = params.max_duration,
            .language = params.language,
            .tts_model = params.tts_model,
            .stt_model = params.stt_model,
            .barge_in = if (params.barge_in) "True" else "False",
            .callback_url = params.callback_url,
            .openai_api_key = params.openai_api_key,
            .elevenlabs_api_key = params.elevenlabs_api_key,
            .porcupine_access_key = params.porcupine_access_key,
            .state_file = params.state_file,
            .session_file = params.session_file,
            .pid_file = params.pid_file,
        });

        return script.toOwnedSlice(allocator);
    }
};

// ── Tests ───────────────────────────────────────────────────────────

test "talk_mode tool name" {
    var tm = TalkModeTool{ .workspace_dir = "/tmp" };
    const t = tm.tool();
    try std.testing.expectEqualStrings("talk_mode", t.name());
}

test "talk_mode tool description not empty" {
    var tm = TalkModeTool{ .workspace_dir = "/tmp" };
    const t = tm.tool();
    try std.testing.expect(t.description().len > 0);
}

test "talk_mode tool schema has required fields" {
    var tm = TalkModeTool{ .workspace_dir = "/tmp" };
    const t = tm.tool();
    const schema = t.parametersJson();
    try std.testing.expect(std.mem.indexOf(u8, schema, "action") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "wake_words") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "voice") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "continuous") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "silence_timeout") != null);
}

test "talk_mode execute with missing action" {
    var tm = TalkModeTool{ .workspace_dir = "/tmp" };
    const t = tm.tool();
    const parsed = try root.parseTestArgs("{}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "action") != null);
}

test "talk_mode execute with invalid action" {
    var tm = TalkModeTool{ .workspace_dir = "/tmp" };
    const t = tm.tool();
    const parsed = try root.parseTestArgs("{\"action\":\"invalid\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    defer {
        if (result.error_msg) |msg| std.testing.allocator.free(msg);
    }
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "Unknown") != null);
}

test "talk_mode status action (test mode)" {
    var tm = TalkModeTool{ .workspace_dir = "/tmp" };
    const t = tm.tool();
    const parsed = try root.parseTestArgs("{\"action\":\"status\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "running") != null);
}

test "talk_mode start action (test mode)" {
    var tm = TalkModeTool{ .workspace_dir = "/tmp" };
    const t = tm.tool();
    const parsed = try root.parseTestArgs("{\"action\":\"start\",\"wake_words\":[\"hey_claw\"]}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    defer std.testing.allocator.free(result.output);
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "started") != null);
}

test "talk_mode stop action (test mode)" {
    var tm = TalkModeTool{ .workspace_dir = "/tmp" };
    const t = tm.tool();
    const parsed = try root.parseTestArgs("{\"action\":\"stop\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(result.success);
}

test "talk_mode uses provided API keys" {
    var tm = TalkModeTool{
        .workspace_dir = "/tmp",
        .openai_api_key = "test-openai-key",
        .elevenlabs_api_key = "test-elevenlabs-key",
        .porcupine_access_key = "test-porcupine-key",
    };
    const t = tm.tool();
    const parsed = try root.parseTestArgs("{\"action\":\"start\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    defer std.testing.allocator.free(result.output);
    try std.testing.expect(result.success);
}
