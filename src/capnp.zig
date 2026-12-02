const std = @import("std");

pub const Error = error{
    InvalidPointer,
    DepthLimitExceeded,
    TraversalLimitExceeded,
    InvalidText,
    OutOfBounds,
    TypeMismatch,
};

/// Errors that can occur while building a message. Builders need the full
/// allocator error set because segment allocation may fail, plus structural
/// errors such as setting a field that does not exist in the wire struct.
pub const BuildError = std.mem.Allocator.Error || Error || error{
    StructTooSmall,
    AlreadyInitialized,
    OffsetOverflow,
    MessageTooLarge,
    SegmentLimitReached,
    NoSpaceLeft,
};

pub const Ptr = extern union {
    pub const Tag = enum(u2) {
        @"struct" = 0,
        list = 1,
        inter_segment = 2,
        capability = 3,
    };

    pub const StructD = packed struct(u64) {
        type: u2 = 0,
        offset_words: i30,
        data_words: u16,
        ptr_words: u16,
    };
    pub const ListD = packed struct(u64) {
        type: u2 = 1,
        offset_words: i30,
        element_size: u3,
        elements_or_words: u29,

        pub fn sizeInWords(ls: *const ListD) u29 {
            return switch (ls.element_size) {
                0 => 0,
                1 => (ls.elements_or_words + 63) / 64,
                2 => (ls.elements_or_words + 7) / 8,
                3 => (ls.elements_or_words + 3) / 4,
                4 => (ls.elements_or_words + 1) / 2,
                5, 6 => ls.elements_or_words,
                7 => ls.elements_or_words + 1,
            };
        }
    };
    pub const InterSegment = packed struct(u64) {
        type: u2 = 2,
        double: bool,
        offset: u29,
        segment: u32,
    };
    pub const Capability = packed struct(u64) {
        type: u2 = 3,
        _: u30 = 0,
        index: u32,
    };
    const Type = packed struct(u64) {
        type: u2,
        _: u62,
    };
    @"struct": StructD,
    list: ListD,
    inter_segment: InterSegment,
    capability: Capability,

    bits: u64,
    type: Type,

    pub fn of_u64(ptr: u64) Ptr {
        return .{ .bits = ptr };
    }

    pub fn to_u64(ptr: Ptr) u64 {
        return ptr.bits;
    }

    pub fn tag(self: Ptr) Tag {
        return @fromBackingInt(self.type.type);
    }
};

pub const ReaderOptions = struct {
    traversal_limit_words: ?u64 = 8 * 1024 * 1024,
    nesting_limit: u32 = 64,

    pub const trusted = ReaderOptions{
        .traversal_limit_words = null,
        .nesting_limit = std.math.maxInt(u32),
    };
};

// pub const Limiter = struct {
//     remaining: u64,
//     trusted: bool = false,

//     pub fn charge(self: *Limiter, words: u64) bool {
//         if (self.trusted) return true;

//         if (words > self.remaining) return false;
//         self.remaining -= words;
//         return true;
//     }
// };

// --------------------------------------- Segment Store ---------------------------------------

pub const SegmentStore = struct {
    // Usefull when the capacity is known in compile time
    // and the allocator is a fixed buffer allocator.
    // This is the additional size the buffer needs to be.
    pub const single_segment_additional_data = 24;

    allocator: std.mem.Allocator,
    segments: std.ArrayList([]align(8) u8),
    capacities: std.ArrayList(u32),

    pub fn init(allocator: std.mem.Allocator, initial_capacity: usize) BuildError!SegmentStore {
        const capacity: usize = @max(8, std.mem.alignForward(usize, initial_capacity, 8));
        const max_bytes: usize = @as(usize, MAX_SEGMENT_WORDS) * 8;
        if (capacity > max_bytes) return error.MessageTooLarge;

        const buffer = try allocator.alignedAlloc(u8, .@"8", capacity);
        errdefer allocator.free(buffer);

        var segments = try std.ArrayList([]align(8) u8).initCapacity(allocator, 1);
        errdefer segments.deinit(allocator);
        try segments.append(allocator, buffer[0..0]);

        var capacities = try std.ArrayList(u32).initCapacity(allocator, 1);
        errdefer capacities.deinit(allocator);
        try capacities.append(allocator, @intCast(capacity));

        return .{
            .segments = segments,
            .allocator = allocator,
            .capacities = capacities,
        };
    }

    pub fn deinit(self: *SegmentStore) void {
        for (self.segments.items, 0..) |bytes, i| {
            self.allocator.free(bytes.ptr[0..self.capacities.items[i]]);
        }
        self.segments.deinit(self.allocator);
        self.capacities.deinit(self.allocator);
    }

    pub fn rootStruct(self: *SegmentStore, T: type, R: type, trait: BuilderCreatorTrait(T, R)) BuildError!T {
        const ctx = self.root();
        return ctx.getOrInitPtr(0, T, R, trait);
    }

    // get the first ptr word context
    pub fn root(self: *SegmentStore) BuildContext {
        if (self.segments.items[0].len == 0) {
            _ = self.reserve(0, 1);
        }
        return .{ .store = self, .segment = 0, .offset_words = 0 };
    }

    pub inline fn get(self: *const SegmentStore, idx: u32) []align(8) u8 {
        return self.segments.items[idx];
    }

    pub inline fn segmentUsed(self: *const SegmentStore, segment: u32) u32 {
        return @intCast(self.segments.items[segment].len);
    }

    /// Returns the segment index
    pub fn add(self: *SegmentStore, words: u32) BuildError!u32 {
        if (self.segments.items.len >= @as(usize, MAX_SEGMENTS)) {
            return error.SegmentLimitReached;
        }

        const bytes = @as(u64, words) * 8;
        const max_bytes: u32 = comptime MAX_SEGMENT_WORDS * 8;
        if (bytes > max_bytes) return error.MessageTooLarge;

        const min_addr = std.mem.alignForward(u64, bytes, 8);

        const last_capacity: u32 = self.capacities.last().?;
        var last_capacity_doubled = std.math.mul(u32, last_capacity, 2) catch std.math.maxInt(u32);
        last_capacity_doubled = std.mem.alignForward(u32, last_capacity_doubled, 8);

        const new_capacity: u32 = @min(@max(last_capacity_doubled, min_addr), max_bytes);

        const buffer = try self.allocator.alignedAlloc(u8, .@"8", @intCast(new_capacity));
        errdefer self.allocator.free(buffer);

        try self.segments.append(self.allocator, buffer[0..0]);
        errdefer _ = self.segments.pop();

        try self.capacities.append(self.allocator, new_capacity);
        return @intCast(self.segments.items.len - 1);
    }

    /// Zeroed reserved memory and returns the word offset where the range starts.
    pub fn reserve(self: *SegmentStore, segment: u32, words: u32) u32 {
        const bytes: u64 = @as(u64, words) * 8;
        const used: usize = @intCast(self.segmentUsed(segment));
        const capacity = self.capacities.items[segment];
        const seg = self.segments.items[segment].ptr[0..capacity];

        std.debug.assert(bytes <= capacity - used);
        @memset(seg[used .. used + bytes], 0);
        self.segments.items[segment] = seg[0 .. used + bytes];
        return @intCast(used / 8);
    }

    pub fn asSegements(self: *const SegmentStore) Segments {
        return .{ .items = self.segments.items };
    }

    pub fn serializedSize(self: *const SegmentStore) usize {
        return self.asSegements().serializedSize();
    }

    test "SegmentStore size" {
        try std.testing.expectEqual(80, @sizeOf(SegmentStore));
    }
};

