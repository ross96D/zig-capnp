const std = @import("std");

// const capnp = @import("../capnp.zig"); // TODO use capnp library instead
const capnp = @import("capnp");
const rpc = @import("generated/rpc.zig");
const twoparty = @import("generated/rpc_twoparty.zig");
const wire = @import("wire.zig");

const Transport = @import("transports/mod.zig").Transport;
const MessageParts = @import("wire.zig").MessageParts;
const SlotMap = @import("slot_map.zig").SlotMap;
pub const Utils = @import("utils.zig");

pub const Side = twoparty.Side;

/// **(level 0)**
///
/// Identifies a question in the sender's question table (which corresponds to the receiver's answer
/// table).  The questioner (caller) chooses an ID when making a call.  The ID remains valid in
/// caller -> callee messages until a Finish message is sent, and remains valid in callee -> caller
/// messages until a Return message is sent.
pub const QuestionId = u32;

/// **(level 0)**
///
/// Identifies an answer in the sender's answer table (which corresponds to the receiver's question
/// table).
///
/// AnswerId is physically equivalent to QuestionId, since the question and answer tables correspond,
/// but we define a separate type for documentation purposes:  we always use the type representing
/// the sender's point of view.
pub const AnswerId = u32;

/// **(level 1)**
///
/// Identifies an exported capability or promise in the sender's export table (which corresponds
/// to the receiver's import table).  The exporter chooses an ID before sending a capability over the
/// wire.  If the capability is already in the table, the exporter should reuse the same ID.  If the
/// ID is a promise (as opposed to a settled capability), this must be indicated at the time the ID
/// is introduced (e.g. by using `senderPromise` instead of `senderHosted` in `CapDescriptor`); in
/// this case, the importer shall expect a later `Resolve` message that replaces the promise.
///
/// ExportId/ImportIds are subject to reference counting.  Whenever an `ExportId` is sent over the
/// wire (from the exporter to the importer), the export's reference count is incremented (unless
/// otherwise specified).  The reference count is later decremented by a `Release` message.  Since
/// the `Release` message can specify an arbitrary number by which to reduce the reference count, the
/// importer should usually batch reference decrements and only send a `Release` when it believes the
/// reference count has hit zero.  Of course, it is possible that a new reference to the export is
/// in-flight at the time that the `Release` message is sent, so it is necessary for the exporter to
/// keep track of the reference count on its end as well to avoid race conditions.
///
/// When a connection is lost, all exports are implicitly released.  It is not possible to restore
/// a connection state after disconnect (although a transport layer could implement a concept of
/// persistent connections if it is transparent to the RPC layer).
pub const ExportId = u32;

/// **(level 1)**
///
/// Identifies an imported capability or promise in the sender's import table (which corresponds to
/// the receiver's export table).
///
/// ImportId is physically equivalent to ExportId, since the export and import tables correspond,
/// but we define a separate type for documentation purposes:  we always use the type representing
/// the sender's point of view.
///
/// An `ImportId` remains valid in importer -> exporter messages until the importer has sent
/// `Release` messages that (it believes) have reduced the reference count to zero.
pub const ImportId = u32;

