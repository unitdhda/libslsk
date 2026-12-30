const std = @import("std");
const testing = std.testing;
const net = std.Io.net;

const slsk = @import("libslsk");
const wire = slsk.wire;
const server = slsk.protocol.server;
const session = slsk.session;

const FrameError = wire.FrameError;

const LoginError = error{
    MissingUsername,
    MissingPassword,
};

fn loadLogin(
    env: *const std.process.Environ.Map,
) LoginError!server.Login {
    const username = env.get("SLSK_USERNAME") orelse return LoginError.MissingUsername;
    const password = env.get("SLSK_PASSWORD") orelse return LoginError.MissingPassword;

    if (username.len == 0) return LoginError.MissingUsername;
    if (password.len == 0) return LoginError.MissingPassword;

    return server.Login{
        .username = username,
        .password = password,
    };
}

const Client = struct {
    session: slsk.session.Session = .{},
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
    target_user: []const u8,

    const header_size = ServerFrame.header_size;
    const max_payload_size = 4096;
    const max_frame_size = max_payload_size + 8;
    const max_frame_len: u32 = max_frame_size - @sizeOf(u32);

    const ClientError = error{
        LoginRejected,
        Relogged,
    };

    fn sendMessage(
        self: *Client,
        message: server.Outbound,
    ) !void {
        var buffer: [max_frame_size]u8 = undefined;

        const frame = try server.encode(message, buffer[header_size..]);

        var w = wire.Writer{ .buffer = buffer[0..wire.Frame(u32).header_size] };

        try frame.writeHeader(&w);

        try self.writer.writeAll(buffer[0 .. header_size + frame.payload.len]);
        try self.writer.flush();
    }

    fn receiveMessage(self: *Client) !server.Inbound {
        const len = try self.reader.peekInt(u32, .little);

        if (len < @sizeOf(u32)) return FrameError.InvalidLength;
        if (len > max_frame_len) return FrameError.FrameTooLarge;

        const bytes = try self.reader.take(len + @sizeOf(u32));
        var r = wire.Reader{
            .buffer = bytes,
        };
        const frame = try ServerFrame.read(&r, max_frame_len);
        return server.decode(frame);
    }

    fn processOutput(
        self: *Client,
        output: session.Output,
    ) !Next {
        var next: Next = .receive;

        for (output.actions) |maybe_action| {
            const action = maybe_action orelse continue;

            switch (action) {
                .send => |message| try self.sendMessage(message),
                .close => {
                    next = .close;
                },
            }
        }

        const event = output.event orelse return next;
        const input = (try self.handleEvent(event)) orelse return next;
        if (next == .close) return next;
        return .{ .input = input };
    }

    fn handleEvent(
        self: *const Client,
        event: session.Event,
    ) ClientError!?session.Input {
        switch (event) {
            .logged_in => |payload| {
                std.debug.print("{s}\n", .{payload.motd});
                return .{ .get_user_status = self.target_user };
            },
            .user_status => |payload| {
                if (!std.mem.eql(u8, self.target_user, payload.username)) return null;
                std.debug.print("{s} {s}\n", .{ payload.username, @tagName(payload.status) });
                return .disconnect;
            },
            .login_rejected => |rejected| {
                std.debug.print("Rejected: {s}\n", .{rejected.reason});
                return ClientError.LoginRejected;
            },
            .relogged => {
                std.debug.print("Relogged\n", .{});
                return ClientError.Relogged;
            },
            .disconnected => {
                std.debug.print("Disconnected\n", .{});
            },
        }
        return null;
    }

    fn onDisconnected(self: *Client) (session.SessionError || ClientError)!void {
        const output = try self.session.step(.disconnected);
        if (output.event) |event| {
            _ = try self.handleEvent(event);
        }
    }

    fn run(self: *Client, login: server.Login) !void {
        var next: Next = .{
            .input = .{ .connected = login },
        };

        while (true) {
            const input: session.Input = switch (next) {
                .input => |value| value,
                .receive => .{ .received = try self.receiveMessage() },
                .close => break,
            };

            const output = try self.session.step(input);
            next = try self.processOutput(output);
        }
    }
};

const Next = union(enum) {
    receive,
    input: session.Input,
    close,
};

const Command = union(enum) {
    status: []const u8,
};

