const std = @import("std");
const testing = std.testing;

pub const WriteError = error{
    InsufficientSpace,
    LengthOverflow,
};

pub const Writer = struct {
    buffer: []u8,
    position: usize = 0,

    pub fn remaining(self: *const Writer) usize {
        return self.buffer.len - self.position;
    }

    pub fn written(self: *const Writer) []const u8 {
        return self.buffer[0..self.position];
    }

    pub fn writeBytes(self: *Writer, bytes: []const u8) WriteError!void {
        if (self.remaining() < bytes.len) return WriteError.InsufficientSpace;

        defer self.position += bytes.len;

        @memcpy(self.buffer[self.position..][0..bytes.len], bytes);
    }

    pub fn writeInt(self: *Writer, comptime T: type, value: T) WriteError!void {
        if (self.remaining() < @sizeOf(T)) return WriteError.InsufficientSpace;

        defer self.position += @sizeOf(T);

        std.mem.writeInt(T, self.buffer[self.position..][0..@sizeOf(T)], value, .little);
    }

    pub fn writeBool(self: *Writer, value: bool) WriteError!void {
        try self.writeInt(u8, @intFromBool(value));
    }

    pub fn writeString(self: *Writer, value: []const u8) WriteError!void {
        if (value.len > std.math.maxInt(u32)) return WriteError.LengthOverflow;

        if (self.remaining() < @sizeOf(u32) or value.len > self.remaining() - @sizeOf(u32))
            return WriteError.InsufficientSpace;

        try self.writeInt(u32, @intCast(value.len));

        try self.writeBytes(value);
    }
};

// TEST

test "writeBytes appends and written exposes only the used bytes" {
    var buf: [5]u8 = undefined;
    var w: Writer = .{ .buffer = &buf };

    try testing.expectEqual(0, w.written().len);

    try w.writeBytes("a");
    try w.writeBytes("bc");

    try testing.expectEqualSlices(u8, "abc", w.written());
    try testing.expect(w.written().ptr == buf[0..].ptr);
    try testing.expectEqual(2, w.remaining());
}

test "writeBytes rejects overflow without a partial write" {
    var buf = "a..".*;
    var w: Writer = .{ .buffer = &buf, .position = 1 };

    try testing.expectError(error.InsufficientSpace, w.writeBytes("bcd"));
    try testing.expectEqual(1, w.position);
    try testing.expectEqualSlices(u8, "a..", &buf);
}

test "writeInt encodes little-endian integers" {
    var buf: [15]u8 = undefined;
    var w: Writer = .{ .buffer = &buf };

    try w.writeInt(u8, 0xff);
    try w.writeInt(u16, 0x1234);
    try w.writeInt(u32, 0x12345678);
    try w.writeInt(u64, 0x0123456789abcdef);

    const expected = "\xff" ++
        "\x34\x12" ++
        "\x78\x56\x34\x12" ++
        "\xef\xcd\xab\x89\x67\x45\x23\x01";

    try testing.expectEqualSlices(u8, expected, w.written());
    try testing.expectEqual(0, w.remaining());
}

test "writeInt rejects a buffer one byte too short" {
    var buf = "...".*;
    var w: Writer = .{ .buffer = &buf };

    try testing.expectError(error.InsufficientSpace, w.writeInt(u32, 42));
    try testing.expectEqual(0, w.position);
    try testing.expectEqualSlices(u8, "...", &buf);
}

test "writeBool encodes false and true as one byte each" {
    var buf: [2]u8 = undefined;
    var w: Writer = .{ .buffer = &buf };

    try w.writeBool(false);
    try w.writeBool(true);

    try testing.expectEqualSlices(u8, "\x00\x01", w.written());
}

test "writeString prefixes each string with its byte length" {
    var buf: [17]u8 = undefined;
    var w: Writer = .{ .buffer = &buf };

    try w.writeString("zig");
    try w.writeString("λ");
    try w.writeString("");

    const expected = "\x03\x00\x00\x00zig" ++
        "\x02\x00\x00\x00λ" ++
        "\x00\x00\x00\x00";

    try testing.expectEqualSlices(u8, expected, w.written());
}

test "writeString leaves the prefix untouched when the body cannot fit" {
    var buf = "x.....".*;
    var w: Writer = .{ .buffer = &buf, .position = 1 };

    try testing.expectError(error.InsufficientSpace, w.writeString("zig"));
    try testing.expectEqual(1, w.position);
    try testing.expectEqualSlices(u8, "x.....", &buf);
}