pub const ConnectionV2 = struct {
    allocator: std.mem.Allocator,
    log_ctx: []const u8,

    is_destroyed: bool = false,

    transport: Transport,
    bootstrap_cap_id: u32 = 0,

    exports: SlotMap(ExportedCapability) = .{},
    imports: std.AutoHashMapUnmanaged(u32, ImportedCapability) = .empty,

    questions: SlotMap(Question) = .init(),
    answers: std.AutoHashMapUnmanaged(u32, Answer) = .{},

    pub fn init(allocator: std.mem.Allocator, transport: Transport, log_ctx: []const u8) ConnectionV2 {
        return .{
            .allocator = allocator,
            .transport = transport,
            .log_ctx = log_ctx,
        };
    }

    pub fn destroy(self: *ConnectionV2) void {
        if (self.is_destroyed) return;
        self.exports.deinit(self.allocator);
        self.imports.deinit(self.allocator);
        self.questions.deinit(self.allocator);
        {
            var iter = self.answers.iterator();
            while (iter.next()) |entry| {
                entry.value_ptr.deinit(self.allocator);
            }
            self.answers.deinit(self.allocator);
        }
        self.is_destroyed = true;
    }

    pub fn setBootstrap(self: *ConnectionV2, capability: LocalCapability) !void {
        if (self.exports.get(self.bootstrap_cap_id) != null) {
            // TODO?: should we support several bootsrap initializations?
            @panic("Initialize bootstrap only once");
        }

        const id = try self.exports.add(self.allocator, .{
            .id = 0,
            .local = capability,
            .ref_count = 1, // is this correct?
        });
        self.bootstrap_cap_id = id;
        self.exports.get(id).?.id = id;
    }

    pub fn bootstrap(
        self: *ConnectionV2,
        context: ?*anyopaque,
        on_return: OnReturnFn,
    ) !QuestionId {
        const buffer_size = wire.bootstrap_size + capnp.SegmentStore.single_segment_additional_data;
        var buffer: [buffer_size]u8 = undefined;
        var stack_allocator = std.heap.FixedBufferAllocator.init(&buffer);

        var store = capnp.SegmentStore.init(
            stack_allocator.allocator(),
            wire.bootstrap_size,
        ) catch |err| unreachable_err(err);

        const question = try self.newQuestion(context, on_return);
        errdefer _ = self.questions.remove(question.id);

        var root = store.rootStruct(
            rpc.Message.Builder,
            rpc.Message.Reader,
            rpc.Message.builder_trait,
        ) catch |err| unreachable_err(err);

        var bootstrap_message = root.bootstrap() catch |err| unreachable_err(err);
        bootstrap_message.questionId(question.id);

        try self.send(store.asSegements());

        return question.id;
    }

    pub fn makeCall(
        self: *ConnectionV2,
        calld: CallD,
        context: ?*anyopaque,
        on_return: OnReturnFn,
    ) !*Question {
        var store = try capnp.SegmentStore.init(self.allocator, message_initial_segment_bytes);
        defer store.deinit();

        const question = try self.newQuestion(context, on_return);
        errdefer _ = self.questions.remove(question.id);

        var root = try store.rootStruct(
            rpc.Message.Builder,
            rpc.Message.Reader,
            rpc.Message.builder_trait,
        );
        var call = try root.call();
        call.questionId(question.id);
        calld.copyTo(self, &call);

        const params = call.params() catch unreachable;
        self.refCapabilitiesFromPayload(question.id, params.asReader(), true);

        try self.send(store.asSegements());

        return question;
    }

    /// Send a message without flattening it into a single allocation.
    pub fn send(self: *ConnectionV2, segments: capnp.Segments) !void {
        self.transport.send(segments) catch |err| {
            // TODO: A failed write means the transport can no longer make progress.
            // Deinitialize connection.
            return err;
        };
    }

    fn sendUnimplemented(self: *ConnectionV2, original: capnp.Segments) !void {
        const size = original.serializedSize() + 16;
        var store = try capnp.SegmentStore.init(self.allocator, size);
        defer store.deinit();

        var reply = try store.rootStruct(
            rpc.Message.Builder,
            rpc.Message.Reader,
            rpc.Message.builder_trait,
        );
        _ = try reply.unimplemented();

        var slot_ctx = reply.builder.context;
        // set the offset to the pointer
        slot_ctx.offset_words += reply.builder.data_words;
        var slot = try capnp.AnyPointerBuilder.fromContext(slot_ctx);
        const source = try capnp.AnyPointerReader.fromContext(original.root());
        try slot.copyFrom(source);

        try self.send(store.asSegements());
    }

    fn getOrCreateAnswer(self: *ConnectionV2, answer_id: AnswerId) !*Answer {
        const entry = try self.answers.getOrPut(self.allocator, answer_id);
        if (!entry.found_existing) {
            entry.value_ptr.zero_init();
            entry.value_ptr.id = answer_id;
        }
        return entry.value_ptr; // note: only valid until the next answers insert
    }

    /// Store the return message for `answer`, replay any pipelined calls that
    /// were waiting for it, then send it to the peer.
    fn completeAnswer(self: *ConnectionV2, answer: *Answer, return_segments: capnp.Segments) !void {
        answer.return_segments = try return_segments.copy(self.allocator);
        answer.dispatchPending(self);
        try self.send(return_segments);
    }

    fn dispatchExportedCap(self: *ConnectionV2, export_id: ExportId, answer: *Answer) void {
        const exported = self.exports.get(export_id) orelse {
            return self.completeAnswerWithException(answer, .failed, "unknown capability");
        };
        self.dispatchLocalCapabilityCall(&exported.local, answer);
    }

    /// Resolve the capability named by a return payload's cap table entry and
    /// dispatch the pending call to it.
    fn dispatchCapDescriptor(self: *ConnectionV2, descriptor: rpc.CapDescriptor.Reader, answer: *Answer) void {
        switch (descriptor.which()) {
            .none => @panic("TODO: how to handle this?"),
            // the author of the answer is the current vat
            // so this capability is in our exports
            .senderHosted => {
                const import_id = descriptor.senderHosted().?;

                const msg = answer.call_segments.rootStruct(
                    rpc.Message.Reader,
                    rpc.Message.reader_trait,
                ) catch |err| unreachable_err(err);
                const original = (msg.call() catch |err| unreachable_err(err)).?;
                const params = original.params() catch |err| unreachable_err(err);

                var params_ctx = BounceParams{ .params = params };
                const bounce_question = self.makeCall(.{
                    .interface_id = original.interfaceId(),
                    .method_id = original.methodId(),
                    .send_results_to = .yourself,
                    .target = .{ .imported_cap = import_id },
                    .fill_params = .{ .context = &params_ctx, .cb = bounceParamsCb },
                }, null, onBouncedReturn) catch @panic("TODO");

                // Answer the original pipelined call immediately. The forwarded
                // call's results are produced in the caller's vat and linked back
                // through `takeFromOtherQuestion`, so they never pass through us.
                var response = ReturnMessage.init(
                    self.allocator,
                    message_initial_segment_bytes,
                    answer.id,
                ) catch |err| unreachable_err(err);
                defer response.deinit();
                var returns = response.returnBuilder() catch |err| unreachable_err(err);
                returns.takeFromOtherQuestion(bounce_question.id);
                self.completeAnswer(answer, response.segments()) catch |err| unreachable_err(err);
            },
            // The capability is hosted by the peer, so the call must travel
            // back to it. Forward it as a tail call so the results are produced
            // in the caller's vat and never pass back through us.
            .receiverHosted => self.dispatchExportedCap(descriptor.receiverHosted().?, answer),
            else => @panic("TODO"),
        }
    }

    fn newQuestion(
        self: *ConnectionV2,
        context: ?*anyopaque,
        on_return: OnReturnFn,
    ) !*Question {
        const id = try self.questions.add(self.allocator, .{
            .id = 0,
            .context = context,
            .on_return = on_return,
        });
        var question = self.questions.get(id).?;
        question.id = id;
        return question;
    }

    pub fn onMessage(self: *ConnectionV2, segments: capnp.Segments) !void {
        const message = try segments.rootStruct(rpc.Message.Reader, rpc.Message.reader_trait);

        std.log.scoped(.capnp_rpc).debug("{s}: on message which {}", .{ self.log_ctx, message.which() });

        switch (message.which()) {
            .unimplemented => {
                const unimplemented = (try message.unimplemented()).?;
                _ = unimplemented;
                // TODO release resources associated with the message
            },
            .abort => {
                const abort = (try message.abort()).?;
                _ = abort;
                self.destroy();
                // TODO release connection
            },
            // ------------- Level 0 features -------------
            .bootstrap => {
                const bootstraps = (try message.bootstrap()).?;

                const answer = try self.getOrCreateAnswer(bootstraps.questionId());

                if (self.exports.get(self.bootstrap_cap_id) == null) {
                    self.completeAnswerWithException(answer, .failed, "no bootstrap interface");
                    return;
                }

                const buffer_size = 8 * (1 + comptime capnp.sizeOfStruct(rpc.Message.builder_trait) +
                    capnp.sizeOfStruct(rpc.Return.builder_trait) +
                    capnp.sizeOfStruct(rpc.Payload.builder_trait) +
                    capnp.sizeOfCompositeList(rpc.CapDescriptor.builder_trait, 1));

                var buffer: [buffer_size + capnp.SegmentStore.single_segment_additional_data]u8 align(8) = undefined;
                var stack_allocator = std.heap.FixedBufferAllocator.init(&buffer);

                var response = try ReturnMessage.init(stack_allocator.allocator(), buffer_size, answer.id);
                defer response.deinit();

                const returns = try response.returnBuilder();
                var results = try returns.results();
                (try results.content()).capability(0);

                var cap_table = try results.capTable();
                try cap_table.init(1);
                cap_table.set(0).receiverHosted(self.bootstrap_cap_id);

                std.log.scoped(.capnp_rpc).debug(
                    "{s}: bootstrap response with cap_id {} to question_id {}",
                    .{ self.log_ctx, self.bootstrap_cap_id, answer.id },
                );

                try self.completeAnswer(answer, response.segments());
            },
            .call => {
                const call = (try message.call()).?;

                self.onCall(&call, &segments) catch |err| std.debug.panic("TODO {}", .{err});
            },
            .@"return" => {
                const returns = (try message.@"return"()).?;
                const anwser_id = returns.answerId();

                // A tail call's results live in a local answer named by
                // `takeFromOtherQuestion`; hand those to the waiting callback.
                var other_return: rpc.Return.Reader = undefined;
                var effective: *const rpc.Return.Reader = &returns;
                if (returns.takeFromOtherQuestion()) |other_id| {
                    const other = self.answers.getPtr(other_id) orelse
                        @panic("BUG: takeFromOtherQuestion names a missing answer");
                    std.debug.assert(other.return_segments.items.len > 0);
                    const other_msg = other.return_segments.rootStruct(
                        rpc.Message.Reader,
                        rpc.Message.reader_trait,
                    ) catch |err| unreachable_err(err);
                    other_return = (other_msg.@"return"() catch |err| unreachable_err(err)).?;
                    effective = &other_return;
                }

                if (self.questions.get(anwser_id)) |question| {
                    std.log.scoped(.capnp_rpc).debug("{s}: return on existing question id {}", .{ self.log_ctx, anwser_id });
                    var release_result_caps: bool = true;
                    question.on_return(question.context, effective, &release_result_caps);
                    question.deinit(self, returns.releaseParamCaps());

                    const buffer_size = wire.finish_size + capnp.SegmentStore.single_segment_additional_data;
                    var buffer: [buffer_size]u8 = undefined;
                    var fixed = std.heap.FixedBufferAllocator.init(&buffer);
                    const finish_message = wire.finishMessage(&fixed, question.id, release_result_caps);

                    std.log.scoped(.capnp_rpc).debug("{s}: send finit to question id {} with {}", .{ self.log_ctx, anwser_id, release_result_caps });
                    try self.send(finish_message);
                } else {
                    std.log.scoped(.capnp_rpc).debug("{s}: return question id {} but question was not found", .{ self.log_ctx, anwser_id });
                }
            },
            .finish => blk: {
                const finish = (try message.finish()).?;
                const answer_id = finish.questionId();

                std.log.scoped(.capnp_rpc).debug(
                    "{s}: on finish to question_id {}",
                    .{ self.log_ctx, answer_id },
                );

                const answer = self.answers.getPtr(answer_id) orelse break :blk;
                answer.dispatchPending(self);
                if (finish.releaseResultCaps()) {
                    for (answer.internal_reference_capabilities.items) |cap_id| {
                        self.unrefExport(cap_id, 1);
                    }
                }
                answer.deinit(self.allocator);
                _ = self.answers.remove(answer_id);
            },
            // ------------- Level 1 features -------------
            .resolve => {},
            .release => {
                const release = (try message.release()).?;
                self.unrefExport(release.id(), release.referenceCount());
            },
            .disembargo,
            // ------------- Level 2 features -------------
            .obsoleteSave,
            .obsoleteDelete,
            // ------------- Level 3 features -------------
            .provide,
            .accept,
            // ------------- Level 4 features -------------
            .join,
            => try self.sendUnimplemented(segments),
            else => try self.sendUnimplemented(segments),
        }
    }

    fn onCall(self: *ConnectionV2, call: *const rpc.Call.Reader, segments: *const capnp.Segments) !void {
        const answer_id = call.questionId();
        const target = try call.target();

        const answer = try self.getOrCreateAnswer(answer_id);
        const sendTo = call.sendResultsTo();
        switch (sendTo.which()) {
            .caller => {
                answer.send_to_caller = true;
            },
            .yourself => {
                answer.send_to_caller = false;
            },
            .thirdParty => @panic("TODO: send unsuported"),
            else => @panic("TODO: send unsuported"),
        }

        answer.call_segments = try segments.copy(self.allocator);

        switch (target.which()) {
            .importedCap => {
                const cap = target.importedCap().?;

                std.log.scoped(.capnp_rpc).debug(
                    "{s}: on call with with question_id {} target importedCap {}",
                    .{ self.log_ctx, answer_id, cap },
                );
                std.log.scoped(.capnp_rpc).debug("{s}: call on imported capability 0x{x}", .{ self.log_ctx, cap });

                self.dispatchExportedCap(cap, answer);
            },
            .promisedAnswer => {
                const promise = (try target.promisedAnswer()).?;

                std.log.scoped(.capnp_rpc).debug(
                    "{s}: on call with with question_id {} target promisedAnswer {}",
                    .{ self.log_ctx, answer_id, promise.questionId() },
                );

                self.onCallPromisedAnswer(answer_id, &promise) catch |err| std.debug.panic("TODO: {}", .{err});
            },
            else => {
                @panic("TODO: send unsuported target");
            },
        }
    }

    fn dispatchLocalCapabilityCall(
        self: *ConnectionV2,
        local: *LocalCapability,
        answer: *Answer,
    ) void {
        var call_message = answer.call_segments.rootStruct(
            rpc.Message.Reader,
            rpc.Message.reader_trait,
        ) catch |err| unreachable_err(err);

        const call_reader = (call_message.call() catch |err| unreachable_err(err)).?;
        const params = call_reader.params() catch |err| unreachable_err(err).?;
        const method_id = call_reader.methodId();

        var response = ReturnMessage.init(
            self.allocator,
            message_initial_segment_bytes,
            answer.id,
        ) catch |err| unreachable_err(err);
        defer response.deinit();

        var returns = response.returnBuilder() catch |err| unreachable_err(err);

        var call_context = CallContext{
            .context = .{ .conn = self },
            .params = &params,
            .results = &returns,
        };

        local.dispatch(local.context, method_id, &call_context);
        self.finishAnswer(answer, &response);
    }

    fn finishAnswer(self: *ConnectionV2, answer: *Answer, response: *ReturnMessage) void {
        var returns = response.returnBuilder() catch |err| unreachable_err(err);

        switch (returns.which()) {
            .results => {
                // If the answer hands back a capability the caller hosts, the
                // caller must keep its exports alive so the cap can be used later.
                if (response.has_receiver_hosted_results()) {
                    returns.releaseParamCaps(false);
                }
            },
            .exception => {},
            else => @panic("answer produced neither results nor an exception"),
        }

        if (!answer.send_to_caller) {
            // `sendResultsTo.yourself`: keep the real message locally so it can
            // be picked up through `takeFromOtherQuestion`; only tell the peer
            // that the results were sent elsewhere.
            answer.return_segments = response.segments().copy(self.allocator) catch |err| unreachable_err(err);

            var elsewhere = ReturnMessage.init(
                self.allocator,
                message_initial_segment_bytes,
                answer.id,
            ) catch |err| unreachable_err(err);
            defer elsewhere.deinit();
            var elsewhere_returns = elsewhere.returnBuilder() catch |err| unreachable_err(err);
            elsewhere_returns.resultsSentElsewhere();
            self.send(elsewhere.segments()) catch |err| unreachable_err(err);
            return;
        }

        if (returns.which() == .results) {
            response.reference_capabilities(self, answer.id) catch @panic("TODO");
        }

        self.completeAnswer(answer, response.segments()) catch |err| std.debug.panic("TODO {}", .{err});
    }

    /// Answer `answer` with an exception of `kind`/`reason`.
    fn completeAnswerWithException(
        self: *ConnectionV2,
        answer: *Answer,
        kind: rpc.Exception.Type,
        reason: [:0]const u8,
    ) void {
        var response = ReturnMessage.init(
            self.allocator,
            message_initial_segment_bytes,
            answer.id,
        ) catch |err| unreachable_err(err);
        defer response.deinit();

        var returns = response.returnBuilder() catch |err| unreachable_err(err);
        var exception = returns.exception() catch |err| unreachable_err(err);
        exception.reason(reason) catch |err| unreachable_err(err);
        exception.type(kind);

        self.finishAnswer(answer, &response);
    }

    fn onCallPromisedAnswer(
        self: *ConnectionV2,
        answer_id: AnswerId,
        promise: *const rpc.PromisedAnswer.Reader,
    ) !void {
        const promised_answer = self.answers.getPtr(promise.questionId()) orelse {
            const answer = self.answers.getPtr(answer_id).?;
            return self.completeAnswerWithException(answer, .failed, "question not found");
        };

        // promised answer is recieved but not yet processed.
        if (promised_answer.return_segments.items.len == 0) {
            const pending_call = try PendingCall.init(self.allocator, answer_id, promise);
            promised_answer.pending_calls.append(&pending_call.node);

            return;
        }

        const segments = promised_answer.return_segments;
        const msg = segments.rootStruct(rpc.Message.Reader, rpc.Message.reader_trait) catch |err| unreachable_err(err);
        const returns = (msg.@"return"() catch |err| unreachable_err(err)).?;

        const answer = self.answers.getPtr(answer_id) orelse
            @panic("BUG: pending answer released but pending call is alive");

        switch (returns.which()) {
            .results => {
                const payload = (returns.results() catch |err| unreachable_err(err)).?;

                // TODO: This is an unnecessary allocation. We are using PendingCall here just to code reuse.
                const pending_call = try PendingCall.init(self.allocator, answer_id, promise);
                defer pending_call.deinit(self.allocator);

                self.dispatchCapDescriptor(pending_call.apply_transform(&payload), answer);
            },
            .exception => {
                const exception = (returns.exception() catch |err| unreachable_err(err)).?;
                self.completeAnswerWithException(
                    answer,
                    exception.type(),
                    exception.reason() catch "exception",
                );
            },
            else => @panic("TODO: promised answer returned takeFromOtherQuestion/canceled"),
        }
    }

    pub fn refCapabilitiesFromPayload(
        self: *ConnectionV2,
        qoa_idx: u32,
        payload: rpc.Payload.Reader,
        is_question: bool,
    ) void {
        const cap_table = payload.capTable() catch |err| unreachable_err(err);

        const internal_reference_capabilities = if (is_question) blk: {
            var a = self.questions.get(qoa_idx).?;
            break :blk &a.internal_reference_capabilities;
        } else blk: {
            var a = self.answers.getPtr(qoa_idx).?;
            break :blk &a.internal_reference_capabilities;
        };

        for (0..cap_table.length) |i| {
            const cap_desc = cap_table.get(@intCast(i));
            switch (cap_desc.which()) {
                .none => {},
                .senderHosted => {
                    const cap_idx = cap_desc.senderHosted().?;
                    if (self.exports.get(cap_idx)) |expo| {
                        expo.ref_count += 1;
                        std.log.scoped(.capnp_rpc).debug("{s}: reference export {} by {s} id {}", .{
                            self.log_ctx,
                            expo.id,
                            if (is_question) "question" else "answer",
                            qoa_idx,
                        });
                        internal_reference_capabilities.append(self.allocator, cap_idx) catch @panic("TODO");
                    }
                },
                .senderPromise => @panic("TODO"),
                .receiverHosted => {
                    std.log.scoped(.capnp_rpc).debug("{s}: TODO refCapabilitiesFromPayload handle receiverHosted", .{self.log_ctx});
                    // const cap_idx = cap_desc.receiverHosted().?;
                    // self.imports.getOrPut(self.allocator, cap_idx);
                },
                .receiverAnswer => @panic("TODO"),
                .thirdPartyHosted => @panic("TODO"),
                else => @panic("capability type not defined"),
            }
        }
    }

    fn unrefExport(self: *ConnectionV2, export_id: u32, count: u32) void {
        if (self.exports.get(export_id)) |expo| {
            expo.ref_count = expo.ref_count -| count;
            if (expo.ref_count == 0) {
                _ = self.exports.remove(export_id);
            }
        }
    }
};

