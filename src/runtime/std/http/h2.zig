const std = @import("std");

pub const Session = opaque {};

pub const data_deferred: isize = -1;
pub const data_error: isize = -2;

pub const default_max_header_list_size: u32 = 64 * 1024;
pub const default_initial_window_size: u32 = 256 * 1024;
pub const default_connection_window_size: u32 = 1024 * 1024;
pub const default_max_concurrent_streams: u32 = 100;

pub const client_preface = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";

pub const HeaderCategory = enum(u8) {
    request = 0,
    response = 1,
    push_response = 2,
    headers = 3,
    _,
};

pub const ErrorCode = struct {
    pub const no_error: u32 = 0x0;
    pub const protocol_error: u32 = 0x1;
    pub const internal_error: u32 = 0x2;
    pub const flow_control_error: u32 = 0x3;
    pub const settings_timeout: u32 = 0x4;
    pub const stream_closed: u32 = 0x5;
    pub const frame_size_error: u32 = 0x6;
    pub const refused_stream: u32 = 0x7;
    pub const cancel: u32 = 0x8;
    pub const compression_error: u32 = 0x9;
    pub const connect_error: u32 = 0xa;
    pub const enhance_your_calm: u32 = 0xb;
    pub const inadequate_security: u32 = 0xc;
    pub const http_1_1_required: u32 = 0xd;
};

pub const Header = extern struct {
    name: [*]const u8,
    name_len: usize,
    value: [*]const u8,
    value_len: usize,

    pub fn init(name: []const u8, value: []const u8) Header {
        return .{
            .name = name.ptr,
            .name_len = name.len,
            .value = value.ptr,
            .value_len = value.len,
        };
    }
};

pub const Callbacks = extern struct {
    on_begin_headers: ?*const fn (ctx: ?*anyopaque, stream_id: i32, category: u8) callconv(.c) c_int = null,
    on_header: ?*const fn (ctx: ?*anyopaque, stream_id: i32, name: [*]const u8, name_len: usize, value: [*]const u8, value_len: usize) callconv(.c) c_int = null,
    on_headers_complete: ?*const fn (ctx: ?*anyopaque, stream_id: i32, category: u8, is_end_stream: c_int) callconv(.c) c_int = null,
    on_data_chunk: ?*const fn (ctx: ?*anyopaque, stream_id: i32, data: [*]const u8, len: usize) callconv(.c) c_int = null,
    on_data_end: ?*const fn (ctx: ?*anyopaque, stream_id: i32) callconv(.c) c_int = null,
    on_stream_close: ?*const fn (ctx: ?*anyopaque, stream_id: i32, error_code: u32) callconv(.c) c_int = null,
    on_goaway: ?*const fn (ctx: ?*anyopaque, last_stream_id: i32, error_code: u32) callconv(.c) c_int = null,
    on_rst_stream: ?*const fn (ctx: ?*anyopaque, stream_id: i32, error_code: u32) callconv(.c) c_int = null,
    on_frame_not_send: ?*const fn (ctx: ?*anyopaque, stream_id: i32, is_headers_too_large: c_int) callconv(.c) void = null,
    on_data_source_read: ?*const fn (ctx: ?*anyopaque, stream_id: i32, buf: [*]u8, length: usize, out_is_eof: *c_int) callconv(.c) isize = null,
};

pub extern fn dusky_h2_client_new(
    callbacks: *const Callbacks,
    ctx: ?*anyopaque,
    max_header_list_size: u32,
    initial_window_size: u32,
    conn_window_size: u32,
) ?*Session;

pub extern fn dusky_h2_server_new(
    callbacks: *const Callbacks,
    ctx: ?*anyopaque,
    max_concurrent_streams: u32,
    max_header_list_size: u32,
    initial_window_size: u32,
    conn_window_size: u32,
) ?*Session;

pub extern fn dusky_h2_session_free(session: *Session) void;
pub extern fn dusky_h2_mem_recv(session: *Session, data: [*]const u8, len: usize) isize;
pub extern fn dusky_h2_mem_send(session: *Session, out_data: *[*]const u8) isize;
pub extern fn dusky_h2_want_read(session: *const Session) c_int;
pub extern fn dusky_h2_want_write(session: *const Session) c_int;
pub extern fn dusky_h2_submit_request(session: *Session, headers: ?[*]const Header, header_count: usize, has_body: c_int) i32;
pub extern fn dusky_h2_submit_response(session: *Session, stream_id: i32, headers: ?[*]const Header, header_count: usize, has_body: c_int) c_int;
pub extern fn dusky_h2_submit_headers(session: *Session, stream_id: i32, headers: ?[*]const Header, header_count: usize, is_end_stream: c_int) c_int;
pub extern fn dusky_h2_resume_data(session: *Session, stream_id: i32) c_int;
pub extern fn dusky_h2_submit_rst_stream(session: *Session, stream_id: i32, error_code: u32) c_int;
pub extern fn dusky_h2_submit_shutdown_notice(session: *Session) c_int;
pub extern fn dusky_h2_submit_goaway(session: *Session, last_stream_id: i32, error_code: u32) c_int;
pub extern fn dusky_h2_consume(session: *Session, stream_id: i32, size: usize) c_int;
pub extern fn dusky_h2_remote_max_concurrent_streams(session: *const Session) u32;
pub extern fn dusky_h2_last_proc_stream_id(session: *const Session) i32;
