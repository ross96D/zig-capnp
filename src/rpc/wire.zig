const std = @import("std");
const capnp = @import("capnp");
const rpc = @import("generated/rpc.zig");

/// Exact framed sizes of the fixed-shape control messages.
pub const finish_size = 8 * (1 + capnp.sizeOfStruct(rpc.Message.builder_trait) +
    capnp.sizeOfStruct(rpc.Finish.builder_trait));

pub const release_size = 8 * (1 + capnp.sizeOfStruct(rpc.Message.builder_trait) +
    capnp.sizeOfStruct(rpc.Release.builder_trait));

pub const bootstrap_size = 8 * (1 + capnp.sizeOfStruct(rpc.Message.builder_trait) +
    capnp.sizeOfStruct(rpc.Bootstrap.builder_trait));

pub const disembargo_size = 8 * (1 + capnp.sizeOfStruct(rpc.Message.builder_trait) +
    capnp.sizeOfStruct(rpc.Disembargo.builder_trait) +
    capnp.sizeOfStruct(rpc.MessageTarget.builder_trait));

pub fn abort_size(text_len: u32) u32 {
    const static_size = 8 * (1 + comptime capnp.sizeOfStruct(rpc.Message.builder_trait) +
        capnp.sizeOfStruct(rpc.Exception.builder_trait));
    // +1 cause string is null terminated
    // -1 cause struct already includes the list pointer word
    return static_size + 8 * capnp.sizeOfList(capnp.ListBuilder(u8).creator_trait, text_len + 1);
}

pub fn exception_size(text_len: u32) u32 {
    const static_size = 8 * (1 + comptime capnp.sizeOfStruct(rpc.Message.builder_trait) +
        capnp.sizeOfStruct(rpc.Return.builder_trait) +
        capnp.sizeOfStruct(rpc.Exception.builder_trait));
    // +1 cause string is null terminated
    // -1 cause struct already includes the list pointer word
    return static_size + 8 * capnp.sizeOfList(capnp.ListBuilder(u8).creator_trait, text_len + 1);
}

pub fn finishMessage(
    fixed: *std.heap.FixedBufferAllocator,
    question_id: u32,
    release_result_caps: bool,
) capnp.Segments {
    var store = capnp.SegmentStore.init(fixed.allocator(), finish_size) catch unreachable;

    var root = store.rootStruct(
        rpc.Message.Builder,
        rpc.Message.Reader,
        rpc.Message.builder_trait,
    ) catch unreachable;
    var finish = root.finish() catch unreachable;
    finish.questionId(question_id);
    finish.releaseResultCaps(release_result_caps);

    return store.asSegements();
}

pub fn releaseMessage(
    fixed: *std.heap.FixedBufferAllocator,
    export_id: u32,
    reference_count: u32,
) capnp.Segments {
    var store = capnp.SegmentStore.init(fixed.allocator(), release_size) catch unreachable;

    var root = store.rootStruct(
        rpc.Message.Builder,
        rpc.Message.Reader,
        rpc.Message.builder_trait,
    ) catch unreachable;
    var finish = root.release() catch unreachable;
    finish.id(export_id);
    finish.referenceCount(reference_count);

    return store.asSegements();
}

pub fn disembargoMessage(
    fixed: *std.heap.FixedBufferAllocator,
    export_id: u32,
    embargo_id: u32,
) capnp.Segments {
    var store = capnp.SegmentStore.init(fixed.allocator(), disembargo_size) catch unreachable;

    var root = store.rootStruct(
        rpc.Message.Builder,
        rpc.Message.Reader,
        rpc.Message.builder_trait,
    ) catch unreachable;
    var disembargo = root.disembargo() catch unreachable;
    var target = disembargo.target() catch unreachable;
    target.importedCap(export_id);
    disembargo.context().senderLoopback(embargo_id);

    return store.asSegements();
}

pub fn bootstrapMessage(fixed: *std.heap.FixedBufferAllocator, question_id: u32) capnp.Segments {
    var store = capnp.SegmentStore.init(fixed.allocator(), disembargo_size) catch unreachable;

    var root = store.rootStruct(
        rpc.Message.Builder,
        rpc.Message.Reader,
        rpc.Message.builder_trait,
    ) catch unreachable;
    var bootstrap = root.bootstrap() catch unreachable;
    bootstrap.questionId(question_id);

    return store.asSegements();
}

pub fn abortMessage(
    arena: std.mem.Allocator,
    reason: [:0]const u8,
    abort_type: rpc.Exception.Type,
) !capnp.Segments {
    var store = try capnp.SegmentStore.init(arena, abort_size(@intCast(reason.len)));

    var root = try store.rootStruct(rpc.Message.Builder, rpc.Message.Reader, rpc.Message.builder_trait);
    var exception = try root.abort();
    try exception.reason(reason);
    exception.type(abort_type);

    return store.asSegements();
}

pub fn exceptionMessage(
    arena: std.mem.Allocator,
    answer_id: u32,
    reason: [:0]const u8,
    release_param_caps: bool,
) !capnp.Segments {
    var store = try capnp.SegmentStore.init(arena, exception_size(@intCast(reason.len)));

    var root = try store.rootStruct(rpc.Message.Builder, rpc.Message.Reader, rpc.Message.builder_trait);
    var return_ = try root.@"return"();
    return_.answerId(answer_id);
    return_.releaseParamCaps(release_param_caps);

    var exception = try return_.exception();
    try exception.reason(reason);
    exception.type(.failed);

    return store.asSegements();
}

const _Root = @This();

test "compiles" {
    std.testing.refAllDecls(_Root);
}