const BounceParams = struct {
    params: rpc.Payload.Reader,
};

fn bounceParamsCb(context: ?*anyopaque, _: ConnectionContext, payload: *rpc.Payload.Builder) void {
    const bp: *BounceParams = @ptrCast(@alignCast(context.?));
    const bounce_params = bp.params.content() catch @panic("TODO: send exception");
    (payload.content() catch @panic("TODO: send exception"))
        .copyFrom(bounce_params) catch @panic("TODO: send exception");
    // TODO: copy/re-encode the params cap table. The current minimal tail call
    // only forwards payload content, which is sufficient when params carry no
    // capabilities.
}

fn onBouncedReturn(_: ?*anyopaque, returns: *const rpc.Return.Reader, _: *bool) void {
    std.debug.assert(returns.resultsSentElsewhere() != null);
}

const ReturnMessage = struct {
    store: capnp.SegmentStore,

    fn init(allocator: std.mem.Allocator, byte_size: usize, answer_id: AnswerId) !ReturnMessage {
        var store = try capnp.SegmentStore.init(allocator, byte_size);
        errdefer store.deinit();

        var root = try store.rootStruct(
            rpc.Message.Builder,
            rpc.Message.Reader,
            rpc.Message.builder_trait,
        );
        const returns = try root.@"return"();
        returns.answerId(answer_id);
        returns.releaseParamCaps(true);

        return .{ .store = store };
    }

    fn deinit(self: *ReturnMessage) void {
        self.store.deinit();
    }

    fn returnBuilder(self: *ReturnMessage) !rpc.Return.Builder {
        var root = try self.store.rootStruct(
            rpc.Message.Builder,
            rpc.Message.Reader,
            rpc.Message.builder_trait,
        );
        return try root.@"return"();
    }

    fn segments(self: *const ReturnMessage) capnp.Segments {
        return self.store.asSegements();
    }

    fn reference_capabilities(self: *const ReturnMessage, conn: *ConnectionV2, answer_id: AnswerId) !void {
        var root = try self.store.asSegements().rootStruct(rpc.Message.Reader, rpc.Message.reader_trait);
        const returns = (try root.@"return"()).?;
        const results = try returns.results();
        if (results) |res| {
            conn.refCapabilitiesFromPayload(answer_id, res, false);
        }
    }

    fn has_receiver_hosted_results(self: *const ReturnMessage) bool {
        var root = self.store.asSegements().rootStruct(
            rpc.Message.Reader,
            rpc.Message.reader_trait,
        ) catch return false;
        const returns = (root.@"return"() catch return false) orelse return false;
        const results = (returns.results() catch return false) orelse return false;
        const cap_table = results.capTable() catch return false;
        for (0..cap_table.length) |i| {
            if (cap_table.get(@intCast(i)).which() == .receiverHosted) return true;
        }
        return false;
    }
};

