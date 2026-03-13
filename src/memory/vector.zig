//! Vector operations — cosine similarity, normalization, hybrid merge.
//!
//! Mirrors ZeroClaw's vector module for semantic search support.

const std = @import("std");

// ── Cosine similarity ─────────────────────────────────────────────

/// Cosine similarity between two vectors. Returns 0.0–1.0.
/// Returns 0.0 for empty, mismatched, or degenerate inputs.
pub fn cosineSimilarity(a: []const f32, b: []const f32) f32 {
    if (a.len != b.len or a.len == 0) return 0.0;

    var dot: f64 = 0.0;
    var norm_a: f64 = 0.0;
    var norm_b: f64 = 0.0;

    for (a, b) |x_raw, y_raw| {
        const x: f64 = @floatCast(x_raw);
        const y: f64 = @floatCast(y_raw);
        dot += x * y;
        norm_a += x * x;
        norm_b += y * y;
    }

    const denom = @sqrt(norm_a) * @sqrt(norm_b);
    if (!std.math.isFinite(denom) or denom < std.math.floatEps(f64)) {
        return 0.0;
    }

    const raw = dot / denom;
    if (!std.math.isFinite(raw)) {
        return 0.0;
    }

    // Clamp to [0, 1] — embeddings are typically positive
    const clamped = @max(0.0, @min(1.0, raw));
    return @floatCast(clamped);
}

// ── Serialization ─────────────────────────────────────────────────

/// Serialize f32 vector to bytes (little-endian). Caller owns result.
pub fn vecToBytes(allocator: std.mem.Allocator, v: []const f32) ![]u8 {
    const bytes = try allocator.alloc(u8, v.len * 4);
    for (v, 0..) |f, i| {
        const le: [4]u8 = @bitCast(f);
        @memcpy(bytes[i * 4 ..][0..4], &le);
    }
    return bytes;
}

/// Deserialize bytes to f32 vector (little-endian). Caller owns result.
pub fn bytesToVec(allocator: std.mem.Allocator, bytes: []const u8) ![]f32 {
    const count = bytes.len / 4;
    const result = try allocator.alloc(f32, count);
    for (0..count) |i| {
        const chunk = bytes[i * 4 ..][0..4];
        result[i] = @bitCast(chunk.*);
    }
    return result;
}

// ── Vector index ──────────────────────────────────────────────────

pub const VectorIndexConfig = struct {
    /// Number of sign-hash bits to use when bucketing normalized vectors.
    /// Clamped to the embedding dimensionality and 64 bits.
    hash_bits: u8 = 12,

    /// Probe one-bit neighboring buckets after the primary bucket lookup.
    probe_neighbors: bool = true,

    /// Soft cap on scored candidates before sorting. `0` means unbounded.
    max_candidates: usize = 128,

    /// If bucket probes produce fewer than this many candidates, fall back to
    /// scoring the full index to avoid empty or low-recall responses.
    fallback_full_scan_threshold: usize = 16,
};

