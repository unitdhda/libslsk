const std = @import("std");
const testing = std.testing;

pub const ReadError = error{
    UnexpectedEndOfBuffer,
    InvalidBoolean,
};

pub const Reader = struct {
    buffer: []const u8,
    position: usize = 0,

    pub fn remaining(self: *const Reader) usize {
        return self.buffer.len - self.position;
    }

    pub fn readBytes(self: *Reader, len: usize) ReadError![]const u8 {
        if (self.remaining() < len) return error.UnexpectedEndOfBuffer;

        defer self.position += len;

        return self.buffer[self.position .. self.position + len];
    }

    pub fn skip(self: *Reader, len: usize) ReadError!void {
        if (self.remaining() < len) return error.UnexpectedEndOfBuffer;

        self.position += len;
    }

    pub fn readInt(self: *Reader, comptime T: type) ReadError!T {
        const bytes = try self.readBytes(@sizeOf(T));

        return std.mem.readInt(T, bytes[0..@sizeOf(T)], .little);
    }

    pub fn readBool(self: *Reader) ReadError!bool {
        const start = self.position;
        errdefer self.position = start;

        switch (try self.readInt(u8)) {
            1 => {
                return true;
            },
            0 => {
                return false;
            },
            else => {
                return ReadError.InvalidBoolean;
            },
        }
    }

    pub fn readString(self: *Reader) ReadError![]const u8 {
        const start = self.position;
        errdefer self.position = start;

        const len = try readInt(self, u32);

        return try self.readBytes(len);
    }
};

// TEST

test "readBytes advances cursor and returns borrowed slice" {
    const input: []const u8 = "abcdef";
    var r: Reader = .{ .buffer = input };

    const bytes = try r.readBytes(3);

    try testing.expectEqualSlices(u8, "abc", bytes);
    try testing.expect(bytes.ptr == input.ptr);
    try testing.expectEqual(3, r.remaining());
}

test "readBytes rejects buffer overflow" {
    var r: Reader = .{ .buffer = "abc", .position = 1 };

    try testing.expectError(error.UnexpectedEndOfBuffer, r.readBytes(3));
    try testing.expectEqual(1, r.position);
}

test "readInt decodes little-endian integers" {
    var r: Reader = .{
        .buffer = "\xff" ++
            "\x34\x12" ++
            "\x78\x56\x34\x12" ++
            "\xef\xcd\xab\x89\x67\x45\x23\x01",
    };

    try testing.expectEqual(0xff, try r.readInt(u8));
    try testing.expectEqual(0x1234, try r.readInt(u16));
    try testing.expectEqual(0x12345678, try r.readInt(u32));
    try testing.expectEqual(0x0123456789abcdef, try r.readInt(u64));
    try testing.expectEqual(0, r.remaining());
}

test "readBool accepts valid values and rejects invalid ones" {
    var r: Reader = .{ .buffer = "\x00\x01\x02" };

    try testing.expectEqual(false, try r.readBool());
    try testing.expectEqual(true, try r.readBool());
    try testing.expectError(error.InvalidBoolean, r.readBool());
    try testing.expectEqual(2, r.position);
}

test "readString decodes length-prefixed strings" {
    var r: Reader = .{
        .buffer = "\x03\x00\x00\x00zig" ++
            "\x02\x00\x00\x00λ" ++
            "\x00\x00\x00\x00",
    };

    try testing.expectEqualStrings("zig", try r.readString());
    try testing.expectEqualStrings("λ", try r.readString());
    try testing.expectEqualStrings("", try r.readString());
    try testing.expectEqual(0, r.remaining());
}

test "readString rolls back on truncated input" {
    var r: Reader = .{
        .buffer = "_\x03\x00\x00\x00ab",
        .position = 1,
    };

    try testing.expectError(error.UnexpectedEndOfBuffer, r.readString());
    try testing.expectEqual(1, r.position);
}

test "skip respects buffer boundaries" {
    var r: Reader = .{ .buffer = "abc" };

    try r.skip(2);
    try testing.expectError(error.UnexpectedEndOfBuffer, r.skip(2));
    try testing.expectEqual(2, r.position);

    try r.skip(1);
    try testing.expectEqual(0, r.remaining());
}