pub const Segments = struct {
    items: []const []align(8) const u8,

    pub fn rootStruct(self: Segments, T: type, trait: ReaderCreatorTrait(T)) !T {
        return trait.from_context(self.root());
    }

    // get the first ptr word context
    pub fn root(self: Segments) ReadContext {
        return .{ .segments = self, .segment = 0, .offset_words = 0 };
    }

    pub inline fn count(self: Segments) u32 {
        return @intCast(self.items.len);
    }

    pub inline fn get(self: Segments, idx: u32) []align(8) const u8 {
        return self.items[idx];
    }

    pub fn total(self: Segments) usize {
        var result: usize = 0;
        for (self.items) |item| {
            result = std.math.add(usize, result, item.len) catch std.math.maxInt(usize);
        }
        return result;
    }

    pub inline fn wordAt(self: Segments, idx: u32, offset: u64) u64 {
        std.debug.assert((std.math.divExact(u64, offset, 8) catch null) != null);
        const segment = self.get(idx);
        std.debug.assert(offset + 8 <= segment.len);
        return alignedReadInt(u64, @alignCast(segment[@intCast(offset)..]));
    }

    /// Validates that [start_word, start_word + words) is inside `segment`.
    pub fn checkObject(self: Segments, idx: u32, start_word: u32, words: u32) bool {
        if (idx >= self.items.len) return false;

        const start_bytes: u64 = @as(u64, start_word) * 8;
        const bytes: u64 = @as(u64, words) * 8;
        const segment_bytes: u64 = self.items[idx].len;

        if (start_bytes > segment_bytes) return false;
        if (bytes > segment_bytes - start_bytes) return false;

        return true;
    }

    /// Exact size of the framed serialized message.
    pub fn serializedSize(self: *const Segments) usize {
        const segment_count = self.items.len;
        const table_bytes = 4 * (segment_count + 1);
        const header_size = std.mem.alignForward(usize, table_bytes, 8);

        var bytes_total: usize = header_size;
        for (self.items[0..segment_count]) |segment| {
            bytes_total = bytes_total + segment.len;
        }
        return bytes_total;
    }

    pub fn copy(self: *const Segments, allocator: std.mem.Allocator) !Segments {
        const segment_count = self.items.len;
        const segments = try allocator.alloc([]align(8) const u8, segment_count);

        for (self.items, 0..) |item, i| {
            const buffer = try allocator.alignedAlloc(u8, .@"8", item.len);
            @memcpy(buffer, item);
            segments[i] = buffer;
        }

        return .{ .items = segments };
    }
};

// --------------------------------------- Builders ---------------------------------------

pub const BuildContext = struct {
    store: *SegmentStore,
    segment: u32,
    offset_words: u32,

    pub fn getSegment(self: *const BuildContext) []align(8) u8 {
        return self.store.segments.items[self.segment];
    }

    pub fn hasCapacity(self: *const BuildContext, segment: u32, words: u32) bool {
        if (segment >= self.store.segments.items.len) return false;
        const used = self.store.segmentUsed(segment);
        const capacity = self.store.capacities.items[segment];
        if (used > capacity) return false;
        const bytes: u64 = @as(u64, words) * 8;
        return capacity - used >= bytes;
    }

    pub fn alloc(self: *const BuildContext, prefered_segment: u32, words: u32) BuildError!BuildContext {
        if (self.hasCapacity(prefered_segment, words)) {
            return .{
                .store = self.store,
                .segment = prefered_segment,
                .offset_words = self.store.reserve(prefered_segment, words),
            };
        }

        for (0..self.store.segments.items.len) |i| {
            if (i == prefered_segment) continue;
            const sgm_idx: u32 = @intCast(i);
            if (self.hasCapacity(sgm_idx, words)) {
                return .{
                    .store = self.store,
                    .segment = sgm_idx,
                    .offset_words = self.store.reserve(sgm_idx, words),
                };
            }
        }

        const new_segment = try self.store.add(words);
        return .{
            .store = self.store,
            .segment = new_segment,
            .offset_words = self.store.reserve(new_segment, words),
        };
    }

    pub fn writeBool(self: *const BuildContext, offset: u32, shift: u3, value: bool) void {
        const old = self.asReader().readInt(u8, offset);

        const mask: u8 = @as(u8, 1) << shift;
        const bit: u8 = @as(u8, @intFromBool(value)) << shift;

        const new = (old & ~mask) | bit;

        self.writeInt(u8, offset, new);
    }

    pub fn writeInt(self: *const BuildContext, T: type, sized_offset: u32, value: T) void {
        const size = @sizeOf(T);
        const offset: u64 = (@as(u64, self.offset_words) * 8) + (@as(u64, sized_offset) * size);

        std.debug.assert(self.store.capacities.items[self.segment] >= offset + size);

        alignedWriteInt(T, @alignCast(self.store.get(self.segment)[offset .. offset + size]), value);
    }

    pub fn writeRawPtr(self: *const BuildContext, ptr: Ptr) void {
        self.writeInt(u64, 0, ptr.to_u64());
    }

    // writes the pointer and return a build context pointing to the ptr content
    pub fn writePtr(self: *const BuildContext, ptr_: Ptr) BuildError!BuildContext {
        var ptr = ptr_;
        var to_alloc: u32 = 0;
        switch (ptr.tag()) {
            .@"struct" => {
                const strc = ptr.@"struct";
                if (strc.ptr_words == 0 and strc.data_words == 0) {
                    if (strc.offset_words == 0) {
                        self.writeInt(u64, 0, 0);
                        return self.*;
                    } else {
                        self.writeRawPtr(ptr);
                        return self.*;
                    }
                }
                to_alloc = @as(u32, strc.data_words) + strc.ptr_words;
            },
            .list => {
                const ls = ptr.list;
                to_alloc = ls.sizeInWords();
            },
            .inter_segment, .capability => {
                self.writeRawPtr(ptr);
                return self.*;
            },
        }

        to_alloc = if (self.hasCapacity(self.segment, to_alloc))
            to_alloc
        else
            std.math.add(u32, to_alloc, 1) catch return error.MessageTooLarge;

        var content_ctx = try self.alloc(self.segment, to_alloc);

        if (content_ctx.segment == self.segment) {
            const delta: i64 = @as(i64, content_ctx.offset_words) - @as(i64, self.offset_words) - 1;
            const offset: i30 = std.math.cast(i30, delta) orelse return error.OffsetOverflow;
            switch (ptr.tag()) {
                .@"struct" => ptr.@"struct".offset_words = offset,
                .list => ptr.list.offset_words = offset,
                else => unreachable,
            }
        } else {
            const ptr_offset: u29 = @truncate(content_ctx.offset_words);
            content_ctx.writeRawPtr(ptr);
            content_ctx.offset_words += 1;
            ptr = Ptr{
                .inter_segment = .{
                    .double = false,
                    .offset = ptr_offset,
                    .segment = content_ctx.segment,
                },
            };
        }
        self.writeRawPtr(ptr);
        return content_ctx;
    }

    pub fn getOrInitPtr(
        self: *const BuildContext,
        offset_words: u32,
        BuilderT: type,
        ReaderT: type,
        trait: BuilderCreatorTrait(BuilderT, ReaderT),
    ) BuildError!BuilderT {
        var ctx = self.*;
        ctx.offset_words += offset_words;
        const raw = ctx.asReader().readPtrRaw();
        if (raw.bits == 0 and trait.ptr.tag() != .list) {
            _ = try ctx.writePtr(trait.ptr);
        }
        return trait.from_context(ctx);
    }

    pub fn memcpy(self: *const BuildContext, source: []const u8) BuildContext {
        const sgmnt = self.getSegment();
        const start: usize = @intCast(@as(u64, self.offset_words) * 8);
        @memcpy(sgmnt[start..][0..source.len], source);
        return .{
            .offset_words = self.offset_words + (std.math.divCeil(
                u32,
                @intCast(source.len),
                8,
            ) catch unreachable),
            .segment = self.segment,
            .store = self.store,
        };
    }

    pub fn asReader(self: *const BuildContext) ReadContext {
        return .{
            .segments = self.store.asSegements(),
            .segment = self.segment,
            .offset_words = self.offset_words,
        };
    }
};

