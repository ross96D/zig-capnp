//! Level 0 smoke test for `ConnectionV2`: request the bootstrap capability,
//! wait for the answer, then call the bootstrap interface (an echo).

const std = @import("std");

const capnp = @import("capnp");
const rpc = @import("../generated/rpc.zig");

const connection = @import("../connection_v2.zig");
const transports = @import("../transports/mod.zig");
const transport = @import("../transports/transport.zig");

const ConnectionV2 = connection.ConnectionV2;
const CallContext = connection.CallContext;
const LocalCapability = connection.LocalCapability;
const Pipe = transport.testing.Pipe;
const testing = std.testing;

const echo_interface_id: u64 = 0x4b7e2d9a1c6f8035;
const echo_interface_id_2: u64 = 0x4b7e2d9a1c6f8035 - 1;
const echo_request = "ping";

/// The bootstrap interface. Method 0 echoes its text parameter back.
fn echoDispatch(_: ?*anyopaque, method_id: u16, call: *CallContext) !void {
    if (method_id != 0) return error.MethodNotFound;

    const request = try (try call.params.content()).asText();
    var results = try call.results.results();
    try (try results.content()).text(request);
}

const BootstrapState = struct {
    done: bool = false,
    capability: u32 = 0xDEAD_BEEF,
};

fn onBootstrapReturn(context: ?*anyopaque, returns: *const rpc.Return.Reader) void {
    const state: *BootstrapState = @ptrCast(@alignCast(context.?));

    const payload = (returns.results() catch @panic("bootstrap answer has no payload")) orelse
        @panic("bootstrap answer has no payload");
    const cap_table = payload.capTable() catch @panic("bootstrap answer has no cap table");
    const descriptor = cap_table.get(0);

    std.log.scoped(.onBootstrapReturn).info("call bootstrap state with {} {?}", .{ descriptor.which(), descriptor.senderHosted() });

    state.capability = descriptor.senderHosted() orelse
        @panic("bootstrap capability is not senderHosted");
    state.done = true;
}

const CallState = struct {
    done: bool = false,
    response: [32]u8 = undefined,
    response_len: usize = 0,

    fn text(self: *const CallState) []const u8 {
        return self.response[0..self.response_len];
    }
};

fn onCallReturn(context: ?*anyopaque, returns: *const rpc.Return.Reader) void {
    const state: *CallState = @ptrCast(@alignCast(context.?));

    const payload = (returns.results() catch @panic("call answer has no payload")) orelse
        @panic("call answer has no payload");
    const text = (payload.content() catch @panic("call answer has no content"))
        .asText() catch @panic("call answer is not text");

    // The connection owns the frame that backs `text`, so copy it out before
    // returning from the callback.
    state.response_len = @min(text.len, state.response.len);
    @memcpy(state.response[0..state.response_len], text[0..state.response_len]);
    state.done = true;
}

const ReturnCapState = struct {
    result_export: u32 = 0,
};

/// Same as `echoDispatch`, but also exports a fresh capability and advertises
/// it in the result cap table. `context` points at a `ReturnCapState`.
fn returnCapabilityDispatch(context: ?*anyopaque, method_id: u16, call: *CallContext) !void {
    if (method_id != 0) return error.MethodNotFound;

    const state: *ReturnCapState = @ptrCast(@alignCast(context.?));
    const request = try (try call.params.content()).asText();

    state.result_export = try call.context.getLocalCap(.{
        .context = null,
        .interface_id = echo_interface_id_2,
        .dispatch = echoDispatch,
    });

    var results = try call.results.results();
    try (try results.content()).text(request);

    var cap_table = try results.capTable();
    try cap_table.init(1);
    cap_table.set(0).senderHosted(state.result_export);
}

