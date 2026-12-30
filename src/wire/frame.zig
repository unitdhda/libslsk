const std = @import("std");
const testing = std.testing;
const Reader = @import("reader.zig").Reader;
const ReadError = @import("reader.zig").ReadError;
const Writer = @import("writer.zig").Writer;
const WriteError = @import("writer.zig").WriteError;

pub const FrameError = error{
    InvalidLength,
    FrameTooLarge,
};

pub fn Frame(comptime Code: type) type {
    if (Code != u8 and Code != u32)
        @compileError("expected u8 or u32");

    return struct {
        const Self = @This();

        code: Code,
        payload: []const u8 = "",

        pub const header_size = @sizeOf(u32) + @sizeOf(Code);

        pub fn read(
            r: *Reader,
            max_len: u32,
        ) (ReadError || FrameError)!Self {
            const start = r.position;
            errdefer r.position = start;

            const len = try r.readInt(u32);
            if (len < @sizeOf(Code)) return FrameError.InvalidLength;
            if (len > max_len) return FrameError.FrameTooLarge;

            const code = try r.readInt(Code);
            const payload = try r.readBytes(len - @sizeOf(Code));

            return .{
                .code = code,
                .payload = payload,
            };
        }

        pub fn writeHeader(
            self: Self,
            w: *Writer,
        ) WriteError!void {
            if (self.payload.len > std.math.maxInt(u32) - @sizeOf(Code))
                return WriteError.LengthOverflow;
            if (w.remaining() < header_size)
                return WriteError.InsufficientSpace;

            const len: u32 = @intCast(self.payload.len + @sizeOf(Code));
            try w.writeInt(u32, len);
            try w.writeInt(Code, self.code);
        }

        pub fn write(
            self: Self,
            w: *Writer,
        ) WriteError!void {
            if (w.remaining() < header_size or self.payload.len > w.remaining() - header_size) return WriteError.InsufficientSpace;

            try self.writeHeader(w);
            try w.writeBytes(self.payload);
        }
    };
}

//TEST

const room_list = "\x04\x00\x00\x00\x40\x00\x00\x00";

test "write encodes a RoomList request" {
    var buf: [8]u8 = undefined;
    var w: Writer = .{ .buffer = &buf };
    const frame: Frame(u32) = .{ .code = 64 };

    try frame.write(&w);

    try testing.expectEqualSlices(u8, room_list, w.written());
}

test "read consumes one frame and borrows its payload" {
    const input: []const u8 =
        "\x06\x00\x00\x00\x78\x56\x34\x12hi" ++ room_list;

    var r: Reader = .{ .buffer = input };

    const first = try Frame(u32).read(&r, 6);

    try testing.expectEqual(0x12345678, first.code);
    try testing.expectEqualSlices(u8, "hi", first.payload);
    try testing.expect(first.payload.ptr == input[8..].ptr);
    try testing.expectEqual(8, r.remaining());

    const second = try Frame(u32).read(&r, 6);

    try testing.expectEqual(64, second.code);
    try testing.expectEqual(0, second.payload.len);
    try testing.expectEqual(0, r.remaining());
}

test "peer init uses a one-byte code" {
    const input = "\x05\x00\x00\x00\x00\x78\x56\x34\x12";
    var r: Reader = .{ .buffer = input };

    const frame = try Frame(u8).read(&r, 5);

    try testing.expectEqual(0, frame.code);
    try testing.expectEqualSlices(u8, "\x78\x56\x34\x12", frame.payload);

    var buf: [9]u8 = undefined;
    var w: Writer = .{ .buffer = &buf };

    try frame.write(&w);

    try testing.expectEqualSlices(u8, input, w.written());
}

test "read rolls back on every incomplete prefix, code or payload" {
    const input: []const u8 = "_\x06\x00\x00\x00\x01\x00\x00\x00hi";

    for (1..input.len) |end| {
        var r: Reader = .{
            .buffer = input[0..end],
            .position = 1,
        };

        try testing.expectError(
            ReadError.UnexpectedEndOfBuffer,
            Frame(u32).read(&r, 6),
        );
        try testing.expectEqual(1, r.position);
    }
}

test "read rejects a length smaller than the code" {
    var r: Reader = .{ .buffer = "\x03\x00\x00\x00" };

    try testing.expectError(
        FrameError.InvalidLength,
        Frame(u32).read(&r, 64),
    );
    try testing.expectEqual(0, r.position);
}

test "read rejects oversized frames before waiting for the body" {
    var r: Reader = .{ .buffer = "\x41\x00\x00\x00" };

    try testing.expectError(
        FrameError.FrameTooLarge,
        Frame(u32).read(&r, 64),
    );
    try testing.expectEqual(0, r.position);
}

test "write leaves the entire buffer unchanged when one byte short" {
    var buf = "x.........".*;
    var w: Writer = .{ .buffer = &buf, .position = 1 };
    const frame: Frame(u32) = .{
        .code = 1,
        .payload = "hi",
    };

    try testing.expectError(
        WriteError.InsufficientSpace,
        frame.write(&w),
    );
    try testing.expectEqual(1, w.position);
    try testing.expectEqualSlices(u8, "x.........", &buf);
}
