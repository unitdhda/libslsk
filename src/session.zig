const testing = @import("std").testing;
const server = @import("protocol/root.zig").server;

pub const State = enum {
    disconnected,
    authenticating,
    ready,
    closing,
};

pub const SessionError = error{
    InvalidState,
    UnexpectedMessage,
};

pub const Input = union(enum) {
    connected: server.Login,
    received: server.Inbound,
    disconnect,
    disconnected,

    get_user_status: []const u8,
    set_status: server.SetStatus,
};

pub const Action = union(enum) {
    send: server.Outbound,
    close,
};

pub const Event = union(enum) {
    logged_in: server.LoginResponse.Success,
    login_rejected: server.LoginResponse.Rejected,
    user_status: server.UserStatus,
    relogged,
    disconnected,
};

pub const Output = struct {
    actions: [2]?Action = .{ null, null },
    event: ?Event = null,
};

pub const Session = struct {
    state: State = .disconnected,
    listen_port: ?u16 = null,
    initial_status: server.SetStatus = .online,

    pub fn step(
        self: *Session,
        input: Input,
    ) SessionError!Output {
        return switch (input) {
            .connected => |credentials| self.onConnected(credentials),
            .received => |message| self.onMessage(message),
            .disconnect => self.disconnect(),
            .disconnected => self.onDisconnected(),
            .get_user_status => |username| self.getUserStatus(username),
            .set_status => |status| self.setStatus(status),
        };
    }

    fn onConnected(self: *Session, credentials: server.Login) SessionError!Output {
        if (self.state != .disconnected) return SessionError.InvalidState;

        self.state = .authenticating;

        return Output{
            .actions = .{
                .{ .send = .{ .login = credentials } },
                null,
            },
        };
    }

    fn onMessage(self: *Session, message: server.Inbound) SessionError!Output {
        return switch (message) {
            .login_response => |response| self.onLoginResponse(response),
            .relogged => self.onRelogged(),
            .user_status => |status| self.onUserStatus(status),
            .unknown => .{},
        };
    }

    fn onLoginResponse(self: *Session, response: server.LoginResponse) SessionError!Output {
        if (self.state != .authenticating)
            return SessionError.UnexpectedMessage;

        switch (response) {
            .success => |success| {
                self.state = .ready;
                var output: Output = .{
                    .event = .{ .logged_in = success },
                };
                const status: Action = .{
                    .send = .{ .set_status = self.initial_status },
                };
                if (self.listen_port) |port| {
                    output.actions = .{
                        Action{ .send = .{ .set_wait_port = .{ .port = port } } },
                        status,
                    };
                } else {
                    output.actions = .{ status, null };
                }
                return output;
            },
            .rejected => |rejected| {
                self.state = .closing;
                return .{
                    .actions = .{
                        .close,
                        null,
                    },
                    .event = .{ .login_rejected = rejected },
                };
            },
        }
    }

    fn onRelogged(self: *Session) SessionError!Output {
        if (self.state != .ready) return SessionError.UnexpectedMessage;
        self.state = .closing;
        return .{
            .actions = .{ .close, null },
            .event = .relogged,
        };
    }

    fn onUserStatus(self: *Session, status: server.UserStatus) SessionError!Output {
        if (self.state != .ready) return SessionError.UnexpectedMessage;

        return .{
            .event = .{ .user_status = status },
        };
    }

    fn disconnect(self: *Session) SessionError!Output {
        if (self.state != .ready) return SessionError.InvalidState;

        self.state = .closing;

        return Output{
            .actions = .{ .close, null },
        };
    }

    fn onDisconnected(self: *Session) Output {
        if (self.state == .disconnected)
            return Output{};
        self.state = .disconnected;

        return Output{
            .event = .disconnected,
        };
    }

    fn getUserStatus(
        self: *const Session,
        username: []const u8,
    ) SessionError!Output {
        if (self.state != .ready) return SessionError.InvalidState;

        return Output{
            .actions = .{
                .{ .send = .{ .get_user_status = .{ .username = username } } },
                null,
            },
        };
    }

    fn setStatus(
        self: *const Session,
        status: server.SetStatus,
    ) SessionError!Output {
        if (self.state != .ready) return SessionError.InvalidState;

        return Output{
            .actions = .{
                .{ .send = .{ .set_status = status } },
                null,
            },
        };
    }
};

// TEST

fn expectStep(
    s: *Session,
    input: Input,
    state: State,
    output: Output,
) !void {
    const actual = try s.step(input);

    try testing.expectEqual(state, s.state);
    try testing.expectEqualDeep(output, actual);
}

const test_login: server.Login = .{
    .username = "alice",
    .password = "password",
};

const test_success: server.LoginResponse.Success = .{
    .motd = "hello",
    .ip = 0x7f000001,
    .checksum = "5f4dcc3b5aa765d61d8327deb882cf99",
    .supporter = true,
};

const login_ok: Input = .{
    .received = .{
        .login_response = .{ .success = test_success },
    },
};

