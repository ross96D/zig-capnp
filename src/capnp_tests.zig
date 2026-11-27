const std = @import("std");
const capnp = @import("capnp");
const schema = @import("capnpc").schema;
const testing = std.testing;

const ExpectedStruct = struct {
    id: u64,
    name: []const u8,
    data_words: u16,
    ptr_words: u16,
    is_group: bool,
    discriminant_count: u16,
    discriminant_offset: u32,
};

// Golden table extracted from:
// capnp decode /usr/local/include/capnp/schema.capnp CodeGeneratorRequest \
//   < capnp-tests/06_schema.capnp.original.1.bin
const expected_schema_structs = [_]ExpectedStruct{
    .{ .id = 0x9aad50a41f4af45f, .name = "Field", .data_words = 3, .ptr_words = 4, .is_group = false, .discriminant_count = 2, .discriminant_offset = 4 },
    .{ .id = 0xe682ab4cf923a417, .name = "Node", .data_words = 6, .ptr_words = 6, .is_group = false, .discriminant_count = 6, .discriminant_offset = 6 },
    .{ .id = 0x9ea0b19b37fb4435, .name = "Node.struct", .data_words = 6, .ptr_words = 6, .is_group = true, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0x978a7cebdc549a4d, .name = "Enumerant", .data_words = 1, .ptr_words = 2, .is_group = false, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xb54ab3364333f598, .name = "Node.enum", .data_words = 6, .ptr_words = 6, .is_group = true, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0x9500cce23b334d80, .name = "Method", .data_words = 3, .ptr_words = 5, .is_group = false, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xa9962a9ed0a4d7f8, .name = "Superclass", .data_words = 1, .ptr_words = 1, .is_group = false, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xe82753cff0c2218f, .name = "Node.interface", .data_words = 6, .ptr_words = 6, .is_group = true, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xd07378ede1f9cc60, .name = "Type", .data_words = 3, .ptr_words = 1, .is_group = false, .discriminant_count = 19, .discriminant_offset = 0 },
    .{ .id = 0xce23dcd2d7b00c9b, .name = "Value", .data_words = 2, .ptr_words = 1, .is_group = false, .discriminant_count = 19, .discriminant_offset = 0 },
    .{ .id = 0xb18aa5ac7a0d9420, .name = "Node.const", .data_words = 6, .ptr_words = 6, .is_group = true, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xec1619d4400a0290, .name = "Node.annotation", .data_words = 6, .ptr_words = 6, .is_group = true, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xdebf55bbfa0fc242, .name = "Node.NestedNode", .data_words = 1, .ptr_words = 1, .is_group = false, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xf1c8950dab257542, .name = "Annotation", .data_words = 1, .ptr_words = 2, .is_group = false, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xb9521bccf10fa3b1, .name = "Node.Parameter", .data_words = 0, .ptr_words = 1, .is_group = false, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0x903455f06065422b, .name = "Brand", .data_words = 0, .ptr_words = 1, .is_group = false, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xabd73485a9636bc9, .name = "Brand.Scope", .data_words = 2, .ptr_words = 1, .is_group = false, .discriminant_count = 2, .discriminant_offset = 4 },
    .{ .id = 0xc863cd16969ee7fc, .name = "Brand.Binding", .data_words = 1, .ptr_words = 1, .is_group = false, .discriminant_count = 2, .discriminant_offset = 0 },
    .{ .id = 0x87e739250a60ea97, .name = "Type.list", .data_words = 3, .ptr_words = 1, .is_group = true, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0x9e0e78711a7f87a9, .name = "Type.enum", .data_words = 3, .ptr_words = 1, .is_group = true, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xac3a6f60ef4cc6d3, .name = "Type.struct", .data_words = 3, .ptr_words = 1, .is_group = true, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xed8bca69f7fb0cbf, .name = "Type.interface", .data_words = 3, .ptr_words = 1, .is_group = true, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0x8e3b5f79fe593656, .name = "Type.anyPointer.unconstrained", .data_words = 3, .ptr_words = 1, .is_group = true, .discriminant_count = 4, .discriminant_offset = 5 },
    .{ .id = 0x9dd1f724f4614a85, .name = "Type.anyPointer.parameter", .data_words = 3, .ptr_words = 1, .is_group = true, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xbaefc9120c56e274, .name = "Type.anyPointer.implicitMethodParameter", .data_words = 3, .ptr_words = 1, .is_group = true, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xc2573fe8a23e49f1, .name = "Type.anyPointer", .data_words = 3, .ptr_words = 1, .is_group = true, .discriminant_count = 3, .discriminant_offset = 4 },
    .{ .id = 0xc42305476bb4746f, .name = "Field.slot", .data_words = 3, .ptr_words = 4, .is_group = true, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xcafccddb68db1d11, .name = "Field.group", .data_words = 3, .ptr_words = 4, .is_group = true, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xbb90d5c287870be6, .name = "Field.ordinal", .data_words = 3, .ptr_words = 4, .is_group = true, .discriminant_count = 2, .discriminant_offset = 5 },
    .{ .id = 0xc2ba9038898e1fa2, .name = "Node.SourceInfo.Member", .data_words = 0, .ptr_words = 1, .is_group = false, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xf38e1de3041357ae, .name = "Node.SourceInfo", .data_words = 2, .ptr_words = 2, .is_group = false, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xd85d305b7d839963, .name = "CapnpVersion", .data_words = 1, .ptr_words = 0, .is_group = false, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xcfea0eb02e810062, .name = "CodeGeneratorRequest.RequestedFile", .data_words = 1, .ptr_words = 3, .is_group = false, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xbfc546f6210ad7ce, .name = "CodeGeneratorRequest", .data_words = 0, .ptr_words = 4, .is_group = false, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xae504193122357e5, .name = "CodeGeneratorRequest.RequestedFile.Import", .data_words = 1, .ptr_words = 1, .is_group = false, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xf8ea2bf176925da0, .name = "CodeGeneratorRequest.RequestedFile.FileSourceInfo", .data_words = 0, .ptr_words = 1, .is_group = false, .discriminant_count = 0, .discriminant_offset = 0 },
    .{ .id = 0xdda719892e0499bb, .name = "CodeGeneratorRequest.RequestedFile.FileSourceInfo.Identifier", .data_words = 3, .ptr_words = 0, .is_group = false, .discriminant_count = 2, .discriminant_offset = 8 },
    .{ .id = 0xfc69d5e1d630a151, .name = "CodeGeneratorRequest.RequestedFile.FileSourceInfo.Identifier.member", .data_words = 3, .ptr_words = 0, .is_group = true, .discriminant_count = 0, .discriminant_offset = 0 },
};

pub fn segmentsFromFile(file: std.Io.File, io: std.Io, buffer_user: *[]align(8) u8, allocator: std.mem.Allocator) !capnp.Segments {
    const len = try file.length(io);

    const buffer: []u8 = try allocator.alignedAlloc(u8, .@"8", len);
    buffer_user.* = @alignCast(buffer);
    _ = try file.readPositionalAll(io, buffer, 0);

    const count = try capnp.Deserializer.readSegmentCount(@alignCast(buffer));
    var segments = try allocator.alloc([]align(8) const u8, count);

    try capnp.Deserializer.parse(@alignCast(buffer), &segments);

    return .{ .items = segments };
}

test "golden: CodeGeneratorRequest node table" {
    const file = try std.Io.Dir.cwd().openFile(std.testing.io, "capnp-tests/06_schema.capnp.original.1.bin", .{});
    defer file.close(std.testing.io);

    var buffer: []align(8) u8 = undefined;
    var segments = try segmentsFromFile(file, std.testing.io, &buffer, std.testing.allocator);
    defer {
        std.testing.allocator.free(segments.items);
        std.testing.allocator.free(buffer);
    }

    const anyptr = try capnp.AnyPointerReader.fromContext(segments.root());
    const request = try anyptr.asStruct(schema.CodeGeneratorRequest.Reader, schema.CodeGeneratorRequest.reader_trait);
    const nodes = try request.nodes();

    try std.testing.expectEqual(@as(u29, 43), nodes.length);

    var seen: [expected_schema_structs.len]bool = @splat(false);
    var schema_struct_count: usize = 0;

    for (0..nodes.length) |i| {
        const node = nodes.get(@intCast(i));
        if (node.which() != .@"struct") continue;

        const display_name = try node.displayName();
        if (std.mem.indexOf(u8, display_name, "schema.capnp:") == null) continue;

        schema_struct_count += 1;
        const struct_node = node.@"struct"().?;
        var found = false;

        for (expected_schema_structs, 0..) |expected, j| {
            if (expected.id != node.id()) continue;

            found = true;
            seen[j] = true;
            try std.testing.expect(std.mem.endsWith(u8, display_name, expected.name));
            try std.testing.expectEqual(expected.data_words, struct_node.dataWordCount());
            try std.testing.expectEqual(expected.ptr_words, struct_node.pointerCount());
            try std.testing.expectEqual(expected.is_group, struct_node.isGroup());
            try std.testing.expectEqual(expected.discriminant_count, struct_node.discriminantCount());
            try std.testing.expectEqual(expected.discriminant_offset, struct_node.discriminantOffset());
            break;
        }

        try std.testing.expect(found);
    }

    try std.testing.expectEqual(expected_schema_structs.len, schema_struct_count);
    for (seen) |was_seen| {
        try std.testing.expect(was_seen);
    }
}

