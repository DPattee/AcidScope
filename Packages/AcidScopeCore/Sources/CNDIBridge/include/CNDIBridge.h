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

// MARK: - NDI Receiver (Audio-Only)

typedef struct AcidScopeNDIReceiver *acidscope_ndi_receiver_t;

typedef enum acidscope_ndi_capture_result_t {
    ACIDSCOPE_NDI_CAPTURE_NONE = 0,
    ACIDSCOPE_NDI_CAPTURE_AUDIO = 1,
    ACIDSCOPE_NDI_CAPTURE_STATUS_CHANGE = 2,
    ACIDSCOPE_NDI_CAPTURE_ERROR = 3,
    ACIDSCOPE_NDI_CAPTURE_OTHER = 4
} acidscope_ndi_capture_result_t;

typedef struct acidscope_ndi_audio_frame_t {
    int32_t sample_rate;
    int32_t channels;
    int32_t sample_count;
    int32_t channel_stride_bytes;
    const float *planar_data;
} acidscope_ndi_audio_frame_t;

acidscope_ndi_receiver_t acidscope_ndi_receiver_create_audio_only(
    const char *source_name,
    const char *source_url,
    const char *receiver_name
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

#ifdef __cplusplus
}
#endif

#endif
