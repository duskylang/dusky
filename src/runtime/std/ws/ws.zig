const IoError = @import("../io/stream_read.zig").IoError;

pub const WsError = enum {
    InvalidUrl,
    UnsupportedScheme,
    InvalidHandshake,
    UpgradeRejected,
    HostNotFound,
    ConnectionRefused,
    NetworkUnreachable,
    TimedOut,
    HandshakeFailed,
    UntrustedCertificate,
    ExpiredCertificate,
    WrongHostCertificate,
    InvalidCertificate,
    ConnectionReset,
    ProtocolError,
    InvalidUtf8,
    MessageTooLarge,
    Closed,
    Busy,
    Other,
};

pub const Opcode = enum(u4) {
    continuation = 0x0,
    text = 0x1,
    binary = 0x2,
    close = 0x8,
    ping = 0x9,
    pong = 0xA,
    _,

    pub fn isControl(self: Opcode) bool {
        return (@intFromEnum(self) & 0x8) != 0;
    }

    pub fn isKnown(self: Opcode) bool {
        return switch (self) {
            .continuation, .text, .binary, .close, .ping, .pong => true,
            _ => false,
        };
    }
};

pub const close_normal: u16 = 1000;
pub const close_protocol_error: u16 = 1002;
pub const close_invalid_payload: u16 = 1007;
pub const close_message_too_big: u16 = 1009;
pub const max_control_payload: usize = 125;

pub fn isValidCloseCode(code: u16) bool {
    if (code >= 1000 and code <= 1003) {
        return true;
    }
    if (code >= 1007 and code <= 1011) {
        return true;
    }
    return code >= 3000 and code <= 4999;
}

pub fn wsErrorFromIo(failure: IoError) WsError {
    return switch (failure) {
        .Closed => .Closed,
        .Busy => .Busy,
        .BrokenPipe, .ConnectionReset, .UnexpectedEnd => .ConnectionReset,
        .InvalidUtf8 => .InvalidUtf8,
        .TimedOut => .TimedOut,
        .HandshakeFailed => .HandshakeFailed,
        .TooLarge, .LineTooLong => .MessageTooLarge,
        .NotTerminal, .Other => .Other,
    };
}