pub const VectorIndex = struct {
    allocator: std.mem.Allocator,
    dimensions: usize,
    config: VectorIndexConfig,
    entries: std.ArrayListUnmanaged(Entry) = .empty,
    slot_by_id: std.StringHashMap(usize),
    buckets: std.AutoHashMap(u64, Bucket),

    const Self = @This();
    const Bucket = std.ArrayListUnmanaged(usize);

    const Entry = struct {
        id: []u8,
        vector: []f32,
        signature: u64,
    };

    pub fn init(allocator: std.mem.Allocator, dimensions: usize, config: VectorIndexConfig) Self {
        return .{
            .allocator = allocator,
            .dimensions = dimensions,
            .config = config,
            .slot_by_id = std.StringHashMap(usize).init(allocator),
            .buckets = std.AutoHashMap(u64, Bucket).init(allocator),
        };
    }

    pub fn deinit(self: *Self) void {
        for (self.entries.items) |entry| {
            self.allocator.free(entry.id);
            self.allocator.free(entry.vector);
        }
        self.entries.deinit(self.allocator);
        self.slot_by_id.deinit();

        var iter = self.buckets.iterator();
        while (iter.next()) |bucket_entry| {
            bucket_entry.value_ptr.deinit(self.allocator);
        }
        self.buckets.deinit();
    }

    pub fn count(self: *const Self) usize {
        return self.entries.items.len;
    }

    /// Insert or replace an embedding vector by stable id.
    pub fn upsert(self: *Self, id: []const u8, vector: []const f32) !void {
        if (vector.len != self.dimensions) return error.DimensionMismatch;

        const normalized = try normalizeVector(self.allocator, vector);
        errdefer self.allocator.free(normalized);

        const signature = vectorSignature(normalized, effectiveHashBits(self));

        if (self.slot_by_id.get(id)) |slot| {
            var entry = &self.entries.items[slot];
            if (entry.signature != signature) {
                try self.appendSlotToBucket(signature, slot);
                self.removeSlotFromBucket(entry.signature, slot);
                entry.signature = signature;
            }

            self.allocator.free(entry.vector);
            entry.vector = normalized;
            return;
        }

        const owned_id = try self.allocator.dupe(u8, id);
        errdefer self.allocator.free(owned_id);

        const slot = self.entries.items.len;
        try self.entries.append(self.allocator, .{
            .id = owned_id,
            .vector = normalized,
            .signature = signature,
        });
        errdefer self.entries.items.len -= 1;

        try self.slot_by_id.put(owned_id, slot);
        errdefer _ = self.slot_by_id.remove(owned_id);

        try self.appendSlotToBucket(signature, slot);
    }

    pub fn remove(self: *Self, id: []const u8) bool {
        const slot = self.slot_by_id.get(id) orelse return false;

        const removed = self.entries.items[slot];
        _ = self.slot_by_id.remove(id);
        self.removeSlotFromBucket(removed.signature, slot);

        const last_index = self.entries.items.len - 1;
        if (slot != last_index) {
            const moved = self.entries.items[last_index];
            self.entries.items[slot] = moved;
            self.slot_by_id.getPtr(moved.id).?.* = slot;
            self.replaceSlotInBucket(moved.signature, last_index, slot);
        }
        self.entries.items.len -= 1;

        self.allocator.free(removed.id);
        self.allocator.free(removed.vector);
        return true;
    }

    /// Search for nearest neighbors. The returned slice is caller-owned, while
    /// each `IdScore.id` borrows storage owned by the index.
    pub fn search(self: *const Self, allocator: std.mem.Allocator, query: []const f32, limit: usize) ![]IdScore {
        if (query.len != self.dimensions) return error.DimensionMismatch;
        if (limit == 0 or self.entries.items.len == 0) {
            return allocator.alloc(IdScore, 0);
        }

        const normalized_query = try normalizeVector(allocator, query);
        defer allocator.free(normalized_query);

        const signature = vectorSignature(normalized_query, effectiveHashBits(self));
        const candidate_budget = searchCandidateBudget(self, limit);

        var candidates: std.ArrayListUnmanaged(usize) = .empty;
        defer candidates.deinit(allocator);

        var seen = std.AutoHashMap(usize, void).init(allocator);
        defer seen.deinit();

        try self.collectBucketCandidates(allocator, &candidates, &seen, signature, candidate_budget);

        if (self.config.probe_neighbors) {
            const used_bits = effectiveHashBits(self);
            var bit_index: u8 = 0;
            while (bit_index < used_bits and candidates.items.len < candidate_budget) : (bit_index += 1) {
                const neighbor = signature ^ (@as(u64, 1) << @intCast(bit_index));
                try self.collectBucketCandidates(allocator, &candidates, &seen, neighbor, candidate_budget);
            }
        }

        if (shouldFallbackToFullScan(self, candidates.items.len)) {
            try self.collectAllCandidates(allocator, &candidates, &seen);
        }

        var results: std.ArrayListUnmanaged(IdScore) = .empty;
        defer results.deinit(allocator);

        for (candidates.items) |slot| {
            const entry = self.entries.items[slot];
            try results.append(allocator, .{
                .id = entry.id,
                .score = normalizedDot(normalized_query, entry.vector),
            });
        }

        std.mem.sortUnstable(IdScore, results.items, {}, struct {
            fn lessThan(_: void, lhs: IdScore, rhs: IdScore) bool {
                return lhs.score > rhs.score;
            }
        }.lessThan);

        const actual_limit = @min(limit, results.items.len);
        return allocator.dupe(IdScore, results.items[0..actual_limit]);
    }

    fn appendSlotToBucket(self: *Self, signature: u64, slot: usize) !void {
        const gop = try self.buckets.getOrPut(signature);
        if (!gop.found_existing) {
            gop.value_ptr.* = .empty;
        }
        try gop.value_ptr.append(self.allocator, slot);
    }

    fn removeSlotFromBucket(self: *Self, signature: u64, slot: usize) void {
        const bucket = self.buckets.getPtr(signature) orelse return;
        for (bucket.items, 0..) |bucket_slot, index| {
            if (bucket_slot == slot) {
                bucket.items[index] = bucket.items[bucket.items.len - 1];
                bucket.items.len -= 1;
                if (bucket.items.len == 0) {
                    bucket.deinit(self.allocator);
                    _ = self.buckets.remove(signature);
                }
                return;
            }
        }
    }

    fn replaceSlotInBucket(self: *Self, signature: u64, old_slot: usize, new_slot: usize) void {
        const bucket = self.buckets.getPtr(signature) orelse return;
        for (bucket.items) |*bucket_slot| {
            if (bucket_slot.* == old_slot) {
                bucket_slot.* = new_slot;
                return;
            }
        }
    }

    fn collectBucketCandidates(
        self: *const Self,
        allocator: std.mem.Allocator,
        candidates: *std.ArrayListUnmanaged(usize),
        seen: *std.AutoHashMap(usize, void),
        signature: u64,
        candidate_budget: usize,
    ) !void {
        const bucket = self.buckets.get(signature) orelse return;
        for (bucket.items) |slot| {
            if (candidates.items.len >= candidate_budget) break;
            const gop = try seen.getOrPut(slot);
            if (gop.found_existing) continue;
            try candidates.append(allocator, slot);
        }
    }

    fn collectAllCandidates(
        self: *const Self,
        allocator: std.mem.Allocator,
        candidates: *std.ArrayListUnmanaged(usize),
        seen: *std.AutoHashMap(usize, void),
    ) !void {
        for (0..self.entries.items.len) |slot| {
            const gop = try seen.getOrPut(slot);
            if (gop.found_existing) continue;
            try candidates.append(allocator, slot);
        }
    }
};

