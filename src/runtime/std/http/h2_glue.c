#define NGHTTP2_STATICLIB 1

#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>

#include <nghttp2/nghttp2.h>

#define DUSKY_H2_DATA_DEFERRED (-1)
#define DUSKY_H2_DATA_ERROR (-2)

#define DUSKY_H2_MAX_DEFLATE_DYNAMIC_TABLE_SIZE 4096
#define DUSKY_H2_MAX_OUTBOUND_ACK 1000
#define DUSKY_H2_MAX_SETTINGS 32
#define DUSKY_H2_MAX_CONTINUATIONS 8
#define DUSKY_H2_RESET_BURST 1000
#define DUSKY_H2_RESET_RATE 33

typedef struct {
    const uint8_t *name;
    size_t name_len;
    const uint8_t *value;
    size_t value_len;
} DuskyH2Header;

typedef struct {
    int (*on_begin_headers)(void *ctx, int32_t stream_id, uint8_t category);
    int (*on_header)(void *ctx, int32_t stream_id, const uint8_t *name, size_t name_len, const uint8_t *value, size_t value_len);
    int (*on_headers_complete)(void *ctx, int32_t stream_id, uint8_t category, int is_end_stream);
    int (*on_data_chunk)(void *ctx, int32_t stream_id, const uint8_t *data, size_t len);
    int (*on_data_end)(void *ctx, int32_t stream_id);
    int (*on_stream_close)(void *ctx, int32_t stream_id, uint32_t error_code);
    int (*on_goaway)(void *ctx, int32_t last_stream_id, uint32_t error_code);
    int (*on_rst_stream)(void *ctx, int32_t stream_id, uint32_t error_code);
    void (*on_frame_not_send)(void *ctx, int32_t stream_id, int is_headers_too_large);
    ptrdiff_t (*on_data_source_read)(void *ctx, int32_t stream_id, uint8_t *buf, size_t length, int *out_is_eof);
} DuskyH2Callbacks;

typedef struct {
    nghttp2_session *session;
    DuskyH2Callbacks callbacks;
    void *ctx;
    uint8_t pending_headers_cat;
    int pending_headers_end_stream;
} DuskyH2Session;

static int on_begin_headers_cb(nghttp2_session *session, const nghttp2_frame *frame, void *user_data) {
    (void)session;
    DuskyH2Session *self = (DuskyH2Session *)user_data;
    if (frame->hd.type != NGHTTP2_HEADERS) {
        return 0;
    }
    if (self->callbacks.on_begin_headers == NULL) {
        return 0;
    }
    int status = self->callbacks.on_begin_headers(self->ctx, frame->hd.stream_id, (uint8_t)frame->headers.cat);
    return status == 0 ? 0 : NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
}

static int on_header_cb(
    nghttp2_session *session,
    const nghttp2_frame *frame,
    const uint8_t *name,
    size_t name_len,
    const uint8_t *value,
    size_t value_len,
    uint8_t flags,
    void *user_data
) {
    (void)session;
    (void)flags;
    DuskyH2Session *self = (DuskyH2Session *)user_data;
    int is_headers = frame->hd.type == NGHTTP2_HEADERS || frame->hd.type == NGHTTP2_CONTINUATION;
    if (!is_headers) {
        return 0;
    }
    if (self->callbacks.on_header == NULL) {
        return 0;
    }
    int status = self->callbacks.on_header(self->ctx, frame->hd.stream_id, name, name_len, value, value_len);
    return status == 0 ? 0 : NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
}