pub const StructBuilder = struct {
    context: BuildContext,
    data_words: u16,
    ptr_words: u16,

    pub fn fromContext(context: BuildContext) Error!StructBuilder {
        const resolved = try context.asReader().readPtr();
        if (resolved.ptr.tag() != .@"struct") {
            return Error.TypeMismatch;
        }
        return .{
            .context = BuildContext{
                .store = context.store,
                .offset_words = resolved.context.offset_words,
                .segment = resolved.context.segment,
            },
            .data_words = resolved.ptr.@"struct".data_words,
            .ptr_words = resolved.ptr.@"struct".ptr_words,
        };
    }

    pub fn writeBoolField(self: *const StructBuilder, offset: u32, shift: u3, value: bool) void {
        return self.context.writeBool(offset, shift, value);
    }

    pub fn writeIntField(self: *const StructBuilder, comptime T: type, sized_offset: u32, value: T) void {
        return self.context.writeInt(T, sized_offset, value);
    }

    pub fn writeStringField(self: *const StructBuilder, ptr_no: u16, value: [:0]const u8) BuildError!void {
        if (ptr_no >= self.ptr_words) return error.StructTooSmall;

        var ctx = self.context;
        ctx.offset_words += self.data_words + ptr_no;

        var text = Text.Builder{ .list = try ListBuilder(u8).fromContext(ctx) };
        try text.text(value);
    }

    pub fn writeDataField(self: *const StructBuilder, ptr_no: u16, value: []const u8) BuildError!void {
        if (ptr_no >= self.ptr_words) return error.StructTooSmall;

        var ctx = self.context;
        ctx.offset_words += self.data_words + ptr_no;

        var data = Data.Builder{ .list = try ListBuilder(u8).fromContext(ctx) };
        try data.setData(value);
    }

    pub fn getOrInitPtrField(
        self: *const StructBuilder,
        ptr_no: u32,
        BuilderT: type,
        ReaderT: type,
        trait: BuilderCreatorTrait(BuilderT, ReaderT),
    ) BuildError!BuilderT {
        if (ptr_no >= self.ptr_words) return error.StructTooSmall;
        return self.context.getOrInitPtr(self.data_words + ptr_no, BuilderT, ReaderT, trait);
    }

    pub fn asReader(self: *const StructBuilder) StructReader {
        return .{
            .context = self.context.asReader(),
            .data_words = self.data_words,
            .ptr_words = self.ptr_words,
        };
    }
};

pub fn ListBuilder(T: type) type {
    return struct {
        const Self = @This();
        const element_size: u3 = listElementSize(T);

        pub const creator_trait = BuilderCreatorTrait(Self, ListReader(T)){
            .from_context = fromContext,
            .from_null = fromNull,
            .reader_trait = ListReader(T).creator_trait,
            .ptr = Ptr{ .list = .{
                .element_size = element_size,
                .offset_words = 0,
                .elements_or_words = 0,
            } },
        };

        context: BuildContext,
        length: u29,

        fn content(self: *const Self) BuildContext {
            const resolved = self.context.asReader().readPtr() catch unreachable;
            return resolved.context.toBuild(self.context.store);
        }

        pub fn fromNull(context: BuildContext) Self {
            return .{ .context = context, .length = 0 };
        }

        pub fn fromContext(context: BuildContext) Error!Self {
            const resolved = try context.asReader().readPtr();
            if (resolved.ptr.bits == 0) return fromNull(context);
            if (resolved.ptr.tag() != .list) return Error.TypeMismatch;
            if (resolved.ptr.list.element_size != element_size) {
                return Error.TypeMismatch;
            }

            return .{
                .context = context,
                .length = resolved.ptr.list.elements_or_words,
            };
        }

        pub fn init(self: *Self, length: u29) BuildError!void {
            if (!self.isNull()) return error.AlreadyInitialized;

            _ = try self.context.writePtr(.{ .list = .{
                .element_size = element_size,
                .elements_or_words = length,
                .offset_words = 0,
            } });

            self.length = length;
        }

        pub fn set(self: *Self, index: u32, value: T) void {
            std.debug.assert(index < self.length);
            if (T == bool) {
                const bucket = index / 8;
                const shift: u3 = @intCast(index % 8);
                self.content().writeBool(bucket, shift, value);
                return;
            }
            if (@typeInfo(T) == .@"enum") {
                self.content().writeInt(u16, index, @intCast(@backingInt(value)));
                return;
            }
            self.content().writeInt(T, index, value);
        }

        pub fn asReader(self: *const Self) ListReader(T) {
            return ListReader(T).fromPtr(self.content().asReader(), .{
                .offset_words = 0,
                .element_size = element_size,
                .elements_or_words = self.length,
            }) catch unreachable;
        }

        pub fn isNull(self: *const Self) bool {
            return self.context.asReader().readPtrRaw().bits == 0;
        }
    };
}

pub fn CompositeListBuilder(T: type, ReaderT: type, trait: BuilderCreatorTrait(T, ReaderT)) type {
    return struct {
        const Self = @This();
        const child_trait = trait;

        pub const creator_trait = BuilderCreatorTrait(Self, CompositeListReader(trait.Reader, trait.reader_trait)){
            .from_context = fromContext,
            .from_null = fromNull,
            .reader_trait = CompositeListReader(trait.Reader, trait.reader_trait).creator_trait,
            .ptr = Ptr{ .list = .{
                .element_size = 7,
                .elements_or_words = 0,
                .offset_words = 0,
            } },
        };

        context: BuildContext,
        length: u32,

        pub fn fromNull(context: BuildContext) Self {
            return .{ .context = context, .length = 0 };
        }

        pub fn fromContext(context: BuildContext) Error!Self {
            const resolved = try context.asReader().readPtr();
            if (resolved.ptr.bits == 0) return fromNull(context);
            if (resolved.ptr.tag() != .list) return Error.TypeMismatch;
            if (resolved.ptr.list.element_size != 7) {
                return Error.TypeMismatch;
            }
            if (resolved.ptr.list.elements_or_words == 0) return fromNull(context);

            const tag = resolved.context.readPtrRaw();
            if (tag.bits == 0 or tag.tag() != .@"struct") return Error.InvalidPointer;
            const len = std.math.cast(u32, tag.@"struct".offset_words) orelse
                return Error.InvalidPointer;

            const stride = @as(u64, tag.@"struct".data_words) + tag.@"struct".ptr_words;
            if (stride * len != resolved.ptr.list.elements_or_words) {
                return Error.InvalidPointer;
            }

            return .{ .context = context, .length = len };
        }

        fn content(self: *const Self) BuildContext {
            var resolved = self.context.asReader().readPtr() catch unreachable;
            resolved.context.offset_words += 1;
            return resolved.context.toBuild(self.context.store);
        }

        pub fn init(self: *Self, length: u29) BuildError!void {
            if (!self.isNull()) return error.AlreadyInitialized;

            const strct = trait.ptr.@"struct";
            const stride = @as(u32, strct.data_words) + strct.ptr_words;
            const payload_words = std.math.mul(u32, stride, length) catch
                return error.MessageTooLarge;

            const content_ctx = try self.context.writePtr(.{ .list = .{
                .element_size = 7,
                .elements_or_words = std.math.cast(u29, payload_words) orelse
                    return error.MessageTooLarge,
                .offset_words = 0,
            } });

            content_ctx.writeRawPtr(.{ .@"struct" = .{
                .data_words = strct.data_words,
                .ptr_words = strct.ptr_words,
                .offset_words = @intCast(length),
            } });

            self.length = length;
        }

        pub fn set(self: *Self, index: u32) T {
            std.debug.assert(index < self.length);

            const stride: u32 = @as(u32, trait.ptr.@"struct".data_words) +
                trait.ptr.@"struct".ptr_words;
            var context = self.content();
            context.offset_words += stride * index;
            return trait.from_struct_builder.?(.{
                .context = context,
                .data_words = trait.ptr.@"struct".data_words,
                .ptr_words = trait.ptr.@"struct".ptr_words,
            });
        }

        pub fn asReader(self: *const Self) CompositeListReader(ReaderT, trait.reader_trait) {
            return .{
                .context = self.content().asReader(),
                .length = self.length,
                .data_words = trait.ptr.@"struct".data_words,
                .ptr_words = trait.ptr.@"struct".ptr_words,
            };
        }

        pub fn isNull(self: *const Self) bool {
            return self.context.asReader().readPtrRaw().bits == 0;
        }
    };
}

