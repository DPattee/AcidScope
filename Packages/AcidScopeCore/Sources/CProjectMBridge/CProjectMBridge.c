#define GL_SILENCE_DEPRECATION 1

#include "CProjectMBridge.h"

#include <CoreFoundation/CoreFoundation.h>
#include <CoreVideo/CoreVideo.h>
#include <OpenGL/OpenGL.h>
#include <OpenGL/CGLIOSurface.h>
#include <OpenGL/gl3.h>
#include <libprojectM/projectM.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct AcidScopePMContext {
    CGLContextObj gl_ctx;
    projectm_handle pm;
    IOSurfaceRef surfaces[ACIDSCOPE_PM_POOL_SIZE];
    GLuint textures[ACIDSCOPE_PM_POOL_SIZE];
    GLuint fbos[ACIDSCOPE_PM_POOL_SIZE];
    GLsync fences[ACIDSCOPE_PM_POOL_SIZE];
    int32_t latest_slot;
    uint64_t generation;
    uint32_t width;
    uint32_t height;
    char renderer[256];
    char version[64];
    AcidScopePMPresetFailedCallback failed_cb;
    void *failed_user_data;
    AcidScopePMPresetRequestedCallback requested_cb;
    void *requested_user_data;
};

static inline bool ensure_current_context(AcidScopePMContext *ctx) {
    if (!ctx || !ctx->gl_ctx) return false;
    if (CGLGetCurrentContext() == ctx->gl_ctx) return true;
    return CGLSetCurrentContext(ctx->gl_ctx) == kCGLNoError;
}

static void write_err(char *buf, size_t len, const char *msg) {
    if (buf && len > 0) {
        snprintf(buf, len, "%s", msg ? msg : "unknown error");
    }
}

static void pm_failed_trampoline(const char *preset_filename, const char *message, void *user_data) {
    AcidScopePMContext *ctx = (AcidScopePMContext *)user_data;
    if (ctx && ctx->failed_cb) {
        ctx->failed_cb(preset_filename, message, ctx->failed_user_data);
    }
}

static void pm_requested_trampoline(bool is_hard_cut, void *user_data) {
    AcidScopePMContext *ctx = (AcidScopePMContext *)user_data;
    if (ctx && ctx->requested_cb) {
        ctx->requested_cb(is_hard_cut, ctx->requested_user_data);
    }
}

static IOSurfaceRef create_bgra_iosurface(uint32_t width, uint32_t height) {
    const size_t bytes_per_element = 4;
    size_t raw_bpr = (size_t)width * bytes_per_element;
    // Query platform IOSurface row alignment (at least 64 bytes for Metal/IOSurface coherence)
    size_t align = IOSurfaceGetPropertyAlignment(kIOSurfaceBytesPerRow);
    if (align < 64u) {
        align = 64u;
    }
    size_t bytes_per_row = ((raw_bpr + align - 1u) / align) * align;
    size_t alloc_size = bytes_per_row * (size_t)height;

    int32_t w = (int32_t)width;
    int32_t h = (int32_t)height;
    int32_t bpe = (int32_t)bytes_per_element;
    int32_t bpr = (int32_t)bytes_per_row;
    int32_t total = (int32_t)alloc_size;
    int32_t pixel_format = (int32_t)kCVPixelFormatType_32BGRA;

    CFNumberRef cf_w = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &w);
    CFNumberRef cf_h = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &h);
    CFNumberRef cf_bpe = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &bpe);
    CFNumberRef cf_bpr = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &bpr);
    CFNumberRef cf_size = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &total);
    CFNumberRef cf_fmt = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &pixel_format);

    const void *keys[] = {
        kIOSurfaceWidth,
        kIOSurfaceHeight,
        kIOSurfaceBytesPerElement,
        kIOSurfaceBytesPerRow,
        kIOSurfaceAllocSize,
        kIOSurfacePixelFormat
    };
    const void *values[] = {cf_w, cf_h, cf_bpe, cf_bpr, cf_size, cf_fmt};

    CFDictionaryRef props = CFDictionaryCreate(
        kCFAllocatorDefault,
        keys,
        values,
        sizeof(keys) / sizeof(keys[0]),
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks
    );

    IOSurfaceRef surface = props ? IOSurfaceCreate(props) : NULL;

    if (props) CFRelease(props);
    if (cf_w) CFRelease(cf_w);
    if (cf_h) CFRelease(cf_h);
    if (cf_bpe) CFRelease(cf_bpe);
    if (cf_bpr) CFRelease(cf_bpr);
    if (cf_size) CFRelease(cf_size);
    if (cf_fmt) CFRelease(cf_fmt);

    return surface;
}

