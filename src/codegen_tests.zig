const std = @import("std");
const capnp = @import("capnp");
const capnp_rpc = @import("capnp_rpc");
const capnpc = @import("capnpc");
const codegen = @import("codegen");

var stateless_server_context: u8 = 0;

const simple = codegen.simple;
const lists = codegen.lists;
const composite = codegen.composite;
const unions = codegen.unions;
const defaults = codegen.defaults;
const bits_floats = codegen.bits_floats;
const features = codegen.features;
const groups = codegen.groups;
const annotations = codegen.annotations;
const interfaces = codegen.interfaces;
const generics = codegen.generics;
const void_setters = codegen.void_setters;

fn expectMessageBytes(actual: []const u8, fixture_path: []const u8) !void {
    const expected = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        fixture_path,
        std.testing.allocator,
        .limited(64 * 1024 * 1024),
    );
    defer std.testing.allocator.free(expected);

    try std.testing.expectEqualSlices(u8, expected, actual);
}

fn segmentsFromFile(
    file: std.Io.File,
    buffer_user: *[]align(8) u8,
    allocator: std.mem.Allocator,
) !capnp.Segments {
    const len = try file.length(std.testing.io);

    const buffer: []u8 = try allocator.alignedAlloc(u8, .@"8", len);
    buffer_user.* = @alignCast(buffer);
    _ = try file.readPositionalAll(std.testing.io, buffer, 0);

    const count = try capnp.Deserializer.readSegmentCount(@alignCast(buffer));
    var segments = try allocator.alloc([]align(8) const u8, count);

    try capnp.Deserializer.parse(@alignCast(buffer), &segments);

    return .{ .items = segments };
}

fn readFixtureSegments(
    path: []const u8,
    buffer_user: *[]align(8) u8,
    allocator: std.mem.Allocator,
) !capnp.Segments {
    const file = try std.Io.Dir.cwd().openFile(std.testing.io, path, .{});
    defer file.close(std.testing.io);
    return segmentsFromFile(file, buffer_user, allocator);
}

/// Copies the root pointer of `src` into the (currently uninitialised) root
/// pointer of `dst`.
fn copyRoot(dst: *capnp.SegmentStore, src: *const capnp.SegmentStore) !void {
    const dst_any = try capnp.AnyPointerBuilder.fromContext(dst.root());
    const src_any = try capnp.AnyPointerReader.fromContext(src.asSegements().root());
    try dst_any.copyFrom(src_any);
}

/// Returns the context of pointer field `ptr_no` in a struct context.
fn ptrFieldContext(base: capnp.ReadContext, data_words: u16, ptr_no: u16) capnp.ReadContext {
    var ctx = base;
    ctx.offset_words += @as(u32, data_words) + ptr_no;
    return ctx;
}

/// Copies the pointer at `src` into the pointer at `dst`.
fn copyPointer(dst: capnp.BuildContext, src: capnp.ReadContext) !void {
    const dst_any = try capnp.AnyPointerBuilder.fromContext(dst);
    const src_any = try capnp.AnyPointerReader.fromContext(src);
    try dst_any.copyFrom(src_any);
}

test "generated message bytes match capnp eval" {
    try expectMessageBytes(simple.date20230714Message(), "capnp-tests/01_simple_struct_date_20230714.bin");
    try expectMessageBytes(simple.datem20230714Message(), "capnp-tests/01_simple_struct_datem_20230714.bin");
    try expectMessageBytes(lists.listTestMessage(), "capnp-tests/02_simple_lists.bin");
    try expectMessageBytes(composite.listTestMessage(), "capnp-tests/03_composite_lists.bin");
    try expectMessageBytes(unions.test1Message(), "capnp-tests/04_unions.bin");
    try expectMessageBytes(defaults.testMessage(), "capnp-tests/05_default_values.bin");
    try expectMessageBytes(bits_floats.testMessage(), "capnp-tests/07_bits_and_floats.bin");
    try expectMessageBytes(features.testMessage(), "capnp-tests/09_codegen_features.bin");
    try expectMessageBytes(groups.pointTestMessage(), "capnp-tests/10_groups_point.bin");
    try expectMessageBytes(groups.unionTestMessage(), "capnp-tests/10_groups_union.bin");
}