pub const AnyPointerBuilder = struct {
    pub const creator_trait = BuilderCreatorTrait(@This(), AnyPointerReader){
        .from_context = fromContext,
        .from_null = fromNull,
        .ptr = Ptr.of_u64(0),
        .reader_trait = AnyPointerReader.creator_trait,
    };

    context: BuildContext,

    pub fn fromNull(context: BuildContext) AnyPointerBuilder {
        return .{ .context = context };
    }

    pub fn fromContext(context: BuildContext) Error!AnyPointerBuilder {
        return .{ .context = context };
    }

    pub fn isNull(self: AnyPointerBuilder) bool {
        return self.context.asReader().readPtrRaw().bits == 0;
    }

    pub fn @"struct"(
        self: AnyPointerBuilder,
        BuilderT: type,
        ReaderT: type,
        trait: BuilderCreatorTrait(BuilderT, ReaderT),
    ) BuildError!BuilderT {
        return self.context.getOrInitPtr(0, BuilderT, ReaderT, trait);
    }

    pub fn list(self: AnyPointerBuilder, comptime T: type) BuildError!ListBuilder(T) {
        return ListBuilder(T).fromContext(self.context);
    }

    pub fn text(self: AnyPointerBuilder, value: []const u8) BuildError!void {
        var text_ = Text.Builder{ .list = try self.list(u8) };
        try text_.text(value);
    }

    pub fn data(self: AnyPointerBuilder, value: []const u8) BuildError!void {
        var data_ = Data.Builder{ .list = try self.list(u8) };
        try data_.setData(value);
    }

    pub fn capability(self: AnyPointerBuilder, index: u32) void {
        self.context.writeRawPtr(.{ .capability = .{ .index = index } });
    }

    pub fn clear(self: AnyPointerBuilder) void {
        self.context.writeRawPtr(.{ .bits = 0 });
    }

    pub fn copyFrom(self: AnyPointerBuilder, other: AnyPointerReader) BuildError!void {
        const other_resolved = try other.context.readPtr();
        const content_ctx = try self.context.writePtr(other_resolved.ptr);
        switch (other_resolved.ptr.tag()) {
            .inter_segment => unreachable,
            .capability => {},
            .@"struct" => {
                const strct = other_resolved.ptr.@"struct";

                const other_data_bytes = try other_resolved.context.readData(
                    @as(u32, strct.data_words) * 8,
                );

                var ptr_ctx = content_ctx.memcpy(other_data_bytes);

                var other_ptr_ctx = other_resolved.context;
                other_ptr_ctx.offset_words += strct.data_words;
                for (0..strct.ptr_words) |_| {
                    const anyptr = try AnyPointerBuilder.fromContext(ptr_ctx);
                    try anyptr.copyFrom(try AnyPointerReader.fromContext(other_ptr_ctx));
                    ptr_ctx.offset_words += 1;
                    other_ptr_ctx.offset_words += 1;
                }
            },
            .list => {
                const ls = other_resolved.ptr.list;
                const size_in_bytes: u32 = ls.sizeInWords() * 8;

                if (ls.element_size == 6) {
                    var elements_ctx = content_ctx;
                    var other_elements_ctx = other_resolved.context;
                    for (0..ls.elements_or_words) |_| {
                        const anyptr = try AnyPointerBuilder.fromContext(elements_ctx);
                        try anyptr.copyFrom(try AnyPointerReader.fromContext(other_elements_ctx));

                        elements_ctx.offset_words += 1;
                        other_elements_ctx.offset_words += 1;
                    }
                } else {
                    const other_data_bytes = try other_resolved.context.readData(@as(u32, size_in_bytes));
                    _ = content_ctx.memcpy(other_data_bytes);

                    if (ls.element_size == 7) {
                        const tag_ptr = content_ctx.asReader().readPtrRaw();
                        if (tag_ptr.tag() != .@"struct")
                            return Error.InvalidPointer;
                        const tag_struct = tag_ptr.@"struct";
                        const count: u32 = std.math.cast(u32, tag_struct.offset_words) orelse
                            return Error.InvalidPointer;

                        var other_elements_ctx = other_resolved.context;
                        other_elements_ctx.offset_words += 1;
                        var elements_ctx = content_ctx;
                        elements_ctx.offset_words += 1;

                        if (tag_struct.ptr_words > 0) {
                            for (0..count) |_| {
                                other_elements_ctx.offset_words += tag_struct.data_words;
                                elements_ctx.offset_words += tag_struct.data_words;

                                for (0..tag_struct.ptr_words) |_| {
                                    const anyptr = try AnyPointerBuilder.fromContext(elements_ctx);
                                    try anyptr.copyFrom(try AnyPointerReader.fromContext(other_elements_ctx));

                                    other_elements_ctx.offset_words += 1;
                                    elements_ctx.offset_words += 1;
                                }
                            }
                        }
                    }
                }
            },
        }
    }
};

pub const AnyPointerListBuilder = struct {
    pub const creator_trait = BuilderCreatorTrait(@This(), AnyPointerListReader){
        .from_null = fromNull,
        .from_context = fromContext,
        .reader_trait = AnyPointerListReader.creator_trait,
        .ptr = Ptr.of_u64(0),
    };

    context: BuildContext,
    length: u29,

    fn content(self: *const AnyPointerListBuilder) BuildContext {
        const resolved = self.context.asReader().readPtr() catch unreachable;
        return resolved.context.toBuild(self.context.store);
    }

    pub fn fromNull(context: BuildContext) AnyPointerListBuilder {
        return .{ .context = context, .length = 0 };
    }

    pub fn fromContext(context: BuildContext) Error!AnyPointerListBuilder {
        const resolved = try context.asReader().readPtr();
        if (resolved.ptr.bits == 0) return fromNull(context);
        if (resolved.ptr.tag() != .list) return Error.TypeMismatch;
        if (resolved.ptr.list.element_size != 6) return Error.TypeMismatch;

        return .{
            .context = context,
            .length = resolved.ptr.list.elements_or_words,
        };
    }

    pub fn init(self: *AnyPointerListBuilder, length: u29) BuildError!void {
        if (!self.isNull()) return error.AlreadyInitialized;

        _ = try self.context.writePtr(.{ .list = .{
            .element_size = 6,
            .elements_or_words = length,
            .offset_words = 0,
        } });

        self.length = length;
    }

    pub fn get(self: *const AnyPointerListBuilder, index: u32) AnyPointerBuilder {
        std.debug.assert(index < self.length);
        var context = self.content();
        context.offset_words += index;
        return AnyPointerBuilder.fromContext(context) catch unreachable;
    }

    pub fn asReader(self: *const AnyPointerListBuilder) AnyPointerListReader {
        return .{ .context = self.content().asReader(), .length = self.length };
    }

    pub fn isNull(self: *const AnyPointerListBuilder) bool {
        return self.context.asReader().readPtrRaw().bits == 0;
    }
};

// --------------------------------------- Readers ---------------------------------------