static void destroy_pool(AcidScopePMContext *ctx) {
    for (int i = 0; i < ACIDSCOPE_PM_POOL_SIZE; ++i) {
        if (ctx->fences[i]) {
            glDeleteSync(ctx->fences[i]);
            ctx->fences[i] = NULL;
        }
        if (ctx->fbos[i]) {
            glDeleteFramebuffers(1, &ctx->fbos[i]);
            ctx->fbos[i] = 0;
        }
        if (ctx->textures[i]) {
            glDeleteTextures(1, &ctx->textures[i]);
            ctx->textures[i] = 0;
        }
        if (ctx->surfaces[i]) {
            CFRelease(ctx->surfaces[i]);
            ctx->surfaces[i] = NULL;
        }
    }
}

static bool attach_surface_fbo(AcidScopePMContext *ctx, uint32_t width, uint32_t height, char *error_out, size_t error_out_len) {
    destroy_pool(ctx);

    for (int i = 0; i < ACIDSCOPE_PM_POOL_SIZE; ++i) {
        IOSurfaceRef surface = create_bgra_iosurface(width, height);
        if (!surface) {
            destroy_pool(ctx);
            write_err(error_out, error_out_len, "IOSurfaceCreate failed");
            return false;
        }

        GLuint tex = 0;
        glGenTextures(1, &tex);
        glBindTexture(GL_TEXTURE_RECTANGLE, tex);

        CGLError cgl_err = CGLTexImageIOSurface2D(
            ctx->gl_ctx,
            GL_TEXTURE_RECTANGLE,
            GL_RGBA8,
            (GLsizei)width,
            (GLsizei)height,
            GL_BGRA,
            GL_UNSIGNED_INT_8_8_8_8_REV,
            surface,
            0
        );
        if (cgl_err != kCGLNoError) {
            glBindTexture(GL_TEXTURE_RECTANGLE, 0);
            glDeleteTextures(1, &tex);
            CFRelease(surface);
            destroy_pool(ctx);
            char msg[128];
            snprintf(msg, sizeof(msg), "CGLTexImageIOSurface2D failed: %s", CGLErrorString(cgl_err));
            write_err(error_out, error_out_len, msg);
            return false;
        }

        glTexParameteri(GL_TEXTURE_RECTANGLE, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_RECTANGLE, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_RECTANGLE, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_RECTANGLE, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glBindTexture(GL_TEXTURE_RECTANGLE, 0);

        GLuint fbo = 0;
        glGenFramebuffers(1, &fbo);
        glBindFramebuffer(GL_FRAMEBUFFER, fbo);
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_RECTANGLE, tex, 0);

        GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        if (status != GL_FRAMEBUFFER_COMPLETE) {
            glDeleteFramebuffers(1, &fbo);
            glDeleteTextures(1, &tex);
            CFRelease(surface);
            destroy_pool(ctx);
            char msg[128];
            snprintf(msg, sizeof(msg), "Framebuffer incomplete: 0x%x", status);
            write_err(error_out, error_out_len, msg);
            return false;
        }

        ctx->surfaces[i] = surface;
        ctx->textures[i] = tex;
        ctx->fbos[i] = fbo;
    }

    ctx->latest_slot = 0;
    ctx->generation += 1;
    ctx->width = width;
    ctx->height = height;
    return true;
}

