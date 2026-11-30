//! `ConnectionV2` tests. Setup, pumping, bootstrap, and result decoding live in
//! `harness.zig`; these tests focus on the RPC behavior under test.

const std = @import("std");

const rpc = @import("../generated/rpc.zig");
const connection = @import("../connection_v2.zig");
const h = @import("harness.zig");

const testing = std.testing;

const echo_request = "ping";

const ReturnCapState = struct {
    result_export: u32 = 0,
};

/// Echoes the text parameter and advertises a fresh capability in the result
/// cap table. `Finish(releaseResultCaps)` must release that capability.
fn returnCapabilityDispatch(context: ?*anyopaque, method_id: u16, call: *h.Call) !void {
    if (method_id != 0) return error.MethodNotFound;

    const state: *ReturnCapState = @ptrCast(@alignCast(context.?));
    state.result_export = try call.replyTextWithCap(try call.text(), h.echo2.capability());
}

/// Returns the caller's capability unchanged. The callee knows it only as an
/// import, so the result is encoded as `receiverHosted`.
fn returnCallerCapDispatch(_: ?*anyopaque, method_id: u16, call: *h.Call) !void {
    if (method_id != 0) return error.MethodNotFound;

    const caller = try call.paramCap(0);
    if (caller.tag != .senderHosted) return error.ExpectedSenderHosted;
    try call.replyReceiverHosted(caller.id);
}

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

    var cap_state = ReturnCapState{};
    var provider = h.Interface{
        .id = h.echo_id,
        .dispatch = returnCapabilityDispatch,
        .context = &cap_state,
    };
    try pair.server.setBootstrap(provider.capability());
    const target = pair.server.bootstrap_cap_id;

    const bootstrap = try pair.startBootstrap();
    const reply = try pair.callText(.{
        .target = .{ .promised_answer = .{
            .question_id = bootstrap.question_id,
            .transforms = &.{},
        } },
        .interface_id = h.echo_id,
    }, "release me");

    // 1. Deliver the Call. Producing the answer exports the result capability
    //    and writes it into the Return's cap table.
    _ = try pair.deliverToServer();
    const result_export = cap_state.result_export;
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

test "pipelined call on a receiverHosted result is bounced to its owner" {
    const pair = try h.Pair.init(testing.allocator);
    defer pair.deinit();

    var provider = h.Interface{
        .id = h.echo_id,
        .dispatch = returnCallerCapDispatch,
    };
    try pair.server.setBootstrap(provider.capability());
    const bootstrap = try pair.bootstrap();

    // The client sends its own capability as a parameter. The server returns it
    // unchanged, encoded as `receiverHosted(client_export)`.
    var own_cap = SendOwnCapState{};
    const provider_call = try pair.callWithParams(.{
        .target = .{ .imported_cap = bootstrap.cap },
        .interface_id = h.echo_id,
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
    const cap = provider_call.cap(0);
    try testing.expectEqual(rpc.CapDescriptor.Tag.receiverHosted, cap.tag);
    try testing.expectEqual(own_cap.export_id, cap.id);
    try pipelined.expectText("pipelined");
}
