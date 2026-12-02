//! `ConnectionV2` tests. Setup, pumping, bootstrap, and result decoding live in
//! `harness.zig`; these tests focus on the RPC behavior under test.

const std = @import("std");

const capnp = @import("capnp");
const rpc = @import("../generated/rpc.zig");
const connection = @import("../connection_v2.zig");
const h = @import("harness.zig");
const fixtures = @import("fixtures.zig");

const testing = std.testing;

const echo_request = "ping";

const SendOwnCapState = struct {
    export_id: u32 = 0,
};

/// Exports a local capability and writes it to the outgoing params cap table.
fn sendOwnCap(context: ?*anyopaque, conn: connection.ConnectionContext, payload: *rpc.Payload.Builder) void {
    const state: *SendOwnCapState = @ptrCast(@alignCast(context.?));
    state.export_id = conn.getLocalCap(h.echo.capability()) catch unreachable;

    (payload.content() catch unreachable).capability(0);

    var cap_table = payload.capTable() catch unreachable;
    cap_table.init(1) catch unreachable;
    cap_table.set(0).senderHosted(state.export_id);
}

test "bootstrap then call the echo bootstrap interface" {
    const pair = try h.Pair.init(testing.allocator);
    defer pair.deinit();

    try pair.server.setBootstrap(h.echo.capability());
    const bootstrap = try pair.bootstrap();

    const reply = try pair.callText(.{
        .target = .{ .imported_cap = bootstrap.cap },
        .interface_id = h.echo_id,
    }, echo_request);

    try pair.pump();
    try reply.expectText(echo_request);
}

test "call on a bootstrap promise" {
    const pair = try h.Pair.init(testing.allocator);
    defer pair.deinit();

    try pair.server.setBootstrap(h.echo.capability());
    const bootstrap = try pair.startBootstrap();

    const reply = try pair.callText(.{
        .target = .{ .promised_answer = .{
            .question_id = bootstrap.question_id,
            .transforms = &.{},
        } },
        .interface_id = h.echo_id,
    }, echo_request);

    try pair.pump();
    try testing.expect(bootstrap.done);
    try reply.expectText(echo_request);
}

test "finish with releaseResultCaps releases result exports" {
    const pair = try h.Pair.init(testing.allocator);
    defer pair.deinit();

    var provider = fixtures.Provider{};
    provider.init();
    try pair.server.setBootstrap(provider.capability());
    const target = pair.server.bootstrap_cap_id;

    const bootstrap = try pair.startBootstrap();
    const reply = try pair.callText(.{
        .target = .{ .promised_answer = .{
            .question_id = bootstrap.question_id,
            .transforms = &.{},
        } },
        .interface_id = h.echo_id,
        .method_id = 3,
    }, "release me");

    // 1. Deliver the Call. Producing the answer exports the result capability
    //    and writes it into the Return's cap table.
    _ = try pair.deliverToServer();
    const result_export = provider.result_export;
    try testing.expect(result_export != 0);
    try testing.expect(pair.server.exports.contains(result_export));

    // 2. Deliver the Return. The client does not take the capability, so it
    //    queues Finish(releaseResultCaps = true) after it.
    _ = try pair.deliverToClient();
    try testing.expect(reply.done);
    try testing.expect(pair.server.exports.contains(result_export));

    // 3. Deliver the Finish. The callee must drop the result export's wire
    //    reference; nothing else references it, so it is destroyed.
    _ = try pair.deliverToServer();
    try reply.expectText("release me");
    try testing.expect(!pair.server.exports.contains(result_export));

    // The called capability is a separate export and must survive.
    try testing.expect(pair.server.exports.contains(target));
}

test "a failing method returns an exception" {
    const pair = try h.Pair.init(testing.allocator);
    defer pair.deinit();

    var provider = fixtures.Provider{};
    provider.init();
    try pair.server.setBootstrap(provider.capability());
    const bootstrap = try pair.bootstrap();

    // Provider returns error.MethodNotFound for unknown methods.
    const reply = try pair.callText(.{
        .target = .{ .imported_cap = bootstrap.cap },
        .interface_id = h.echo_id,
        .method_id = 99,
    }, "");

    try pair.pump();

    try testing.expect(reply.done);
    try reply.expectException("MethodNotFound");
}

test "pipelined call on a failed answer receives the exception" {
    const pair = try h.Pair.init(testing.allocator);
    defer pair.deinit();

    var provider = fixtures.Provider{};
    provider.init();
    try pair.server.setBootstrap(provider.capability());
    const bootstrap = try pair.bootstrap();

    // This call will fail on the callee.
    const failing = try pair.callText(.{
        .target = .{ .imported_cap = bootstrap.cap },
        .interface_id = h.echo_id,
        .method_id = 99, // Provider -> unimplemented "MethodNotFound"
    }, "");

    // Pipeline on its result before the Return arrives.
    const pipelined = try pair.callText(.{
        .target = .{ .promised_answer = .{
            .question_id = failing.question_id,
            .transforms = &.{},
        } },
        .interface_id = h.echo_id,
    }, "");

    try pair.pump();

    try failing.expectException("MethodNotFound");
    try pipelined.expectException("MethodNotFound");
}

