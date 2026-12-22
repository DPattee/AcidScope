#ifndef ACIDSCOPE_CPROJECTM_BRIDGE_H
#define ACIDSCOPE_CPROJECTM_BRIDGE_H

#include <IOSurface/IOSurface.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct AcidScopePMContext AcidScopePMContext;

/// Callback invoked when libprojectM fails to load/compile a preset.
typedef void (*AcidScopePMPresetFailedCallback)(
    const char *preset_filename,
    const char *message,
    void *user_data
);

/// Callback invoked when libprojectM requests a preset switch (timer or hard cut).
typedef void (*AcidScopePMPresetRequestedCallback)(
    bool is_hard_cut,
    void *user_data
);

#define ACIDSCOPE_PM_POOL_SIZE 4

/// Creates an offscreen OpenGL 4.1 Core CGLContext, an IOSurface-backed GL_TEXTURE_RECTANGLE FBO,
/// and initializes a libprojectM v4.2 instance bound to that context.
/// Returns NULL on failure and writes a diagnostic message to `error_out` if provided.
AcidScopePMContext *acidscope_pm_create(
    uint32_t width,
    uint32_t height,
    char *error_out,
    size_t error_out_len
);

/// Destroys the projectM instance, FBO, IOSurface, and CGLContext.
void acidscope_pm_destroy(AcidScopePMContext *ctx);

/// Resizes the IOSurface-backed FBO and updates projectM window size.
bool acidscope_pm_resize(AcidScopePMContext *ctx, uint32_t width, uint32_t height);

/// Returns the latest rendered IOSurfaceRef (not retained; valid until next resize or destroy).
IOSurfaceRef acidscope_pm_get_iosurface(AcidScopePMContext *ctx);

/// Returns the IOSurfaceRef at the given quad-buffer pool slot (0..<ACIDSCOPE_PM_POOL_SIZE).
IOSurfaceRef acidscope_pm_get_iosurface_at(AcidScopePMContext *ctx, int32_t slot);

/// Returns the pool size (always ACIDSCOPE_PM_POOL_SIZE).
int32_t acidscope_pm_get_pool_size(void);

/// Returns the index of the most recently rendered slot (0..<ACIDSCOPE_PM_POOL_SIZE).
int32_t acidscope_pm_get_latest_slot(AcidScopePMContext *ctx);

/// Monotonically incremented whenever the IOSurface pool is reallocated (e.g. resize).
uint64_t acidscope_pm_get_generation(AcidScopePMContext *ctx);

uint32_t acidscope_pm_get_width(AcidScopePMContext *ctx);
uint32_t acidscope_pm_get_height(AcidScopePMContext *ctx);

/// Returns the OpenGL renderer string (e.g. "Apple M2 Max") or "" if unavailable.
const char *acidscope_pm_get_gl_renderer(AcidScopePMContext *ctx);

/// Returns the libprojectM runtime version string (caller must NOT free).
const char *acidscope_pm_get_version(AcidScopePMContext *ctx);

/// Registers a preset-switch failure callback.
void acidscope_pm_set_preset_failed_callback(
    AcidScopePMContext *ctx,
    AcidScopePMPresetFailedCallback callback,
    void *user_data
);

/// Registers a preset-switch requested callback.
void acidscope_pm_set_preset_requested_callback(
    AcidScopePMContext *ctx,
    AcidScopePMPresetRequestedCallback callback,
    void *user_data
);

/// Loads a `.milk` preset file from disk.
void acidscope_pm_load_preset_file(
    AcidScopePMContext *ctx,
    const char *path,
    bool smooth_transition
);

/// Loads a `.milk` preset from UTF-8 text in memory.
void acidscope_pm_load_preset_data(
    AcidScopePMContext *ctx,
    const char *data,
    bool smooth_transition
);

/// Feeds interleaved stereo Float32 PCM frames (LRLRLR...).
void acidscope_pm_add_pcm_float_stereo(
    AcidScopePMContext *ctx,
    const float *samples,
    uint32_t frame_count
);

/// Engine parameter controls.
void acidscope_pm_set_fps(AcidScopePMContext *ctx, int32_t fps);
void acidscope_pm_set_mesh_size(AcidScopePMContext *ctx, size_t width, size_t height);
void acidscope_pm_set_preset_duration(AcidScopePMContext *ctx, double seconds);
void acidscope_pm_set_soft_cut_duration(AcidScopePMContext *ctx, double seconds);
void acidscope_pm_set_beat_sensitivity(AcidScopePMContext *ctx, float sensitivity);
void acidscope_pm_set_hard_cut_enabled(AcidScopePMContext *ctx, bool enabled);
void acidscope_pm_set_hard_cut_sensitivity(AcidScopePMContext *ctx, float sensitivity);
void acidscope_pm_set_hard_cut_duration(AcidScopePMContext *ctx, double seconds);
void acidscope_pm_set_preset_locked(AcidScopePMContext *ctx, bool locked);
void acidscope_pm_set_aspect_correction(AcidScopePMContext *ctx, bool enabled);

/// Renders one frame directly into the specified pool slot (0..<ACIDSCOPE_PM_POOL_SIZE),
/// unbinds the FBO, and finishes GL GPU commands before returning so Metal readers see coherent pixels.
bool acidscope_pm_render_to_slot(AcidScopePMContext *ctx, int32_t slot);

/// Renders one frame directly into the next pool IOSurface-backed FBO slot via
/// `projectm_opengl_render_frame_fbo` and waits for GPU completion.
/// Returns the rendered slot index (0..<ACIDSCOPE_PM_POOL_SIZE), or -1 on error.
int32_t acidscope_pm_render_next_slot(AcidScopePMContext *ctx);

/// Renders one frame directly into the IOSurface-backed FBO via `projectm_opengl_render_frame_fbo`
/// and waits for GPU completion so CPU/Metal readers see consistent pixels.
bool acidscope_pm_render_frame(AcidScopePMContext *ctx);

/// Counts pixels with any RGB channel > threshold inside the current IOSurface (BGRA8).
/// Also writes the max channel sum across sampled pixels if `max_luma_out` is non-null.
size_t acidscope_pm_count_non_black_pixels(
    AcidScopePMContext *ctx,
    uint8_t threshold,
    uint32_t *max_rgb_sum_out
);

#ifdef __cplusplus
}
#endif

#endif