// ---------------------------------------------------------------------------
// Test schemas (the minimum surface used by generated code)
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

fn writeWord(segment: []u8, word_index: usize, value: u64) void {
    std.mem.writeInt(u64, segment[word_index * 8 ..][0..8], value, .little);
}

fn structPointer(offset_words: i30, data_words: u16, ptr_words: u16) u64 {
    return @bitCast(capnp.Ptr.StructD{
        .offset_words = offset_words,
        .data_words = data_words,
        .ptr_words = ptr_words,
    });
}

fn listPointer(offset_words: i30, element_size: u3, elements_or_words: u29) u64 {
    return @bitCast(capnp.Ptr.ListD{
        .offset_words = offset_words,
        .element_size = element_size,
        .elements_or_words = elements_or_words,
    });
}

fn farPointer(segment: u32, offset_words: u29, double: bool) u64 {
    return @bitCast(capnp.Ptr.InterSegment{
        .double = double,
        .offset = offset_words,
        .segment = segment,
    });
}

fn readContext(segments: [][]align(8) u8) capnp.ReadContext {
    return capnp.ReadContext.fromSegments(segments);
}

/// Accepts any library error. Used where the exact error kind is an API choice.
fn expectAnyError(result: anytype) !void {
    if (result) |_| return error.TestExpectedError else |_| {}
}