// fn parseArgs(args: []const []const u8) error{InvalidArguments}!Command {}
const ServerFrame = wire.Frame(u32);

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const allocator = init.arena.allocator();

    const args = try init.minimal.args.toSlice(allocator);

    // const command = parseArgs(args) catch {
    // std.debug.print("Usage: slsk status <username>\n", .{});
    // return;
    // };
    const login = try loadLogin(init.environ_map);

    const address = try net.IpAddress.parse("127.0.0.1", 2242);

    const stream = try address.connect(io, .{
        .mode = .stream,
        .protocol = .tcp,
    });

    var read_buffer: [Client.max_frame_size]u8 = undefined;
    var write_buffer: [Client.max_frame_size]u8 = undefined;

    var reader = stream.reader(io, &read_buffer);
    var writer = stream.writer(io, &write_buffer);

    var client: Client = .{
        .reader = &reader.interface,
        .writer = &writer.interface,
        .target_user = args[2],
    };

    defer {
        stream.close(io);
        client.onDisconnected() catch |err| {
            std.debug.print("Cleanup failed: {any}\n", .{err});
        };
    }

    try client.run(login);
}

// TEST

fn testClient(
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
) Client {
    return .{
        .reader = reader,
        .writer = writer,
        .target_user = "alice",
    };
}

const test_login: server.Login = .{
    .username = "test",
    .password = "password",
};

const login_success =
    "\x32\x00\x00\x00" ++ // Frame length
    "\x01\x00\x00\x00" ++ // Login
    "\x01" ++ // Success
    "\x00\x00\x00\x00" ++ // Empty MOTD
    "\x7f\x00\x00\x01" ++ // IP
    "\x20\x00\x00\x00" ++ // Checksum length
    "00000000000000000000000000000000" ++
    "\x00"; // Supporter

test "sendMessage writes a complete server frame" {
    var buffer: [64]u8 = undefined;
    var reader: std.Io.Reader = .fixed("");
    var writer: std.Io.Writer = .fixed(&buffer);
    var client = testClient(&reader, &writer);

    try client.sendMessage(.{
        .get_user_status = .{ .username = "alice" },
    });

    try testing.expectEqualSlices(u8, &.{
        13, 0, 0, 0, // Length
        7, 0, 0, 0, // Code
        5,   0,   0,   0, // Username length
        'a', 'l', 'i', 'c',
        'e',
    }, writer.buffered());
}

test "sendMessage propagates writer errors" {
    var buffer: [1]u8 = undefined;
    var reader: std.Io.Reader = .fixed("");
    var writer: std.Io.Writer = .fixed(&buffer);
    var client = testClient(&reader, &writer);

    try testing.expectError(
        error.WriteFailed,
        client.sendMessage(.{
            .get_user_status = .{ .username = "alice" },
        }),
    );
}

test "receiveMessage consumes exactly one frame at a time" {
    var reader: std.Io.Reader = .fixed(&.{
        // Alice
        18,  0,   0,   0,
        7,   0,   0,   0,
        5,   0,   0,   0,
        'a', 'l', 'i', 'c',
        'e', 2,   0,   0,
        0,   1,

        // Bob
          16,  0,
        0,   0,   7,   0,
        0,   0,   3,   0,
        0,   0,   'b', 'o',
        'b', 1,   0,   0,
        0,   0,
    });
    var writer: std.Io.Writer = .fixed(&.{});
    var client = testClient(&reader, &writer);

    const first = try client.receiveMessage();
    try testing.expect(first == .user_status);
    try testing.expectEqualStrings("alice", first.user_status.username);

    const second = try client.receiveMessage();
    try testing.expect(second == .user_status);
    try testing.expectEqualStrings("bob", second.user_status.username);

    try testing.expectError(
        error.EndOfStream,
        client.receiveMessage(),
    );
}

test "receiveMessage rejects invalid frame lengths" {
    var reader: std.Io.Reader = .fixed(&.{ 3, 0, 0, 0 });
    var writer: std.Io.Writer = .fixed(&.{});
    var client = testClient(&reader, &writer);

    try testing.expectError(
        error.InvalidLength,
        client.receiveMessage(),
    );

    reader = .fixed(&.{ 0xff, 0xff, 0xff, 0xff });

    try testing.expectError(
        error.FrameTooLarge,
        client.receiveMessage(),
    );
}

test "processOutput waits for messages when output is empty" {
    var reader: std.Io.Reader = .fixed("");
    var writer: std.Io.Writer = .fixed(&.{});
    var client = testClient(&reader, &writer);

    const next = try client.processOutput(.{});

    try testing.expect(next == .receive);
}