pub const ReadContext = struct {
    segments: Segments,
    segment: u32,
    offset_words: u32,

    pub fn fromSegments(segments: []const []align(8) const u8) ReadContext {
        return ReadContext{
            .segments = .{ .items = segments },
            .segment = 0,
            .offset_words = 0,
        };
    }

    pub fn toBuild(self: *const ReadContext, store: *SegmentStore) BuildContext {
        return .{
            .store = store,
            .segment = self.segment,
            .offset_words = self.offset_words,
        };
    }

    pub fn readPtrRaw(self: *const ReadContext) Ptr {
        return Ptr.of_u64(self.segments.wordAt(self.segment, self.offset_words * 8));
    }

    pub const Resolved = struct { context: ReadContext, ptr: Ptr };

    pub fn readPtr(self: *const ReadContext) Error!Resolved {
        var hops: u8 = 0;

        var ctx = self.*;

        while (true) {
            hops += 1;
            if (hops > 2) return Error.InvalidPointer;

            const raw = ctx.readPtrRaw();

            var tag: Ptr = undefined;
            var content_segment: u32 = 0;
            var content_word_offset: u32 = 0;

            switch (raw.tag()) {
                .capability => return .{ .context = ctx, .ptr = raw },
                .inter_segment => {
                    const far = raw.inter_segment;

                    if (far.segment >= ctx.segments.count()) return Error.InvalidPointer;

                    const pad_words: u64 = if (far.double) 2 else 1;

                    const segment_words: u64 = ctx.segments.get(far.segment).len / 8;
                    if (@as(u64, far.offset) + pad_words > segment_words) return Error.InvalidPointer;

                    if (!far.double) {
                        // The landing pad is a normal pointer relative to itself.
                        ctx.segment = far.segment;
                        ctx.offset_words = far.offset;
                        continue;
                    }

                    // Double-far: word 0 points at the content, word 1 is a tag.
                    const far_content = Ptr.of_u64(ctx.segments.wordAt(
                        far.segment,
                        @as(u64, far.offset) * 8,
                    ));
                    switch (far_content.tag()) {
                        .inter_segment => {
                            const target = far_content.inter_segment;
                            if (target.double) return Error.InvalidPointer;
                            if (target.segment >= ctx.segments.count()) return Error.InvalidPointer;

                            content_segment = target.segment;
                            content_word_offset = target.offset;
                        },
                        else => return Error.InvalidPointer,
                    }

                    tag = Ptr.of_u64(ctx.segments.wordAt(far.segment, @as(u64, (far.offset + 1)) * 8));
                    switch (tag.tag()) {
                        .list, .@"struct" => if (tag.list.offset_words != 0) return Error.InvalidPointer,
                        else => return Error.InvalidPointer,
                    }
                },
                .@"struct" => {
                    const strct = raw.@"struct";
                    content_segment = ctx.segment;

                    const tmp: i64 = @as(i64, ctx.offset_words) + 1 + @as(i32, strct.offset_words);
                    if (tmp < 0) return Error.InvalidPointer;

                    content_word_offset = @intCast(tmp);
                    tag = raw;
                },
                .list => {
                    const ls = raw.list;
                    content_segment = ctx.segment;

                    const tmp: i64 = @as(i64, ctx.offset_words) + 1 + @as(i32, ls.offset_words);
                    if (tmp < 0) return Error.InvalidPointer;

                    content_word_offset = @intCast(tmp);
                    tag = raw;
                },
            }

            switch (tag.tag()) {
                .@"struct" => {
                    const strct = tag.@"struct";
                    const words = @as(u32, strct.data_words) + strct.ptr_words;
                    if (!ctx.segments.checkObject(content_segment, content_word_offset, words)) {
                        return Error.OutOfBounds;
                    }

                    // if (!depth_lim.charge(1)) return Error.DepthLimitExceeded;
                    // if (!traversal_lim.charge(words)) return Error.TraversalLimitExceeded;

                    ctx.segment = content_segment;
                    ctx.offset_words = content_word_offset;

                    return .{
                        .ptr = Ptr{
                            .@"struct" = .{
                                .offset_words = strct.offset_words,
                                .data_words = strct.data_words,
                                .ptr_words = strct.ptr_words,
                            },
                        },
                        .context = ctx,
                    };
                },
                .list => {
                    const ls = tag.list;

                    const size_in_words = ls.sizeInWords();

                    if (!ctx.segments.checkObject(content_segment, content_word_offset, size_in_words)) {
                        return Error.OutOfBounds;
                    }

                    // // Void/zero-sized elements occupy no wire space, but they
                    // // count as one word each for traversal-limit purposes.
                    // const traversal_words: u32 =
                    //     if (ls.element_size == 0) ls.elements_or_words else words;

                    // if (!depth_lim.charge(1)) return Error.DepthLimitExceeded;
                    // if (!traversal_lim.charge(traversal_words)) return Error.TraversalLimitExceeded;

                    ctx.segment = content_segment;
                    ctx.offset_words = content_word_offset;

                    return .{
                        .ptr = Ptr{ .list = .{
                            .offset_words = ls.offset_words,
                            .element_size = ls.element_size,
                            .elements_or_words = ls.elements_or_words,
                        } },
                        .context = ctx,
                    };
                },
                else => return Error.InvalidPointer,
            }
        }
    }

    pub fn readInt(self: *const ReadContext, comptime T: type, sized_offset: u32) T {
        const size_in_bytes = @sizeOf(T);
        const offset = @as(u64, self.offset_words) * 8 + @as(u64, sized_offset) * size_in_bytes;
        const segment = self.segments.get(self.segment);

        if (segment.len < offset + size_in_bytes) {
            std.debug.panic("Read int out of bounds. Segment length: {} offset: {} size: {}", .{ self.segments.get(self.segment).len, offset, size_in_bytes });
        }
        return alignedReadInt(T, @alignCast(segment[offset .. offset + size_in_bytes]));
    }

    pub fn readBool(self: *const ReadContext, offset: u32, shift: u3) bool {
        return ((self.readInt(u8, offset) >> shift) & 1) != 0;
    }

    pub fn readString(self: *const ReadContext, length: u32) Error![:0]const u8 {
        if (length == 0) return "";

        const start: usize = self.offset_words * 8;
        const segment = self.segments.get(self.segment);
        if (start + length > segment.len) return Error.OutOfBounds;

        const text = segment[start..][0..length];
        if (text[length - 1] != 0) return Error.InvalidText;
        return text[0 .. length - 1 :0];
    }

    pub fn readData(self: ReadContext, length: u32) Error![]const u8 {
        if (length == 0) return "";

        const start: usize = @intCast(@as(u64, self.offset_words) * 8);
        const segment = self.segments.get(self.segment);
        if (start + length > segment.len) return Error.OutOfBounds;

        return segment[start..][0..length];
    }

    pub fn format(self: ReadContext, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("{{segments = {}, segment = {}, offset_words = {}}}", .{ self.segments.count(), self.segment, self.offset_words });
    }
};

pub fn ReaderCreatorTrait(T: type) type {
    return struct {
        from_null: fn (ReadContext) T,
        from_context: fn (context: ReadContext) Error!T,
        /// Used when the context already points at the struct content rather than
        /// at a pointer word, e.g. for inline-composite list elements.
        from_struct_reader: ?fn (StructReader) T = null,
        comptime type: type = T,
    };
}

const Tuple = struct {
    reader: type,
    builder: type,
};
pub fn AssertIsBuilderCreatorTrait(comptime trait: anytype) Tuple {
    const Type = @TypeOf(trait);
    const name = @typeName(Type);
    const info = @typeInfo(Type);
    const message = "Type " ++ name ++ " != BuilderCreatorTrait";
    if (info != .@"struct") @compileError(message);
    const strct = info.@"struct";

    const expected_strct = @typeInfo(@TypeOf(AnyPointerBuilder.creator_trait)).@"struct";
    const expected_field_names = expected_strct.field_names;

    if (expected_field_names.len != strct.field_names.len) {
        @compileError(message);
    }

    for (expected_field_names, 0..) |expected, i| {
        if (!std.mem.eql(u8, expected, strct.field_names[i])) {
            @compileError(message ++ "\n  field name expected " ++ expected ++ " got: " ++ strct.field_names[i]);
        }
    }

    return .{ .reader = trait.Reader, .builder = trait.Builder };
}