fn normalizeVector(allocator: std.mem.Allocator, vector: []const f32) ![]f32 {
    const normalized = try allocator.alloc(f32, vector.len);
    if (vector.len == 0) return normalized;

    var norm_sq: f64 = 0.0;
    for (vector) |value| {
        const widened: f64 = @floatCast(value);
        norm_sq += widened * widened;
    }

    const norm = @sqrt(norm_sq);
    if (!std.math.isFinite(norm) or norm < std.math.floatEps(f64)) {
        @memset(normalized, 0.0);
        return normalized;
    }

    for (vector, 0..) |value, index| {
        normalized[index] = @floatCast(@as(f64, @floatCast(value)) / norm);
    }
    return normalized;
}

fn normalizedDot(a: []const f32, b: []const f32) f32 {
    if (a.len != b.len or a.len == 0) return 0.0;

    var dot: f64 = 0.0;
    for (a, b) |lhs, rhs| {
        dot += @as(f64, @floatCast(lhs)) * @as(f64, @floatCast(rhs));
    }

    if (!std.math.isFinite(dot)) return 0.0;
    return @floatCast(@max(0.0, @min(1.0, dot)));
}

fn effectiveHashBits(index: *const VectorIndex) u8 {
    const max_bits = @min(index.dimensions, 64);
    return @intCast(@min(@as(usize, index.config.hash_bits), max_bits));
}