test "generated modules compile" {
    std.testing.refAllDecls(simple);
    std.testing.refAllDecls(lists);
    std.testing.refAllDecls(composite);
    std.testing.refAllDecls(unions);
    std.testing.refAllDecls(defaults);
    std.testing.refAllDecls(features);
    std.testing.refAllDecls(groups);
    std.testing.refAllDecls(annotations);
    std.testing.refAllDecls(interfaces);
    std.testing.refAllDecls(generics);
    std.testing.refAllDecls(void_setters);
}

test "generated primitive list round-trip" {
    var store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer store.deinit();

    var root = try store.rootStruct(lists.Lists.Builder, lists.Lists.Reader, lists.Lists.builder_trait);
    var values = try root.@"u8"();
    try values.init(7);
    for (0..7) |i| values.set(@intCast(i), @intCast(i));

    const segments = store.asSegements();
    const reader = try segments.rootStruct(lists.Lists.Reader, lists.Lists.reader_trait);
    const got = try reader.@"u8"();
    try std.testing.expectEqual(@as(u29, 7), got.length);
    for (0..7) |i| try std.testing.expectEqual(@as(u8, @intCast(i)), got.get(@intCast(i)));
}

test "generated composite list round-trip" {
    var store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer store.deinit();

    var root = try store.rootStruct(composite.Lists.Builder, composite.Lists.Reader, composite.Lists.builder_trait);
    var dates = try root.dates();
    try dates.init(2);

    var first = dates.set(0);
    first.year(2023);
    first.month(7);
    first.day(14);

    var second = dates.set(1);
    second.year(2022);
    second.month(7);
    second.day(14);

    const segments = store.asSegements();
    const reader = try segments.rootStruct(composite.Lists.Reader, composite.Lists.reader_trait);
    const got = try reader.dates();
    try std.testing.expectEqual(@as(u29, 2), got.length);
    try std.testing.expectEqual(@as(i16, 2023), got.get(0).year());
    try std.testing.expectEqual(@as(i16, 2022), got.get(1).year());
}

test "generated union round-trip" {
    var store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer store.deinit();

    var root = try store.rootStruct(unions.UnionTestList.Builder, unions.UnionTestList.Reader, unions.UnionTestList.builder_trait);
    var list = try root.unionTests();
    try list.init(3);

    var first = list.set(0);
    first.int32(0);

    var second = list.set(1);
    second.@"void"();

    var third = list.set(2);
    third.int32(2);

    const segments = store.asSegements();
    const reader = try segments.rootStruct(unions.UnionTestList.Reader, unions.UnionTestList.reader_trait);
    const got = try reader.unionTests();
    try std.testing.expectEqual(unions.UnionTest.Tag.int32, got.get(0).which());
    try std.testing.expectEqual(@as(?i32, 0), got.get(0).int32());
    try std.testing.expectEqual(unions.UnionTest.Tag.void, got.get(1).which());
    try std.testing.expectEqual(@as(?i32, null), got.get(1).int32());
    try std.testing.expectEqual(@as(?i32, 2), got.get(2).int32());
}

test "generated defaults round-trip and fixture" {
    var store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer store.deinit();

    var root = try store.rootStruct(defaults.Defaults.Builder, defaults.Defaults.Reader, defaults.Defaults.builder_trait);
    try std.testing.expectEqual(@as(i32, 17), root.asReader().int32());
    root.int32(100);

    const segments = store.asSegements();
    const reader = try segments.rootStruct(defaults.Defaults.Reader, defaults.Defaults.reader_trait);
    try std.testing.expectEqual(@as(i32, 100), reader.int32());

    var buffer: []align(8) u8 = undefined;
    const fixture_segments = try readFixtureSegments("capnp-tests/05_default_values.bin", &buffer, std.testing.allocator);
    defer {
        std.testing.allocator.free(fixture_segments.items);
        std.testing.allocator.free(buffer);
    }

    const fixture = try fixture_segments.rootStruct(defaults.Defaults.Reader, defaults.Defaults.reader_trait);
    try std.testing.expectEqual(@as(i32, 17), fixture.int32());
}