static CGLContextObj create_gl_context(char *error_out, size_t error_out_len) {
    CGLPixelFormatAttribute attrs_accel[] = {
        kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core,
        kCGLPFAAccelerated,
        kCGLPFANoRecovery,
        kCGLPFAColorSize, (CGLPixelFormatAttribute)24,
        kCGLPFAAlphaSize, (CGLPixelFormatAttribute)8,
        (CGLPixelFormatAttribute)0
    };
    CGLPixelFormatAttribute attrs_fallback[] = {
        kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core,
        kCGLPFAColorSize, (CGLPixelFormatAttribute)24,
        kCGLPFAAlphaSize, (CGLPixelFormatAttribute)8,
        (CGLPixelFormatAttribute)0
    };

    CGLPixelFormatObj pix = NULL;
    GLint npix = 0;
    CGLError err = CGLChoosePixelFormat(attrs_accel, &pix, &npix);
    if (err != kCGLNoError || !pix) {
        err = CGLChoosePixelFormat(attrs_fallback, &pix, &npix);
    }
    if (err != kCGLNoError || !pix) {
        char msg[128];
        snprintf(msg, sizeof(msg), "CGLChoosePixelFormat failed: %s", CGLErrorString(err));
        write_err(error_out, error_out_len, msg);
        return NULL;
    }

    CGLContextObj gl_ctx = NULL;
    err = CGLCreateContext(pix, NULL, &gl_ctx);
    CGLDestroyPixelFormat(pix);
    if (err != kCGLNoError || !gl_ctx) {
        char msg[128];
        snprintf(msg, sizeof(msg), "CGLCreateContext failed: %s", CGLErrorString(err));
        write_err(error_out, error_out_len, msg);
        return NULL;
    }

    return gl_ctx;
}

AcidScopePMContext *acidscope_pm_create(
    uint32_t width,
    uint32_t height,
    char *error_out,
    size_t error_out_len
) {
    if (width == 0 || height == 0) {
        write_err(error_out, error_out_len, "Invalid render dimensions");
        return NULL;
    }

    AcidScopePMContext *ctx = (AcidScopePMContext *)calloc(1, sizeof(AcidScopePMContext));
    if (!ctx) {
        write_err(error_out, error_out_len, "Out of memory");
        return NULL;
    }

    ctx->gl_ctx = create_gl_context(error_out, error_out_len);
    if (!ctx->gl_ctx) {
        free(ctx);
        return NULL;
    }

    CGLError err = CGLSetCurrentContext(ctx->gl_ctx);
    if (err != kCGLNoError) {
        char msg[128];
        snprintf(msg, sizeof(msg), "CGLSetCurrentContext failed: %s", CGLErrorString(err));
        write_err(error_out, error_out_len, msg);
        CGLDestroyContext(ctx->gl_ctx);
        free(ctx);
        return NULL;
    }

    const GLubyte *renderer = glGetString(GL_RENDERER);
    if (renderer) {
        snprintf(ctx->renderer, sizeof(ctx->renderer), "%s", (const char *)renderer);
    }

    if (!attach_surface_fbo(ctx, width, height, error_out, error_out_len)) {
        CGLSetCurrentContext(NULL);
        CGLDestroyContext(ctx->gl_ctx);
        free(ctx);
        return NULL;
    }

    ctx->pm = projectm_create();
    if (!ctx->pm) {
        write_err(error_out, error_out_len, "projectm_create() returned NULL");
        acidscope_pm_destroy(ctx);
        return NULL;
    }

    char *ver = projectm_get_version_string();
    if (ver) {
        snprintf(ctx->version, sizeof(ctx->version), "%s", ver);
        projectm_free_string(ver);
    }

    projectm_set_window_size(ctx->pm, width, height);
    projectm_set_fps(ctx->pm, 60);
    projectm_set_mesh_size(ctx->pm, 48, 36);
    projectm_set_aspect_correction(ctx->pm, true);
    projectm_set_preset_switch_failed_event_callback(ctx->pm, pm_failed_trampoline, ctx);
    projectm_set_preset_switch_requested_event_callback(ctx->pm, pm_requested_trampoline, ctx);

    return ctx;
}

void acidscope_pm_destroy(AcidScopePMContext *ctx) {
    if (!ctx) return;

    if (ctx->gl_ctx) {
        CGLSetCurrentContext(ctx->gl_ctx);
    }
    if (ctx->pm) {
        projectm_destroy(ctx->pm);
        ctx->pm = NULL;
    }
    destroy_pool(ctx);
    if (ctx->gl_ctx) {
        CGLSetCurrentContext(NULL);
        CGLDestroyContext(ctx->gl_ctx);
        ctx->gl_ctx = NULL;
    }
    free(ctx);
}

bool acidscope_pm_resize(AcidScopePMContext *ctx, uint32_t width, uint32_t height) {
    if (!ctx || width == 0 || height == 0) return false;
    if (!ensure_current_context(ctx)) return false;
    if (!attach_surface_fbo(ctx, width, height, NULL, 0)) return false;
    projectm_set_window_size(ctx->pm, width, height);
    return true;
}