static int on_frame_recv_cb(nghttp2_session *session, const nghttp2_frame *frame, void *user_data) {
    (void)session;
    DuskyH2Session *self = (DuskyH2Session *)user_data;
    if (frame->hd.type == NGHTTP2_HEADERS) {
        self->pending_headers_cat = (uint8_t)frame->headers.cat;
        self->pending_headers_end_stream = (frame->hd.flags & NGHTTP2_FLAG_END_STREAM) != 0 ? 1 : 0;
        if ((frame->hd.flags & NGHTTP2_FLAG_END_HEADERS) == 0) {
            return 0;
        }
        if (self->callbacks.on_headers_complete == NULL) {
            return 0;
        }
        int status = self->callbacks.on_headers_complete(self->ctx, frame->hd.stream_id, self->pending_headers_cat, self->pending_headers_end_stream);
        return status == 0 ? 0 : NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
    }
    if (frame->hd.type == NGHTTP2_CONTINUATION) {
        if ((frame->hd.flags & NGHTTP2_FLAG_END_HEADERS) == 0) {
            return 0;
        }
        if (self->callbacks.on_headers_complete == NULL) {
            return 0;
        }
        int status = self->callbacks.on_headers_complete(self->ctx, frame->hd.stream_id, self->pending_headers_cat, self->pending_headers_end_stream);
        return status == 0 ? 0 : NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
    }
    if (frame->hd.type == NGHTTP2_DATA) {
        if ((frame->hd.flags & NGHTTP2_FLAG_END_STREAM) == 0) {
            return 0;
        }
        if (self->callbacks.on_data_end == NULL) {
            return 0;
        }
        int status = self->callbacks.on_data_end(self->ctx, frame->hd.stream_id);
        return status == 0 ? 0 : NGHTTP2_ERR_CALLBACK_FAILURE;
    }
    if (frame->hd.type == NGHTTP2_GOAWAY) {
        if (self->callbacks.on_goaway == NULL) {
            return 0;
        }
        int status = self->callbacks.on_goaway(self->ctx, frame->goaway.last_stream_id, frame->goaway.error_code);
        return status == 0 ? 0 : NGHTTP2_ERR_CALLBACK_FAILURE;
    }
    if (frame->hd.type == NGHTTP2_RST_STREAM) {
        if (self->callbacks.on_rst_stream == NULL) {
            return 0;
        }
        int status = self->callbacks.on_rst_stream(self->ctx, frame->hd.stream_id, frame->rst_stream.error_code);
        return status == 0 ? 0 : NGHTTP2_ERR_CALLBACK_FAILURE;
    }
    return 0;
}

static int on_data_chunk_recv_cb(
    nghttp2_session *session,
    uint8_t flags,
    int32_t stream_id,
    const uint8_t *data,
    size_t len,
    void *user_data
) {
    (void)session;
    (void)flags;
    DuskyH2Session *self = (DuskyH2Session *)user_data;
    if (self->callbacks.on_data_chunk == NULL) {
        return 0;
    }
    int status = self->callbacks.on_data_chunk(self->ctx, stream_id, data, len);
    return status == 0 ? 0 : NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
}

static int on_stream_close_cb(nghttp2_session *session, int32_t stream_id, uint32_t error_code, void *user_data) {
    (void)session;
    DuskyH2Session *self = (DuskyH2Session *)user_data;
    if (self->callbacks.on_stream_close == NULL) {
        return 0;
    }
    int status = self->callbacks.on_stream_close(self->ctx, stream_id, error_code);
    return status == 0 ? 0 : NGHTTP2_ERR_CALLBACK_FAILURE;
}

static nghttp2_ssize data_source_read_cb(
    nghttp2_session *session,
    int32_t stream_id,
    uint8_t *buf,
    size_t length,
    uint32_t *data_flags,
    nghttp2_data_source *source,
    void *user_data
) {
    (void)session;
    (void)source;
    DuskyH2Session *self = (DuskyH2Session *)user_data;
    if (self->callbacks.on_data_source_read == NULL) {
        *data_flags |= NGHTTP2_DATA_FLAG_EOF;
        return 0;
    }
    int is_eof = 0;
    ptrdiff_t count = self->callbacks.on_data_source_read(self->ctx, stream_id, buf, length, &is_eof);
    if (count == DUSKY_H2_DATA_DEFERRED) {
        return NGHTTP2_ERR_DEFERRED;
    }
    if (count < 0) {
        return NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
    }
    if (is_eof) {
        *data_flags |= NGHTTP2_DATA_FLAG_EOF;
    }
    return count;
}

static int on_frame_not_send_cb(
    nghttp2_session *session,
    const nghttp2_frame *frame,
    int lib_error_code,
    void *user_data
) {
    (void)session;
    DuskyH2Session *self = (DuskyH2Session *)user_data;
    if (frame->hd.type != NGHTTP2_HEADERS || frame->hd.stream_id <= 0) {
        return 0;
    }
    if (self->callbacks.on_frame_not_send == NULL) {
        return 0;
    }
    int is_headers_too_large = (lib_error_code == NGHTTP2_ERR_HEADER_COMP || lib_error_code == NGHTTP2_ERR_FRAME_SIZE_ERROR) ? 1 : 0;
    self->callbacks.on_frame_not_send(self->ctx, frame->hd.stream_id, is_headers_too_large);
    return 0;
}

static int configure_callbacks(nghttp2_session_callbacks **out_callbacks) {
    if (nghttp2_session_callbacks_new(out_callbacks) != 0) {
        return -1;
    }
    nghttp2_session_callbacks_set_on_begin_headers_callback(*out_callbacks, on_begin_headers_cb);
    nghttp2_session_callbacks_set_on_header_callback(*out_callbacks, on_header_cb);
    nghttp2_session_callbacks_set_on_frame_recv_callback(*out_callbacks, on_frame_recv_cb);
    nghttp2_session_callbacks_set_on_data_chunk_recv_callback(*out_callbacks, on_data_chunk_recv_cb);
    nghttp2_session_callbacks_set_on_stream_close_callback(*out_callbacks, on_stream_close_cb);
    nghttp2_session_callbacks_set_on_frame_not_send_callback(*out_callbacks, on_frame_not_send_cb);
    return 0;
}

