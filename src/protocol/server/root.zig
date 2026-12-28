const testing = @import("std").testing;

const wire = @import("../../wire/root.zig");
const Reader = wire.Reader;
const ReadError = wire.ReadError;
const Writer = wire.Writer;
const WriteError = wire.WriteError;
const ServerFrame = wire.Frame(u32);

const login = @import("login.zig");
const status = @import("status.zig");
const connection = @import("connection.zig");

pub const Login = login.Login;
pub const LoginResponse = login.LoginResponse;

pub const Status = status.Status;
pub const GetUserStatus = status.GetUserStatus;
pub const SetStatus = status.SetStatus;
pub const UserStatus = status.UserStatus;
pub const SetWaitPort = connection.SetWaitPort;

pub const Code = enum(u32) {
    login = 1,
    set_wait_port = 2,
    get_user_status = 7,
    set_status = 28,
    relogged = 41,
    _,
};

pub const DecodeError = ReadError || error{
    InvalidPayload,
};

pub const Outbound = union(enum) {
    login: Login,
    set_wait_port: SetWaitPort,
    get_user_status: GetUserStatus,
    set_status: SetStatus,
};

pub const Inbound = union(enum) {
    login_response: LoginResponse,
    user_status: UserStatus,
    relogged: void,
    unknown: ServerFrame,
};

pub fn encode(
    message: Outbound,
    buffer: []u8,
) WriteError!ServerFrame {
    var writer: Writer = .{
        .buffer = buffer,
    };
    switch (message) {
        inline else => |request, tag| {
            const code: Code = @field(Code, @tagName(tag));

            try request.write(&writer);

            return .{
                .code = @backingInt(code),
                .payload = writer.written(),
            };
        },
    }
}

pub fn decode(
    frame: ServerFrame,
) DecodeError!Inbound {
    var reader: Reader = .{
        .buffer = frame.payload,
    };
    const code: Code = @fromBackingInt(frame.code);
    const message: Inbound = switch (code) {
        .login => .{
            .login_response = try LoginResponse.read(&reader),
        },
        .get_user_status => .{
            .user_status = try UserStatus.read(&reader),
        },
        .relogged => .relogged,
        else => return .{ .unknown = frame },
    };

    if (reader.remaining() > 0) return DecodeError.InvalidPayload;

    return message;
}

//TEST

test {
    _ = status;
    _ = login;
    _ = connection;
}

test "encode dispatches outbound messages" {
    var buffer: [128]u8 = undefined;

    const status_frame = try encode(.{
        .get_user_status = .{ .username = "zig" },
    }, &buffer);

    try testing.expectEqual(7, status_frame.code);
    try testing.expectEqualSlices(
        u8,
        "\x03\x00\x00\x00zig",
        status_frame.payload,
    );

    const login_frame = try encode(.{
        .login = .{
            .username = "username",
            .password = "password",
        },
    }, &buffer);

    try testing.expectEqual(1, login_frame.code);
    try testing.expectEqual(68, login_frame.payload.len);

    const port_frame = try encode(.{
        .set_wait_port = .{ .port = 2234 },
    }, &buffer);

    try testing.expectEqual(2, port_frame.code);
    try testing.expectEqualSlices(
        u8,
        "\xba\x08\x00\x00",
        port_frame.payload,
    );

    const set_status_frame = try encode(.{
        .set_status = .away,
    }, &buffer);

    try testing.expectEqual(28, set_status_frame.code);
    try testing.expectEqualSlices(
        u8,
        "\x01\x00\x00\x00",
        set_status_frame.payload,
    );
}

test "decode dispatches inbound messages" {
    const status_message = try decode(.{
        .code = 7,
        .payload = "\x03\x00\x00\x00zig" ++
            "\x02\x00\x00\x00\x01",
    });

    try testing.expect(status_message == .user_status);

    const login_message = try decode(.{
        .code = 1,
        .payload = "\x00\x0b\x00\x00\x00INVALIDPASS",
    });

    try testing.expect(login_message == .login_response);
}

test "decode preserves unknown messages" {
    const message = try decode(.{
        .code = 0xdeadbeef,
        .payload = "raw",
    });

    try testing.expect(message == .unknown);
    try testing.expectEqual(0xdeadbeef, message.unknown.code);
    try testing.expectEqualStrings("raw", message.unknown.payload);
}

test "decode rejects trailing bytes" {
    try testing.expectError(
        DecodeError.InvalidPayload,
        decode(.{
            .code = 7,
            .payload = "\x03\x00\x00\x00zig" ++
                "\x02\x00\x00\x00\x01" ++
                "\xff",
        }),
    );
}

test "decode relogged" {
    const message = try decode(.{
        .code = 41,
        .payload = "",
    });

    try testing.expect(message == .relogged);
}

test "decode rejects non-empty relogged payload" {
    try testing.expectError(
        DecodeError.InvalidPayload,
        decode(.{
            .code = 41,
            .payload = "\x00",
        }),
    );
}