test "processOutput executes send actions in order" {
    var buffer: [64]u8 = undefined;
    var reader: std.Io.Reader = .fixed("");
    var writer: std.Io.Writer = .fixed(&buffer);
    var client = testClient(&reader, &writer);

    const first: session.Action = .{
        .send = .{ .get_user_status = .{ .username = "a" } },
    };

    const second: session.Action = .{
        .send = .{ .get_user_status = .{ .username = "b" } },
    };

    const next = try client.processOutput(.{
        .actions = .{ first, second },
    });

    try testing.expect(next == .receive);

    try testing.expectEqualSlices(u8, &.{
        // First frame
        9,   0,   0, 0,
        7,   0,   0, 0,
        1,   0,   0, 0,
        'a',

        // Second frame
        9,   0, 0,
        0,   7,   0, 0,
        0,   1,   0, 0,
        0,   'b',
    }, writer.buffered());
}

test "processOutput requests connection closure" {
    var reader: std.Io.Reader = .fixed("");
    var writer: std.Io.Writer = .fixed(&.{});
    var client = testClient(&reader, &writer);

    const next = try client.processOutput(.{
        .actions = .{ .close, null },
    });

    try testing.expect(next == .close);
}

test "processOutput propagates send errors" {
    var reader: std.Io.Reader = .fixed("");
    var writer: std.Io.Writer = .fixed(&.{});
    var client = testClient(&reader, &writer);

    const action: session.Action = .{
        .send = .{ .get_user_status = .{ .username = "alice" } },
    };

    try testing.expectError(
        error.WriteFailed,
        client.processOutput(.{
            .actions = .{ action, null },
        }),
    );
}

test "handleEvent requests target user status after login" {
    var reader: std.Io.Reader = .fixed("");
    var writer: std.Io.Writer = .fixed(&.{});
    const client = testClient(&reader, &writer);

    const input = try client.handleEvent(.{
        .logged_in = .{
            .motd = "Welcome",
            .ip = 0,
            .checksum = "",
            .supporter = false,
        },
    }) orelse return error.ExpectedInput;

    try testing.expect(input == .get_user_status);
    try testing.expectEqualStrings("alice", input.get_user_status);
}

test "handleEvent requests disconnect after matching user status" {
    var reader: std.Io.Reader = .fixed("");
    var writer: std.Io.Writer = .fixed(&.{});
    const client = testClient(&reader, &writer);

    const input = try client.handleEvent(.{
        .user_status = .{
            .username = "alice",
            .status = .online,
            .privileged = false,
        },
    }) orelse return error.ExpectedInput;

    try testing.expect(input == .disconnect);
}

test "handleEvent ignores unrelated user status" {
    var reader: std.Io.Reader = .fixed("");
    var writer: std.Io.Writer = .fixed(&.{});
    const client = testClient(&reader, &writer);

    const input = try client.handleEvent(.{
        .user_status = .{
            .username = "bob",
            .status = .online,
            .privileged = false,
        },
    });

    try testing.expect(input == null);
}

test "handleEvent handles terminal events" {
    var reader: std.Io.Reader = .fixed("");
    var writer: std.Io.Writer = .fixed(&.{});
    const client = testClient(&reader, &writer);

    try testing.expectError(
        Client.ClientError.Relogged,
        client.handleEvent(.relogged),
    );

    try testing.expectError(
        Client.ClientError.LoginRejected,
        client.handleEvent(.{
            .login_rejected = .{
                .reason = "INVALIDPASS",
                .detail = null,
            },
        }),
    );

    try testing.expect(
        (try client.handleEvent(.disconnected)) == null,
    );
}

test "processOutput schedules follow-up input from event" {
    var reader: std.Io.Reader = .fixed("");
    var writer: std.Io.Writer = .fixed(&.{});
    var client = testClient(&reader, &writer);

    const next = try client.processOutput(.{
        .event = .{
            .logged_in = .{
                .motd = "Welcome",
                .ip = 0,
                .checksum = "",
                .supporter = false,
            },
        },
    });

    try testing.expect(next == .input);
    try testing.expect(next.input == .get_user_status);
    try testing.expectEqualStrings("alice", next.input.get_user_status);
}