test "connection sends login and successful login configures the session" {
    var s: Session = .{
        .listen_port = 2234,
        .initial_status = .away,
    };

    try testing.expectEqual(State.disconnected, s.state);

    try expectStep(&s, .{ .connected = test_login }, .authenticating, .{
        .actions = .{
            .{ .send = .{ .login = test_login } },
            null,
        },
    });

    try expectStep(&s, login_ok, .ready, .{
        .actions = .{
            .{ .send = .{ .set_wait_port = .{ .port = 2234 } } },
            .{ .send = .{ .set_status = .away } },
        },
        .event = .{ .logged_in = test_success },
    });
}

test "login without a listener sends only the default status" {
    var s: Session = .{ .state = .authenticating };

    try expectStep(&s, login_ok, .ready, .{
        .actions = .{
            .{ .send = .{ .set_status = .online } },
            null,
        },
        .event = .{ .logged_in = test_success },
    });
}

test "login rejection preserves the reason and requests close" {
    var s: Session = .{ .state = .authenticating };

    const rejection: server.LoginResponse.Rejected = .{
        .reason = "INVALIDUSERNAME",
        .detail = "Nick too long.",
    };

    try expectStep(&s, .{
        .received = .{
            .login_response = .{ .rejected = rejection },
        },
    }, .closing, .{
        .actions = .{ .close, null },
        .event = .{ .login_rejected = rejection },
    });
}

test "relogged requests close and reports the reason" {
    var s: Session = .{ .state = .ready };

    try expectStep(&s, .{ .received = .relogged }, .closing, .{
        .actions = .{ .close, null },
        .event = .relogged,
    });
}

test "disconnect waits for the transport to confirm closure" {
    var s: Session = .{ .state = .ready };

    try expectStep(&s, .disconnect, .closing, .{
        .actions = .{ .close, null },
    });

    try expectStep(&s, .disconnected, .disconnected, .{
        .event = .disconnected,
    });
}

test "connection loss during login or after login resets the session" {
    for ([_]State{ .authenticating, .ready }) |state| {
        var s: Session = .{ .state = state };

        try expectStep(&s, .disconnected, .disconnected, .{
            .event = .disconnected,
        });
    }
}

test "invalid transitions leave the session unchanged" {
    var s: Session = .{ .state = .ready };

    try testing.expectError(
        SessionError.InvalidState,
        s.step(.{ .connected = test_login }),
    );

    try testing.expectError(
        SessionError.UnexpectedMessage,
        s.step(login_ok),
    );

    try testing.expectEqual(State.ready, s.state);
}

test "unknown server messages are ignored" {
    var s: Session = .{ .state = .ready };

    try expectStep(&s, .{
        .received = .{
            .unknown = .{ .code = 0xdeadbeef, .payload = "raw" },
        },
    }, .ready, .{});
}

test "get_user_status sends status request" {
    var s: Session = .{ .state = .ready };

    try expectStep(&s, .{ .get_user_status = "bob" }, .ready, .{
        .actions = .{
            .{ .send = .{ .get_user_status = .{ .username = "bob" } } },
            null,
        },
    });
}

test "set_status sends away and online statuses" {
    var s: Session = .{ .state = .ready };

    for ([_]server.SetStatus{ .away, .online }) |status| {
        try expectStep(&s, .{ .set_status = status }, .ready, .{
            .actions = .{
                .{ .send = .{ .set_status = status } },
                null,
            },
        });
    }
}

test "received user status emits event" {
    var s: Session = .{ .state = .ready };

    const status: server.UserStatus = .{
        .username = "bob",
        .status = .online,
        .privileged = true,
    };

    try expectStep(&s, .{ .received = .{ .user_status = status } }, .ready, .{
        .event = .{ .user_status = status },
    });
}

test "status commands require ready state" {
    for ([_]State{ .disconnected, .authenticating, .closing }) |state| {
        var s: Session = .{ .state = state };

        try testing.expectError(
            SessionError.InvalidState,
            s.step(.{ .get_user_status = "bob" }),
        );

        try testing.expectError(
            SessionError.InvalidState,
            s.step(.{ .set_status = .away }),
        );

        try testing.expectEqual(state, s.state);
    }
}

test "user status during authentication is unexpected" {
    var s: Session = .{ .state = .authenticating };

    try testing.expectError(
        SessionError.UnexpectedMessage,
        s.step(.{
            .received = .{
                .user_status = .{
                    .username = "bob",
                    .status = .online,
                    .privileged = false,
                },
            },
        }),
    );

    try testing.expectEqual(State.authenticating, s.state);
}

test "disconnected resets an active session" {
    inline for (.{ .authenticating, .ready, .closing }) |state| {
        var s: Session = .{ .state = state };

        const output = try s.step(.disconnected);

        try testing.expect(s.state == .disconnected);
        try testing.expect(output.event != null);
        try testing.expect(output.event.? == .disconnected);
        try testing.expect(output.actions[0] == null);
        try testing.expect(output.actions[1] == null);
    }
}

test "disconnected is idempotent" {
    var s: Session = .{};

    const output = try s.step(.disconnected);

    try testing.expect(s.state == .disconnected);
    try testing.expect(output.event == null);
    try testing.expect(output.actions[0] == null);
    try testing.expect(output.actions[1] == null);
}
