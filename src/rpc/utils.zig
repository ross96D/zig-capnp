const std = @import("std");
const connection = @import("connection_v2.zig");
const rpc = @import("generated/rpc.zig");
const capnp = @import("capnp");

pub const Adapter = struct {
    pub fn ReturnT(T: type) type {
        return union(enum) {
            result: T,
            exception: [:0]const u8, // todo dedicated exception struct
            canceled: void,
            resultsSentElsewhere: void,
            takeFromOtherQuestion: u32,
            acceptFromThirdParty: void,

            unexpected_fail: capnp.Error,
        };
    }

    pub fn fromReturn(
        returns: *const rpc.Return.Reader,
        comptime reader_trait: anytype,
    ) ReturnT(capnp.AssertIsReaderCreatorTrait(reader_trait)) {
        const T = capnp.AssertIsReaderCreatorTrait(reader_trait);
        switch (returns.which()) {
            .results => {
                const payload = (returns.results() catch |err| return .{ .unexpected_fail = err }).?;
                const content = payload.content() catch |err| return .{ .unexpected_fail = err };
                const value = content.asStruct(T, reader_trait) catch |err| return .{ .unexpected_fail = err };
                return .{ .result = value };
            },
            .exception => {
                const exception = (returns.exception() catch |err| return .{ .unexpected_fail = err }).?;
                const reason = exception.reason() catch "unknown exception";
                return .{ .exception = reason };
            },
            .canceled => return .{ .canceled = {} },
            .resultsSentElsewhere => return .{ .resultsSentElsewhere = {} },
            .takeFromOtherQuestion => {
                const question_id = returns.takeFromOtherQuestion().?;
                return .{ .takeFromOtherQuestion = question_id };
            },
            .acceptFromThirdParty => @panic("TODO"),
            else => @panic("TODO maybe abort connection??"),
        }
    }
};

test "fromReturn" {
    {
        // .results
        var store = try capnp.SegmentStore.init(std.testing.allocator, 1024);
        defer store.deinit();

        var message = try store.rootStruct(rpc.Message.Builder, rpc.Message.Reader, rpc.Message.builder_trait);
        var return_ = try message.@"return"();
        const payload = try return_.results();
        const content = try payload.content();
        var bootstrap = try content.@"struct"(rpc.Bootstrap.Builder, rpc.Bootstrap.Reader, rpc.Bootstrap.builder_trait);
        bootstrap.questionId(1234);

        const segments = store.asSegements();
        const message_reader = try segments.rootStruct(rpc.Message.Reader, rpc.Message.reader_trait);
        const returns = (try message_reader.@"return"()).?;

        switch (Adapter.fromReturn(&returns, rpc.Bootstrap.reader_trait)) {
            .result => |value| try std.testing.expectEqual(@as(u32, 1234), value.questionId()),
            else => return error.UnexpectedReturnTag,
        }
    }

    {
        // .exception
        var store = try capnp.SegmentStore.init(std.testing.allocator, 1024);
        defer store.deinit();

        var message = try store.rootStruct(rpc.Message.Builder, rpc.Message.Reader, rpc.Message.builder_trait);
        var return_ = try message.@"return"();
        const exception = try return_.exception();
        try exception.reason("something went wrong");

        const segments = store.asSegements();
        const message_reader = try segments.rootStruct(rpc.Message.Reader, rpc.Message.reader_trait);
        const returns = (try message_reader.@"return"()).?;

        switch (Adapter.fromReturn(&returns, rpc.Bootstrap.reader_trait)) {
            .exception => |reason| try std.testing.expectEqualStrings("something went wrong", reason),
            else => return error.UnexpectedReturnTag,
        }
    }

    {
        // .takeFromOtherQuestion
        var store = try capnp.SegmentStore.init(std.testing.allocator, 1024);
        defer store.deinit();

        var message = try store.rootStruct(rpc.Message.Builder, rpc.Message.Reader, rpc.Message.builder_trait);
        var return_ = try message.@"return"();
        return_.takeFromOtherQuestion(1234);

        const segments = store.asSegements();
        const message_reader = try segments.rootStruct(rpc.Message.Reader, rpc.Message.reader_trait);
        const returns = (try message_reader.@"return"()).?;

        switch (Adapter.fromReturn(&returns, rpc.Bootstrap.reader_trait)) {
            .takeFromOtherQuestion => |v| try std.testing.expectEqual(@as(u32, 1234), v),
            else => return error.UnexpectedReturnTag,
        }
    }

    {
        // .canceled
        var store = try capnp.SegmentStore.init(std.testing.allocator, 1024);
        defer store.deinit();

        var message = try store.rootStruct(rpc.Message.Builder, rpc.Message.Reader, rpc.Message.builder_trait);
        var return_ = try message.@"return"();
        return_.canceled();

        const segments = store.asSegements();
        const message_reader = try segments.rootStruct(rpc.Message.Reader, rpc.Message.reader_trait);
        const returns = (try message_reader.@"return"()).?;

        switch (Adapter.fromReturn(&returns, rpc.Bootstrap.reader_trait)) {
            .canceled => {},
            else => return error.UnexpectedReturnTag,
        }
    }
}