fn vectorSignature(vector: []const f32, used_bits: u8) u64 {
    if (vector.len == 0 or used_bits == 0) return 0;

    var signature: u64 = 0;
    const used_bits_usize: usize = used_bits;
    for (0..used_bits_usize) |bit_index| {
        const dimension_index = @min(vector.len - 1, (bit_index * vector.len) / used_bits_usize);
        if (vector[dimension_index] >= 0.0) {
            signature |= (@as(u64, 1) << @intCast(bit_index));
        }
    }
    return signature;
}

fn searchCandidateBudget(index: *const VectorIndex, limit: usize) usize {
    if (index.config.max_candidates == 0) return index.entries.items.len;
    return @max(limit, index.config.max_candidates);
}

fn shouldFallbackToFullScan(index: *const VectorIndex, candidate_count: usize) bool {
    const threshold = index.config.fallback_full_scan_threshold;
    return threshold > 0 and candidate_count < threshold and candidate_count < index.entries.items.len;
}

// ── Scored result ─────────────────────────────────────────────────

pub const ScoredResult = struct {
    id: []const u8,
    vector_score: ?f32 = null,
    keyword_score: ?f32 = null,
    final_score: f32 = 0.0,
};

// ── Hybrid merge ──────────────────────────────────────────────────

pub const IdScore = struct {
    id: []const u8,
    score: f32,
};

/// Hybrid merge: combine vector and keyword results with weighted fusion.
///
/// Normalizes keyword scores to [0, 1]. Vector scores (cosine similarity)
/// are assumed to already be in [0, 1].
///
/// final_score = vector_weight * vector_score + keyword_weight * keyword_score
///
/// Deduplicates by id. Results sorted by final_score descending.
/// Caller owns the returned slice and must free it.
pub fn hybridMerge(
    allocator: std.mem.Allocator,
    vector_results: []const IdScore,
    keyword_results: []const IdScore,
    vector_weight: f32,
    keyword_weight: f32,
    limit: usize,
) ![]ScoredResult {
    // Use a simple approach: collect all unique ids, track scores
    var ids: std.ArrayList([]const u8) = .empty;
    defer ids.deinit(allocator);

    var vec_scores = std.StringHashMap(f32).init(allocator);
    defer vec_scores.deinit();

    var kw_scores = std.StringHashMap(f32).init(allocator);
    defer kw_scores.deinit();

    for (vector_results) |vr| {
        const entry = try vec_scores.getOrPut(vr.id);
        if (!entry.found_existing) {
            entry.value_ptr.* = vr.score;
            try ids.append(allocator, vr.id);
        } else {
            // Keep best score
            entry.value_ptr.* = @max(entry.value_ptr.*, vr.score);
        }
    }

    // Normalize keyword scores
    var max_kw: f32 = 0.0;
    for (keyword_results) |kr| {
        max_kw = @max(max_kw, kr.score);
    }
    if (max_kw < std.math.floatEps(f32)) max_kw = 1.0;

    for (keyword_results) |kr| {
        const normalized = kr.score / max_kw;
        const entry = try kw_scores.getOrPut(kr.id);
        if (!entry.found_existing) {
            entry.value_ptr.* = normalized;
            // Check if this id already exists in vector results
            if (!vec_scores.contains(kr.id)) {
                try ids.append(allocator, kr.id);
            }
        } else {
            entry.value_ptr.* = @max(entry.value_ptr.*, normalized);
        }
    }

    // Build scored results
    var results: std.ArrayList(ScoredResult) = .empty;
    defer results.deinit(allocator);

    for (ids.items) |id| {
        const vs = vec_scores.get(id);
        const ks = kw_scores.get(id);
        const vs_val = vs orelse 0.0;
        const ks_val = ks orelse 0.0;
        const final = vector_weight * vs_val + keyword_weight * ks_val;
        try results.append(allocator, .{
            .id = id,
            .vector_score = vs,
            .keyword_score = ks,
            .final_score = final,
        });
    }

    // Sort by final_score descending
    std.mem.sortUnstable(ScoredResult, results.items, {}, struct {
        fn lessThan(_: void, lhs: ScoredResult, rhs: ScoredResult) bool {
            return lhs.final_score > rhs.final_score;
        }
    }.lessThan);

    // Truncate to limit
    const actual_limit = @min(limit, results.items.len);
    return allocator.dupe(ScoredResult, results.items[0..actual_limit]);
}