pub const ConnectionContext = struct {
    conn: *ConnectionV2,

    pub fn getLocalCap(self: ConnectionContext, capability: LocalCapability) !u32 {
        // TODO 1: avoid O(n) lookup for exisiting capability
        var iter = self.conn.exports.iterator();
        while (iter.next()) |entry| {
            if (entry.value.local.interface_id == capability.interface_id) {
                return entry.id;
            }
        }
        const id = try self.conn.exports.add(self.conn.allocator, .{
            .id = 0,
            .local = capability,
            .ref_count = 0,
        });
        self.conn.exports.get(id).?.id = id;
        return id;
    }
};

pub const CallContext = struct {
    context: ConnectionContext,
    params: *const rpc.Payload.Reader,
    results: *rpc.Return.Builder,

    /// Turns this Return into an exception. This is terminal: the dispatch
    /// function must return immediately after calling it.
    pub fn fail(self: *CallContext, kind: rpc.Exception.Type, reason: [:0]const u8) void {
        var exception = self.results.exception() catch @panic("TODO: cannot build exception");
        exception.reason(reason) catch @panic("TODO: cannot build exception");
        exception.type(kind);
    }

    /// Convenience for infrastructure errors: reports them as `.failed`.
    pub fn failFromError(self: *CallContext, err: anyerror) void {
        if (err == std.mem.Allocator.Error.OutOfMemory) {
            self.fail(.overloaded, @errorName(err));
        } else {
            self.fail(.failed, @errorName(err));
        }
    }
};

