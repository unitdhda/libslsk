const std = @import("std");
const testing = std.testing;

const wire = @import("../../wire/root.zig");
const Reader = wire.Reader;
const ReadError = wire.ReadError;
const Writer = wire.Writer;
const WriteError = wire.WriteError;

pub const Login = struct {
    username: []const u8,
    password: []const u8,
    major_version: u32 = 177,
    minor_version: u32 = 1,

    fn checksum(self: Login) [32]u8 {
        var md5 = std.crypto.hash.Md5.init(.{});

        md5.update(self.username);
        md5.update(self.password);

        const digest = md5.finalResult();

        return std.fmt.bytesToHex(digest, .lower);
    }

    pub fn write(self: Login, w: *Writer) WriteError!void {
        try w.writeString(self.username);
        try w.writeString(self.password);
        try w.writeInt(u32, self.major_version);
        try w.writeString(&self.checksum());
        try w.writeInt(u32, self.minor_version);
    }
};

pub const LoginResponse = union(enum) {
    success: Success,
    rejected: Rejected,

    pub const Success = struct {
        motd: []const u8,
        ip: u32,
        checksum: []const u8,
        supporter: bool,
    };

    pub const Rejected = struct {
        reason: []const u8,
        detail: ?[]const u8 = null,
    };

    pub fn read(r: *Reader) ReadError!LoginResponse {
        const success = try r.readBool();

        if (success) {
            const motd = try r.readString();
            const ip = try r.readInt(u32);
            const checksum = try r.readString();
            const supporter = try r.readBool();
            return .{ .success = .{
                .motd = motd,
                .ip = ip,
                .checksum = checksum,
                .supporter = supporter,
            } };
        }

        const reason = try r.readString();

        const detail: ?[]const u8 = if (std.mem.eql(u8, reason, "INVALIDUSERNAME"))
            try r.readString()
        else
            null;

        return .{ .rejected = .{
            .reason = reason,
            .detail = detail,
        } };
    }
};

//TEST

test "Login writes credentials, versions and checksum" {
    var buffer: [68]u8 = undefined;
    var w: Writer = .{ .buffer = &buffer };

    const request: Login = .{
        .username = "username",
        .password = "password",
    };

    try request.write(&w);

    const expected = "\x08\x00\x00\x00username" ++
        "\x08\x00\x00\x00password" ++
        "\xb1\x00\x00\x00" ++
        "\x20\x00\x00\x00" ++
        "d51c9a7e9353746a6020f9602d452929" ++
        "\x01\x00\x00\x00";

    try testing.expectEqualSlices(u8, expected, w.written());
    try testing.expectEqual(0, w.remaining());
}

test "LoginResponse reads successful login" {
    var r: Reader = .{
        .buffer = "\x01" ++
            "\x05\x00\x00\x00hello" ++
            "\x01\x00\x00\x7f" ++
            "\x20\x00\x00\x00" ++
            "5f4dcc3b5aa765d61d8327deb882cf99" ++
            "\x01",
    };

    const response = try LoginResponse.read(&r);

    try testing.expect(response == .success);

    const success = response.success;

    try testing.expectEqualStrings("hello", success.motd);
    try testing.expectEqual(0x7f000001, success.ip);
    try testing.expectEqualStrings(
        "5f4dcc3b5aa765d61d8327deb882cf99",
        success.checksum,
    );
    try testing.expect(success.supporter);
    try testing.expectEqual(0, r.remaining());
}

test "LoginResponse reads rejection" {
    var r: Reader = .{
        .buffer = "\x00\x0b\x00\x00\x00INVALIDPASS",
    };

    const response = try LoginResponse.read(&r);

    try testing.expect(response == .rejected);
    try testing.expectEqualStrings("INVALIDPASS", response.rejected.reason);
    try testing.expect(response.rejected.detail == null);
    try testing.expectEqual(0, r.remaining());
}

test "LoginResponse reads rejection with detail" {
    var r: Reader = .{
        .buffer = "\x00" ++
            "\x0f\x00\x00\x00INVALIDUSERNAME" ++
            "\x0b\x00\x00\x00Nick empty.",
    };

    const response = try LoginResponse.read(&r);

    try testing.expect(response == .rejected);
    try testing.expectEqualStrings("INVALIDUSERNAME", response.rejected.reason);
    try testing.expectEqualStrings("Nick empty.", response.rejected.detail.?);
    try testing.expectEqual(0, r.remaining());
}

test "LoginResponse rejects truncated payload" {
    var r: Reader = .{
        .buffer = "\x01\x05\x00\x00\x00hello",
    };

    try testing.expectError(
        ReadError.UnexpectedEndOfBuffer,
        LoginResponse.read(&r),
    );

    r = .{
        .buffer = "\x00\x0f\x00\x00\x00INVALIDUSERNAME",
    };

    try testing.expectError(
        ReadError.UnexpectedEndOfBuffer,
        LoginResponse.read(&r),
    );
}