const OneWord = struct {
    pub const Reader = struct {
        reader: capnp.StructReader,

        pub fn fromStructReader(reader: capnp.StructReader) Reader {
            return .{ .reader = reader };
        }

        pub fn fromReadContext(context: capnp.ReadContext) capnp.Error!Reader {
            return .{ .reader = try capnp.StructReader.fromContext(context) };
        }

        pub fn fromNull(context: capnp.ReadContext) Reader {
            return .{ .reader = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }

        pub fn value(self: Reader) u64 {
            return self.reader.readIntField(u64, 0);
        }
    };

    pub const Builder = struct {
        builder: capnp.StructBuilder,

        pub fn fromBuildContext(context: capnp.BuildContext) capnp.Error!@This() {
            return .{ .builder = try capnp.StructBuilder.fromContext(context) };
        }

        pub fn fromStructBuilder(builder: capnp.StructBuilder) Builder {
            return .{ .builder = builder };
        }

        pub fn fromNull(context: capnp.BuildContext) Builder {
            return .{ .builder = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }

        pub fn value(self: Builder, v: u64) void {
            self.builder.writeIntField(u64, 0, v);
        }
    };

    pub const reader_trait = capnp.ReaderCreatorTrait(Reader){
        .from_context = Reader.fromReadContext,
        .from_null = Reader.fromNull,
        .from_struct_reader = Reader.fromStructReader,
    };

    pub const builder_trait = capnp.BuilderCreatorTrait(Builder, Reader){
        .from_null = Builder.fromNull,
        .from_context = Builder.fromBuildContext,
        .from_struct_builder = Builder.fromStructBuilder,
        .ptr = capnp.Ptr{ .@"struct" = .{
            .offset_words = 0,
            .data_words = 1,
            .ptr_words = 0,
        } },
        .reader_trait = reader_trait,
    };
};

const BigStruct = struct {
    pub const Reader = struct {
        reader: capnp.StructReader,

        pub fn fromStructReader(reader: capnp.StructReader) Reader {
            return .{ .reader = reader };
        }

        pub fn fromReadContext(context: capnp.ReadContext) capnp.Error!Reader {
            return .{ .reader = try capnp.StructReader.fromContext(context) };
        }

        pub fn fromNull(context: capnp.ReadContext) Reader {
            return .{ .reader = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }

        pub fn value(self: Reader) u64 {
            return self.reader.readIntField(u64, 0);
        }
    };

    pub const Builder = struct {
        builder: capnp.StructBuilder,

        pub fn fromBuildContext(context: capnp.BuildContext) capnp.Error!@This() {
            return .{ .builder = try capnp.StructBuilder.fromContext(context) };
        }

        pub fn fromStructBuilder(builder: capnp.StructBuilder) Builder {
            return .{ .builder = builder };
        }

        pub fn fromNull(context: capnp.BuildContext) Builder {
            return .{ .builder = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }

        pub fn value(self: Builder, v: u64) void {
            self.builder.writeIntField(u64, 0, v);
        }
    };

    pub const reader_trait = capnp.ReaderCreatorTrait(Reader){
        .from_context = Reader.fromReadContext,
        .from_null = Reader.fromNull,
        .from_struct_reader = Reader.fromStructReader,
    };

    pub const builder_trait = capnp.BuilderCreatorTrait(Builder, Reader){
        .from_null = Builder.fromNull,
        .from_context = Builder.fromBuildContext,
        .from_struct_builder = Builder.fromStructBuilder,
        .ptr = capnp.Ptr{ .@"struct" = .{
            .offset_words = 0,
            .data_words = 9000,
            .ptr_words = 0,
        } },
        .reader_trait = reader_trait,
    };
};

const ByteListHolder = struct {
    pub const Reader = struct {
        reader: capnp.StructReader,

        pub fn fromStructReader(reader: capnp.StructReader) Reader {
            return .{ .reader = reader };
        }

        pub fn fromReadContext(context: capnp.ReadContext) capnp.Error!Reader {
            return .{ .reader = try capnp.StructReader.fromContext(context) };
        }

        pub fn fromNull(context: capnp.ReadContext) Reader {
            return .{ .reader = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }

        pub fn getBytes(self: Reader) capnp.Error!capnp.ListReader(u8) {
            return self.reader.readPtrField(
                capnp.ListReader(u8),
                capnp.ListReader(u8).creator_trait,
                0,
            );
        }
    };

    pub const Builder = struct {
        builder: capnp.StructBuilder,

        pub fn fromStructBuilder(builder: capnp.StructBuilder) Builder {
            return .{ .builder = builder };
        }

        pub fn fromBuildContext(context: capnp.BuildContext) capnp.Error!@This() {
            return .{ .builder = try capnp.StructBuilder.fromContext(context) };
        }

        pub fn fromNull(context: capnp.BuildContext) Builder {
            return .{ .builder = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }

        pub fn getBytes(self: Builder) capnp.BuildError!capnp.ListBuilder(u8) {
            return try self.builder.getOrInitPtrField(
                0,
                capnp.ListBuilder(u8),
                capnp.ListReader(u8),
                capnp.ListBuilder(u8).creator_trait,
            );
        }
    };

    pub const reader_trait = capnp.ReaderCreatorTrait(Reader){
        .from_context = Reader.fromReadContext,
        .from_null = Reader.fromNull,
        .from_struct_reader = Reader.fromStructReader,
    };

    pub const builder_trait = capnp.BuilderCreatorTrait(Builder, Reader){
        .from_null = Builder.fromNull,
        .from_context = Builder.fromBuildContext,
        .from_struct_builder = Builder.fromStructBuilder,
        .ptr = capnp.Ptr{ .@"struct" = .{
            .offset_words = 0,
            .data_words = 0,
            .ptr_words = 1,
        } },
        .reader_trait = reader_trait,
    };
};

const ItemListHolder = struct {
    pub const Reader = struct {
        reader: capnp.StructReader,

        pub fn fromStructReader(reader: capnp.StructReader) Reader {
            return .{ .reader = reader };
        }

        pub fn fromReadContext(context: capnp.ReadContext) capnp.Error!Reader {
            return .{ .reader = try capnp.StructReader.fromContext(context) };
        }

        pub fn fromNull(context: capnp.ReadContext) Reader {
            return .{ .reader = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }

        pub fn getItems(
            self: Reader,
        ) capnp.Error!capnp.CompositeListReader(OneWord.Reader, OneWord.reader_trait) {
            return self.reader.readPtrField(
                capnp.CompositeListReader(OneWord.Reader, OneWord.reader_trait),
                capnp.CompositeListReader(OneWord.Reader, OneWord.reader_trait).creator_trait,
                0,
            );
        }
    };

    pub const Builder = struct {
        builder: capnp.StructBuilder,

        pub fn fromStructBuilder(builder: capnp.StructBuilder) Builder {
            return .{ .builder = builder };
        }

        pub fn fromBuildContext(context: capnp.BuildContext) capnp.Error!@This() {
            return .{ .builder = try capnp.StructBuilder.fromContext(context) };
        }

        pub fn fromNull(context: capnp.BuildContext) Builder {
            return .{ .builder = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }

        pub fn getItems(
            self: Builder,
        ) capnp.BuildError!capnp.CompositeListBuilder(OneWord.Builder, OneWord.Reader, OneWord.builder_trait) {
            return try self.builder.getOrInitPtrField(
                0,
                capnp.CompositeListBuilder(OneWord.Builder, OneWord.Reader, OneWord.builder_trait),
                capnp.CompositeListReader(OneWord.Reader, OneWord.reader_trait),
                capnp.CompositeListBuilder(OneWord.Builder, OneWord.Reader, OneWord.builder_trait).creator_trait,
            );
        }
    };

    pub const reader_trait = capnp.ReaderCreatorTrait(Reader){
        .from_context = Reader.fromReadContext,
        .from_null = Reader.fromNull,
        .from_struct_reader = Reader.fromStructReader,
    };

    pub const builder_trait = capnp.BuilderCreatorTrait(Builder, Reader){
        .from_null = Builder.fromNull,
        .from_context = Builder.fromBuildContext,
        .from_struct_builder = Builder.fromStructBuilder,
        .ptr = capnp.Ptr{ .@"struct" = .{
            .offset_words = 0,
            .data_words = 0,
            .ptr_words = 1,
        } },
        .reader_trait = reader_trait,
    };
};

const Empty = struct {
    pub const Reader = struct {
        reader: capnp.StructReader,

        pub fn fromStructReader(reader: capnp.StructReader) Reader {
            return .{ .reader = reader };
        }

        pub fn fromReadContext(context: capnp.ReadContext) capnp.Error!Reader {
            return .{ .reader = try capnp.StructReader.fromContext(context) };
        }

        pub fn fromNull(context: capnp.ReadContext) Reader {
            return .{ .reader = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }
    };

    pub const Builder = struct {
        builder: capnp.StructBuilder,

        pub fn fromStructBuilder(builder: capnp.StructBuilder) Builder {
            return .{ .builder = builder };
        }

        pub fn fromBuildContext(context: capnp.BuildContext) capnp.Error!@This() {
            return .{ .builder = try capnp.StructBuilder.fromContext(context) };
        }

        pub fn fromNull(context: capnp.BuildContext) Builder {
            return .{ .builder = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }
    };

    pub const reader_trait = capnp.ReaderCreatorTrait(Reader){
        .from_context = Reader.fromReadContext,
        .from_null = Reader.fromNull,
        .from_struct_reader = Reader.fromStructReader,
    };

    pub const builder_trait = capnp.BuilderCreatorTrait(Builder, Reader){
        .from_null = Builder.fromNull,
        .from_context = Builder.fromBuildContext,
        .from_struct_builder = Builder.fromStructBuilder,
        .ptr = capnp.Ptr{ .@"struct" = .{
            .offset_words = -1,
            .data_words = 0,
            .ptr_words = 0,
        } },
        .reader_trait = reader_trait,
    };
};

/// Generic-struct scaffold.
///
/// `Box(T)` has one pointer field, `value @0 :T`. The generic argument is
/// described by a `BuilderCreatorTrait`, which carries the builder type,
/// reader type, and reader trait. Generated generic structs will use the same
/// contract.
fn Box(comptime trait: anytype) type {
    const result = capnp.AssertIsBuilderCreatorTrait(trait);
    const B = result.builder;
    const R = result.reader;
    const child_reader_trait: capnp.ReaderCreatorTrait(R) = trait.reader_trait;

    return struct {
        pub const Reader = struct {
            reader: capnp.StructReader,

            pub fn fromStructReader(reader: capnp.StructReader) @This() {
                return .{ .reader = reader };
            }

            pub fn fromReadContext(context: capnp.ReadContext) capnp.Error!@This() {
                return .{ .reader = try capnp.StructReader.fromContext(context) };
            }

            pub fn fromNull(context: capnp.ReadContext) @This() {
                return .{ .reader = .{
                    .context = context,
                    .data_words = 0,
                    .ptr_words = 0,
                } };
            }

            pub fn value(self: @This()) capnp.Error!R {
                return self.reader.readPtrField(R, child_reader_trait, 0);
            }
        };

        pub const Builder = struct {
            builder: capnp.StructBuilder,

            pub fn fromStructBuilder(builder: capnp.StructBuilder) @This() {
                return .{ .builder = builder };
            }

            pub fn fromBuildContext(context: capnp.BuildContext) capnp.Error!@This() {
                return .{ .builder = try capnp.StructBuilder.fromContext(context) };
            }

            pub fn fromNull(context: capnp.BuildContext) @This() {
                return .{ .builder = .{
                    .context = context,
                    .data_words = 0,
                    .ptr_words = 0,
                } };
            }

            pub fn value(self: @This()) capnp.BuildError!B {
                return self.builder.getOrInitPtrField(0, B, R, trait);
            }
        };

        pub const reader_trait = capnp.ReaderCreatorTrait(Reader){
            .from_context = Reader.fromReadContext,
            .from_null = Reader.fromNull,
            .from_struct_reader = Reader.fromStructReader,
        };

        pub const builder_trait = capnp.BuilderCreatorTrait(Builder, Reader){
            .from_null = Builder.fromNull,
            .from_context = Builder.fromBuildContext,
            .from_struct_builder = Builder.fromStructBuilder,
            .ptr = capnp.Ptr{ .@"struct" = .{
                .offset_words = 0,
                .data_words = 0,
                .ptr_words = 1,
            } },
            .reader_trait = reader_trait,
        };
    };
}

/// Manual sketch of the code the generator should emit for pointer lists.
///
/// The schema shape is:
///
///   struct PointerHolder {
///     interfaces  @0 :List(Interface);
///     texts       @1 :List(Text);
///     anyPointers @2 :List(AnyPointer);
///     numbers     @3 :List(UInt32);
///   }
///
/// `List(AnyPointer)` is rejected by the Cap'n Proto schema compiler, but it is
/// kept here to show the generated API shape for a pointer list. `List(Text)`
/// and `List(Data)` use the same `AnyPointerList*` types because all pointer
/// lists share element size 6.
const PointerHolder = struct {
    pub const Reader = struct {
        reader: capnp.StructReader,

        pub fn fromStructReader(reader: capnp.StructReader) Reader {
            return .{ .reader = reader };
        }

        pub fn fromReadContext(context: capnp.ReadContext) capnp.Error!Reader {
            return .{ .reader = try capnp.StructReader.fromContext(context) };
        }

        pub fn fromNull(context: capnp.ReadContext) Reader {
            return .{ .reader = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }

        pub fn interfaces(self: Reader) capnp.Error!capnp.AnyPointerListReader {
            return self.reader.readPtrField(
                capnp.AnyPointerListReader,
                capnp.AnyPointerListReader.creator_trait,
                0,
            );
        }

        pub fn texts(self: Reader) capnp.Error!capnp.AnyPointerListReader {
            return self.reader.readPtrField(
                capnp.AnyPointerListReader,
                capnp.AnyPointerListReader.creator_trait,
                1,
            );
        }

        pub fn anyPointers(self: Reader) capnp.Error!capnp.AnyPointerListReader {
            return self.reader.readPtrField(
                capnp.AnyPointerListReader,
                capnp.AnyPointerListReader.creator_trait,
                2,
            );
        }

        pub fn numbers(self: Reader) capnp.Error!capnp.ListReader(u32) {
            return self.reader.readPtrField(
                capnp.ListReader(u32),
                capnp.ListReader(u32).creator_trait,
                3,
            );
        }
    };

    pub const reader_trait = capnp.ReaderCreatorTrait(Reader){
        .from_context = Reader.fromReadContext,
        .from_null = Reader.fromNull,
        .from_struct_reader = Reader.fromStructReader,
    };

    pub const Builder = struct {
        builder: capnp.StructBuilder,

        pub fn fromStructBuilder(builder: capnp.StructBuilder) Builder {
            return .{ .builder = builder };
        }

        pub fn fromBuildContext(context: capnp.BuildContext) capnp.Error!Builder {
            return .{ .builder = try capnp.StructBuilder.fromContext(context) };
        }

        pub fn fromNull(context: capnp.BuildContext) Builder {
            return .{ .builder = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }

        fn listBuilder(self: Builder, ptr_no: u32) capnp.BuildError!capnp.AnyPointerListBuilder {
            return try self.builder.getOrInitPtrField(
                ptr_no,
                capnp.AnyPointerListBuilder,
                capnp.AnyPointerListReader,
                capnp.AnyPointerListBuilder.creator_trait,
            );
        }

        pub fn interfaces(self: Builder) capnp.BuildError!capnp.AnyPointerListBuilder {
            return self.listBuilder(0);
        }

        pub fn texts(self: Builder) capnp.BuildError!capnp.AnyPointerListBuilder {
            return self.listBuilder(1);
        }

        pub fn anyPointers(self: Builder) capnp.BuildError!capnp.AnyPointerListBuilder {
            return self.listBuilder(2);
        }

        pub fn numbers(self: Builder) capnp.BuildError!capnp.ListBuilder(u32) {
            return try self.builder.getOrInitPtrField(
                3,
                capnp.ListBuilder(u32),
                capnp.ListReader(u32),
                capnp.ListBuilder(u32).creator_trait,
            );
        }
    };

    pub const builder_trait = capnp.BuilderCreatorTrait(Builder, Reader){
        .from_null = Builder.fromNull,
        .from_context = Builder.fromBuildContext,
        .from_struct_builder = Builder.fromStructBuilder,
        .ptr = capnp.Ptr{ .@"struct" = .{
            .offset_words = 0,
            .data_words = 0,
            .ptr_words = 4,
        } },
        .reader_trait = reader_trait,
    };
};

/// Composite-list element with both data and pointer fields.
const Record = struct {
    pub const Reader = struct {
        reader: capnp.StructReader,

        pub fn fromStructReader(reader: capnp.StructReader) Reader {
            return .{ .reader = reader };
        }

        pub fn fromReadContext(context: capnp.ReadContext) capnp.Error!Reader {
            return .{ .reader = try capnp.StructReader.fromContext(context) };
        }

        pub fn fromNull(context: capnp.ReadContext) Reader {
            return .{ .reader = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }

        pub fn value(self: Reader) u32 {
            return self.reader.readIntField(u32, 0);
        }

        pub fn name(self: Reader) capnp.Error![:0]const u8 {
            return self.reader.readStringField(0);
        }

        pub fn blob(self: Reader) capnp.Error![]const u8 {
            return self.reader.readDataField(1);
        }
    };

    pub const reader_trait = capnp.ReaderCreatorTrait(Reader){
        .from_context = Reader.fromReadContext,
        .from_null = Reader.fromNull,
        .from_struct_reader = Reader.fromStructReader,
    };

    pub const Builder = struct {
        builder: capnp.StructBuilder,

        pub fn fromStructBuilder(builder: capnp.StructBuilder) Builder {
            return .{ .builder = builder };
        }

        pub fn fromBuildContext(context: capnp.BuildContext) capnp.Error!Builder {
            return .{ .builder = try capnp.StructBuilder.fromContext(context) };
        }

        pub fn fromNull(context: capnp.BuildContext) Builder {
            return .{ .builder = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }

        pub fn value(self: Builder, v: u32) void {
            self.builder.writeIntField(u32, 0, v);
        }

        pub fn name(self: Builder, v: [:0]const u8) capnp.BuildError!void {
            try self.builder.writeStringField(0, v);
        }

        pub fn blob(self: Builder, v: []const u8) capnp.BuildError!void {
            try self.builder.writeDataField(1, v);
        }
    };

    pub const builder_trait = capnp.BuilderCreatorTrait(Builder, Reader){
        .from_null = Builder.fromNull,
        .from_context = Builder.fromBuildContext,
        .from_struct_builder = Builder.fromStructBuilder,
        .ptr = capnp.Ptr{ .@"struct" = .{
            .offset_words = 0,
            .data_words = 1,
            .ptr_words = 2,
        } },
        .reader_trait = reader_trait,
    };
};

/// Holder for a composite list of `Record`.
const RecordListHolder = struct {
    pub const Reader = struct {
        reader: capnp.StructReader,

        pub fn fromStructReader(reader: capnp.StructReader) Reader {
            return .{ .reader = reader };
        }

        pub fn fromReadContext(context: capnp.ReadContext) capnp.Error!Reader {
            return .{ .reader = try capnp.StructReader.fromContext(context) };
        }

        pub fn fromNull(context: capnp.ReadContext) Reader {
            return .{ .reader = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }

        pub fn records(
            self: Reader,
        ) capnp.Error!capnp.CompositeListReader(Record.Reader, Record.reader_trait) {
            return self.reader.readPtrField(
                capnp.CompositeListReader(Record.Reader, Record.reader_trait),
                capnp.CompositeListReader(Record.Reader, Record.reader_trait).creator_trait,
                0,
            );
        }
    };

    pub const Builder = struct {
        builder: capnp.StructBuilder,

        pub fn fromStructBuilder(builder: capnp.StructBuilder) Builder {
            return .{ .builder = builder };
        }

        pub fn fromBuildContext(context: capnp.BuildContext) capnp.Error!Builder {
            return .{ .builder = try capnp.StructBuilder.fromContext(context) };
        }

        pub fn fromNull(context: capnp.BuildContext) Builder {
            return .{ .builder = .{
                .context = context,
                .data_words = 0,
                .ptr_words = 0,
            } };
        }

        pub fn records(
            self: Builder,
        ) capnp.BuildError!capnp.CompositeListBuilder(Record.Builder, Record.Reader, Record.builder_trait) {
            return try self.builder.getOrInitPtrField(
                0,
                capnp.CompositeListBuilder(Record.Builder, Record.Reader, Record.builder_trait),
                capnp.CompositeListReader(Record.Reader, Record.reader_trait),
                capnp.CompositeListBuilder(Record.Builder, Record.Reader, Record.builder_trait).creator_trait,
            );
        }
    };

    pub const reader_trait = capnp.ReaderCreatorTrait(Reader){
        .from_context = Reader.fromReadContext,
        .from_null = Reader.fromNull,
        .from_struct_reader = Reader.fromStructReader,
    };

    pub const builder_trait = capnp.BuilderCreatorTrait(Builder, Reader){
        .from_null = Builder.fromNull,
        .from_context = Builder.fromBuildContext,
        .from_struct_builder = Builder.fromStructBuilder,
        .ptr = capnp.Ptr{ .@"struct" = .{
            .offset_words = 0,
            .data_words = 0,
            .ptr_words = 1,
        } },
        .reader_trait = reader_trait,
    };
};

test "BUG: writeBoolField preserves sibling bits" {
    var store = try capnp.SegmentStore.init(testing.allocator, 65536);
    defer store.deinit();

    const value = try store.rootStruct(OneWord.Builder, OneWord.Reader, OneWord.builder_trait);

    value.builder.context.writeBool(0, 0, true);
    value.builder.context.writeBool(0, 1, true);
    try testing.expectEqual(@as(u8, 0b11), value.builder.context.asReader().readInt(u8, 0));

    value.builder.context.writeBool(0, 0, false);
    try testing.expectEqual(@as(u8, 0b10), value.builder.context.asReader().readInt(u8, 0));
}

test "BUG: root struct larger than one segment must round-trip" {
    var store = try capnp.SegmentStore.init(testing.allocator, 65536);
    defer store.deinit();

    var value = try store.rootStruct(BigStruct.Builder, BigStruct.Reader, BigStruct.builder_trait);
    value.value(0xdead_beef);

    const segments = store.asSegements();

    // The root pointer must be a single-far pointer to segment 1.
    const root_ptr = capnp.Ptr.of_u64(std.mem.readInt(u64, segments.items[0][0..8], .little));
    try testing.expectEqual(.inter_segment, root_ptr.tag());
    try testing.expectEqual(false, root_ptr.inter_segment.double);
    try testing.expectEqual(1, root_ptr.inter_segment.segment);

    // Segment 1 word 0 is the landing pad: a struct pointer with offset 0.
    const pad_ptr = capnp.Ptr.of_u64(std.mem.readInt(u64, segments.items[1][0..8], .little));
    try testing.expectEqual(.@"struct", pad_ptr.tag());
    try testing.expectEqual(0, pad_ptr.@"struct".offset_words);
    try testing.expectEqual(9000, pad_ptr.@"struct".data_words);

    const reader = try BigStruct.Reader.fromReadContext(segments.root());
    try testing.expectEqual(@as(u64, 0xdead_beef), reader.value());
}

test "BUG: empty lists round-trip at the end of a segment" {
    {
        var store = try capnp.SegmentStore.init(testing.allocator, 65536);
        defer store.deinit();

        var holder = try store.rootStruct(ByteListHolder.Builder, ByteListHolder.Reader, ByteListHolder.builder_trait);

        var bytes = try holder.getBytes();
        try bytes.init(0);

        const segments = store.asSegements();
        const reader = try ByteListHolder.Reader.fromReadContext(segments.root());
        const list = try reader.getBytes();
        try testing.expectEqual(@as(u29, 0), list.length);
    }

    {
        var store = try capnp.SegmentStore.init(testing.allocator, 65536);
        defer store.deinit();

        var holder = try store.rootStruct(ItemListHolder.Builder, ItemListHolder.Reader, ItemListHolder.builder_trait);

        var items = try holder.getItems();
        try items.init(0);

        const segments = store.asSegements();
        const reader = try ItemListHolder.Reader.fromReadContext(segments.root());
        const list = try reader.getItems();
        try testing.expectEqual(@as(u29, 0), list.length);
    }
}

test "BUG: empty struct is encoded with offset -1" {
    var store = try capnp.SegmentStore.init(testing.allocator, 65536);
    defer store.deinit();

    _ = try store.rootStruct(Empty.Builder, Empty.Reader, Empty.builder_trait);

    const segments = store.asSegements();
    const root_ptr = capnp.Ptr.of_u64(std.mem.readInt(u64, segments.items[0][0..8], .little));
    try testing.expect(root_ptr.tag() == .@"struct");
    try testing.expectEqual(-1, root_ptr.@"struct".offset_words);
    try testing.expectEqual(0, root_ptr.@"struct".data_words);
    try testing.expectEqual(0, root_ptr.@"struct".ptr_words);

    const reader = try Empty.Reader.fromReadContext(segments.root());
    try testing.expectEqual(0, reader.reader.data_words);
    try testing.expectEqual(0, reader.reader.ptr_words);
}

test "regresion: byte list that crosses a segment must round-trip" {
    var store = try capnp.SegmentStore.init(testing.allocator, 65536);
    defer store.deinit();

    {
        var holder = try store.rootStruct(ByteListHolder.Builder, ByteListHolder.Reader, ByteListHolder.builder_trait);

        var list = try holder.getBytes();
        try list.init(100_000);

        list.set(0, 0x12);
        list.set(99_999, 0x34);
    }

    const segments = store.asSegements();
    const holder = try segments.rootStruct(ByteListHolder.Reader, ByteListHolder.reader_trait);
    const list = try holder.getBytes();

    try testing.expectEqual(@as(u29, 100_000), list.length);
    try testing.expectEqual(@as(u8, 0x12), list.get(0));
    try testing.expectEqual(@as(u8, 0x34), list.get(99_999));
}

test "BUG: struct pointer with maximal offset must not overflow" {
    var data: [16]u8 align(8) = @splat(0);
    writeWord(data[0..], 0, structPointer(std.math.maxInt(i30), 0, 0));

    var segments = [_][]align(8) u8{data[0..]};
    var context = readContext(segments[0..]);

    try std.testing.expectError(capnp.Error.OutOfBounds, context.readPtr());
}

test "BUG: text without a NUL terminator is rejected" {
    var data: [32]u8 align(8) = @splat(0);
    writeWord(data[0..], 0, structPointer(0, 0, 1));
    writeWord(data[0..], 1, listPointer(0, 2, 4));
    data[16] = 'a';
    data[17] = 'b';
    data[18] = 'c';
    data[19] = 'd';

    var segments = [_][]align(8) u8{data[0..]};
    const s = try capnp.StructReader.fromContext(readContext(segments[0..]));

    try std.testing.expectError(capnp.Error.InvalidText, s.readStringField(0));
}

test "BUG: Ptr round-trips through u64" {
    const words = [_]u64{
        0,
        structPointer(0, 1, 2),
        structPointer(-1, 3, 4),
        listPointer(0, 2, 17),
        listPointer(-5, 7, 9000),
        farPointer(3, 42, false),
        farPointer(1, 0, true),
        // Capability pointer: type 3, reserved bits zero, index 7.
        (@as(u64, 7) << 32) | 3,
    };

    for (words) |word| {
        try testing.expectEqual(word, capnp.Ptr.of_u64(word).to_u64());
    }
}

test "BUG: scalar fields beyond the data section read as zero" {
    var data: [16]u8 align(8) = @splat(0);
    writeWord(data[0..], 0, structPointer(0, 1, 0));
    writeWord(data[0..], 1, 0xffff_ffff_ffff_ffff);

    var segments = [_][]align(8) u8{data[0..]};
    const s = try capnp.StructReader.fromContext(readContext(segments[0..]));

    // dataWords == 1, so offset 1 (8 bytes in) is outside the data section.
    try testing.expectEqual(@as(u64, 0), s.readIntField(u64, 1));
    try testing.expectEqual(false, s.readBoolField(8, 0));
}

test "BUG: primitive list indexing uses the element stride" {
    var data: [10 * 8]u8 align(8) = @splat(0);
    writeWord(data[0..], 0, structPointer(0, 0, 1));
    writeWord(data[0..], 1, listPointer(0, 4, 8)); // element size 4 => 32-bit

    for (0..8) |i| {
        const value: u32 = @intCast(i * 7);
        std.mem.writeInt(u32, data[16 + i * 4 ..][0..4], value, .little);
    }

    var segments = [_][]align(8) u8{data[0..]};
    const s = try capnp.StructReader.fromContext(readContext(segments[0..]));

    const list = try s.readPtrField(capnp.ListReader(u32), capnp.ListReader(u32).creator_trait, 0);
    try testing.expectEqual(@as(u29, 8), list.length);

    for (0..8) |i| {
        try testing.expectEqual(@as(u32, @intCast(i * 7)), list.get(@intCast(i)));
    }
}

test "readBoolField must mask the requested bit" {
    var data: [16]u8 align(8) = @splat(0);
    writeWord(data[0..], 0, structPointer(0, 1, 0));
    writeWord(data[0..], 1, 0b11); // bits 0 and 1 set

    var segments = [_][]align(8) u8{data[0..]};
    const s = try capnp.StructReader.fromContext(readContext(segments[0..]));

    try testing.expectEqual(true, s.readBoolField(0, 0));
    try testing.expectEqual(true, s.readBoolField(0, 1));
    try testing.expectEqual(false, s.readBoolField(0, 2));
}

test "BUG: alloc must allow an allocation that exactly fits a segment" {
    var store = try capnp.SegmentStore.init(testing.allocator, 65536);
    defer store.deinit();

    // minus one becuase root() always reserve space for the root pointer.
    _ = try (store.root()).alloc(0, 8192 - 1);

    try testing.expectEqual(@as(usize, 1), store.segments.items.len);
}

test "BUG: struct pointer whose data section exceeds the segment is rejected" {
    var data: [16]u8 align(8) = @splat(0);
    // Claims 100 data words, but only one word follows the pointer.
    writeWord(data[0..], 0, structPointer(0, 100, 0));

    var segments = [_][]align(8) u8{data[0..]};
    const context = readContext(segments[0..]);

    try std.testing.expectError(error.OutOfBounds, capnp.StructReader.fromContext(context));
}

test "BUG: list pointer whose target exceeds the segment is rejected" {
    var data: [16]u8 align(8) = @splat(0);
    // 100 64-bit elements => 800 bytes, but the segment ends after the pointer.
    writeWord(data[0..], 0, listPointer(0, 5, 100));

    var segments = [_][]align(8) u8{data[0..]};
    const context = readContext(segments[0..]);

    try std.testing.expectError(error.OutOfBounds, capnp.ListReader(u64).fromContext(context));
}

test "BUG: pointer whose target is before the segment must be rejected" {
    var data: [16]u8 align(8) = @splat(0);
    // offset -2 means target = pointer + 1 - 2 = -1.
    writeWord(data[0..], 0, structPointer(-2, 0, 0));

    var segments = [_][]align(8) u8{data[0..]};
    var context = readContext(segments[0..]);

    try std.testing.expectError(error.InvalidPointer, context.readPtr());
}

test "BUG: far pointer with an out-of-range segment must be rejected" {
    var data: [8]u8 align(8) = @splat(0);
    writeWord(data[0..], 0, farPointer(7, 0, false));

    var segments = [_][]align(8) u8{data[0..]};
    const context = readContext(segments[0..]);

    try std.testing.expectError(error.InvalidPointer, capnp.StructReader.fromContext(context));
}

test "BUG: single-far pointer must be resolved through its landing pad" {
    var segment0: [8]u8 align(8) = @splat(0);
    var segment1: [16]u8 align(8) = @splat(0);

    writeWord(segment0[0..], 0, farPointer(1, 0, false));
    // Landing pad in segment 1, word 0: struct pointer to word 1.
    writeWord(segment1[0..], 0, structPointer(0, 1, 0));
    writeWord(segment1[0..], 1, 0x1234_5678);

    var segments = [_][]align(8) u8{ segment0[0..], segment1[0..] };
    const context = readContext(segments[0..]);

    const s = try capnp.StructReader.fromContext(context);
    try testing.expectEqual(0x1234_5678, s.readIntField(u64, 0));
}

test "BUG: double-far pointer resolves to its content" {
    var segment0: [8]u8 align(8) = @splat(0);
    var segment1: [16]u8 align(8) = @splat(0);
    var segment2: [8]u8 align(8) = @splat(0);

    writeWord(segment0[0..], 0, farPointer(1, 0, true));
    // Double-far landing pad: word 0 points at the content, word 1 is the tag.
    writeWord(segment1[0..], 0, farPointer(2, 0, false));
    writeWord(segment1[0..], 1, structPointer(0, 1, 0));
    writeWord(segment2[0..], 0, 0xabcd_ef01);

    var segments = [_][]align(8) u8{ segment0[0..], segment1[0..], segment2[0..] };
    const context = readContext(segments[0..]);

    const s = try capnp.StructReader.fromContext(context);
    try testing.expectEqual(0xabcd_ef01, s.readIntField(u64, 0));
}

test "BUG: missing pointer field must read as a null pointer" {
    var data: [16]u8 align(8) = @splat(0);
    // Non-null struct with one data word but no pointer words. (An all-zero
    // struct pointer word is the null pointer, so dataWords must be non-zero.)
    writeWord(data[0..], 0, structPointer(0, 1, 0));
    writeWord(data[0..], 1, 0xffff_ffff_ffff_ffff);

    var segments = [_][]align(8) u8{data[0..]};
    const s = try capnp.StructReader.fromContext(readContext(segments[0..]));

    const list = try s.readPtrField(capnp.ListReader(u8), capnp.ListReader(u8).creator_trait, 0);
    try testing.expectEqual(0, list.length);
}

test "BUG: composite list with a non-struct tag must be an error" {
    var data: [32]u8 align(8) = @splat(0);
    writeWord(data[0..], 0, structPointer(0, 0, 1));
    // element size 7 == inline composite, one word of content, followed by
    // the tag word at word 2.
    writeWord(data[0..], 1, listPointer(0, 7, 1));
    // word 2 is the tag word and is zero (null), not a struct pointer.

    var segments = [_][]align(8) u8{data[0..]};
    const s = try capnp.StructReader.fromContext(readContext(segments[0..]));

    const ListT = capnp.CompositeListReader(Empty.Reader, Empty.reader_trait);
    try std.testing.expectError(error.InvalidPointer, s.readPtrField(ListT, ListT.creator_trait, 0));
}

test "BUG: composite list behind a far pointer must not read as empty" {
    // Three segments:
    //   0: root far pointer -> holder struct
    //   1: holder struct with one pointer field -> far pointer to the list
    //   2: composite-list landing pad, tag word, and two elements
    var segment0: [8]u8 align(8) = @splat(0);
    var segment1: [16]u8 align(8) = @splat(0);
    var segment2: [32]u8 align(8) = @splat(0);

    writeWord(segment0[0..], 0, farPointer(1, 0, false));

    // Landing pad for the root struct: content starts at segment 1, word 1.
    writeWord(segment1[0..], 0, structPointer(0, 0, 1));
    // The holder's single pointer field points at the list in segment 2.
    writeWord(segment1[0..], 1, farPointer(2, 0, false));

    // A single-far landing pad holds a normal pointer whose offset is relative
    // to the landing pad itself, so it points at segment 2, word 1.
    writeWord(segment2[0..], 0, listPointer(0, 7, 2));
    // Inline-composite tag: two elements, each one data word, no pointer words.
    writeWord(segment2[0..], 1, structPointer(2, 1, 0));
    writeWord(segment2[0..], 2, 0x1111_2222_3333_4444);
    writeWord(segment2[0..], 3, 0x5555_6666_7777_8888);

    var segments = [_][]align(8) u8{ segment0[0..], segment1[0..], segment2[0..] };
    const holder = try ItemListHolder.Reader.fromReadContext(readContext(segments[0..]));

    // Sanity-check the fixture: the list really is behind a far pointer.
    var field_context = holder.reader.context;
    field_context.offset_words += holder.reader.data_words;
    try testing.expectEqual(capnp.Ptr.Tag.inter_segment, field_context.readPtrRaw().tag());

    const ListT = capnp.CompositeListReader(OneWord.Reader, OneWord.reader_trait);

    // Generated getters turn any read error into a null list, which is how the
    // composite list silently appears empty to callers.
    const lenient = holder.getItems() catch ListT.fromNull(holder.reader.context);
    try testing.expectEqual(@as(u29, 2), lenient.length);

    // The runtime itself must resolve the far pointer and expose the elements.
    const list = try holder.getItems();
    try testing.expectEqual(@as(u29, 2), list.length);
    try testing.expectEqual(0x1111_2222_3333_4444, list.get(0).value());
    try testing.expectEqual(0x5555_6666_7777_8888, list.get(1).value());
}

test "BUG: double-far tag offset must be zero" {
    var segment0: [8]u8 align(8) = @splat(0);
    var segment1: [16]u8 align(8) = @splat(0);
    var segment2: [8]u8 align(8) = @splat(0);

    writeWord(segment0[0..], 0, farPointer(1, 0, true));
    writeWord(segment1[0..], 0, farPointer(2, 0, false));
    // Spec: the double-far tag's offset is always zero.
    writeWord(segment1[0..], 1, structPointer(7, 1, 0));
    writeWord(segment2[0..], 0, 0xabcd_ef01);

    var segments = [_][]align(8) u8{ segment0[0..], segment1[0..], segment2[0..] };
    const context = readContext(segments[0..]);

    // Currently this succeeds; it should reject the pointer.
    try testing.expectError(
        capnp.Error.InvalidPointer,
        capnp.StructReader.fromContext(context),
    );
}

test "BUG: large double-far offset must not overflow u29" {
    const offset: u29 = 1 << 26; // 512 MiB into segment 1
    const seg1_len: usize = (@as(usize, offset) + 2) * 8;
    const seg1 = try std.testing.allocator.alignedAlloc(u8, .@"8", seg1_len);
    defer std.testing.allocator.free(seg1);

    var seg0: [8]u8 align(8) = @splat(0);
    var seg2: [8]u8 align(8) = @splat(0);

    writeWord(seg0[0..], 0, farPointer(1, offset, true));
    writeWord(seg1, @intCast(offset), farPointer(2, 0, false));
    writeWord(seg1, @intCast(offset + 1), structPointer(0, 1, 0));
    writeWord(seg2[0..], 0, 0x1234_5678);

    var segments = [_][]align(8) u8{ seg0[0..], seg1, seg2[0..] };
    const s = try capnp.StructReader.fromContext(readContext(segments[0..]));
    try testing.expectEqual(@as(u64, 0x1234_5678), s.readIntField(u64, 0));
}

test "double-far pointer to a list resolves to its content" {
    var segment0: [8]u8 align(8) = @splat(0);
    var segment1: [16]u8 align(8) = @splat(0);
    var segment2: [16]u8 align(8) = @splat(0);

    writeWord(segment0[0..], 0, farPointer(1, 0, true));
    writeWord(segment1[0..], 0, farPointer(2, 0, false));
    writeWord(segment1[0..], 1, listPointer(0, 5, 2)); // two u64 elements
    writeWord(segment2[0..], 0, 0x1111_2222_3333_4444);
    writeWord(segment2[0..], 1, 0x5555_6666_7777_8888);

    var segments = [_][]align(8) u8{ segment0[0..], segment1[0..], segment2[0..] };
    const list = try capnp.ListReader(u64).fromContext(readContext(segments[0..]));
    try testing.expectEqual(@as(u29, 2), list.length);
    try testing.expectEqual(@as(u64, 0x1111_2222_3333_4444), list.get(0));
    try testing.expectEqual(@as(u64, 0x5555_6666_7777_8888), list.get(1));
}

test "generic struct scaffold round-trip" {
    const OneWordBox = Box(OneWord.builder_trait);

    var store = try capnp.SegmentStore.init(testing.allocator, 65536);
    defer store.deinit();

    var box = try store.rootStruct(
        OneWordBox.Builder,
        OneWordBox.Reader,
        OneWordBox.builder_trait,
    );
    var item = try box.value();
    item.value(0xdead_beef);

    const segments = store.asSegements();
    const read_box = try segments.rootStruct(OneWordBox.Reader, OneWordBox.reader_trait);
    const read_item = try read_box.value();

    try testing.expectEqual(@as(u64, 0xdead_beef), read_item.value());
}

test "generic Text wrapper round-trip" {
    const TextBox = Box(capnp.Text.builder_trait);

    var store = try capnp.SegmentStore.init(testing.allocator, 65536);
    defer store.deinit();

    var box = try store.rootStruct(TextBox.Builder, TextBox.Reader, TextBox.builder_trait);
    var text = try box.value();
    try text.text("hello");

    const segments = store.asSegements();
    const read_box = try segments.rootStruct(TextBox.Reader, TextBox.reader_trait);
    const read_text = try read_box.value();

    try testing.expectEqual(@as(u29, 6), read_text.length());
    try testing.expectEqualStrings("hello", try read_text.string());
}

test "generic Data wrapper round-trip" {
    const DataFrame = Box(capnp.Data.builder_trait);
    const bytes = [_]u8{ 1, 2, 3, 4 };

    var store = try capnp.SegmentStore.init(testing.allocator, 65536);
    defer store.deinit();

    var box = try store.rootStruct(DataFrame.Builder, DataFrame.Reader, DataFrame.builder_trait);
    var data = try box.value();
    try data.setData(&bytes);

    const segments = store.asSegements();
    const read_box = try segments.rootStruct(DataFrame.Reader, DataFrame.reader_trait);
    const read_data = try read_box.value();

    try testing.expectEqual(@as(u29, bytes.len), read_data.length());
    try testing.expectEqualSlices(u8, &bytes, try read_data.data());
}

test "pointer lists round-trip" {
    var store = try capnp.SegmentStore.init(testing.allocator, 65536);
    defer store.deinit();

    var holder = try store.rootStruct(
        PointerHolder.Builder,
        PointerHolder.Reader,
        PointerHolder.builder_trait,
    );

    var interfaces = try holder.interfaces();
    try interfaces.init(2);
    interfaces.get(0).capability(3);
    interfaces.get(1).capability(7);

    var texts = try holder.texts();
    try texts.init(2);
    try texts.get(0).text("hello");
    try texts.get(1).text("world");

    var any_pointers = try holder.anyPointers();
    try any_pointers.init(3);
    try any_pointers.get(0).data(&[_]u8{ 1, 2, 3 });

    var numbers = try any_pointers.get(1).list(u32);
    try numbers.init(2);
    numbers.set(0, 10);
    numbers.set(1, 20);

    const item = try any_pointers.get(2).@"struct"(
        OneWord.Builder,
        OneWord.Reader,
        OneWord.builder_trait,
    );
    item.value(0xdead_beef);

    const segments = store.asSegements();
    const read_holder = try segments.rootStruct(PointerHolder.Reader, PointerHolder.reader_trait);

    const read_interfaces = try read_holder.interfaces();
    try testing.expectEqual(@as(u29, 2), read_interfaces.length);
    try testing.expectEqual(@as(u32, 3), try (try read_interfaces.get(0)).asCapability());
    try testing.expectEqual(@as(u32, 7), try (try read_interfaces.get(1)).asCapability());

    const read_texts = try read_holder.texts();
    try testing.expectEqual(@as(u29, 2), read_texts.length);
    try testing.expectEqualStrings("hello", try (try read_texts.get(0)).asText());
    try testing.expectEqualStrings("world", try (try read_texts.get(1)).asText());

    const read_any = try read_holder.anyPointers();
    try testing.expectEqual(@as(u29, 3), read_any.length);
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, try (try read_any.get(0)).asData());

    const read_numbers = try (try read_any.get(1)).asList(u32);
    try testing.expectEqual(@as(u29, 2), read_numbers.length);
    try testing.expectEqual(@as(u32, 10), read_numbers.get(0));
    try testing.expectEqual(@as(u32, 20), read_numbers.get(1));

    const read_item = try (try read_any.get(2)).asStruct(OneWord.Reader, OneWord.reader_trait);
    try testing.expectEqual(@as(u64, 0xdead_beef), read_item.value());
}

test "BUG: builder getOrInit resolves existing primitive list" {
    var store = try capnp.SegmentStore.init(testing.allocator, 65536);
    defer store.deinit();

    var holder = try store.rootStruct(
        PointerHolder.Builder,
        PointerHolder.Reader,
        PointerHolder.builder_trait,
    );

    var numbers = try holder.numbers();
    try numbers.init(3);
    numbers.set(0, 11);
    numbers.set(1, 22);
    numbers.set(2, 33);

    var existing = try holder.numbers();
    try testing.expectEqual(@as(u29, 3), existing.length);
    try testing.expectEqual(@as(u29, 11), existing.asReader().get(0));
    try testing.expectEqual(@as(u29, 22), existing.asReader().get(1));
    try testing.expectEqual(@as(u29, 33), existing.asReader().get(2));

    const existing_reader = existing.asReader();
    try testing.expectEqual(@as(u32, 11), existing_reader.get(0));
    try testing.expectEqual(@as(u32, 22), existing_reader.get(1));
    try testing.expectEqual(@as(u32, 33), existing_reader.get(2));
}

test "BUG: builder getOrInit resolves existing composite list" {
    var store = try capnp.SegmentStore.init(testing.allocator, 65536);
    defer store.deinit();

    var holder = try store.rootStruct(
        RecordListHolder.Builder,
        RecordListHolder.Reader,
        RecordListHolder.builder_trait,
    );

    var records = try holder.records();
    try records.init(2);

    const first = records.set(0);
    first.value(0x1111);
    try first.name("first");
    try first.blob(&.{ 0xaa, 0xbb });

    const second = records.set(1);
    second.value(0x2222);
    try second.name("second");
    try second.blob(&.{0xcc});

    var existing = try holder.records();
    var existing_reader = existing.asReader();
    try testing.expectEqual(@as(u29, 2), existing.length);
    try testing.expectEqual(0x1111, existing_reader.get(0).value());
    try testing.expectEqualStrings("first", try existing_reader.get(0).name());

    try testing.expectEqual(0x2222, existing_reader.get(1).value());
    try testing.expectEqualStrings("second", try existing_reader.get(1).name());

    const changed = existing.set(1);
    changed.value(0x3333);
    try changed.name("change");

    const segments = store.asSegements();
    const read_holder = try segments.rootStruct(RecordListHolder.Reader, RecordListHolder.reader_trait);
    const read_records = try read_holder.records();
    const read_changed = read_records.get(1);
    try testing.expectEqual(@as(u32, 0x3333), read_changed.value());
    try testing.expectEqualStrings("change", try read_changed.name());
}

test "BUG: builder getOrInit resolves existing pointer list" {
    var store = try capnp.SegmentStore.init(testing.allocator, 65536);
    defer store.deinit();

    var holder = try store.rootStruct(
        PointerHolder.Builder,
        PointerHolder.Reader,
        PointerHolder.builder_trait,
    );

    var texts = try holder.texts();
    try texts.init(2);
    try texts.get(0).text("hellow");
    try texts.get(1).text("world");

    var interfaces = try holder.interfaces();
    try interfaces.init(2);
    interfaces.get(0).capability(3);
    interfaces.get(1).capability(7);

    var existing_texts = try holder.texts();
    try testing.expectEqual(@as(u29, 2), existing_texts.length);

    const texts_reader = existing_texts.asReader();
    try testing.expectEqualStrings("hellow", try (try texts_reader.get(0)).asText());
    try testing.expectEqualStrings("world", try (try texts_reader.get(1)).asText());

    var existing_interfaces = try holder.interfaces();
    try testing.expectEqual(@as(u29, 2), existing_interfaces.length);

    const interfaces_reader = existing_interfaces.asReader();
    try testing.expectEqual(@as(u32, 3), try (try interfaces_reader.get(0)).asCapability());
    try testing.expectEqual(@as(u32, 7), try (try interfaces_reader.get(1)).asCapability());

    try existing_texts.get(0).text("change");

    const segments = store.asSegements();
    const read_holder = try segments.rootStruct(PointerHolder.Reader, PointerHolder.reader_trait);
    const read_texts = try read_holder.texts();
    try testing.expectEqualStrings("change", try (try read_texts.get(0)).asText());
}

test "BUG: Text builder getOrInit resolves existing text" {
    const TextBox = Box(capnp.Text.builder_trait);

    var store = try capnp.SegmentStore.init(testing.allocator, 65536);
    defer store.deinit();

    var box = try store.rootStruct(TextBox.Builder, TextBox.Reader, TextBox.builder_trait);
    var text = try box.value();
    try text.text("hello");

    var existing = try box.value();
    const existing_reader = existing.asReader();
    try testing.expectEqual(@as(u29, 6), existing_reader.length());
    try testing.expectEqualStrings("hello", try existing_reader.string());
}

test "BUG: Data builder getOrInit resolves existing data" {
    const DataFrame = Box(capnp.Data.builder_trait);
    const bytes = [_]u8{ 1, 2, 3, 4 };

    var store = try capnp.SegmentStore.init(testing.allocator, 65536);
    defer store.deinit();

    var box = try store.rootStruct(DataFrame.Builder, DataFrame.Reader, DataFrame.builder_trait);
    var data = try box.value();
    try data.setData(&bytes);

    var existing = try box.value();
    const existing_reader = existing.asReader();
    try testing.expectEqual(@as(u29, bytes.len), existing_reader.length());
    try testing.expectEqualSlices(u8, &bytes, try existing_reader.data());
}

test "BUG: composite list element count must be equal to list pointer words count" {
    var data: [32]u8 align(8) = @splat(0);

    // Word 0: root struct with one pointer word.
    writeWord(data[0..], 0, structPointer(0, 0, 1));

    // Word 1: pointer to an inline-composite list whose payload is one word.
    // elements_or_words = 1 means tag word + one element word.
    writeWord(data[0..], 1, listPointer(0, 7, 1));

    // Word 2: composite tag claims 100000 elements, one data word each.
    // 100000 * 1 words required, but only one payload word exists.
    writeWord(data[0..], 2, structPointer(100_000, 1, 0));

    // Word 3: the only element payload word.
    writeWord(data[0..], 3, 0x1111_2222_3333_4444);

    var segments = [_][]align(8) u8{data[0..]};
    const s = try capnp.StructReader.fromContext(readContext(segments[0..]));
    const ListT = capnp.CompositeListReader(OneWord.Reader, OneWord.reader_trait);

    try testing.expectError(
        error.InvalidPointer,
        s.readPtrField(ListT, ListT.creator_trait, 0),
    );
}

test "BUG: getOrInitPtrField rejects a field outside the struct" {
    {
        // Old struct: one data word, no pointer words.
        var store = try capnp.SegmentStore.init(testing.allocator, 256);
        defer store.deinit();

        const root = store.root();
        const content = try root.writePtr(.{ .@"struct" = .{
            .offset_words = 0,
            .data_words = 1,
            .ptr_words = 0,
        } });
        content.writeInt(u64, 0, 0);

        const s = try capnp.StructBuilder.fromContext(store.root());
        try testing.expectEqual(@as(u16, 1), s.data_words);
        try testing.expectEqual(@as(u16, 0), s.ptr_words);

        try testing.expectError(error.StructTooSmall, s.getOrInitPtrField(
            0,
            capnp.ListBuilder(u8),
            capnp.ListReader(u8),
            capnp.ListBuilder(u8).creator_trait,
        ));

        // The data word must not have been repurposed as a list pointer.
        try testing.expectEqual(
            @as(u64, 0),
            std.mem.readInt(u64, store.segments.items[0][8..16], .little),
        );
    }

    {
        // Old struct: no data words, one pointer word. A new field would have
        // ptr_no 1, but only ptr_no 0 exists.
        var store = try capnp.SegmentStore.init(testing.allocator, 256);
        defer store.deinit();

        const root = store.root();
        const content = try root.writePtr(.{ .@"struct" = .{
            .offset_words = 0,
            .data_words = 0,
            .ptr_words = 1,
        } });
        content.writeInt(u64, 0, 0);

        const s = try capnp.StructBuilder.fromContext(store.root());
        try testing.expectEqual(@as(u16, 0), s.data_words);
        try testing.expectEqual(@as(u16, 1), s.ptr_words);

        try testing.expectError(error.StructTooSmall, s.getOrInitPtrField(
            1,
            capnp.ListBuilder(u8),
            capnp.ListReader(u8),
            capnp.ListBuilder(u8).creator_trait,
        ));

        try testing.expectEqual(
            @as(u64, 0),
            std.mem.readInt(u64, store.segments.items[0][8..16], .little),
        );
    }
}

test "BUG: allocation failures return OutOfMemory" {
    {
        var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
        try testing.expectError(
            error.OutOfMemory,
            capnp.SegmentStore.init(failing.allocator(), 64),
        );
    }

    {
        // Let the three SegmentStore.init allocations succeed, then fail the
        // next allocation when the root struct needs a second segment.
        var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 3 });
        var store = try capnp.SegmentStore.init(failing.allocator(), 8);
        defer store.deinit();

        try testing.expectError(
            error.OutOfMemory,
            store.rootStruct(OneWord.Builder, OneWord.Reader, OneWord.builder_trait),
        );
    }

    {
        var store = try capnp.SegmentStore.init(testing.allocator, 16);
        defer store.deinit();

        var holder = try store.rootStruct(ByteListHolder.Builder, ByteListHolder.Reader, ByteListHolder.builder_trait);
        var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
        store.allocator = failing.allocator();

        var bytes = try holder.getBytes();
        try testing.expectError(error.OutOfMemory, bytes.init(4));
    }
}

test "BUG: builder init returns AlreadyInitialized" {
    var store = try capnp.SegmentStore.init(testing.allocator, 256);
    defer store.deinit();

    var holder = try store.rootStruct(ByteListHolder.Builder, ByteListHolder.Reader, ByteListHolder.builder_trait);
    var bytes = try holder.getBytes();
    try bytes.init(4);
    try testing.expectError(error.AlreadyInitialized, bytes.init(4));
}

test "BUG: builder getOrInit returns TypeMismatch instead of panicking" {
    var store = try capnp.SegmentStore.init(testing.allocator, 256);
    defer store.deinit();

    const root = store.root();
    const content = try root.writePtr(.{ .@"struct" = .{
        .offset_words = 0,
        .data_words = 0,
        .ptr_words = 1,
    } });
    _ = try content.writePtr(.{ .list = .{
        .offset_words = 0,
        .element_size = 2,
        .elements_or_words = 4,
    } });

    const s = try capnp.StructBuilder.fromContext(store.root());
    try testing.expectError(error.TypeMismatch, s.getOrInitPtrField(
        0,
        OneWord.Builder,
        OneWord.Reader,
        OneWord.builder_trait,
    ));
}

test "BUG: oversized segment count is rejected" {
    var bytes: [8]u8 align(8) = undefined;
    @memset(&bytes, 0xff);
    try testing.expectError(
        error.InvalidSegmentCount,
        capnp.Deserializer.readSegmentCount(&bytes),
    );
}

// -------------------------------------     Size helpers     -------------------------------------------

test "sizeOfStruct includes the struct pointer word" {
    // OneWord: 1 data word, 0 pointer words.
    try testing.expectEqual(@as(u32, 2), capnp.sizeOfStruct(OneWord.builder_trait));

    // Box(OneWord): 0 data words, 1 pointer word.
    try testing.expectEqual(
        @as(u32, 2),
        capnp.sizeOfStruct(Box(OneWord.builder_trait).builder_trait),
    );

    // Record: 1 data word, 2 pointer words.
    try testing.expectEqual(@as(u32, 4), capnp.sizeOfStruct(Record.builder_trait));

    // PointerHolder: 0 data words, 4 pointer words.
    try testing.expectEqual(@as(u32, 5), capnp.sizeOfStruct(PointerHolder.builder_trait));
}

test "sizeOfCompositeList includes the tag and list pointer words" {
    // Empty list: just the list pointer word and the composite tag word.
    try testing.expectEqual(
        @as(u32, 2),
        capnp.sizeOfCompositeList(OneWord.builder_trait, 0),
    );

    // OneWord has a one-word stride: 2 + 5 * 1 = 7.
    try testing.expectEqual(
        @as(u32, 7),
        capnp.sizeOfCompositeList(OneWord.builder_trait, 5),
    );
}

test "BUG: sizeOfCompositeList uses the full element stride" {
    // A Record element is 1 data word + 2 pointer words, so its stride is
    // 3 words. Three elements occupy 9 words; the list pointer and the
    // composite tag add 2 more: 2 + 3 * 3 = 11.
    try testing.expectEqual(
        @as(u32, 11),
        capnp.sizeOfCompositeList(Record.builder_trait, 3),
    );
}

test "BUG: sizeOfList includes the list pointer for void lists" {
    // A List(Void) has no element words, only the list pointer word.
    try testing.expectEqual(
        @as(u32, 1),
        capnp.sizeOfList(capnp.ListBuilder(void).creator_trait, 7),
    );
}

test "BUG: sizeOfList counts bit list elements" {
    // 65 bools occupy two words (ceil(65 / 64) = 2), plus the list pointer.
    try testing.expectEqual(
        @as(u32, 3),
        capnp.sizeOfList(capnp.ListBuilder(bool).creator_trait, 65),
    );
}

test "BUG: sizeOfList counts byte list elements" {
    // 8 bytes occupy one word, plus the list pointer.
    try testing.expectEqual(
        @as(u32, 2),
        capnp.sizeOfList(capnp.ListBuilder(u8).creator_trait, 8),
    );
}

test "BUG: sizeOfList counts u16 list elements" {
    // 5 u16 values occupy two words (ceil(5 / 4) = 2), plus the list pointer.
    try testing.expectEqual(
        @as(u32, 3),
        capnp.sizeOfList(capnp.ListBuilder(u16).creator_trait, 5),
    );
}

test "BUG: sizeOfList counts u32 list elements" {
    // 5 u32 values occupy three words (ceil(5 / 2) = 3), plus the list pointer.
    try testing.expectEqual(
        @as(u32, 4),
        capnp.sizeOfList(capnp.ListBuilder(u32).creator_trait, 5),
    );
}

test "BUG: sizeOfList counts u64 list elements" {
    // 3 u64 values occupy three words, plus the list pointer.
    try testing.expectEqual(
        @as(u32, 4),
        capnp.sizeOfList(capnp.ListBuilder(u64).creator_trait, 3),
    );
}

test "BUG: sizeOfList handles composite lists" {
    const RecordList = capnp.CompositeListBuilder(
        Record.Builder,
        Record.Reader,
        Record.builder_trait,
    );

    // Three Record elements occupy nine words. The list pointer and the
    // composite tag add two more, so this must match sizeOfCompositeList.
    try testing.expectEqual(
        @as(u32, 11),
        capnp.sizeOfList(RecordList.creator_trait, 3),
    );
}

// -------------------------------------  Stack-allocated builders  -------------------------------------

test "stack buffer sized from the size helpers builds a message" {
    // Mirrors the RPC bootstrap response path: a root Message that points at a
    // Return, which points at a Payload, which points at a one-element
    // composite list (the capability table). The buffer is sized exactly from
    // the size helpers and the SegmentStore is backed by a stack buffer.
    const Payload = ItemListHolder;
    const Return = Box(Payload.builder_trait);
    const Message = Box(Return.builder_trait);

    const buffer_size = 8 * (comptime capnp.sizeOfStruct(Message.builder_trait) +
        capnp.sizeOfStruct(Return.builder_trait) +
        capnp.sizeOfStruct(Payload.builder_trait) +
        capnp.sizeOfCompositeList(OneWord.builder_trait, 1));

    var buffer: [buffer_size + capnp.SegmentStore.single_segment_additional_data]u8 align(8) = undefined;
    var stack_allocator = std.heap.FixedBufferAllocator.init(&buffer);
    var store = try capnp.SegmentStore.init(stack_allocator.allocator(), buffer_size);
    defer store.deinit();

    var message = try store.rootStruct(Message.Builder, Message.Reader, Message.builder_trait);
    var returns = try message.value();
    var payload = try returns.value();
    var items = try payload.getItems();
    try items.init(1);
    items.set(0).value(0x1234_5678_9abc_def0);

    const segments = store.asSegements();
    const message_reader = try segments.rootStruct(Message.Reader, Message.reader_trait);
    const returns_reader = try message_reader.value();
    const payload_reader = try returns_reader.value();
    const items_reader = try payload_reader.getItems();

    try testing.expectEqual(@as(u29, 1), items_reader.length);
    try testing.expectEqual(@as(u64, 0x1234_5678_9abc_def0), items_reader.get(0).value());
}