pub const OnReturnFn = *const fn (
    context: ?*anyopaque,
    returns: *const rpc.Return.Reader,
    release_caps: *bool,
) void;

pub const DispatchFn = *const fn (
    context: ?*anyopaque,
    method_id: u16,
    call_context: *CallContext,
) void;

/// Capability located in the current side of the connection
pub const ExportedCapability = struct {
    id: u32,
    ref_count: u32,

    /// for a two party only implementation an exported capability is always
    /// a locally implemented capability
    local: LocalCapability,

    fn dispatch(
        self: *ExportedCapability,
        method_id: u16,
        params: *const rpc.Payload.Reader,
        results: *rpc.Return.Builder,
    ) void {
        const call_context = CallContext{
            .connection = &.{},
            .params = params,
            .results = &results,
        };

        self.dispatch(self.local.context, method_id, call_context) catch {
            @panic("TODO: send exception");
        };
    }
};

/// Locally implemented capability
pub const LocalCapability = struct {
    context: ?*anyopaque,
    interface_id: u64,
    dispatch: DispatchFn,
};

pub const ImportedCapability = struct {
    id: u32,
    ref_count: u32,
};

pub const Question = struct {
    id: QuestionId,
    context: ?*anyopaque,
    on_return: OnReturnFn,

    internal_reference_capabilities: std.ArrayList(u32) = .empty,

    fn deinit(self: *Question, conn: *ConnectionV2, release_param_caps: bool) void {
        if (release_param_caps) {
            for (self.internal_reference_capabilities.items) |cap_idx| {
                conn.unrefExport(cap_idx, 1);
            }
        }
        self.internal_reference_capabilities.deinit(conn.allocator);
        _ = conn.questions.remove(self.id);
    }
};