pub fn AssertIsReaderCreatorTrait(comptime trait: anytype) type {
    const Type = @TypeOf(trait);
    const name = @typeName(Type);
    const info = @typeInfo(Type);
    const message = "Type " ++ name ++ " != ReaderCreatorTrait";
    if (info != .@"struct") @compileError(message);
    const strct = info.@"struct";

    const expected_strct = @typeInfo(@TypeOf(AnyPointerReader.creator_trait)).@"struct";
    const expected_field_names = expected_strct.field_names;

    if (expected_field_names.len != strct.field_names.len) {
        @compileError(message);
    }

    for (expected_field_names, 0..) |expected, i| {
        if (!std.mem.eql(u8, expected, strct.field_names[i])) {
            @compileError(message ++ "\n  field name expected " ++ expected ++ " got: " ++ strct.field_names[i]);
        }
    }

    return trait.type;
}

pub fn BuilderCreatorTrait(T: type, ReaderT: type) type {
    return struct {
        from_null: fn (BuildContext) T,
        from_context: fn (context: BuildContext) Error!T,
        /// Used when the context already points at the struct content rather than
        /// at a pointer word, e.g. for inline-composite list elements.
        from_struct_builder: ?fn (StructBuilder) T = null,
        // Description of the pointer to create when the field is null.
        // The offset is unnecessary.
        ptr: Ptr = Ptr.of_u64(0),

        comptime Reader: type = ReaderT,
        comptime Builder: type = T,
        reader_trait: ReaderCreatorTrait(ReaderT),
    };
}

pub const StructReader = struct {
    context: ReadContext,
    data_words: u16,
    ptr_words: u16,

    pub fn fromContext(context: ReadContext) Error!StructReader {
        const resolved = try context.readPtr();
        return switch (resolved.ptr.tag()) {
            .@"struct" => .{
                .context = resolved.context,
                .data_words = resolved.ptr.@"struct".data_words,
                .ptr_words = resolved.ptr.@"struct".ptr_words,
            },
            else => Error.TypeMismatch,
        };
    }

    pub fn readIntField(self: *const StructReader, comptime T: type, sized_offset: u32) T {
        if (@sizeOf(T) * sized_offset >= @as(u32, self.data_words) * 8) return 0;
        return self.context.readInt(T, sized_offset);
    }

    pub fn readBoolField(self: *const StructReader, offset: u32, shift: u3) bool {
        if (offset >= self.data_words * 8) return false;
        return self.context.readBool(offset, shift);
    }

    pub inline fn readVoid(_: StructReader) void {}

    pub fn readPtrField(self: *const StructReader, T: type, trait: ReaderCreatorTrait(T), ptr_no: u16) Error!T {
        // A field past the end of the pointer section reads as null. This is
        // normal when a newer schema reads an older, shorter struct.
        if (ptr_no >= self.ptr_words) return trait.from_null(self.context);

        var context = self.context;
        context.offset_words = context.offset_words + self.data_words + ptr_no;
        return trait.from_context(context);
    }

    pub fn readStringField(self: *const StructReader, ptr_no: u16) Error![:0]const u8 {
        return (try self.readPtrField(ListReader(u8), ListReader(u8).creator_trait, ptr_no)).string();
    }

    pub fn readDataField(self: *const StructReader, ptr_no: u16) Error![]const u8 {
        return (try self.readPtrField(ListReader(u8), ListReader(u8).creator_trait, ptr_no)).data();
    }
};

fn listElementSize(comptime T: type) u3 {
    return switch (T) {
        void => 0,
        bool => 1,
        u8, i8 => 2,
        u16, i16 => 3,
        u32, i32, f32 => 4,
        u64, i64, f64 => 5,
        else => switch (@typeInfo(T)) {
            .@"enum" => 3,
            else => @compileError("unsupported list element type"),
        },
    };
}

pub const AnyPointerReader = struct {
    pub const creator_trait = ReaderCreatorTrait(@This()){
        .from_context = fromContext,
        .from_null = fromNull,
    };

    context: ReadContext,

    pub fn fromNull(context: ReadContext) AnyPointerReader {
        return .{ .context = context };
    }

    pub fn fromContext(context: ReadContext) Error!AnyPointerReader {
        return .{ .context = context };
    }

    pub fn asStruct(self: *const AnyPointerReader, T: type, trait: ReaderCreatorTrait(T)) Error!T {
        const resolved = try self.context.readPtr();

        return switch (resolved.ptr.tag()) {
            .@"struct" => trait.from_context(self.context),
            else => Error.TypeMismatch,
        };
    }

    pub fn asList(self: *const AnyPointerReader, T: type) Error!ListReader(T) {
        const resolved = try self.context.readPtr();

        return switch (resolved.ptr.tag()) {
            .list => ListReader(T).fromPtr(resolved.context, resolved.ptr.list),
            else => Error.TypeMismatch,
        };
    }

    pub fn asCompositeList(
        self: *const AnyPointerReader,
        T: type,
        trait: ReaderCreatorTrait(T),
    ) Error!CompositeListReader(T, trait) {
        return CompositeListReader(T, trait).fromContext(self.context);
    }

    pub fn asText(self: *const AnyPointerReader) Error![:0]const u8 {
        const resolved = try self.context.readPtr();

        return switch (resolved.ptr.tag()) {
            .list => blk: {
                const aa = try ListReader(u8).fromPtr(resolved.context, resolved.ptr.list);
                break :blk aa.string();
            },
            else => Error.TypeMismatch,
        };
    }

    pub fn asData(self: *const AnyPointerReader) Error![]const u8 {
        const resolved = try self.context.readPtr();

        return switch (resolved.ptr.tag()) {
            .list => blk: {
                const aa = try ListReader(u8).fromPtr(resolved.context, resolved.ptr.list);
                break :blk aa.data();
            },
            else => Error.TypeMismatch,
        };
    }

    pub fn asCapability(self: *const AnyPointerReader) Error!u32 {
        const resolved = try self.context.readPtr();
        return switch (resolved.ptr.tag()) {
            .capability => resolved.ptr.capability.index,
            else => Error.TypeMismatch,
        };
    }

    pub fn asAnyPointerList(self: *const AnyPointerReader) Error!AnyPointerListReader {
        return AnyPointerListReader.fromContext(self.context);
    }
};

pub const AnyPointerListReader = struct {
    pub const creator_trait = ReaderCreatorTrait(@This()){
        .from_context = fromContext,
        .from_null = fromNull,
    };

    context: ReadContext,
    length: u29,

    pub fn fromNull(context: ReadContext) AnyPointerListReader {
        return .{ .context = context, .length = 0 };
    }

    pub fn fromContext(context: ReadContext) Error!AnyPointerListReader {
        const resolved = try context.readPtr();
        if (resolved.ptr.bits == 0) return fromNull(resolved.context);
        if (resolved.ptr.tag() != .list) return Error.TypeMismatch;

        const list = resolved.ptr.list;
        if (list.element_size != 6) return Error.TypeMismatch;

        return .{ .context = resolved.context, .length = list.elements_or_words };
    }

    pub fn get(self: *const AnyPointerListReader, index: u32) Error!AnyPointerReader {
        var context = self.context;
        context.offset_words += index;
        return AnyPointerReader.fromContext(context);
    }
};

pub fn ListReader(comptime T: type) type {
    return struct {
        const Self = @This();

        pub const creator_trait = ReaderCreatorTrait(Self){
            .from_context = Self.fromContext,
            .from_null = Self.fromNull,
        };

        context: ReadContext,
        element_size: u3,
        length: u29,

        pub fn fromNull(context: ReadContext) Self {
            return .{ .context = context, .element_size = 0, .length = 0 };
        }

        pub fn fromContext(context: ReadContext) Error!Self {
            const resolved = try context.readPtr();
            if (resolved.ptr.bits == 0) return Self.fromNull(resolved.context);

            switch (resolved.ptr.tag()) {
                .list => return Self.fromPtr(resolved.context, resolved.ptr.list),
                else => return Error.TypeMismatch,
            }
        }

        pub fn fromPtr(context: ReadContext, list: Ptr.ListD) Error!Self {
            if (list.element_size != listElementSize(T)) return Error.TypeMismatch;

            return Self{
                .context = context,
                .element_size = list.element_size,
                .length = list.elements_or_words,
            };
        }

        pub fn get(self: *const Self, idx: u32) T {
            if (T == bool) {
                const offset = idx / 8;
                const shift: u3 = @intCast(idx % 8);
                return self.context.readBool(u8, offset, shift);
            }
            if (@typeInfo(T) == .@"enum") {
                return @fromBackingInt(@intCast(self.context.readInt(u16, idx)));
            }
            return self.context.readInt(T, idx);
        }

        pub fn string(self: *const Self) Error![:0]const u8 {
            comptime std.debug.assert(T == u8);
            return self.context.readString(self.length);
        }

        pub fn data(self: *const Self) Error![]const u8 {
            comptime std.debug.assert(T == u8);
            return self.context.readData(self.length);
        }
    };
}