test "generated text, data, enum, list, and defaults round-trip" {
    var store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer store.deinit();

    var root = try store.rootStruct(features.Features.Builder, features.Features.Reader, features.Features.builder_trait);
    const initial = root.asReader();
    try std.testing.expectEqual(true, initial.enabled());
    try std.testing.expectEqual(@as(f32, 1.5), initial.ratio());
    try std.testing.expectEqual(@as(i32, -7), initial.offset());
    try std.testing.expectEqual(features.Color.green, initial.color());

    try root.name("hello");
    try root.blob("bytes");
    root.color(.blue);
    root.enabled(false);
    root.ratio(3.25);
    root.offset(1234);

    var colors = try root.colors();
    try colors.init(3);
    colors.set(0, .red);
    colors.set(1, .green);
    colors.set(2, .blue);

    var child = try root.child();
    try child.name("child");

    const segments = store.asSegements();
    const reader = try segments.rootStruct(features.Features.Reader, features.Features.reader_trait);
    try std.testing.expectEqualStrings("hello", try reader.name());
    try std.testing.expectEqualStrings("bytes", try reader.blob());
    try std.testing.expectEqual(false, reader.enabled());
    try std.testing.expectEqual(@as(f32, 3.25), reader.ratio());
    try std.testing.expectEqual(@as(i32, 1234), reader.offset());
    try std.testing.expectEqual(features.Color.blue, reader.color());
    try std.testing.expectEqual(features.Color.blue, (try reader.colors()).get(2));
    try std.testing.expectEqualStrings("child", try (try reader.child()).name());
}

test "generated AnyPointer round-trip" {
    {
        var store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
        defer store.deinit();

        var root = try store.rootStruct(features.Features.Builder, features.Features.Reader, features.Features.builder_trait);
        try (try root.ptr()).text("any-pointer");

        const segments = store.asSegements();
        const reader = try segments.rootStruct(features.Features.Reader, features.Features.reader_trait);
        const ptr = try reader.ptr();
        try std.testing.expectEqualStrings("any-pointer", try ptr.asText());
    }

    {
        var store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
        defer store.deinit();

        var root = try store.rootStruct(features.Features.Builder, features.Features.Reader, features.Features.builder_trait);
        var nested = try (try root.ptr()).@"struct"(features.Features.Builder, features.Features.Reader, features.Features.builder_trait);
        try nested.name("nested");

        const segments = store.asSegements();
        const reader = try segments.rootStruct(features.Features.Reader, features.Features.reader_trait);
        const ptr = try reader.ptr();
        const nested_reader = try ptr.asStruct(features.Features.Reader, features.Features.reader_trait);
        try std.testing.expectEqualStrings("nested", try nested_reader.name());
    }

    {
        var store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
        defer store.deinit();

        var root = try store.rootStruct(features.Features.Builder, features.Features.Reader, features.Features.builder_trait);
        var list = try (try root.ptr()).list(u16);
        try list.init(2);
        list.set(0, 7);
        list.set(1, 9);

        const segments = store.asSegements();
        const reader = try segments.rootStruct(features.Features.Reader, features.Features.reader_trait);
        const ptr = try reader.ptr();
        const got = try ptr.asList(u16);
        try std.testing.expectEqual(@as(u29, 2), got.length);
        try std.testing.expectEqual(@as(u16, 7), got.get(0));
        try std.testing.expectEqual(@as(u16, 9), got.get(1));
    }

    {
        var store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
        defer store.deinit();

        var root = try store.rootStruct(features.Features.Builder, features.Features.Reader, features.Features.builder_trait);
        const ptr = try root.ptr();
        const ListBuilder = capnp.CompositeListBuilder(features.Features.Builder, features.Features.Reader, features.Features.builder_trait);
        var list = try ListBuilder.fromContext(ptr.context);
        try list.init(2);

        var first = list.set(0);
        try first.name("first");
        var second = list.set(1);
        try second.name("second");

        const segments = store.asSegements();
        const reader = try segments.rootStruct(features.Features.Reader, features.Features.reader_trait);
        const reader_ptr = try reader.ptr();
        const got = try reader_ptr.asCompositeList(features.Features.Reader, features.Features.reader_trait);
        try std.testing.expectEqual(@as(u29, 2), got.length);
        try std.testing.expectEqualStrings("first", try got.get(0).name());
        try std.testing.expectEqualStrings("second", try got.get(1).name());
    }
}