static int configure_options(nghttp2_option **out_option) {
    if (nghttp2_option_new(out_option) != 0) {
        return -1;
    }
    nghttp2_option_set_no_auto_window_update(*out_option, 1);
    nghttp2_option_set_max_deflate_dynamic_table_size(*out_option, DUSKY_H2_MAX_DEFLATE_DYNAMIC_TABLE_SIZE);
    nghttp2_option_set_max_outbound_ack(*out_option, DUSKY_H2_MAX_OUTBOUND_ACK);
    nghttp2_option_set_max_settings(*out_option, DUSKY_H2_MAX_SETTINGS);
    nghttp2_option_set_stream_reset_rate_limit(*out_option, DUSKY_H2_RESET_BURST, DUSKY_H2_RESET_RATE);
    nghttp2_option_set_max_continuations(*out_option, DUSKY_H2_MAX_CONTINUATIONS);
    nghttp2_option_set_no_closed_streams(*out_option, 1);
    return 0;
}

static DuskyH2Session *create_session(
    int is_server,
    const DuskyH2Callbacks *callbacks,
    void *ctx,
    uint32_t max_concurrent_streams,
    uint32_t max_header_list_size,
    uint32_t initial_window_size,
    uint32_t conn_window_size
) {
    DuskyH2Session *self = (DuskyH2Session *)calloc(1, sizeof(DuskyH2Session));
    if (self == NULL) {
        return NULL;
    }
    self->callbacks = *callbacks;
    self->ctx = ctx;

    nghttp2_session_callbacks *ng_callbacks = NULL;
    nghttp2_option *ng_option = NULL;
    if (configure_callbacks(&ng_callbacks) != 0 || configure_options(&ng_option) != 0) {
        nghttp2_session_callbacks_del(ng_callbacks);
        nghttp2_option_del(ng_option);
        free(self);
        return NULL;
    }

    int rc = is_server
        ? nghttp2_session_server_new2(&self->session, ng_callbacks, self, ng_option)
        : nghttp2_session_client_new2(&self->session, ng_callbacks, self, ng_option);
    nghttp2_session_callbacks_del(ng_callbacks);
    nghttp2_option_del(ng_option);
    if (rc != 0) {
        free(self);
        return NULL;
    }

    nghttp2_settings_entry settings[4];
    size_t setting_count = 0;
    if (is_server) {
        settings[setting_count++] = (nghttp2_settings_entry){NGHTTP2_SETTINGS_MAX_CONCURRENT_STREAMS, max_concurrent_streams};
    } else {
        settings[setting_count++] = (nghttp2_settings_entry){NGHTTP2_SETTINGS_ENABLE_PUSH, 0};
    }
    settings[setting_count++] = (nghttp2_settings_entry){NGHTTP2_SETTINGS_MAX_HEADER_LIST_SIZE, max_header_list_size};
    settings[setting_count++] = (nghttp2_settings_entry){NGHTTP2_SETTINGS_INITIAL_WINDOW_SIZE, initial_window_size};

    if (nghttp2_submit_settings(self->session, NGHTTP2_FLAG_NONE, settings, setting_count) != 0) {
        nghttp2_session_del(self->session);
        free(self);
        return NULL;
    }
    if (nghttp2_session_set_local_window_size(self->session, NGHTTP2_FLAG_NONE, 0, (int32_t)conn_window_size) != 0) {
        nghttp2_session_del(self->session);
        free(self);
        return NULL;
    }
    return self;
}

DuskyH2Session *dusky_h2_client_new(
    const DuskyH2Callbacks *callbacks,
    void *ctx,
    uint32_t max_header_list_size,
    uint32_t initial_window_size,
    uint32_t conn_window_size
) {
    return create_session(0, callbacks, ctx, 0, max_header_list_size, initial_window_size, conn_window_size);
}

DuskyH2Session *dusky_h2_server_new(
    const DuskyH2Callbacks *callbacks,
    void *ctx,
    uint32_t max_concurrent_streams,
    uint32_t max_header_list_size,
    uint32_t initial_window_size,
    uint32_t conn_window_size
) {
    return create_session(1, callbacks, ctx, max_concurrent_streams, max_header_list_size, initial_window_size, conn_window_size);
}

void dusky_h2_session_free(DuskyH2Session *self) {
    if (self == NULL) {
        return;
    }
    if (self->session != NULL) {
        nghttp2_session_del(self->session);
    }
    free(self);
}