/// Flush `sender`'s outbox and deliver every complete frame to `conn`.
fn transfer(
    sender: transport.Transport,
    receiver: transport.Transport,
    conn: *ConnectionV2,
    allocator: std.mem.Allocator,
) !void {
    try sender.flush();

    while (try receiver.receive(allocator)) |segments| {
        conn.onMessage(segments) catch |err| std.debug.panic("unexpected {}", .{err});
        for (segments.items) |item| allocator.free(item);
        allocator.free(segments.items);
    }
}

fn pump(pipe: *Pipe, client: *ConnectionV2, server: *ConnectionV2) !void {
    const server_transport = pipe.endpoint(.a);
    const client_transport = pipe.endpoint(.b);

    var rounds: usize = 0;
    while (rounds < 32) : (rounds += 1) {
        var progressed = false;

        try server_transport.flush();
        try client_transport.flush();

        while (try server_transport.receive(testing.allocator)) |segments| {
            server.onMessage(segments) catch |err| std.debug.panic("unexpected {}", .{err});
            {
                for (segments.items) |item| {
                    testing.allocator.free(item);
                }
                testing.allocator.free(segments.items);
            }
            progressed = true;
        }

        while (try client_transport.receive(testing.allocator)) |segments| {
            client.onMessage(segments) catch |err| std.debug.panic("unexpected {}", .{err});
            {
                for (segments.items) |item| {
                    testing.allocator.free(item);
                }
                testing.allocator.free(segments.items);
            }
            progressed = true;
        }

        if (!progressed) return;
    }

    return error.PumpDidNotSettle;
}

test "bootstrap then call the echo bootstrap interface" {
    const pipe = try Pipe.init(testing.allocator, .{});
    defer pipe.deinit();

    var server = ConnectionV2.init(testing.allocator, pipe.endpoint(.a), "server");
    defer server.destroy();

    var client = ConnectionV2.init(testing.allocator, pipe.endpoint(.b), "client");
    defer client.destroy();

    try server.setBootstrap(LocalCapability{
        .context = null,
        .interface_id = echo_interface_id,
        .dispatch = echoDispatch,
    });

    // 1. Ask for the bootstrap capability and wait for the answer.
    var bootstrap_state = BootstrapState{};
    _ = try client.bootstrap(&bootstrap_state, onBootstrapReturn);

    try pump(pipe, &client, &server);
    try testing.expect(bootstrap_state.done);

    const call = connection.CallD{
        .interface_id = echo_interface_id,
        .method_id = 0,
        .send_results_to = .caller,
        .target = .{ .imported_cap = bootstrap_state.capability },
        .fill_params = .{
            .context = null,
            .cb = struct {
                fn cb(_: ?*anyopaque, _: connection.ConnectionContext, payload: *rpc.Payload.Builder) void {
                    const content = payload.content() catch unreachable;
                    content.text(echo_request) catch unreachable;
                }
            }.cb,
        },
    };

    var call_state = CallState{};
    _ = try client.makeCall(call, &call_state, onCallReturn);

    // 3. Pump until the echo answer comes back.
    try pump(pipe, &client, &server);
    try testing.expect(call_state.done);
    try testing.expectEqualStrings(echo_request, call_state.text());
}

test "call on a bootstrap promise" {
    const pipe = try Pipe.init(testing.allocator, .{});
    defer pipe.deinit();

    var server = ConnectionV2.init(testing.allocator, pipe.endpoint(.a), "server");
    defer server.destroy();

    var client = ConnectionV2.init(testing.allocator, pipe.endpoint(.b), "client");
    defer client.destroy();

    try server.setBootstrap(LocalCapability{
        .context = null,
        .interface_id = echo_interface_id,
        .dispatch = echoDispatch,
    });

    var bootstrap_state = BootstrapState{};
    const provider_id = try client.bootstrap(&bootstrap_state, onBootstrapReturn);

    const call = connection.CallD{
        .interface_id = echo_interface_id,
        .method_id = 0,
        .send_results_to = .caller,
        .target = .{ .promised_answer = .{
            .question_id = provider_id,
            .transforms = &.{},
        } },
        .fill_params = .{
            .context = null,
            .cb = struct {
                fn cb(_: ?*anyopaque, _: connection.ConnectionContext, payload: *rpc.Payload.Builder) void {
                    const content = payload.content() catch unreachable;
                    content.text(echo_request) catch unreachable;
                }
            }.cb,
        },
    };

    var call_state = CallState{};
    _ = try client.makeCall(call, &call_state, onCallReturn);

    // 3. Pump until the echo answer comes back.
    try pump(pipe, &client, &server);
    try testing.expect(bootstrap_state.done);
    try testing.expect(call_state.done);
    try testing.expectEqualStrings(echo_request, call_state.text());
}