// ── Tests ─────────────────────────────────────────────────────────

test "cosine identical vectors" {
    const v = [_]f32{ 1.0, 2.0, 3.0 };
    const sim = cosineSimilarity(&v, &v);
    try std.testing.expect(@abs(sim - 1.0) < 0.001);
}

test "cosine orthogonal vectors" {
    const a = [_]f32{ 1.0, 0.0, 0.0 };
    const b = [_]f32{ 0.0, 1.0, 0.0 };
    const sim = cosineSimilarity(&a, &b);
    try std.testing.expect(@abs(sim) < 0.001);
}

test "cosine similar vectors" {
    const a = [_]f32{ 1.0, 2.0, 3.0 };
    const b = [_]f32{ 1.1, 2.1, 3.1 };
    const sim = cosineSimilarity(&a, &b);
    try std.testing.expect(sim > 0.99);
}

test "cosine empty returns zero" {
    const empty: []const f32 = &.{};
    try std.testing.expectEqual(@as(f32, 0.0), cosineSimilarity(empty, empty));
}

test "cosine mismatched lengths" {
    const a = [_]f32{1.0};
    const b = [_]f32{ 1.0, 2.0 };
    try std.testing.expectEqual(@as(f32, 0.0), cosineSimilarity(&a, &b));
}

test "cosine zero vector" {
    const a = [_]f32{ 0.0, 0.0, 0.0 };
    const b = [_]f32{ 1.0, 2.0, 3.0 };
    try std.testing.expectEqual(@as(f32, 0.0), cosineSimilarity(&a, &b));
}

test "cosine opposite vectors clamped to zero" {
    const a = [_]f32{ 1.0, 0.0 };
    const b = [_]f32{ -1.0, 0.0 };
    const sim = cosineSimilarity(&a, &b);
    try std.testing.expect(@abs(sim) < std.math.floatEps(f32));
}

test "cosine both zero vectors" {
    const a = [_]f32{ 0.0, 0.0 };
    const b = [_]f32{ 0.0, 0.0 };
    try std.testing.expect(@abs(cosineSimilarity(&a, &b)) < std.math.floatEps(f32));
}

test "cosine single element" {
    const a = [_]f32{5.0};
    const b = [_]f32{5.0};
    try std.testing.expect(@abs(cosineSimilarity(&a, &b) - 1.0) < 0.001);

    const c = [_]f32{-5.0};
    try std.testing.expect(@abs(cosineSimilarity(&a, &c)) < std.math.floatEps(f32));
}

test "vec bytes roundtrip" {
    const original = [_]f32{ 1.0, -2.5, 3.14, 0.0 };
    const bytes = try vecToBytes(std.testing.allocator, &original);
    defer std.testing.allocator.free(bytes);

    const restored = try bytesToVec(std.testing.allocator, bytes);
    defer std.testing.allocator.free(restored);

    try std.testing.expectEqual(@as(usize, 4), restored.len);
    for (original, restored) |a, b| {
        try std.testing.expect(@abs(a - b) < std.math.floatEps(f32));
    }
}

test "vec bytes empty" {
    const empty: []const f32 = &.{};
    const bytes = try vecToBytes(std.testing.allocator, empty);
    defer std.testing.allocator.free(bytes);
    try std.testing.expectEqual(@as(usize, 0), bytes.len);

    const restored = try bytesToVec(std.testing.allocator, bytes);
    defer std.testing.allocator.free(restored);
    try std.testing.expectEqual(@as(usize, 0), restored.len);
}

