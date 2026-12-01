//! Reusable capabilities for RPC tests.
//!
//! Fixtures that need per-test state are structs (not globals) so the state can
//! live on the test's stack. Call `init` before handing `capability()` to a
//! connection.
const h = @import("harness.zig");

pub const echo = h.echo;
pub const echo2 = h.echo2;

/// A provider with a handful of methods used across tests:
///
/// - 0: echo the text parameter
/// - 1: return the caller's own capability (`receiverHosted`)
/// - 2: return a fresh `echo2` capability
/// - 3: echo the text and also advertise a fresh `echo2` capability
pub const Provider = struct {
    calls: usize = 0,
    result_export: u32 = 0,
    iface: h.Interface = undefined,

    pub fn init(self: *Provider) void {
        self.* = .{};
        self.iface = .{
            .id = h.echo_id,
            .dispatch = dispatch,
            .context = self,
        };
    }

    pub fn capability(self: *Provider) h.LocalCapability {
        return self.iface.capability();
    }

    fn dispatch(context: ?*anyopaque, method_id: u16, call: *h.Call) void {
        const self: *Provider = @ptrCast(@alignCast(context.?));
        self.calls += 1;

        switch (method_id) {
            0 => {
                const text = call.text() catch |err| return call.failFromError(err);
                call.replyText(text) catch |err| call.failFromError(err);
            },
            1 => {
                const caller = call.paramCap(0) catch |err| return call.failFromError(err);
                if (caller.tag != .senderHosted) return call.fail(.failed, "ExpectedSenderHosted");
                call.replyReceiverHosted(caller.id) catch |err| call.failFromError(err);
            },
            2 => self.result_export = call.replyCap(echo2.capability()) catch |err| return call.failFromError(err),
            3 => {
                const text = call.text() catch |err| return call.failFromError(err);
                self.result_export = call.replyTextWithCap(text, echo2.capability()) catch |err| return call.failFromError(err);
            },
            else => call.fail(.unimplemented, "MethodNotFound"),
        }
    }
};