test "finish with releaseResultCaps releases result exports" {
    const pipe = try Pipe.init(testing.allocator, .{});
    defer pipe.deinit();

    var server = ConnectionV2.init(testing.allocator, pipe.endpoint(.a), "server");
    defer server.destroy();

    var client = ConnectionV2.init(testing.allocator, pipe.endpoint(.b), "client");
    defer client.destroy();

    const server_transport = pipe.endpoint(.a);
    const client_transport = pipe.endpoint(.b);

    // The called capability. Its dispatch exports a second capability and
    // names it in the answer's result cap table; that second export is the
    // one `Finish(releaseResultCaps = true)` must release.
    var cap_state = ReturnCapState{};
    try server.setBootstrap(.{
        .context = &cap_state,
        .interface_id = echo_interface_id,
        .dispatch = returnCapabilityDispatch,
    });
    const target = server.bootstrap_cap_id;

    var bootstrap_state = BootstrapState{};
    const question_id = try client.bootstrap(&bootstrap_state, onBootstrapReturn);

    const call = connection.CallD{
        .interface_id = echo_interface_id,
        .method_id = 0,
        .send_results_to = .caller,
        .target = .{
            .promised_answer = .{
                .question_id = question_id,
                .transforms = &.{},
            },
        },
        .fill_params = .{
            .context = null,
            .cb = struct {
                fn cb(_: ?*anyopaque, _: connection.ConnectionContext, payload: *rpc.Payload.Builder) void {
                    const content = payload.content() catch unreachable;
                    content.text("release me") catch unreachable;
                }
            }.cb,
        },
    };

    var call_state = CallState{};
    _ = try client.makeCall(call, &call_state, onCallReturn);

    // 1. Deliver the Call. Producing the answer exports the result capability
    //    and writes it into the Return's cap table.
    try transfer(client_transport, server_transport, &server, testing.allocator);
    const result_export = cap_state.result_export;
    try testing.expect(result_export != 0);
    try testing.expect(server.exports.contains(result_export));

    // 2. Deliver the Return. `onCallReturn` does not take the capability, so
    //    the client queues Finish(releaseResultCaps = true) after it.
    try transfer(server_transport, client_transport, &client, testing.allocator);
    try testing.expect(call_state.done);
    try testing.expect(server.exports.contains(result_export));

    // 3. Deliver the Finish. The caller released the result capability
    //    implicitly, so the callee must drop the export's wire reference.
    //    Nothing else references it, so it is destroyed.
    try transfer(client_transport, server_transport, &server, testing.allocator);
    try testing.expectEqualStrings("release me", call_state.text());
    try testing.expect(!server.exports.contains(result_export));

    // The called capability is a separate export and must survive.
    try testing.expect(server.exports.contains(target));
}

const DoneState = struct {
    done: bool = false,
};

fn onDoneReturn(context: ?*anyopaque, _: *const rpc.Return.Reader) void {
    const state: *DoneState = @ptrCast(@alignCast(context.?));
    state.done = true;
}