/// Typed wrapper around a byte list used for Cap'n Proto Text.
///
/// `Reader.string()` validates and strips the trailing NUL. `Builder.setText`
/// handles the terminator; `init`/`set` remain available for low-level use and
/// treat the length as including the terminator.
pub const Text = struct {
    pub const Reader = struct {
        list: ListReader(u8),

        pub fn fromNull(context: ReadContext) Reader {
            return .{ .list = ListReader(u8).fromNull(context) };
        }

        pub fn fromContext(context: ReadContext) Error!Reader {
            return .{ .list = try ListReader(u8).fromContext(context) };
        }

        pub fn length(self: Reader) u29 {
            return self.list.length;
        }

        pub fn get(self: Reader, index: u32) u8 {
            return self.list.get(index);
        }

        pub fn string(self: Reader) Error![:0]const u8 {
            return self.list.string();
        }
    };

    pub const Builder = struct {
        list: ListBuilder(u8),

        pub fn fromNull(context: BuildContext) Builder {
            return .{ .list = ListBuilder(u8).fromNull(context) };
        }

        pub fn fromContext(context: BuildContext) Error!Builder {
            return .{ .list = try ListBuilder(u8).fromContext(context) };
        }

        pub fn init(self: *Builder, length: u29) BuildError!void {
            try self.list.init(length);
        }

        pub fn get(self: Builder, index: u32) u8 {
            const reader = self.list.asReader();
            return reader.get(index);
        }

        pub fn set(self: *Builder, index: u32, value: u8) void {
            self.list.set(index, value);
        }

        pub fn asReader(self: Builder) Reader {
            return .{ .list = self.list.asReader() };
        }

        /// Writes `value` plus the required trailing NUL.
        pub fn text(self: *Builder, value: []const u8) BuildError!void {
            const len = std.math.cast(u29, value.len) orelse return Error.OutOfBounds;
            const text_len = std.math.add(u29, len, 1) catch return Error.OutOfBounds;

            if (self.list.isNull()) {
                try self.list.init(text_len);
            } else if (self.list.length != text_len) {
                return Error.OutOfBounds;
            }
            for (value, 0..) |byte, i| {
                self.list.set(@intCast(i), byte);
            }
            self.list.set(@intCast(value.len), 0);
        }
    };

    pub const reader_trait = ReaderCreatorTrait(Reader){
        .from_context = Reader.fromContext,
        .from_null = Reader.fromNull,
    };

    pub const builder_trait = BuilderCreatorTrait(Builder, Reader){
        .from_null = Builder.fromNull,
        .from_context = Builder.fromContext,
        .reader_trait = reader_trait,
    };
};

/// Typed wrapper around a byte list used for Cap'n Proto Data.
///
/// Unlike `Text`, data is not NUL-terminated. `Builder.setData` copies raw
/// bytes; `init`/`set` remain available for low-level use.
pub const Data = struct {
    pub const Reader = struct {
        list: ListReader(u8),

        pub fn fromNull(context: ReadContext) Reader {
            return .{ .list = ListReader(u8).fromNull(context) };
        }

        pub fn fromContext(context: ReadContext) Error!Reader {
            return .{ .list = try ListReader(u8).fromContext(context) };
        }

        pub fn length(self: Reader) u29 {
            return self.list.length;
        }

        pub fn get(self: Reader, index: u32) u8 {
            return self.list.get(index);
        }

        pub fn data(self: Reader) Error![]const u8 {
            return self.list.data();
        }
    };

    pub const Builder = struct {
        list: ListBuilder(u8),

        pub fn fromNull(context: BuildContext) Builder {
            return .{ .list = ListBuilder(u8).fromNull(context) };
        }

        pub fn fromContext(context: BuildContext) Error!Builder {
            return .{ .list = try ListBuilder(u8).fromContext(context) };
        }

        pub fn init(self: *Builder, length: u29) BuildError!void {
            try self.list.init(length);
        }

        pub fn get(self: Builder, index: u32) u8 {
            const reader = self.list.asReader();
            return reader.get(index);
        }

        pub fn set(self: *Builder, index: u32, value: u8) void {
            self.list.set(index, value);
        }

        pub fn asReader(self: Builder) Reader {
            return .{ .list = self.list.asReader() };
        }

        pub fn setData(self: *Builder, value: []const u8) BuildError!void {
            const len = std.math.cast(u29, value.len) orelse return Error.OutOfBounds;

            if (self.list.isNull()) {
                try self.list.init(len);
            } else if (self.list.length != value.len) {
                return Error.OutOfBounds;
            }
            for (value, 0..) |byte, i| {
                self.list.set(@intCast(i), byte);
            }
        }
    };

    pub const reader_trait = ReaderCreatorTrait(Reader){
        .from_context = Reader.fromContext,
        .from_null = Reader.fromNull,
    };

    pub const builder_trait = BuilderCreatorTrait(Builder, Reader){
        .from_null = Builder.fromNull,
        .from_context = Builder.fromContext,
        .reader_trait = reader_trait,
    };
};

pub fn CompositeListReader(T: type, trait: ReaderCreatorTrait(T)) type {
    return struct {
        const Self = @This();
        pub const creator_trait = ReaderCreatorTrait(Self){
            .from_context = fromContext,
            .from_null = fromNull,
        };

        context: ReadContext,
        length: u32,

        data_words: u16,
        ptr_words: u16,

        pub fn fromNull(context: ReadContext) Self {
            return .{ .context = context, .length = 0, .data_words = 0, .ptr_words = 0 };
        }

        pub fn fromContext(context: ReadContext) Error!Self {
            const raw = context.readPtrRaw();
            if (raw.bits == 0) return fromNull(context);

            var resolved = try context.readPtr();
            if (resolved.ptr.tag() != .list) return Error.TypeMismatch;
            if (resolved.ptr.list.element_size != 7) return Error.TypeMismatch;

            const tag_ptr = resolved.context.readPtrRaw();
            if (tag_ptr.bits == 0) return Error.InvalidPointer;
            if (tag_ptr.tag() != .@"struct") return Error.InvalidPointer;

            const count = tag_ptr.@"struct".offset_words;
            if (count < 0) return Error.InvalidPointer;
            const stride = tag_ptr.@"struct".data_words + tag_ptr.@"struct".ptr_words;

            if (resolved.ptr.list.elements_or_words != count * stride) {
                return Error.InvalidPointer;
            }

            resolved.context.offset_words += 1;

            return Self{
                .context = resolved.context,
                .data_words = tag_ptr.@"struct".data_words,
                .ptr_words = tag_ptr.@"struct".ptr_words,
                .length = @intCast(count),
            };
        }

        pub fn get(self: *const Self, idx: u32) T {
            var context = self.context;
            const struct_size_in_words: u32 = self.data_words + self.ptr_words;
            context.offset_words += struct_size_in_words * idx;

            return trait.from_struct_reader.?(.{
                .context = context,
                .data_words = self.data_words,
                .ptr_words = self.ptr_words,
            });
        }

        pub fn iter(self: Self) ListIterator(Self, T) {
            return ListIterator(T, trait){ .reader = self };
        }
    };
}