test "pipelined call on a receiverHosted result is bounced to its owner" {
    const pair = try h.Pair.init(testing.allocator);
    defer pair.deinit();

    var provider = fixtures.Provider{};
    provider.init();
    try pair.server.setBootstrap(provider.capability());
    const bootstrap = try pair.bootstrap();

    // The client sends its own capability as a parameter. The server returns it
    // unchanged, encoded as `receiverHosted(client_export)`.
    var own_cap = SendOwnCapState{};
    const provider_call = try pair.callWithParams(.{
        .target = .{ .imported_cap = bootstrap.cap },
        .interface_id = h.echo_id,
        .method_id = 1,
    }, &own_cap, sendOwnCap);
    try testing.expect(pair.client.exports.contains(own_cap.export_id));

    // Pipeline a call on the not-yet-returned result. The server must bounce it
    // back to the client that owns the capability.
    const pipelined = try pair.callText(.{
        .target = .{ .promised_answer = .{
            .question_id = provider_call.question_id,
            .transforms = &.{},
        } },
        .interface_id = h.echo_id_2,
    }, "pipelined");

    try pair.pump();

    try testing.expect(provider_call.done);
    try provider_call.expectReceiverHosted(0, own_cap.export_id);
    try pipelined.expectText("pipelined");
}

test "bootstrap without a bootstrap capability returns an exception" {
    const pair = try h.Pair.init(testing.allocator);
    defer pair.deinit();

    // The server deliberately has no bootstrap capability.
    const bootstrap = try pair.startBootstrap();
    try pair.pump();

    try testing.expect(bootstrap.done);
    try bootstrap.expectException("bootstrap");
}

test "calling an unknown capability returns an exception" {
    const pair = try h.Pair.init(testing.allocator);
    defer pair.deinit();

    const reply = try pair.callText(.{
        .target = .{ .imported_cap = 0xDEAD_BEEF },
        .interface_id = h.echo_id,
    }, "");

    try pair.pump();

    try reply.expectException("unknown capability");
}

test "pipelined call on an unknown question returns an exception" {
    const pair = try h.Pair.init(testing.allocator);
    defer pair.deinit();

    // No question with this id was ever asked.
    const reply = try pair.callText(.{
        .target = .{ .promised_answer = .{
            .question_id = 0xDEAD,
            .transforms = &.{},
        } },
        .interface_id = h.echo_id,
    }, "");

    try pair.pump();

    try testing.expect(reply.done);
    try testing.expect(reply.exception != null);
}

test "an unknown message type is answered with unimplemented" {
    const pair = try h.Pair.init(testing.allocator);
    defer pair.deinit();

    var store = try capnp.SegmentStore.init(testing.allocator, 256);
    defer store.deinit();

    var message = try store.rootStruct(
        rpc.Message.Builder,
        rpc.Message.Reader,
        rpc.Message.builder_trait,
    );
    // An unrecognized union tag.
    message.builder.writeIntField(u16, 0, 0x7FFF);

    try pair.server.onMessage(store.asSegements());

    try pair.flushServer();
    const segments = (try pair.pipe.endpoint(.b).receive(testing.allocator)) orelse
        return error.ExpectedUnimplementedReply;
    defer {
        for (segments.items) |item| testing.allocator.free(item);
        testing.allocator.free(segments.items);
    }

    const reply = try segments.rootStruct(rpc.Message.Reader, rpc.Message.reader_trait);
    try testing.expectEqual(rpc.Message.Tag.unimplemented, reply.which());
}

test "a returned capability stays callable until released" {
    const pair = try h.Pair.init(testing.allocator);
    defer pair.deinit();

    var provider = fixtures.Provider{};
    provider.init();
    try pair.server.setBootstrap(provider.capability());
    const bootstrap = try pair.bootstrap();

    // Obtain a server-hosted capability (Provider method 2).
    const reply = try pair.callText(.{
        .target = .{ .imported_cap = bootstrap.cap },
        .interface_id = h.echo_id,
        .method_id = 2,
        .release_caps = false,
    }, "");
    try pair.pump();

    const cap = reply.cap(0);
    try testing.expectEqual(rpc.CapDescriptor.Tag.senderHosted, cap.tag);

    // The call is finished and the caller still holds the capability, so it
    // must remain callable.
    const before = try pair.callText(.{
        .target = .{ .imported_cap = cap.id },
        .interface_id = h.echo_id_2,
    }, "still alive");
    try pair.pump();
    try before.expectText("still alive");

    // Drop the caller's reference: the callee must release the export.
    try pair.releaseCapability(cap.id, 1);
    try pair.pump();

    // With the export gone, the next call fails.
    const after = try pair.callText(.{
        .target = .{ .imported_cap = cap.id },
        .interface_id = h.echo_id_2,
    }, "after release");
    try pair.pump();
    try after.expectException("unknown capability");
}

test "releasing an import sends Release and drops the export" {
    const pair = try h.Pair.init(testing.allocator);
    defer pair.deinit();

    var provider = fixtures.Provider{};
    provider.init();
    try pair.server.setBootstrap(provider.capability());
    const bootstrap = try pair.bootstrap();

    // Receive a server-hosted capability and keep it.
    const reply = try pair.callText(.{
        .target = .{ .imported_cap = bootstrap.cap },
        .interface_id = h.echo_id,
        .method_id = 2,
        .release_caps = false,
    }, "");
    try pair.pump();

    const cap = reply.cap(0);
    try testing.expectEqual(rpc.CapDescriptor.Tag.senderHosted, cap.tag);

    // Prove it is live before releasing.
    const before = try pair.callText(.{
        .target = .{ .imported_cap = cap.id },
        .interface_id = h.echo_id_2,
    }, "still alive");
    try pair.pump();
    try before.expectText("still alive");

    // Drop the caller's reference through the connection's import tracking.
    try pair.releaseImport(cap.id, 1);
    try pair.pump();

    // The export is gone, so the next call fails.
    const after = try pair.callText(.{
        .target = .{ .imported_cap = cap.id },
        .interface_id = h.echo_id_2,
    }, "after release");
    try pair.pump();
    try after.expectException("unknown capability");
}
