//! Test harness for `ConnectionV2`.
//!
//! The goal is to keep tests about RPC behavior rather than about transport,
//! bootstrap, and capnp plumbing. `Pair` owns two connected vats and an arena
//! for per-call results; `callText`/`call` return an `Outcome` that is safe to
//! inspect after the message frame has been released.
const std = @import("std");

const capnp = @import("capnp");
const rpc = @import("../generated/rpc.zig");
const connection = @import("../connection_v2.zig");
const transport = @import("../transports/transport.zig");

pub const ConnectionV2 = connection.ConnectionV2;
pub const CallContext = connection.CallContext;
pub const ConnectionContext = connection.ConnectionContext;
pub const LocalCapability = connection.LocalCapability;
pub const QuestionId = connection.QuestionId;
pub const Pipe = transport.testing.Pipe;

pub const echo_id: u64 = 0x4b7e2d9a1c6f8035;
pub const echo_id_2: u64 = echo_id - 1;

/// Two vats connected by an in-memory pipe. `server` is endpoint `.a` and
/// `client` is endpoint `.b`.
pub const Pair = struct {
    gpa: std.mem.Allocator,
    arena_state: std.heap.ArenaAllocator,
    pipe: *Pipe,
    server: ConnectionV2,
    client: ConnectionV2,
    bootstrap_state: Bootstrap = .{},

    pub fn init(gpa: std.mem.Allocator) !*Pair {
        return initOptions(gpa, .{});
    }

    pub fn initOptions(gpa: std.mem.Allocator, options: Pipe.Options) !*Pair {
        const self = try gpa.create(Pair);
        errdefer gpa.destroy(self);

        const pipe = try Pipe.init(gpa, options);
        errdefer pipe.deinit();

        self.* = .{
            .gpa = gpa,
            .arena_state = std.heap.ArenaAllocator.init(gpa),
            .pipe = pipe,
            .server = ConnectionV2.init(gpa, pipe.endpoint(.a), "server"),
            .client = ConnectionV2.init(gpa, pipe.endpoint(.b), "client"),
        };
        return self;
    }

    pub fn deinit(self: *Pair) void {
        self.client.destroy();
        self.server.destroy();
        self.pipe.deinit();
        self.arena_state.deinit();
        self.gpa.destroy(self);
    }

    pub fn arena(self: *Pair) std.mem.Allocator {
        return self.arena_state.allocator();
    }

    // ------------------------------------------------------------------
    // Message movement
    // ------------------------------------------------------------------

    pub fn flushServer(self: *Pair) !void {
        try self.pipe.endpoint(.a).flush();
    }

    pub fn flushClient(self: *Pair) !void {
        try self.pipe.endpoint(.b).flush();
    }

    /// Flush the client's outbox and deliver every complete frame to the server.
    pub fn deliverToServer(self: *Pair) !usize {
        try self.flushClient();
        return self.receiveAll(.a, &self.server);
    }

    /// Flush the server's outbox and deliver every complete frame to the client.
    pub fn deliverToClient(self: *Pair) !usize {
        try self.flushServer();
        return self.receiveAll(.b, &self.client);
    }

    fn receiveAll(self: *Pair, endpoint: Pipe.Endpoint, conn: *ConnectionV2) !usize {
        var count: usize = 0;
        while (try self.pipe.endpoint(endpoint).receive(self.gpa)) |segments| {
            conn.onMessage(segments) catch |err| std.debug.panic("onMessage failed: {}", .{err});
            for (segments.items) |item| self.gpa.free(item);
            self.gpa.free(segments.items);
            count += 1;
        }
        return count;
    }

    /// Drop one reference to an imported capability. This must originate from
    /// the connection's import bookkeeping, not from a hand-built message.
    pub fn releaseImport(self: *Pair, id: u32, count: u32) !void {
        if (@hasDecl(ConnectionV2, "releaseImport")) {
            self.client.releaseImport(id, count);
        } else {
            return error.MissingReleaseImportApi;
        }
    }

    /// Send a `Release` from the client for `id`. This is what the caller does
    /// when it drops one reference to an imported capability.
    pub fn releaseCapability(self: *Pair, id: u32, count: u32) !void {
        var store = try capnp.SegmentStore.init(self.gpa, 128);
        defer store.deinit();

        var root = try store.rootStruct(
            rpc.Message.Builder,
            rpc.Message.Reader,
            rpc.Message.builder_trait,
        );
        var release = try root.release();
        release.id(id);
        release.referenceCount(count);

        try self.pipe.endpoint(.b).send(store.asSegements());
    }

    /// Move messages in both directions until neither side makes progress.
    pub fn pump(self: *Pair) !void {
        var rounds: usize = 0;
        while (rounds < 64) : (rounds += 1) {
            try self.flushServer();
            try self.flushClient();

            var progressed = false;
            if (try self.receiveAll(.a, &self.server) != 0) progressed = true;
            if (try self.receiveAll(.b, &self.client) != 0) progressed = true;

            if (!progressed) return;
        }

        return error.PumpDidNotSettle;
    }

    // ------------------------------------------------------------------
    // Bootstrap
    // ------------------------------------------------------------------

    /// Send a `Bootstrap` and return immediately. The capability id is filled
    /// in after a later `pump`.
    pub fn startBootstrap(self: *Pair) !*Bootstrap {
        self.bootstrap_state = .{ .allocator = self.arena() };
        const id = try self.client.bootstrap(&self.bootstrap_state, onBootstrapReturn);
        self.bootstrap_state.question_id = id;
        return &self.bootstrap_state;
    }

    /// Send a `Bootstrap`, pump until it returns, and return the result.
    pub fn bootstrap(self: *Pair) !*Bootstrap {
        const state = try self.startBootstrap();
        try self.pump();
        if (!state.done) return error.BootstrapDidNotComplete;
        return state;
    }

    // ------------------------------------------------------------------
    // Calls
    // ------------------------------------------------------------------

    pub fn call(self: *Pair, spec: CallSpec) !*Outcome {
        return self.callWithParams(spec, null, emptyParams);
    }

    pub fn callText(self: *Pair, spec: CallSpec, text: []const u8) !*Outcome {
        const params = try self.arena().create(TextParams);
        params.* = .{ .text = text };
        return self.callWithParams(spec, params, TextParams.fill);
    }

    pub fn callWithParams(
        self: *Pair,
        spec: CallSpec,
        context: ?*anyopaque,
        fill: *const fn (?*anyopaque, ConnectionContext, *rpc.Payload.Builder) void,
    ) !*Outcome {
        const outcome = try self.arena().create(Outcome);
        outcome.* = .{ .allocator = self.arena(), .question_id = 0, .release_caps = spec.release_caps };

        const calld = connection.CallD{
            .interface_id = spec.interface_id,
            .method_id = spec.method_id,
            .send_results_to = spec.send_results_to,
            .target = spec.target,
            .fill_params = .{ .context = context, .cb = fill },
        };

        const question = try self.client.makeCall(calld, outcome, onOutcomeReturn);
        outcome.question_id = question.id;
        return outcome;
    }
};