IOSurfaceRef acidscope_pm_get_iosurface(AcidScopePMContext *ctx) {
    if (!ctx) return NULL;
    return ctx->surfaces[ctx->latest_slot];
}

IOSurfaceRef acidscope_pm_get_iosurface_at(AcidScopePMContext *ctx, int32_t slot) {
    if (!ctx || slot < 0 || slot >= ACIDSCOPE_PM_POOL_SIZE) return NULL;
    return ctx->surfaces[slot];
}

int32_t acidscope_pm_get_pool_size(void) {
    return ACIDSCOPE_PM_POOL_SIZE;
}

int32_t acidscope_pm_get_latest_slot(AcidScopePMContext *ctx) {
    return ctx ? ctx->latest_slot : 0;
}

uint64_t acidscope_pm_get_generation(AcidScopePMContext *ctx) {
    return ctx ? ctx->generation : 0;
}

uint32_t acidscope_pm_get_width(AcidScopePMContext *ctx) {
    return ctx ? ctx->width : 0;
}

uint32_t acidscope_pm_get_height(AcidScopePMContext *ctx) {
    return ctx ? ctx->height : 0;
}

const char *acidscope_pm_get_gl_renderer(AcidScopePMContext *ctx) {
    return ctx ? ctx->renderer : "";
}

const char *acidscope_pm_get_version(AcidScopePMContext *ctx) {
    return ctx ? ctx->version : "";
}

void acidscope_pm_set_preset_failed_callback(
    AcidScopePMContext *ctx,
    AcidScopePMPresetFailedCallback callback,
    void *user_data
) {
    if (!ctx) return;
    ctx->failed_cb = callback;
    ctx->failed_user_data = user_data;
}

void acidscope_pm_set_preset_requested_callback(
    AcidScopePMContext *ctx,
    AcidScopePMPresetRequestedCallback callback,
    void *user_data
) {
    if (!ctx) return;
    ctx->requested_cb = callback;
    ctx->requested_user_data = user_data;
}

void acidscope_pm_load_preset_file(AcidScopePMContext *ctx, const char *path, bool smooth_transition) {
    if (!ctx || !ctx->pm || !path) return;
    if (!ensure_current_context(ctx)) return;
    projectm_load_preset_file(ctx->pm, path, smooth_transition);
}

void acidscope_pm_load_preset_data(AcidScopePMContext *ctx, const char *data, bool smooth_transition) {
    if (!ctx || !ctx->pm || !data) return;
    if (!ensure_current_context(ctx)) return;
    projectm_load_preset_data(ctx->pm, data, smooth_transition);
}

void acidscope_pm_add_pcm_float_stereo(AcidScopePMContext *ctx, const float *samples, uint32_t frame_count) {
    if (!ctx || !ctx->pm || !samples || frame_count == 0) return;
    if (!ensure_current_context(ctx)) return;
    projectm_pcm_add_float(ctx->pm, samples, frame_count, PROJECTM_STEREO);
}

void acidscope_pm_set_fps(AcidScopePMContext *ctx, int32_t fps) {
    if (!ctx || !ctx->pm) return;
    projectm_set_fps(ctx->pm, fps);
}

void acidscope_pm_set_mesh_size(AcidScopePMContext *ctx, size_t width, size_t height) {
    if (!ctx || !ctx->pm) return;
    projectm_set_mesh_size(ctx->pm, width, height);
}

void acidscope_pm_set_preset_duration(AcidScopePMContext *ctx, double seconds) {
    if (!ctx || !ctx->pm) return;
    projectm_set_preset_duration(ctx->pm, seconds);
}

void acidscope_pm_set_soft_cut_duration(AcidScopePMContext *ctx, double seconds) {
    if (!ctx || !ctx->pm) return;
    projectm_set_soft_cut_duration(ctx->pm, seconds);
}

void acidscope_pm_set_beat_sensitivity(AcidScopePMContext *ctx, float sensitivity) {
    if (!ctx || !ctx->pm) return;
    projectm_set_beat_sensitivity(ctx->pm, sensitivity);
}

void acidscope_pm_set_hard_cut_enabled(AcidScopePMContext *ctx, bool enabled) {
    if (!ctx || !ctx->pm) return;
    projectm_set_hard_cut_enabled(ctx->pm, enabled);
}