test "bytes to vec non-aligned truncates" {
    // 5 bytes -> only first 4 used (1 float), last byte dropped
    const bytes = [_]u8{ 0, 0, 0, 0, 0xFF };
    const result = try bytesToVec(std.testing.allocator, &bytes);
    defer std.testing.allocator.free(result);
    try std.testing.expectEqual(@as(usize, 1), result.len);
    try std.testing.expect(@abs(result[0]) < std.math.floatEps(f32));
}

test "bytes to vec three bytes returns empty" {
    const bytes = [_]u8{ 1, 2, 3 };
    const result = try bytesToVec(std.testing.allocator, &bytes);
    defer std.testing.allocator.free(result);
    try std.testing.expectEqual(@as(usize, 0), result.len);
}

test "hybrid merge vector only" {
    const vec_results = [_]IdScore{
        .{ .id = "a", .score = 0.9 },
        .{ .id = "b", .score = 0.5 },
    };
    const merged = try hybridMerge(std.testing.allocator, &vec_results, &.{}, 0.7, 0.3, 10);
    defer std.testing.allocator.free(merged);

    try std.testing.expectEqual(@as(usize, 2), merged.len);
    try std.testing.expectEqualStrings("a", merged[0].id);
    try std.testing.expect(merged[0].final_score > merged[1].final_score);
}

test "hybrid merge keyword only" {
    const kw_results = [_]IdScore{
        .{ .id = "x", .score = 10.0 },
        .{ .id = "y", .score = 5.0 },
    };
    const merged = try hybridMerge(std.testing.allocator, &.{}, &kw_results, 0.7, 0.3, 10);
    defer std.testing.allocator.free(merged);

    try std.testing.expectEqual(@as(usize, 2), merged.len);
    try std.testing.expectEqualStrings("x", merged[0].id);
}

test "hybrid merge deduplicates" {
    const vec_results = [_]IdScore{
        .{ .id = "a", .score = 0.9 },
    };
    const kw_results = [_]IdScore{
        .{ .id = "a", .score = 10.0 },
    };
    const merged = try hybridMerge(std.testing.allocator, &vec_results, &kw_results, 0.7, 0.3, 10);
    defer std.testing.allocator.free(merged);

    try std.testing.expectEqual(@as(usize, 1), merged.len);
    try std.testing.expectEqualStrings("a", merged[0].id);
    try std.testing.expect(merged[0].vector_score != null);
    try std.testing.expect(merged[0].keyword_score != null);
    // Final score should be higher than vector alone
    try std.testing.expect(merged[0].final_score > 0.7 * 0.9);
}

test "hybrid merge respects limit" {
    var vec_results: [20]IdScore = undefined;
    var id_bufs: [20][8]u8 = undefined;
    for (0..20) |i| {
        const id = std.fmt.bufPrint(&id_bufs[i], "item_{d}", .{i}) catch "?";
        vec_results[i] = .{ .id = id, .score = 1.0 - @as(f32, @floatFromInt(i)) * 0.05 };
    }
    const merged = try hybridMerge(std.testing.allocator, &vec_results, &.{}, 1.0, 0.0, 5);
    defer std.testing.allocator.free(merged);
    try std.testing.expectEqual(@as(usize, 5), merged.len);
}

test "hybrid merge empty inputs" {
    const merged = try hybridMerge(std.testing.allocator, &.{}, &.{}, 0.7, 0.3, 10);
    defer std.testing.allocator.free(merged);
    try std.testing.expectEqual(@as(usize, 0), merged.len);
}

test "hybrid merge limit zero" {
    const vec_results = [_]IdScore{
        .{ .id = "a", .score = 0.9 },
    };
    const merged = try hybridMerge(std.testing.allocator, &vec_results, &.{}, 0.7, 0.3, 0);
    defer std.testing.allocator.free(merged);
    try std.testing.expectEqual(@as(usize, 0), merged.len);
}