pub const PendingQuestion = struct {
    id: QuestionId,
    builder: capnp.GrowableMessage,
    call: rpc.Call.Builder,
    node: std.DoublyLinkedList.Node,
};

const _empty_byte_slice: [0][]align(8) const u8 = .{};

pub const Answer = struct {
    id: u32,
    send_to_caller: bool = true,
    pending_calls: std.DoublyLinkedList = .{},
    // bytes that decode into a rpc.Message from the call message
    call_segments: capnp.Segments,
    // bytes that decode into a rpc.Message from the return message
    return_segments: capnp.Segments = .{ .items = &_empty_byte_slice },

    internal_reference_capabilities: std.ArrayList(u32) = .empty,

    fn zero_init(self: *Answer) void {
        self.id = 0;
        self.send_to_caller = true;
        self.pending_calls = .{};
        self.call_segments = capnp.Segments{ .items = &_empty_byte_slice };
        self.return_segments = capnp.Segments{ .items = &_empty_byte_slice };
        self.internal_reference_capabilities = .empty;
    }

    fn deinit(self: *Answer, allocator: std.mem.Allocator) void {
        if (self.call_segments.items.len > 0) {
            for (self.call_segments.items) |item| {
                allocator.free(item);
            }
            allocator.free(self.call_segments.items);
        }
        if (self.return_segments.items.len > 0) {
            for (self.return_segments.items) |item| {
                allocator.free(item);
            }
            allocator.free(self.return_segments.items);
        }
        self.internal_reference_capabilities.deinit(allocator);
    }

    fn dispatchPending(self: *Answer, conn: *ConnectionV2) void {
        if (self.pending_calls.first == null) return;

        var msg = self.return_segments;
        std.debug.assert(msg.items.len > 0);

        const message = msg.rootStruct(rpc.Message.Reader, rpc.Message.reader_trait) catch |err| unreachable_err(err);
        const returns = (message.@"return"() catch |err| unreachable_err(err)).?;

        switch (returns.which()) {
            .results => {
                const payload = (returns.results() catch |err| unreachable_err(err)) orelse return;

                while (self.pending_calls.popFirst()) |node| {
                    const pending: *PendingCall = @fieldParentPtr("node", node);
                    defer pending.deinit(conn.allocator);

                    const pending_answer = conn.answers.getPtr(pending.answer_id) orelse @panic("BUG: pending answer released but pending call is alive");
                    conn.dispatchCapDescriptor(pending.apply_transform(&payload), pending_answer);
                }
            },
            .exception => {
                const exception = (returns.exception() catch |err| unreachable_err(err)) orelse return;
                const kind = exception.type();
                const reason = exception.reason() catch "exception";

                while (self.pending_calls.popFirst()) |node| {
                    const pending: *PendingCall = @fieldParentPtr("node", node);
                    defer pending.deinit(conn.allocator);

                    const pending_answer = conn.answers.getPtr(pending.answer_id) orelse @panic("BUG: pending answer released but pending call is alive");
                    conn.completeAnswerWithException(pending_answer, kind, reason);
                }
            },
            else => @panic("TODO: pending calls on takeFromOtherQuestion/canceled"),
        }
    }
};