test "generated interface fields and pointer lists round-trip" {
    var store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer store.deinit();

    var root = try store.rootStruct(interfaces.InterfaceHolder.Builder, interfaces.InterfaceHolder.Reader, interfaces.InterfaceHolder.builder_trait);
    try (try root.calculator()).text("calculator");

    var list = try root.calculators();
    try list.init(2);
    try list.get(0).text("first");
    try list.get(1).text("second");

    const segments = store.asSegements();
    const reader = try segments.rootStruct(interfaces.InterfaceHolder.Reader, interfaces.InterfaceHolder.reader_trait);
    const calculator = try reader.calculator();
    try std.testing.expectEqualStrings("calculator", try calculator.asText());

    const got = try reader.calculators();
    try std.testing.expectEqual(@as(u29, 2), got.length);
    const first = try got.get(0);
    const second = try got.get(1);
    try std.testing.expectEqualStrings("first", try first.asText());
    try std.testing.expectEqualStrings("second", try second.asText());
}

test "generated generic struct round-trip" {
    var store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer store.deinit();

    var root = try store.rootStruct(generics.Holder.Builder, generics.Holder.Reader, generics.Holder.builder_trait);
    var box = try root.itemBox();
    var item = try box.value();
    item.n(42);

    const segments = store.asSegements();
    const reader = try segments.rootStruct(generics.Holder.Reader, generics.Holder.reader_trait);
    const item_reader = try (try reader.itemBox()).value();
    try std.testing.expectEqual(@as(i32, 42), item_reader.n());
}

const TypedValue = struct {
    fn eval(
        _: *anyopaque,
        _: interfaces.Calculator.Value.EvalParams.Reader,
        results: interfaces.Calculator.Value.EvalResults.Builder,
        _: *capnp_rpc.CallContext,
    ) anyerror!void {
        results.value(42);
    }
};

const TypedCalculator = struct {
    fn add(
        context: *anyopaque,
        _: interfaces.Calculator.AddParams.Reader,
        results: interfaces.Calculator.AddResults.Builder,
        call: *capnp_rpc.CallContext,
    ) anyerror!void {
        const value: *interfaces.Calculator.Value.Server = @ptrCast(@alignCast(context));
        const index = try interfaces.Calculator.Server.addLocalResultCapability(call, value.localCapability());
        const sum = try results.sum();
        sum.capability(index);
    }

    fn reset(
        _: *anyopaque,
        _: interfaces.Calculator.ResetParams.Reader,
        _: interfaces.Calculator.ResetResults.Builder,
        _: *capnp_rpc.CallContext,
    ) anyerror!void {}
};

test "generated groups round-trip" {
    var store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer store.deinit();

    var root = try store.rootStruct(groups.WithGroup.Builder, groups.WithGroup.Reader, groups.WithGroup.builder_trait);
    var point = root.point();
    point.x(10);
    point.y(20);

    var union_store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer union_store.deinit();

    var union_root = try union_store.rootStruct(groups.WithUnionGroup.Builder, groups.WithUnionGroup.Reader, groups.WithUnionGroup.builder_trait);
    try std.testing.expectEqual(groups.WithUnionGroup.Tag.a, union_root.which());
    var a = union_root.a();
    a.x(5);
    union_root.b(7);
    try std.testing.expectEqual(groups.WithUnionGroup.Tag.b, union_root.which());

    const segments = store.asSegements();
    const reader = try segments.rootStruct(groups.WithGroup.Reader, groups.WithGroup.reader_trait);
    try std.testing.expectEqual(@as(i32, 10), reader.point().x());
    try std.testing.expectEqual(@as(i32, 20), reader.point().y());

    const union_segments = union_store.asSegements();
    const union_reader = try union_segments.rootStruct(groups.WithUnionGroup.Reader, groups.WithUnionGroup.reader_trait);
    try std.testing.expectEqual(groups.WithUnionGroup.Tag.b, union_reader.which());
    try std.testing.expectEqual(@as(?i32, 7), union_reader.b());
}

test "generated non-union void setters compile and work" {
    var store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer store.deinit();

    var root = try store.rootStruct(void_setters.VoidFields.Builder, void_setters.VoidFields.Reader, void_setters.VoidFields.builder_trait);

    // A non-union Void field has no discriminant to write, which previously
    // left the generated setter's `self` parameter unused and failed to compile.
    root.nothing();
    root.flag(true);
    try std.testing.expect(root.asReader().flag());

    root.value(7);
    try std.testing.expectEqual(void_setters.VoidFields.Tag.value, root.which());
    try std.testing.expectEqual(@as(?i32, 7), root.asReader().value());

    root.choice();
    try std.testing.expectEqual(void_setters.VoidFields.Tag.choice, root.which());
    try std.testing.expect(root.asReader().choice() != null);
}