ptrdiff_t dusky_h2_mem_recv(DuskyH2Session *self, const uint8_t *data, size_t len) {
    return nghttp2_session_mem_recv2(self->session, data, len);
}

ptrdiff_t dusky_h2_mem_send(DuskyH2Session *self, const uint8_t **out_data) {
    return nghttp2_session_mem_send2(self->session, out_data);
}

int dusky_h2_want_read(const DuskyH2Session *self) {
    return nghttp2_session_want_read(self->session);
}

int dusky_h2_want_write(const DuskyH2Session *self) {
    return nghttp2_session_want_write(self->session);
}

static nghttp2_nv *build_nva(const DuskyH2Header *headers, size_t count) {
    if (count == 0) {
        return NULL;
    }
    nghttp2_nv *nva = (nghttp2_nv *)malloc(count * sizeof(nghttp2_nv));
    if (nva == NULL) {
        return NULL;
    }
    for (size_t i = 0; i < count; i++) {
        nva[i].name = (uint8_t *)headers[i].name;
        nva[i].namelen = headers[i].name_len;
        nva[i].value = (uint8_t *)headers[i].value;
        nva[i].valuelen = headers[i].value_len;
        nva[i].flags = NGHTTP2_NV_FLAG_NONE;
    }
    return nva;
}

int32_t dusky_h2_submit_request(
    DuskyH2Session *self,
    const DuskyH2Header *headers,
    size_t header_count,
    int has_body
) {
    nghttp2_nv *nva = build_nva(headers, header_count);
    if (header_count > 0 && nva == NULL) {
        return NGHTTP2_ERR_NOMEM;
    }
    nghttp2_data_provider2 provider = {0};
    provider.read_callback = data_source_read_cb;
    int32_t stream_id = nghttp2_submit_request2(
        self->session,
        NULL,
        nva,
        header_count,
        has_body ? &provider : NULL,
        NULL
    );
    free(nva);
    return stream_id;
}

int dusky_h2_submit_response(
    DuskyH2Session *self,
    int32_t stream_id,
    const DuskyH2Header *headers,
    size_t header_count,
    int has_body
) {
    nghttp2_nv *nva = build_nva(headers, header_count);
    if (header_count > 0 && nva == NULL) {
        return NGHTTP2_ERR_NOMEM;
    }
    nghttp2_data_provider2 provider = {0};
    provider.read_callback = data_source_read_cb;
    int rc = nghttp2_submit_response2(
        self->session,
        stream_id,
        nva,
        header_count,
        has_body ? &provider : NULL
    );
    free(nva);
    return rc;
}

int dusky_h2_submit_headers(
    DuskyH2Session *self,
    int32_t stream_id,
    const DuskyH2Header *headers,
    size_t header_count,
    int is_end_stream
) {
    nghttp2_nv *nva = build_nva(headers, header_count);
    if (header_count > 0 && nva == NULL) {
        return NGHTTP2_ERR_NOMEM;
    }
    uint8_t flags = is_end_stream ? NGHTTP2_FLAG_END_STREAM : NGHTTP2_FLAG_NONE;
    int32_t rc = nghttp2_submit_headers(self->session, flags, stream_id, NULL, nva, header_count, NULL);
    free(nva);
    return rc < 0 ? rc : 0;
}

int dusky_h2_resume_data(DuskyH2Session *self, int32_t stream_id) {
    return nghttp2_session_resume_data(self->session, stream_id);
}

int dusky_h2_submit_rst_stream(DuskyH2Session *self, int32_t stream_id, uint32_t error_code) {
    return nghttp2_submit_rst_stream(self->session, NGHTTP2_FLAG_NONE, stream_id, error_code);
}

int dusky_h2_submit_shutdown_notice(DuskyH2Session *self) {
    return nghttp2_submit_shutdown_notice(self->session);
}

int dusky_h2_submit_goaway(DuskyH2Session *self, int32_t last_stream_id, uint32_t error_code) {
    return nghttp2_submit_goaway(self->session, NGHTTP2_FLAG_NONE, last_stream_id, error_code, NULL, 0);
}

int dusky_h2_consume(DuskyH2Session *self, int32_t stream_id, size_t size) {
    return nghttp2_session_consume(self->session, stream_id, size);
}

uint32_t dusky_h2_remote_max_concurrent_streams(const DuskyH2Session *self) {
    return nghttp2_session_get_remote_settings(self->session, NGHTTP2_SETTINGS_MAX_CONCURRENT_STREAMS);
}

int32_t dusky_h2_last_proc_stream_id(const DuskyH2Session *self) {
    return nghttp2_session_get_last_proc_stream_id(self->session);
}