const Op = struct {
    pointer_field: u16,

    const empty: [0]Op = .{};
};

const PendingCall = struct {
    answer_id: u32,
    operations: []Op,
    node: std.DoublyLinkedList.Node,

    fn init(
        allocator: std.mem.Allocator,
        answer_id: u32,
        promised_answer: *const rpc.PromisedAnswer.Reader,
    ) !*PendingCall {
        const transform = try promised_answer.transform();

        const pending_call = try allocator.create(PendingCall);
        pending_call.answer_id = answer_id;

        var len: u32 = 0;
        for (0..transform.length) |i| {
            const op = transform.get(@intCast(i));
            switch (op.which()) {
                .noop => {},
                .getPointerField => len += 1,
                else => @panic("TODO: return unsuported"),
            }
        }

        const operations = try allocator.alloc(Op, len);
        for (0..transform.length) |i| {
            const op = transform.get(@intCast(i));
            switch (op.which()) {
                .noop => {},
                .getPointerField => {
                    operations[i].pointer_field = op.getPointerField().?;
                },
                else => unreachable,
            }
        }

        pending_call.operations = operations;

        return pending_call;
    }

    fn deinit(self: *PendingCall, allocator: std.mem.Allocator) void {
        allocator.free(self.operations);
        allocator.destroy(self);
    }

    fn apply_transform(self: *const PendingCall, payload: *const rpc.Payload.Reader) rpc.CapDescriptor.Reader {
        var value = payload.content() catch @panic("TODO: send exception");
        const cap_table = payload.capTable() catch @panic("TODO: send exception");

        for (self.operations) |op| {
            const resolved = value.context.readPtr() catch @panic("TODO: send exception");
            const ptr = resolved.ptr;
            const ctx = resolved.context;
            switch (ptr.tag()) {
                .@"struct" => {
                    const strct = ptr.@"struct";
                    const reader = capnp.StructReader{
                        .context = ctx,
                        .data_words = strct.data_words,
                        .ptr_words = strct.ptr_words,
                    };
                    value = reader.readPtrField(
                        capnp.AnyPointerReader,
                        capnp.AnyPointerReader.creator_trait,
                        op.pointer_field,
                    ) catch @panic("TODO send exception in pending call");
                },
                else => @panic("TODO send exception in pending call"),
            }
        }

        const cap_index = value.asCapability() catch @panic("TODO: send exception in pending call");
        if (cap_index >= cap_table.length) {
            @panic("TODO: send exception");
        }
        return cap_table.get(cap_index);
    }
};

