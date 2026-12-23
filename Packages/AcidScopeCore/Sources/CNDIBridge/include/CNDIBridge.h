#ifndef ACIDSCOPE_CNDI_BRIDGE_H
#define ACIDSCOPE_CNDI_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Loads `libndi.dylib` dynamically using `explicit_path` (if non-null) or standard search paths:
/// 1. `ACIDSCOPE_NDI_DYLIB_PATH` env var
/// 2. `<executable_dir>/../Frameworks/libndi.dylib`
/// 3. `@rpath/libndi.dylib` / `libndi.dylib`
/// 4. Repo-relative `ThirdParty/NDI/libndi.dylib`
/// 5. `/Library/NDI SDK for Apple/lib/macOS/libndi.dylib`
/// 6. `/Applications/NDI Scan Converter.app/Contents/Frameworks/libndi.dylib`
/// 7. `/Applications/NDI Virtual Input.app/Contents/Frameworks/libndi.dylib`
bool acidscope_ndi_load(const char *explicit_path, char *error_out, size_t error_out_len);

/// Returns true if `libndi.dylib` is loaded and core symbols were resolved.
bool acidscope_ndi_is_loaded(void);

/// Returns the filesystem path or install name used to load `libndi.dylib`, or "" if unloaded.
const char *acidscope_ndi_loaded_path(void);

/// Ref-counted wrapper around `NDIlib_initialize()`. Loads the runtime automatically if not yet loaded.
bool acidscope_ndi_initialize(void);

/// Ref-counted wrapper around `NDIlib_destroy()`. Destroys the underlying runtime when refcount reaches 0.
void acidscope_ndi_destroy(void);

/// Wraps `NDIlib_version()`. Returns "" if unloaded or unavailable.
const char *acidscope_ndi_version(void);

/// Wraps `NDIlib_is_supported_CPU()`.
bool acidscope_ndi_is_supported_cpu(void);

// MARK: - NDI Finder (Discovery)

typedef struct AcidScopeNDIFinder *acidscope_ndi_finder_t;

typedef struct acidscope_ndi_source_t {
    const char *name;
    const char *url_address;
} acidscope_ndi_source_t;

acidscope_ndi_finder_t acidscope_ndi_finder_create(
    bool show_local_sources,
    const char *groups,
    const char *extra_ips
);

void acidscope_ndi_finder_destroy(acidscope_ndi_finder_t finder);

bool acidscope_ndi_finder_wait(acidscope_ndi_finder_t finder, uint32_t timeout_ms);

/// Returns a pointer to a finder-owned snapshot of discovered sources.
/// Pointers remain valid until the next call to `acidscope_ndi_finder_get_sources` or `acidscope_ndi_finder_destroy`.
const acidscope_ndi_source_t *acidscope_ndi_finder_get_sources(
    acidscope_ndi_finder_t finder,
    uint32_t *out_count
);

// MARK: - NDI Receiver (Audio-Only & Video Test Helpers)

typedef struct AcidScopeNDIReceiver *acidscope_ndi_receiver_t;

typedef enum acidscope_ndi_pixel_format_t {
    ACIDSCOPE_NDI_PIXEL_UYVY = 0,
    ACIDSCOPE_NDI_PIXEL_BGRA = 1
} acidscope_ndi_pixel_format_t;

typedef enum acidscope_ndi_capture_result_t {
    ACIDSCOPE_NDI_CAPTURE_NONE = 0,
    ACIDSCOPE_NDI_CAPTURE_AUDIO = 1,
    ACIDSCOPE_NDI_CAPTURE_STATUS_CHANGE = 2,
    ACIDSCOPE_NDI_CAPTURE_ERROR = 3,
    ACIDSCOPE_NDI_CAPTURE_OTHER = 4,
    ACIDSCOPE_NDI_CAPTURE_VIDEO = 5
} acidscope_ndi_capture_result_t;

typedef struct acidscope_ndi_audio_frame_t {
    int32_t sample_rate;
    int32_t channels;
    int32_t sample_count;
    int32_t channel_stride_bytes;
    const float *planar_data;
} acidscope_ndi_audio_frame_t;