pub const CallSpec = struct {
    target: connection.CallD.MessageTargetD,
    interface_id: u64,
    method_id: u16 = 0,
    send_results_to: rpc.Call.sendResultsTo.Tag = .caller,
    release_caps: bool = true,
};

pub const Bootstrap = struct {
    allocator: std.mem.Allocator = undefined,
    question_id: QuestionId = 0,
    done: bool = false,
    cap: u32 = 0,
    exception: ?[]const u8 = null,

    pub fn expectException(self: *const Bootstrap, reason_contains: []const u8) !void {
        const reason = self.exception orelse return failExpectation(
            "bootstrap question {d}: expected an exception, but the call completed with cap {d}",
            .{ self.question_id, self.cap },
        );
        if (std.mem.indexOf(u8, reason, reason_contains) == null) {
            return failExpectation(
                "bootstrap question {d}: expected exception containing \"{s}\", got \"{s}\"",
                .{ self.question_id, reason_contains, reason },
            );
        }
    }
};

/// Print a hint and return a single failure error. `std.debug.print` output is
/// captured by the test runner and replayed when the test fails.
fn failExpectation(comptime format: []const u8, args: anytype) error{ExpectationFailed} {
    std.debug.print(format ++ "\n", args);
    return error.ExpectationFailed;
}

fn onBootstrapReturn(context: ?*anyopaque, returns: *const rpc.Return.Reader, _: *bool) void {
    const state: *Bootstrap = @ptrCast(@alignCast(context.?));
    defer state.done = true;

    switch (returns.which()) {
        .results => {
            const payload = (returns.results() catch @panic("bootstrap answer has no payload")) orelse
                @panic("bootstrap answer has no payload");
            const cap_table = payload.capTable() catch @panic("bootstrap answer has no cap table");
            const descriptor = cap_table.get(0);
            state.cap = descriptor.receiverHosted() orelse
                @panic("bootstrap capability is not receiverHosted");
        },
        .exception => {
            const exception = (returns.exception() catch return) orelse return;
            const reason = exception.reason() catch return;
            state.exception = state.allocator.dupe(u8, reason) catch @panic("OOM");
        },
        else => {},
    }
}