pub fn ListIterator(comptime T: type, trait: ReaderCreatorTrait(T)) type {
    return struct {
        const Self = @This();

        reader: CompositeListReader(T, trait),
        idx: u29 = 0,

        pub fn next(self: *Self) ?T {
            if (self.idx < self.reader.length) {
                const out = self.reader.get(self.idx);
                self.idx += 1;
                return out;
            } else {
                return null;
            }
        }
    };
}

// -------------------------------------     Sizes     -------------------------------------------

/// Size of a struct in words excluding the ptr
pub fn sizeOfStruct(comptime trait: anytype) u32 {
    _ = AssertIsBuilderCreatorTrait(trait);
    const ptr: Ptr = trait.ptr;
    std.debug.assert(ptr.bits != 0);
    std.debug.assert(ptr.tag() == .@"struct");

    return ptr.@"struct".data_words + ptr.@"struct".ptr_words;
}

/// Size of a composite list in words excluding the ptr.
pub fn sizeOfCompositeList(comptime trait: anytype, elements: u32) u32 {
    _ = AssertIsBuilderCreatorTrait(trait);
    const ptr: Ptr = trait.ptr;
    std.debug.assert(ptr.bits != 0);
    std.debug.assert(ptr.tag() == .@"struct");

    const strct = ptr.@"struct";
    const stride = strct.data_words + strct.ptr_words;

    // (stride * elements) + tag word
    return (stride * elements) + 1;
}

/// Size of a list in words excluding the ptr.
pub fn sizeOfList(comptime trait: anytype, elements: u32) u32 {
    _ = AssertIsBuilderCreatorTrait(trait);
    const ptr: Ptr = trait.ptr;
    std.debug.assert(ptr.bits != 0);
    std.debug.assert(ptr.tag() == .list);
    const ls = ptr.list;

    if (ls.element_size == 7) {
        return sizeOfCompositeList(trait.Builder.child_trait, elements);
    } else {
        var new_ls = ls;
        new_ls.elements_or_words = std.math.cast(u29, elements) orelse @panic("elements overflow. only max u29 allowed");
        return new_ls.sizeInWords();
    }
}

// ------------------------------------- Serialization -------------------------------------------

pub const SerializationError = error{
    EndOfStream,
    InvalidSegmentCount,
    InvalidSegment,
    MessageEndsPrematurely,
    MessageTooLarge,
    NoSpaceLeft,
    InvalidSegmentId,
    SegmentLimitReached,
};

pub const Serializer = struct {
    pub fn serialize(segments: *const Segments, buffer: []u8) SerializationError!usize {
        const size = segments.serializedSize();
        if (size > buffer.len) {
            return SerializationError.NoSpaceLeft;
        }

        const header_end = try serializeHeader(segments, buffer);
        const segment_count = segments.items.len;

        var start = header_end;
        for (0..segment_count) |i| {
            const end = start + segments.items[i].len;
            @memcpy(buffer[start..end], segments.items[i]);
            start = end;
        }

        return size;
    }

    pub fn serializeHeader(segments: *const Segments, buffer: []u8) SerializationError!usize {
        const segment_count: u32 = std.math.cast(u32, segments.items.len) orelse
            return SerializationError.InvalidSegmentCount;

        if (segment_count == 0) return SerializationError.InvalidSegmentCount;
        if (segment_count > MAX_SEGMENTS) return SerializationError.SegmentLimitReached;

        const header_bytes = 4 * (@as(usize, segment_count) + 1);
        const header_end = std.mem.alignForward(usize, header_bytes, 8);
        if (header_end > buffer.len) return SerializationError.NoSpaceLeft;

        std.mem.writeInt(u32, buffer[0..4], segment_count - 1, .little);

        for (0..segment_count) |i| {
            const segment_len = segments.items[i].len;
            if (segment_len % 8 != 0) return SerializationError.InvalidSegment;

            const words = segment_len / 8;
            if (words > MAX_SEGMENT_WORDS) return SerializationError.MessageTooLarge;

            const start = 4 + (i * 4);
            std.mem.writeInt(u32, buffer[start..][0..4], @intCast(words), .little);
        }
        if (header_bytes < header_end) {
            @memset(buffer[header_bytes..header_end], 0);
        }

        return header_end;
    }
};

pub const Deserializer = struct {
    pub fn readSegmentCount(bytes: []align(8) const u8) error{InvalidSegmentCount}!u32 {
        std.debug.assert(bytes.len >= 4);
        const raw = alignedReadInt(u32, @alignCast(bytes));
        return std.math.add(u32, raw, 1) catch return error.InvalidSegmentCount;
    }

    pub fn parse(bytes: []align(8) const u8, segments: *[][]align(8) const u8) SerializationError!usize {
        if (bytes.len < 8) return error.MessageEndsPrematurely;
        const count = try readSegmentCount(bytes);
        if (count > segments.len) return SerializationError.InvalidSegmentCount;
        if (count > MAX_SEGMENTS) return SerializationError.SegmentLimitReached;

        const header_bytes = std.mem.alignForward(usize, 4 * @as(usize, count) + 1, 8);
        if (bytes.len < header_bytes) return error.MessageEndsPrematurely;

        var start: usize = header_bytes;
        for (0..count) |i| {
            const segment_words: u32 = alignedReadInt(u32, @alignCast(bytes[4 + i * 4 ..]));
            if (segment_words > MAX_SEGMENT_WORDS) return error.MessageTooLarge;

            const segment_len: usize = segment_words * 8;
            const end = std.math.add(usize, start, segment_len) catch return error.MessageTooLarge;
            if (bytes.len < end) return SerializationError.MessageEndsPrematurely;

            segments.*[i] = @alignCast(bytes[start..end]);
            start = end;
        }
        return start;
    }
};

// --------------------------------------- Utils -----------------------------------------

fn alignedReadInt(T: type, bytes: []align(@divExact(@typeInfo(T).int.bits, 8)) const u8) T {
    const size = comptime @divExact(@typeInfo(T).int.bits, 8);
    const result: T = @bitCast(bytes[0..size].*);
    return std.mem.nativeToLittle(T, result);
}

fn alignedWriteInt(T: type, dest: []align(@sizeOf(T)) u8, value: T) void {
    const size = @sizeOf(T);
    const v = std.mem.nativeToLittle(T, value);
    dest[0..size].* = @bitCast(v);
}

pub const MAX_SEGMENTS: u32 = 512;
pub const MAX_SEGMENT_WORDS: u32 = (1 << 29) - 1;
pub const MAX_MESSAGE_WORDS: u64 = 8 * 1024 * 1024; // 64 MiB, matches capnp-rust default

const _Root = @This();
test "compile" {
    std.testing.refAllDecls(_Root);
    std.testing.refAllDecls(_Root.SegmentStore);
    std.testing.refAllDecls(_Root.ReadContext);
    std.testing.refAllDecls(_Root.Serializer);
}

test "alignedReadInt" {
    {
        var buffer: [4]u8 align(4) = undefined;
        const value: u32 = 0x12345678;
        std.mem.writeInt(u32, &buffer, value, .little);
        try std.testing.expectEqual(value, alignedReadInt(u32, buffer[0..4]));
    }
    {
        var buffer: [8]u8 align(8) = undefined;
        const value: u64 = 0x1234567890ABCDF;
        std.mem.writeInt(u64, &buffer, value, .little);
        try std.testing.expectEqual(value, alignedReadInt(u64, buffer[0..8]));
    }
}

test "alignedWriteInt" {
    {
        var buffer: [4]u8 align(4) = undefined;
        const value: u32 = 0x12345678;
        alignedWriteInt(u32, &buffer, value);
        try std.testing.expectEqual(value, std.mem.readInt(u32, &buffer, .little));
    }
    {
        var buffer: [8]u8 align(8) = undefined;
        const value: u64 = 0x1234567890ABCDF;
        alignedWriteInt(u64, &buffer, value);
        try std.testing.expectEqual(value, std.mem.readInt(u64, &buffer, .little));
    }
}