const message_initial_segment_bytes: u32 = 1024;

/// `MessageBuilder` stores at most 16 segments. Header size for 16 segments is
/// 4 * (16 + 1) = 68 bytes, aligned up to 72.
const message_header_buffer_bytes: usize = (capnp.max_segments + 1) * 4;

inline fn unreachable_err(err: anyerror) noreturn {
    std.debug.panicExtra(@returnAddress(), "unreachable {}", .{err});
}

// ---------------------------- Types ---------------------------------

pub const CallD = struct {
    pub const PromisedAnswer = struct {
        question_id: QuestionId,
        transforms: []Op = &Op.empty,
    };

    pub const MessageTargetD = union(enum) {
        imported_cap: ImportId,
        promised_answer: PromisedAnswer,
    };

    pub const FillParams = struct {
        context: ?*anyopaque,
        cb: *const fn (?*anyopaque, ConnectionContext, *rpc.Payload.Builder) void,

        pub fn @"void"() FillParams {
            return .{
                .context = null,
                .cb = (struct {
                    fn empty(_: ?*anyopaque, _: ConnectionContext, _: *rpc.Payload.Builder) void {}
                }).empty,
            };
        }
    };

    interface_id: u64,
    method_id: u16,

    /// Indicates whether or not the receiver is allowed to send a `Return` containing
    /// `acceptFromThirdParty`.  Level 3 implementations should set this true.  Otherwise, the callee
    /// will have to proxy the return in the case of a tail call to a third-party vat.
    allow_third_party_call: bool = false,

    /// If true, the sender promises that it won't make any promise-pipelined calls on the results of
    /// this call. If it breaks this promise, the receiver may throw an arbitrary error from such
    /// calls.
    ///
    /// The receiver may use this as an optimization, by skipping the bookkeeping needed for pipelining
    /// when no pipelined calls are expected. The sender typically sets this to false when the method's
    /// schema does not specify any return capabilities.
    no_promise_pipelining: bool = false,

    /// If true, the sender only plans to use this call to make pipelined calls. The receiver need not
    /// send a `Return` message (but is still allowed to do so).
    ///
    /// Since the sender does not know whether a `Return` will be sent, it must release all state
    /// related to the call when it sends `Finish`. However, in the case that the callee does not
    /// recognize this hint and chooses to send a `Return`, then technically the caller is not allowed
    /// to reuse the question ID until it receives said `Return`. This creates a conundrum: How does
    /// the caller decide when it's OK to reuse the ID? To sidestep the problem, the C++ implementation
    /// uses high-numbered IDs (with the high-order bit set) for such calls, and cycles through the
    /// IDs in order. If all 2^31 IDs in this space are used without ever seeing a `Return`, then the
    /// implementation assumes that the other end is in fact honoring the hint, and the ID counter is
    /// allowed to loop around. If a `Return` is ever seen when `onlyPromisePipeline` was set, then
    /// the implementation stops using this hint.
    only_promise_pipeline: bool = false,

    /// Where should the return message be sent?
    send_results_to: rpc.Call.sendResultsTo.Tag,

    /// The call parameters.  `params.content` is a struct whose fields correspond to the parameters of
    /// the method.
    fill_params: FillParams,

    target: MessageTargetD,

    pub fn copyTo(self: *const CallD, conn: *ConnectionV2, call: *rpc.Call.Builder) void {
        call.interfaceId(self.interface_id);
        call.methodId(self.method_id);
        call.allowThirdPartyTailCall(self.allow_third_party_call);
        call.noPromisePipelining(self.no_promise_pipelining);
        call.onlyPromisePipeline(self.only_promise_pipeline);
        switch (self.send_results_to) {
            .caller => call.sendResultsTo().caller(),
            .yourself => call.sendResultsTo().yourself(),
            .thirdParty => @panic("TODO"),
            else => unreachable,
        }
        var target = call.target() catch |err| unreachable_err(err);
        switch (self.target) {
            .imported_cap => |v| target.importedCap(v),
            .promised_answer => |v| {
                const promised_answer = target.promisedAnswer() catch |err| unreachable_err(err);
                promised_answer.questionId(v.question_id);
                var transforms = promised_answer.transform() catch |err| unreachable_err(err);
                transforms.init(@intCast(v.transforms.len)) catch |err| unreachable_err(err);
                for (v.transforms, 0..) |t, i| {
                    const op = transforms.set(@intCast(i));
                    op.getPointerField(t.pointer_field);
                }
            },
        }
        var params = call.params() catch |err| unreachable_err(err);
        self.fill_params.cb(self.fill_params.context, .{ .conn = conn }, &params);
    }
};

test "compiles" {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(ConnectionV2);
    std.testing.refAllDecls(Question);
    std.testing.refAllDecls(Answer);
    std.testing.refAllDecls(CallContext);
    std.testing.refAllDecls(ConnectionContext);
    std.testing.refAllDecls(ExportedCapability);
    std.testing.refAllDecls(ImportedCapability);
    std.testing.refAllDecls(LocalCapability);
}

test {
    _ = @import("tests/connection_v2.zig");
    _ = @import("utils.zig");
}