typedef struct acidscope_ndi_video_frame_t {
    int32_t width;
    int32_t height;
    int32_t line_stride_bytes;
    int32_t fps_num;
    int32_t fps_den;
    acidscope_ndi_pixel_format_t pixel_format;
    const uint8_t *data;
} acidscope_ndi_video_frame_t;

acidscope_ndi_receiver_t acidscope_ndi_receiver_create_audio_only(
    const char *source_name,
    const char *source_url,
    const char *receiver_name
);

acidscope_ndi_receiver_t acidscope_ndi_receiver_create_video(
    const char *source_name,
    const char *source_url,
    const char *receiver_name,
    bool prefer_bgra
);

void acidscope_ndi_receiver_connect(
    acidscope_ndi_receiver_t receiver,
    const char *source_name,
    const char *source_url
);

void acidscope_ndi_receiver_destroy(acidscope_ndi_receiver_t receiver);

int32_t acidscope_ndi_receiver_get_connections(acidscope_ndi_receiver_t receiver);

/// Captures an audio frame (FLTP planar float32). When returning `ACIDSCOPE_NDI_CAPTURE_AUDIO`,
/// caller MUST invoke `acidscope_ndi_receiver_free_audio(receiver)` before the next capture or destroy.
acidscope_ndi_capture_result_t acidscope_ndi_receiver_capture_audio(
    acidscope_ndi_receiver_t receiver,
    uint32_t timeout_ms,
    acidscope_ndi_audio_frame_t *out_frame
);

void acidscope_ndi_receiver_free_audio(acidscope_ndi_receiver_t receiver);

/// Captures a video frame (UYVY, BGRA, or BGRX mapped to BGRA). When returning `ACIDSCOPE_NDI_CAPTURE_VIDEO`,
/// caller MUST invoke `acidscope_ndi_receiver_free_video(receiver)` before the next capture or destroy.
acidscope_ndi_capture_result_t acidscope_ndi_receiver_capture_video(
    acidscope_ndi_receiver_t receiver,
    uint32_t timeout_ms,
    acidscope_ndi_video_frame_t *out_frame
);

void acidscope_ndi_receiver_free_video(acidscope_ndi_receiver_t receiver);

// MARK: - NDI Sender (Async Video v2 + Planar Float32 Audio v3)

typedef struct AcidScopeNDISender *acidscope_ndi_sender_t;

acidscope_ndi_sender_t acidscope_ndi_sender_create(
    const char *stream_name,
    const char *groups,
    bool clock_video,
    bool clock_audio
);

/// Flushes any in-flight async video buffer (`NULL` frame) before destroying the sender instance.
void acidscope_ndi_sender_destroy(acidscope_ndi_sender_t sender);

/// Returns the fully-qualified NDI source name (`HOST (Stream Name)`), or "" if unavailable.
const char *acidscope_ndi_sender_get_source_name(acidscope_ndi_sender_t sender);

int32_t acidscope_ndi_sender_get_connections(acidscope_ndi_sender_t sender, uint32_t timeout_ms);

/// Submits a progressive video frame asynchronously. Passing `data == NULL` flushes any
/// previously submitted async buffer so the caller may safely reuse or free it.
bool acidscope_ndi_sender_send_video_async(
    acidscope_ndi_sender_t sender,
    const uint8_t *data,
    int32_t width,
    int32_t height,
    int32_t line_stride_bytes,
    acidscope_ndi_pixel_format_t pixel_format,
    int32_t fps_num,
    int32_t fps_den
);

/// Sends a planar Float32 (FLTP) audio frame via `NDIlib_send_send_audio_v3`.
bool acidscope_ndi_sender_send_audio_planar_f32(
    acidscope_ndi_sender_t sender,
    const float *planar_data,
    int32_t sample_rate,
    int32_t channels,
    int32_t sample_count,
    int32_t channel_stride_bytes
);

#ifdef __cplusplus
}
#endif

#endif