test "generated struct copyFrom copies all field kinds" {
    var src_store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer src_store.deinit();

    var src = try src_store.rootStruct(features.Features.Builder, features.Features.Reader, features.Features.builder_trait);
    try src.name("root");
    try src.blob(&[_]u8{ 1, 2, 3, 4 });
    src.color(.blue);
    src.enabled(true);
    src.ratio(1.5);
    src.offset(-42);

    var colors = try src.colors();
    try colors.init(3);
    colors.set(0, .red);
    colors.set(1, .green);
    colors.set(2, .blue);

    var child = try src.child();
    try child.name("child");
    child.offset(7);

    try (try src.ptr()).text("payload");

    const src_segments = src_store.asSegements();
    const src_reader = try src_segments.rootStruct(features.Features.Reader, features.Features.reader_trait);

    var dst_store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer dst_store.deinit();

    try copyRoot(&dst_store, &src_store);

    const dst_segments = dst_store.asSegements();
    const got = try dst_segments.rootStruct(features.Features.Reader, features.Features.reader_trait);

    try std.testing.expectEqualStrings("root", try got.name());
    try std.testing.expectEqualSlices(u8, &[_]u8{ 1, 2, 3, 4 }, try got.blob());
    try std.testing.expectEqual(features.Color.blue, got.color());
    try std.testing.expectEqual(src_reader.enabled(), got.enabled());
    try std.testing.expectEqual(src_reader.ratio(), got.ratio());
    try std.testing.expectEqual(@as(i32, -42), got.offset());

    const got_colors = try got.colors();
    try std.testing.expectEqual(@as(u29, 3), got_colors.length);
    try std.testing.expectEqual(features.Color.red, got_colors.get(0));
    try std.testing.expectEqual(features.Color.green, got_colors.get(1));
    try std.testing.expectEqual(features.Color.blue, got_colors.get(2));

    const got_child = try got.child();
    try std.testing.expectEqualStrings("child", try got_child.name());
    try std.testing.expectEqual(@as(i32, 7), got_child.offset());

    const got_ptr = try got.ptr();
    try std.testing.expectEqualStrings("payload", try got_ptr.asText());
}

test "generated primitive list copyFrom" {
    var src_store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer src_store.deinit();

    var src = try src_store.rootStruct(features.Features.Builder, features.Features.Reader, features.Features.builder_trait);
    var colors = try src.colors();
    try colors.init(4);
    colors.set(0, .red);
    colors.set(1, .green);
    colors.set(2, .blue);
    colors.set(3, .red);

    const src_segments = src_store.asSegements();
    const src_reader = try src_segments.rootStruct(features.Features.Reader, features.Features.reader_trait);

    var dst_store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer dst_store.deinit();

    var dst = try dst_store.rootStruct(features.Features.Builder, features.Features.Reader, features.Features.builder_trait);
    const dst_colors = try dst.colors();
    try copyPointer(
        dst_colors.context,
        ptrFieldContext(src_reader.reader.context, src_reader.reader.data_words, 2),
    );

    const dst_segments = dst_store.asSegements();
    const got = try dst_segments.rootStruct(features.Features.Reader, features.Features.reader_trait);
    const got_colors = try got.colors();

    try std.testing.expectEqual(@as(u29, 4), got_colors.length);
    try std.testing.expectEqual(features.Color.red, got_colors.get(0));
    try std.testing.expectEqual(features.Color.green, got_colors.get(1));
    try std.testing.expectEqual(features.Color.blue, got_colors.get(2));
    try std.testing.expectEqual(features.Color.red, got_colors.get(3));
}