/// Returns the caller's capability unchanged. The callee only knows that
/// capability as an import, so the Return's cap table encodes it as
/// `receiverHosted`.
fn returnCallerCapDispatch(_: ?*anyopaque, method_id: u16, call: *CallContext) !void {
    if (method_id != 0) return error.MethodNotFound;

    const params_cap_table = try call.params.capTable();
    if (params_cap_table.length != 1) return error.MissingCapability;
    const caller_export = params_cap_table.get(0).senderHosted() orelse
        return error.ExpectedSenderHosted;

    var results = try call.results.results();
    (try results.content()).capability(0);

    var cap_table = try results.capTable();
    try cap_table.init(1);
    cap_table.set(0).receiverHosted(caller_export);
}

const SendOwnCapState = struct {
    export_id: u32 = 0,
};

/// Exports a local capability and writes it to the outgoing params cap table.
fn sendOwnCap(context: ?*anyopaque, conn: connection.ConnectionContext, payload: *rpc.Payload.Builder) void {
    const state: *SendOwnCapState = @ptrCast(@alignCast(context.?));
    state.export_id = conn.getLocalCap(.{
        .context = null,
        .interface_id = echo_interface_id_2,
        .dispatch = echoDispatch,
    }) catch unreachable;

    (payload.content() catch unreachable).capability(0);

    var cap_table = payload.capTable() catch unreachable;
    cap_table.init(1) catch unreachable;
    cap_table.set(0).senderHosted(state.export_id);
}

test "pipelined call on a receiverHosted result is bounced to its owner" {
    const pipe = try Pipe.init(testing.allocator, .{});
    defer pipe.deinit();

    var server = ConnectionV2.init(testing.allocator, pipe.endpoint(.a), "server");
    defer server.destroy();

    var client = ConnectionV2.init(testing.allocator, pipe.endpoint(.b), "client");
    defer client.destroy();

    try server.setBootstrap(.{
        .context = null,
        .interface_id = echo_interface_id,
        .dispatch = returnCallerCapDispatch,
    });

    // The client learns the server's bootstrap capability.
    var bootstrap_state = BootstrapState{};
    _ = try client.bootstrap(&bootstrap_state, onBootstrapReturn);
    try pump(pipe, &client, &server);
    try testing.expect(bootstrap_state.done);

    // The client sends its own capability as a parameter and the server returns
    // it unchanged. The server only knows that capability as an import, so the
    // Return encodes it as `receiverHosted(client_export)`. Building that
    // Return goes through `refExportFromPayload(..., is_question = false)`.
    var own_cap = SendOwnCapState{};
    var provider_result = DoneState{};
    const provider_call = connection.CallD{
        .interface_id = echo_interface_id,
        .method_id = 0,
        .send_results_to = .caller,
        .target = .{ .imported_cap = bootstrap_state.capability },
        .fill_params = .{ .context = &own_cap, .cb = sendOwnCap },
    };
    const provider_question = try client.makeCall(provider_call, &provider_result, onDoneReturn);
    try testing.expect(client.exports.contains(own_cap.export_id));

    // Pipeline a call on the not-yet-returned result. When the server receives
    // it, `dispatchCapDescriptor` sees the `receiverHosted` descriptor and must
    // bounce the call back to the client that owns the capability.
    var pipelined_result = CallState{};
    const pipelined_call = connection.CallD{
        .interface_id = echo_interface_id_2,
        .method_id = 0,
        .send_results_to = .caller,
        .target = .{ .promised_answer = .{
            .question_id = provider_question.id,
            .transforms = &.{},
        } },
        .fill_params = .{
            .context = null,
            .cb = struct {
                fn cb(_: ?*anyopaque, _: connection.ConnectionContext, payload: *rpc.Payload.Builder) void {
                    (payload.content() catch unreachable).text("pipelined") catch unreachable;
                }
            }.cb,
        },
    };
    _ = try client.makeCall(pipelined_call, &pipelined_result, onCallReturn);

    try pump(pipe, &client, &server);

    try testing.expect(provider_result.done);
    try testing.expect(pipelined_result.done);
    try testing.expectEqualStrings("pipelined", pipelined_result.text());
}