test "run logs in, requests user status and exits" {
    const user_status =
        "\x12\x00\x00\x00" ++
        "\x07\x00\x00\x00" ++
        "\x05\x00\x00\x00" ++
        "alice" ++
        "\x02\x00\x00\x00" ++
        "\x00";

    var buffer: [1024]u8 = undefined;
    var reader: std.Io.Reader = .fixed(login_success ++ user_status);
    var writer: std.Io.Writer = .fixed(&buffer);
    var client = testClient(&reader, &writer);

    try client.run(test_login);

    try testing.expect(client.session.state == .closing);

    var r: wire.Reader = .{
        .buffer = writer.buffered(),
    };

    // Login, SetStatus, GetUserStatus
    const expected_codes = [_]u32{ 1, 28, 7 };

    for (expected_codes) |code| {
        const frame = try ServerFrame.read(
            &r,
            Client.max_frame_len,
        );

        try testing.expectEqual(code, frame.code);
    }

    try testing.expectEqual(0, r.remaining());
}

test "run propagates unexpected connection loss" {
    var buffer: [1024]u8 = undefined;
    var reader: std.Io.Reader = .fixed(login_success);
    var writer: std.Io.Writer = .fixed(&buffer);
    var client = testClient(&reader, &writer);

    try testing.expectError(
        error.EndOfStream,
        client.run(test_login),
    );
}

test "onDisconnected completes graceful disconnection" {
    var reader: std.Io.Reader = .fixed("");
    var writer: std.Io.Writer = .fixed(&.{});
    var client = testClient(&reader, &writer);

    client.session.state = .ready;

    const output = try client.session.step(.disconnect);
    const next = try client.processOutput(output);

    try testing.expect(next == .close);
    try testing.expect(client.session.state == .closing);

    try client.onDisconnected();

    try testing.expect(client.session.state == .disconnected);
}

test "session can reconnect after disconnection" {
    var reader: std.Io.Reader = .fixed("");
    var writer: std.Io.Writer = .fixed(&.{});
    var client = testClient(&reader, &writer);

    client.session.state = .closing;

    try client.onDisconnected();

    const output = try client.session.step(.{
        .connected = test_login,
    });

    try testing.expect(client.session.state == .authenticating);
    try testing.expect(output.actions[0].? == .send);
    try testing.expect(output.actions[0].?.send == .login);
}

test "connection lost during authentication" {
    var buffer: [1024]u8 = undefined;
    var reader: std.Io.Reader = .fixed("");
    var writer: std.Io.Writer = .fixed(&buffer);
    var client = testClient(&reader, &writer);

    try testing.expectError(
        error.EndOfStream,
        client.run(test_login),
    );

    try testing.expect(client.session.state == .authenticating);

    try client.onDisconnected();

    try testing.expect(client.session.state == .disconnected);
}

test "connection lost after authentication" {
    var buffer: [1024]u8 = undefined;
    var reader: std.Io.Reader = .fixed(login_success);
    var writer: std.Io.Writer = .fixed(&buffer);
    var client = testClient(&reader, &writer);

    try testing.expectError(
        error.EndOfStream,
        client.run(test_login),
    );

    try testing.expect(client.session.state == .ready);

    try client.onDisconnected();

    try testing.expect(client.session.state == .disconnected);
}

test "run returns LoginRejected on rejected login" {
    const login_rejected =
        "\x14\x00\x00\x00" ++ // Frame length
        "\x01\x00\x00\x00" ++ // Login
        "\x00" ++ // Success = false
        "\x0b\x00\x00\x00" ++ // Reason length
        "INVALIDPASS";

    var buffer: [1024]u8 = undefined;
    var reader: std.Io.Reader = .fixed(login_rejected);
    var writer: std.Io.Writer = .fixed(&buffer);
    var client = testClient(&reader, &writer);

    try testing.expectError(
        Client.ClientError.LoginRejected,
        client.run(test_login),
    );

    try testing.expect(client.session.state == .closing);

    var r: wire.Reader = .{
        .buffer = writer.buffered(),
    };

    const frame = try ServerFrame.read(
        &r,
        Client.max_frame_len,
    );

    try testing.expectEqual(@as(u32, 1), frame.code);
    try testing.expectEqual(0, r.remaining());

    try client.onDisconnected();

    try testing.expect(client.session.state == .disconnected);
}

test "run returns Relogged when logged in elsewhere" {
    const relogged =
        "\x04\x00\x00\x00" ++ // Frame length
        "\x29\x00\x00\x00"; // Relogged (41)

    var buffer: [1024]u8 = undefined;
    var reader: std.Io.Reader = .fixed(login_success ++ relogged);
    var writer: std.Io.Writer = .fixed(&buffer);
    var client = testClient(&reader, &writer);

    try testing.expectError(
        Client.ClientError.Relogged,
        client.run(test_login),
    );

    try testing.expect(client.session.state == .closing);

    try client.onDisconnected();

    try testing.expect(client.session.state == .disconnected);
}
