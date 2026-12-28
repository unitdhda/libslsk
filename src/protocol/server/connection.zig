const std = @import("std");
const testing = std.testing;

const wire = @import("../../wire/root.zig");
const Writer = wire.Writer;
const WriteError = wire.WriteError;

pub const SetWaitPort = struct {
    port: u16,
    obfuscated_port: ?u16 = null,

    pub fn write(self: SetWaitPort, w: *Writer) WriteError!void {
        try w.writeInt(u32, self.port);
        if (self.obfuscated_port) |port| {
            try w.writeInt(u32, 1);
            try w.writeInt(u32, port);
        }
    }
};

//TEST

test "SetWaitPort writes listening port" {
    var buffer: [4]u8 = undefined;
    var w: Writer = .{ .buffer = &buffer };

    const request: SetWaitPort = .{ .port = 2234 };

    try request.write(&w);

    try testing.expectEqualSlices(u8, "\xba\x08\x00\x00", w.written());
    try testing.expectEqual(0, w.remaining());
}

test "SetWaitPort writes optional obfuscated port" {
    var buffer: [12]u8 = undefined;
    var w: Writer = .{ .buffer = &buffer };

    const request: SetWaitPort = .{
        .port = 2234,
        .obfuscated_port = 2235,
    };

    try request.write(&w);

    const expected = "\xba\x08\x00\x00" ++
        "\x01\x00\x00\x00" ++
        "\xbb\x08\x00\x00";

    try testing.expectEqualSlices(u8, expected, w.written());
    try testing.expectEqual(0, w.remaining());
}

test "SetWaitPort rejects insufficient space" {
    var buffer: [3]u8 = undefined;
    var w: Writer = .{ .buffer = &buffer };

    const request: SetWaitPort = .{ .port = 2234 };

    try testing.expectError(
        WriteError.InsufficientSpace,
        request.write(&w),
    );
}