pub const CapDesc = struct {
    tag: rpc.CapDescriptor.Tag,
    id: u32 = 0,
};

/// A completed (or in-flight) call. `text` and `caps` are owned by the pair's
/// arena, so they stay valid until `Pair.deinit`.
pub const Outcome = struct {
    allocator: std.mem.Allocator,
    question_id: QuestionId,
    release_caps: bool,

    done: bool = false,
    exception: ?[]const u8 = null,
    text: ?[]const u8 = null,
    caps: []CapDesc = &.{},

    pub fn cap(self: *const Outcome, index: usize) CapDesc {
        return self.caps[index];
    }

    pub fn expectText(self: *const Outcome, expected_text: []const u8) !void {
        const text = self.text orelse return self.expected(.text);
        if (!std.mem.eql(u8, text, expected_text)) {
            return failExpectation(
                "question {d}: expected text \"{s}\", got \"{s}\"",
                .{ self.question_id, expected_text, text },
            );
        }
    }

    pub fn expectException(self: *const Outcome, reason_contains: []const u8) !void {
        const reason = self.exception orelse return self.expected(.exception);
        if (std.mem.indexOf(u8, reason, reason_contains) == null) {
            return failExpectation(
                "question {d}: expected exception containing \"{s}\", got \"{s}\"",
                .{ self.question_id, reason_contains, reason },
            );
        }
    }

    pub fn expectCap(self: *const Outcome, index: usize, tag: rpc.CapDescriptor.Tag, id: u32) !void {
        if (index >= self.caps.len) {
            return failExpectation(
                "question {d}: expected cap {s}({d}) at index {d}, but the result has {d} descriptor(s)",
                .{ self.question_id, @tagName(tag), id, index, self.caps.len },
            );
        }

        const descriptor = self.cap(index);
        if (descriptor.tag != tag or descriptor.id != id) {
            return failExpectation(
                "question {d}: expected cap {s}({d}) at index {d}, got {s}({d})",
                .{
                    self.question_id,
                    @tagName(tag),
                    id,
                    index,
                    @tagName(descriptor.tag),
                    descriptor.id,
                },
            );
        }
    }

    pub fn expectSenderHosted(self: *const Outcome, index: usize, id: u32) !void {
        try self.expectCap(index, .senderHosted, id);
    }

    pub fn expectReceiverHosted(self: *const Outcome, index: usize, id: u32) !void {
        try self.expectCap(index, .receiverHosted, id);
    }

    /// Build a hint for "the value we expected isn't here".
    fn expected(self: *const Outcome, what: Expectation) error{ExpectationFailed} {
        if (!self.done) {
            return failExpectation(
                "question {d}: expected {s}, but the call has not completed",
                .{ self.question_id, @tagName(what) },
            );
        }
        if (self.exception) |reason| {
            return failExpectation(
                "question {d}: expected {s}, but the call failed with \"{s}\"",
                .{ self.question_id, @tagName(what), reason },
            );
        }
        if (self.text) |text| {
            return failExpectation(
                "question {d}: expected {s}, but the result was text \"{s}\"",
                .{ self.question_id, @tagName(what), text },
            );
        }
        if (self.caps.len != 0) {
            return failExpectation(
                "question {d}: expected {s}, but the result had {d} capability descriptor(s)",
                .{ self.question_id, @tagName(what), self.caps.len },
            );
        }
        return failExpectation(
            "question {d}: expected {s}, but the result was empty",
            .{ self.question_id, @tagName(what) },
        );
    }
};

const Expectation = enum { text, exception };

fn onOutcomeReturn(context: ?*anyopaque, returns: *const rpc.Return.Reader, release_caps: *bool) void {
    const outcome: *Outcome = @ptrCast(@alignCast(context.?));
    defer outcome.done = true;
    release_caps.* = outcome.release_caps;

    switch (returns.which()) {
        .exception => {
            const exception = (returns.exception() catch return) orelse return;
            const reason = exception.reason() catch return;
            outcome.exception = outcome.allocator.dupe(u8, reason) catch @panic("OOM");
        },
        .results => {
            const payload = (returns.results() catch @panic("call answer has no payload")) orelse return;
            const content = payload.content() catch return;

            if (content.asText() catch null) |text| {
                outcome.text = outcome.allocator.dupe(u8, text) catch @panic("OOM");
            }

            const cap_table = payload.capTable() catch return;
            if (cap_table.length == 0) return;

            outcome.caps = outcome.allocator.alloc(CapDesc, cap_table.length) catch @panic("OOM");
            for (0..cap_table.length) |i| {
                const descriptor = cap_table.get(@intCast(i));
                outcome.caps[i] = .{
                    .tag = descriptor.which(),
                    .id = descriptorId(descriptor),
                };
            }
        },
        else => {},
    }
}