test "generated composite list copyFrom" {
    var src_store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer src_store.deinit();

    var src = try src_store.rootStruct(composite.Lists.Builder, composite.Lists.Reader, composite.Lists.builder_trait);
    var dates = try src.dates();
    try dates.init(2);

    var first = dates.set(0);
    first.year(2023);
    first.month(7);
    first.day(14);

    var second = dates.set(1);
    second.year(2022);
    second.month(12);
    second.day(31);

    const src_segments = src_store.asSegements();
    const src_reader = try src_segments.rootStruct(composite.Lists.Reader, composite.Lists.reader_trait);

    // Copy the whole struct (exercises the generic pointer/list copy path).
    var whole_store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer whole_store.deinit();

    try copyRoot(&whole_store, &src_store);

    const whole_segments = whole_store.asSegements();
    const whole_reader = try whole_segments.rootStruct(composite.Lists.Reader, composite.Lists.reader_trait);
    const whole_dates = try whole_reader.dates();
    try std.testing.expectEqual(@as(u29, 2), whole_dates.length);
    try std.testing.expectEqual(@as(i16, 2023), whole_dates.get(0).year());
    try std.testing.expectEqual(@as(u8, 7), whole_dates.get(0).month());
    try std.testing.expectEqual(@as(i16, 2022), whole_dates.get(1).year());

    // Copy just the composite list.
    var list_store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer list_store.deinit();

    var list_root = try list_store.rootStruct(composite.Lists.Builder, composite.Lists.Reader, composite.Lists.builder_trait);
    const list_dates = try list_root.dates();
    try copyPointer(
        list_dates.context,
        ptrFieldContext(src_reader.reader.context, src_reader.reader.data_words, 0),
    );

    const list_segments = list_store.asSegements();
    const list_reader = try list_segments.rootStruct(composite.Lists.Reader, composite.Lists.reader_trait);
    const got_dates = try list_reader.dates();
    try std.testing.expectEqual(@as(u29, 2), got_dates.length);
    try std.testing.expectEqual(@as(u8, 31), got_dates.get(1).day());
}

test "generated union and group copyFrom" {
    var union_src_store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer union_src_store.deinit();

    var union_root = try union_src_store.rootStruct(unions.UnionTestList.Builder, unions.UnionTestList.Reader, unions.UnionTestList.builder_trait);
    var union_list = try union_root.unionTests();
    try union_list.init(2);
    union_list.set(0).int32(123);
    union_list.set(1).@"void"();

    var union_dst_store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer union_dst_store.deinit();

    try copyRoot(&union_dst_store, &union_src_store);

    const union_dst_segments = union_dst_store.asSegements();
    const union_got = try union_dst_segments.rootStruct(unions.UnionTestList.Reader, unions.UnionTestList.reader_trait);
    const got_list = try union_got.unionTests();
    try std.testing.expectEqual(@as(u29, 2), got_list.length);
    try std.testing.expectEqual(unions.UnionTest.Tag.int32, got_list.get(0).which());
    try std.testing.expectEqual(@as(?i32, 123), got_list.get(0).int32());
    try std.testing.expectEqual(unions.UnionTest.Tag.void, got_list.get(1).which());

    var group_src_store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer group_src_store.deinit();

    var group_src = try group_src_store.rootStruct(groups.WithGroup.Builder, groups.WithGroup.Reader, groups.WithGroup.builder_trait);
    var src_point = group_src.point();
    src_point.x(10);
    src_point.y(20);

    var group_dst_store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer group_dst_store.deinit();

    try copyRoot(&group_dst_store, &group_src_store);

    const group_dst_segments = group_dst_store.asSegements();
    const group_got = try group_dst_segments.rootStruct(groups.WithGroup.Reader, groups.WithGroup.reader_trait);
    try std.testing.expectEqual(@as(i32, 10), group_got.point().x());
    try std.testing.expectEqual(@as(i32, 20), group_got.point().y());
}

test "generated builder copyFrom accepts asReader" {
    var src_store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer src_store.deinit();

    var src = try src_store.rootStruct(features.Features.Builder, features.Features.Reader, features.Features.builder_trait);
    try src.name("from-builder");
    src.offset(99);

    // Exercise the builder's reader view before copying.
    const src_reader = src.asReader();
    try std.testing.expectEqualStrings("from-builder", try src_reader.name());
    try std.testing.expectEqual(@as(i32, 99), src_reader.offset());

    var dst_store = try capnp.SegmentStore.init(std.testing.allocator, 65536);
    defer dst_store.deinit();

    try copyRoot(&dst_store, &src_store);

    const dst_segments = dst_store.asSegements();
    const got = try dst_segments.rootStruct(features.Features.Reader, features.Features.reader_trait);
    try std.testing.expectEqualStrings("from-builder", try got.name());
    try std.testing.expectEqual(@as(i32, 99), got.offset());
}