void acidscope_pm_set_hard_cut_sensitivity(AcidScopePMContext *ctx, float sensitivity) {
    if (!ctx || !ctx->pm) return;
    projectm_set_hard_cut_sensitivity(ctx->pm, sensitivity);
}

void acidscope_pm_set_hard_cut_duration(AcidScopePMContext *ctx, double seconds) {
    if (!ctx || !ctx->pm) return;
    projectm_set_hard_cut_duration(ctx->pm, seconds);
}

void acidscope_pm_set_preset_locked(AcidScopePMContext *ctx, bool locked) {
    if (!ctx || !ctx->pm) return;
    projectm_set_preset_locked(ctx->pm, locked);
}

void acidscope_pm_set_aspect_correction(AcidScopePMContext *ctx, bool enabled) {
    if (!ctx || !ctx->pm) return;
    projectm_set_aspect_correction(ctx->pm, enabled);
}

bool acidscope_pm_render_to_slot(AcidScopePMContext *ctx, int32_t slot) {
    if (!ctx || !ctx->pm || slot < 0 || slot >= ACIDSCOPE_PM_POOL_SIZE) return false;
    GLuint fbo = ctx->fbos[slot];
    if (!fbo) return false;
    if (!ensure_current_context(ctx)) return false;

    if (ctx->fences[slot]) {
        glDeleteSync(ctx->fences[slot]);
        ctx->fences[slot] = NULL;
    }

    projectm_opengl_render_frame_fbo(ctx->pm, fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, 0);

    // Cross-API GL -> Metal synchronization on IOSurface:
    // Use a GLsync fence + flush and wait until GPU writes to the IOSurface complete
    // before publishing to Metal/NDI readers (falling back to glFinish if unavailable).
    GLsync fence = glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
    if (fence) {
        ctx->fences[slot] = fence;
        glFlush();
        GLenum wait_res = glClientWaitSync(fence, GL_SYNC_FLUSH_COMMANDS_BIT, 1000000000ULL);
        if (wait_res == GL_TIMEOUT_EXPIRED || wait_res == GL_WAIT_FAILED) {
            glFinish();
        }
        glDeleteSync(fence);
        ctx->fences[slot] = NULL;
    } else {
        glFinish();
    }

    ctx->latest_slot = slot;
    return true;
}

int32_t acidscope_pm_render_next_slot(AcidScopePMContext *ctx) {
    if (!ctx || !ctx->pm) return -1;
    int32_t next_slot = (ctx->latest_slot + 1) % ACIDSCOPE_PM_POOL_SIZE;
    return acidscope_pm_render_to_slot(ctx, next_slot) ? next_slot : -1;
}

bool acidscope_pm_render_frame(AcidScopePMContext *ctx) {
    return acidscope_pm_render_next_slot(ctx) >= 0;
}

size_t acidscope_pm_count_non_black_pixels(
    AcidScopePMContext *ctx,
    uint8_t threshold,
    uint32_t *max_rgb_sum_out
) {
    IOSurfaceRef surface = acidscope_pm_get_iosurface(ctx);
    if (!surface) return 0;

    if (IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL) != kIOReturnSuccess) {
        return 0;
    }

    const uint8_t *base = (const uint8_t *)IOSurfaceGetBaseAddress(surface);
    size_t width = IOSurfaceGetWidth(surface);
    size_t height = IOSurfaceGetHeight(surface);
    size_t bpr = IOSurfaceGetBytesPerRow(surface);

    size_t count = 0;
    uint32_t max_sum = 0;

    if (base) {
        for (size_t y = 0; y < height; ++y) {
            const uint8_t *row = base + y * bpr;
            for (size_t x = 0; x < width; ++x) {
                const uint8_t b = row[x * 4 + 0];
                const uint8_t g = row[x * 4 + 1];
                const uint8_t r = row[x * 4 + 2];
                uint32_t sum = (uint32_t)r + (uint32_t)g + (uint32_t)b;
                if (sum > max_sum) max_sum = sum;
                if (r > threshold || g > threshold || b > threshold) {
                    count++;
                }
            }
        }
    }

    IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
    if (max_rgb_sum_out) *max_rgb_sum_out = max_sum;
    return count;
}