fn descriptorId(descriptor: rpc.CapDescriptor.Reader) u32 {
    return switch (descriptor.which()) {
        .senderHosted => descriptor.senderHosted().?,
        .senderPromise => descriptor.senderPromise().?,
        .receiverHosted => descriptor.receiverHosted().?,
        else => 0,
    };
}

const TextParams = struct {
    text: []const u8,

    fn fill(context: ?*anyopaque, _: ConnectionContext, payload: *rpc.Payload.Builder) void {
        const self: *TextParams = @ptrCast(@alignCast(context.?));
        (payload.content() catch unreachable).text(self.text) catch unreachable;
    }
};

fn emptyParams(_: ?*anyopaque, _: ConnectionContext, _: *rpc.Payload.Builder) void {}

// ----------------------------------------------------------------------
// Dispatch helpers
// ----------------------------------------------------------------------

pub const Dispatch = *const fn (context: ?*anyopaque, method_id: u16, call: *Call) void;

/// A test capability: an interface id, a dispatch function, and an optional
/// user context. Keep the `Interface` alive for as long as the connection may
/// call it.
pub const Interface = struct {
    id: u64,
    dispatch: Dispatch,
    context: ?*anyopaque = null,

    pub fn capability(self: *const Interface) LocalCapability {
        return .{
            .context = @constCast(self),
            .interface_id = self.id,
            .dispatch = trampoline,
        };
    }

    fn trampoline(context: ?*anyopaque, method_id: u16, call_context: *CallContext) void {
        const self: *const Interface = @ptrCast(@alignCast(context.?));
        var call = Call{ .ctx = call_context, .context = self.context };
        self.dispatch(self.context, method_id, &call);
    }
};

pub const Call = struct {
    ctx: *CallContext,
    context: ?*anyopaque = null,

    pub fn text(self: *Call) ![]const u8 {
        return (try self.ctx.params.content()).asText();
    }

    pub fn replyText(self: *Call, value: []const u8) !void {
        var results = try self.ctx.results.results();
        try (try results.content()).text(value);
    }

    /// Return a fresh local capability as the result content.
    pub fn replyCap(self: *Call, cap: LocalCapability) !u32 {
        const export_id = try self.ctx.context.getLocalCap(cap);
        var results = try self.ctx.results.results();
        (try results.content()).capability(0);
        var cap_table = try results.capTable();
        try cap_table.init(1);
        cap_table.set(0).senderHosted(export_id);
        return export_id;
    }

    /// Return text plus an unrelated capability in the result cap table.
    pub fn replyTextWithCap(self: *Call, value: []const u8, cap: LocalCapability) !u32 {
        const export_id = try self.ctx.context.getLocalCap(cap);
        var results = try self.ctx.results.results();
        try (try results.content()).text(value);
        var cap_table = try results.capTable();
        try cap_table.init(1);
        cap_table.set(0).senderHosted(export_id);
        return export_id;
    }

    /// Return a capability the caller hosts, encoded as `receiverHosted`.
    pub fn replyReceiverHosted(self: *Call, export_id: u32) !void {
        var results = try self.ctx.results.results();
        (try results.content()).capability(0);
        var cap_table = try results.capTable();
        try cap_table.init(1);
        cap_table.set(0).receiverHosted(export_id);
    }

    pub fn paramCap(self: *Call, index: u32) !CapDesc {
        const cap_table = try self.ctx.params.capTable();
        const descriptor = cap_table.get(index);
        return .{ .tag = descriptor.which(), .id = descriptorId(descriptor) };
    }

    /// Terminal: report an exception and return immediately.
    pub fn fail(self: *Call, kind: rpc.Exception.Type, reason: [:0]const u8) void {
        self.ctx.fail(kind, reason);
    }

    pub fn failFromError(self: *Call, err: anyerror) void {
        self.ctx.failFromError(err);
    }
};

fn echoDispatch(_: ?*anyopaque, method_id: u16, call: *Call) void {
    if (method_id != 0) return call.fail(.unimplemented, "MethodNotFound");

    const text = call.text() catch |err| return call.failFromError(err);
    call.replyText(text) catch |err| call.failFromError(err);
}

/// The standard echo capability: method 0 returns its text parameter unchanged.
pub const echo = Interface{ .id = echo_id, .dispatch = echoDispatch };

/// A second echo capability with a distinct interface id, so `getLocalCap`
/// allocates a separate export instead of reusing `echo`.
pub const echo2 = Interface{ .id = echo_id_2, .dispatch = echoDispatch };
