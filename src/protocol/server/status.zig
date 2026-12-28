const testing = @import("std").testing;
const wire = @import("../../wire/root.zig");

const Reader = wire.Reader;
const ReadError = wire.ReadError;
const Writer = wire.Writer;
const WriteError = wire.WriteError;

pub const Status = enum(u32) {
    offline = 0,
    away = 1,
    online = 2,
    _,
};

pub const GetUserStatus = struct {
    username: []const u8,

    pub fn write(
        self: GetUserStatus,
        w: *Writer,
    ) WriteError!void {
        try w.writeString(self.username);
    }
};

pub const SetStatus = enum(i32) {
    away = 1,
    online = 2,

    pub fn write(self: SetStatus, w: *Writer) WriteError!void {
        try w.writeInt(i32, @backingInt(self));
    }
};

pub const UserStatus = struct {
    username: []const u8,
    status: Status,
    privileged: bool,

    pub fn read(
        r: *Reader,
    ) ReadError!UserStatus {
        const username: []const u8 = try r.readString();
        const status: Status = @fromBackingInt(try r.readInt(u32));
        const privileged: bool = try r.readBool();

        return .{
            .username = username,
            .status = status,
            .privileged = privileged,
        };
    }
};

//TEST

test "GetUserStatus writes username" {
    var buffer: [7]u8 = undefined;
    var w: Writer = .{ .buffer = &buffer };

    const request: GetUserStatus = .{ .username = "zig" };
    try request.write(&w);

    try testing.expectEqualSlices(u8, "\x03\x00\x00\x00zig", w.written());
    try testing.expectEqual(0, w.remaining());
}

test "GetUserStatus rejects insufficient space" {
    var buffer: [6]u8 = undefined;
    var w: Writer = .{ .buffer = &buffer };

    const request: GetUserStatus = .{ .username = "zig" };

    try testing.expectError(WriteError.InsufficientSpace, request.write(&w));
    try testing.expectEqual(0, w.position);
}

test "UserStatus reads username, status and privileged flag" {
    const payload: []const u8 = "\x03\x00\x00\x00zig" ++
        "\x02\x00\x00\x00" ++
        "\x01";

    var r: Reader = .{ .buffer = payload };

    const response = try UserStatus.read(&r);

    try testing.expectEqualStrings("zig", response.username);
    try testing.expect(response.username.ptr == payload[4..].ptr);
    try testing.expectEqual(Status.online, response.status);
    try testing.expect(response.privileged);
    try testing.expectEqual(0, r.remaining());
}

test "UserStatus handles unknown status and malformed payloads" {
    const payload = "\x03\x00\x00\x00zig" ++
        "\x63\x00\x00\x00";

    var r: Reader = .{ .buffer = payload ++ "\x00" };

    const response = try UserStatus.read(&r);

    try testing.expectEqual(99, @backingInt(response.status));
    try testing.expect(!response.privileged);

    r = .{ .buffer = payload };

    try testing.expectError(
        ReadError.UnexpectedEndOfBuffer,
        UserStatus.read(&r),
    );

    r = .{ .buffer = payload ++ "\x02" };

    try testing.expectError(
        ReadError.InvalidBoolean,
        UserStatus.read(&r),
    );
}

test "SetStatus writes away and online" {
    var buffer: [8]u8 = undefined;
    var w: Writer = .{ .buffer = &buffer };

    try SetStatus.away.write(&w);
    try SetStatus.online.write(&w);

    const expected = "\x01\x00\x00\x00" ++
        "\x02\x00\x00\x00";

    try testing.expectEqualSlices(u8, expected, w.written());
    try testing.expectEqual(0, w.remaining());
}

test "SetStatus rejects insufficient space" {
    var buffer: [3]u8 = undefined;
    var w: Writer = .{ .buffer = &buffer };

    try testing.expectError(
        WriteError.InsufficientSpace,
        SetStatus.online.write(&w),
    );

    try testing.expectEqual(0, w.position);
}