test "hybrid merge zero weights" {
    const vec_results = [_]IdScore{
        .{ .id = "a", .score = 0.9 },
    };
    const kw_results = [_]IdScore{
        .{ .id = "b", .score = 10.0 },
    };
    const merged = try hybridMerge(std.testing.allocator, &vec_results, &kw_results, 0.0, 0.0, 10);
    defer std.testing.allocator.free(merged);
    for (merged) |r| {
        try std.testing.expect(@abs(r.final_score) < std.math.floatEps(f32));
    }
}

test "vector index search ranks nearest normalized neighbor" {
    var index = VectorIndex.init(std.testing.allocator, 3, .{});
    defer index.deinit();

    try index.upsert("alpha", &.{ 1.0, 0.0, 0.0 });
    try index.upsert("beta", &.{ 0.0, 1.0, 0.0 });
    try index.upsert("gamma", &.{ 0.8, 0.2, 0.0 });

    const results = try index.search(std.testing.allocator, &.{ 0.9, 0.1, 0.0 }, 2);
    defer std.testing.allocator.free(results);

    try std.testing.expectEqual(@as(usize, 2), results.len);
    try std.testing.expectEqualStrings("alpha", results[0].id);
    try std.testing.expect(results[0].score >= results[1].score);
}

test "vector index upsert updates bucket membership without growing count" {
    var index = VectorIndex.init(std.testing.allocator, 2, .{
        .hash_bits = 2,
        .fallback_full_scan_threshold = 0,
    });
    defer index.deinit();

    try index.upsert("doc", &.{ 1.0, 0.0 });
    try std.testing.expectEqual(@as(usize, 1), index.count());

    try index.upsert("doc", &.{ -1.0, 0.0 });
    try std.testing.expectEqual(@as(usize, 1), index.count());

    const results = try index.search(std.testing.allocator, &.{ -1.0, 0.0 }, 1);
    defer std.testing.allocator.free(results);

    try std.testing.expectEqual(@as(usize, 1), results.len);
    try std.testing.expectEqualStrings("doc", results[0].id);
    try std.testing.expect(results[0].score > 0.99);
}

test "vector index remove compacts moved entries" {
    var index = VectorIndex.init(std.testing.allocator, 2, .{
        .hash_bits = 2,
        .fallback_full_scan_threshold = 0,
    });
    defer index.deinit();

    try index.upsert("alpha", &.{ 1.0, 0.0 });
    try index.upsert("beta", &.{ 0.0, 1.0 });
    try index.upsert("gamma", &.{ -1.0, 0.0 });

    try std.testing.expect(index.remove("beta"));
    try std.testing.expectEqual(@as(usize, 2), index.count());
    try std.testing.expect(!index.remove("beta"));

    const results = try index.search(std.testing.allocator, &.{ -1.0, 0.0 }, 2);
    defer std.testing.allocator.free(results);

    try std.testing.expectEqual(@as(usize, 2), results.len);
    try std.testing.expectEqualStrings("gamma", results[0].id);
}

test "vector index falls back to full scan when bucket is sparse" {
    var index = VectorIndex.init(std.testing.allocator, 2, .{
        .hash_bits = 2,
        .probe_neighbors = false,
        .fallback_full_scan_threshold = 2,
    });
    defer index.deinit();

    try index.upsert("alpha", &.{ 1.0, -0.1 });
    try index.upsert("beta", &.{ -0.1, 1.0 });

    const results = try index.search(std.testing.allocator, &.{ -1.0, 0.0 }, 1);
    defer std.testing.allocator.free(results);

    try std.testing.expectEqual(@as(usize, 1), results.len);
    try std.testing.expectEqualStrings("beta", results[0].id);
}

test "vector index rejects mismatched dimensions" {
    var index = VectorIndex.init(std.testing.allocator, 3, .{});
    defer index.deinit();

    try std.testing.expectError(error.DimensionMismatch, index.upsert("bad", &.{ 1.0, 2.0 }));
    try std.testing.expectError(error.DimensionMismatch, index.search(std.testing.allocator, &.{ 1.0, 2.0 }, 1));
}
