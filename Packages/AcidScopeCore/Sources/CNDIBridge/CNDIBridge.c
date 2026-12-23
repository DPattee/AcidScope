#include "CNDIBridge.h"

#include <dlfcn.h>
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// MARK: - Internal NDI v6 C ABI Definitions (LP64 macOS)

#define AS_NDI_FOURCC(c0, c1, c2, c3) \
    ((int32_t)((uint32_t)(uint8_t)(c0) | ((uint32_t)(uint8_t)(c1) << 8) | \
               ((uint32_t)(uint8_t)(c2) << 16) | ((uint32_t)(uint8_t)(c3) << 24)))

#define AS_NDI_FOURCC_VIDEO_UYVY AS_NDI_FOURCC('U', 'Y', 'V', 'Y')
#define AS_NDI_FOURCC_VIDEO_BGRA AS_NDI_FOURCC('B', 'G', 'R', 'A')
#define AS_NDI_FOURCC_VIDEO_BGRX AS_NDI_FOURCC('B', 'G', 'R', 'X')
// CRITICAL: NDI planar float32 FourCC uses lowercase 'p'.
#define AS_NDI_FOURCC_AUDIO_FLTP AS_NDI_FOURCC('F', 'L', 'T', 'p')

static const int64_t AS_NDI_TIMECODE_SYNTHESIZE = INT64_MAX;

enum {
    AS_NDI_FRAME_TYPE_NONE = 0,
    AS_NDI_FRAME_TYPE_VIDEO = 1,
    AS_NDI_FRAME_TYPE_AUDIO = 2,
    AS_NDI_FRAME_TYPE_METADATA = 3,
    AS_NDI_FRAME_TYPE_ERROR = 4,
    AS_NDI_FRAME_TYPE_STATUS_CHANGE = 100,
    AS_NDI_FRAME_TYPE_SOURCE_CHANGE = 101
};

enum {
    AS_NDI_RECV_BANDWIDTH_METADATA_ONLY = -10,
    AS_NDI_RECV_BANDWIDTH_LOWEST = 0,
    AS_NDI_RECV_BANDWIDTH_AUDIO_ONLY = 10,
    AS_NDI_RECV_BANDWIDTH_HIGHEST = 100
};

enum {
    AS_NDI_RECV_COLOR_BGRX_BGRA = 0,
    AS_NDI_RECV_COLOR_UYVY_BGRA = 1,
    AS_NDI_RECV_COLOR_FASTEST = 100
};

enum {
    AS_NDI_FRAME_FORMAT_PROGRESSIVE = 1
};

typedef struct ndi_source_t {
    const char *p_ndi_name;
    const char *p_url_address;
} ndi_source_t;

typedef struct ndi_find_create_t {
    bool show_local_sources;
    const char *p_groups;
    const char *p_extra_ips;
} ndi_find_create_t;

typedef struct ndi_recv_create_v3_t {
    ndi_source_t source_to_connect_to;
    int32_t color_format;
    int32_t bandwidth;
    bool allow_video_fields;
    const char *p_ndi_recv_name;
} ndi_recv_create_v3_t;

typedef struct ndi_send_create_t {
    const char *p_ndi_name;
    const char *p_groups;
    bool clock_video;
    bool clock_audio;
} ndi_send_create_t;

typedef struct ndi_video_frame_v2_t {
    int xres;
    int yres;
    int32_t FourCC;
    int frame_rate_N;
    int frame_rate_D;
    float picture_aspect_ratio;
    int32_t frame_format_type;
    int64_t timecode;
    uint8_t *p_data;
    union {
        int line_stride_in_bytes;
        int data_size_in_bytes;
    };
    const char *p_metadata;
    int64_t timestamp;
} ndi_video_frame_v2_t;

typedef struct ndi_audio_frame_v3_t {
    int sample_rate;
    int no_channels;
    int no_samples;
    int64_t timecode;
    int32_t FourCC;
    uint8_t *p_data;
    union {
        int channel_stride_in_bytes;
        int data_size_in_bytes;
    };
    const char *p_metadata;
    int64_t timestamp;
} ndi_audio_frame_v3_t;

typedef struct ndi_metadata_frame_t {
    int length;
    int64_t timecode;
    char *p_data;
} ndi_metadata_frame_t;

typedef void *ndi_find_instance_t;
typedef void *ndi_recv_instance_t;
typedef void *ndi_send_instance_t;

// Function pointer typedefs
typedef bool (*ndi_initialize_fn)(void);
typedef void (*ndi_destroy_fn)(void);
typedef const char *(*ndi_version_fn)(void);
typedef bool (*ndi_is_supported_cpu_fn)(void);

typedef ndi_find_instance_t (*ndi_find_create_v2_fn)(const ndi_find_create_t *);
typedef void (*ndi_find_destroy_fn)(ndi_find_instance_t);
typedef bool (*ndi_find_wait_for_sources_fn)(ndi_find_instance_t, uint32_t);
typedef const ndi_source_t *(*ndi_find_get_current_sources_fn)(ndi_find_instance_t, uint32_t *);

typedef ndi_recv_instance_t (*ndi_recv_create_v3_fn)(const ndi_recv_create_v3_t *);
typedef void (*ndi_recv_destroy_fn)(ndi_recv_instance_t);
typedef void (*ndi_recv_connect_fn)(ndi_recv_instance_t, const ndi_source_t *);
typedef int32_t (*ndi_recv_capture_v3_fn)(ndi_recv_instance_t, ndi_video_frame_v2_t *, ndi_audio_frame_v3_t *, ndi_metadata_frame_t *, uint32_t);
typedef void (*ndi_recv_free_video_v2_fn)(ndi_recv_instance_t, const ndi_video_frame_v2_t *);
typedef void (*ndi_recv_free_audio_v3_fn)(ndi_recv_instance_t, const ndi_audio_frame_v3_t *);
typedef void (*ndi_recv_free_metadata_fn)(ndi_recv_instance_t, const ndi_metadata_frame_t *);
typedef int (*ndi_recv_get_no_connections_fn)(ndi_recv_instance_t);

typedef ndi_send_instance_t (*ndi_send_create_fn)(const ndi_send_create_t *);
typedef void (*ndi_send_destroy_fn)(ndi_send_instance_t);
typedef void (*ndi_send_send_video_async_v2_fn)(ndi_send_instance_t, const ndi_video_frame_v2_t *);
typedef void (*ndi_send_send_video_v2_fn)(ndi_send_instance_t, const ndi_video_frame_v2_t *);
typedef void (*ndi_send_send_audio_v3_fn)(ndi_send_instance_t, const ndi_audio_frame_v3_t *);
typedef int (*ndi_send_get_no_connections_fn)(ndi_send_instance_t, uint32_t);
typedef const ndi_source_t *(*ndi_send_get_source_name_fn)(ndi_send_instance_t);

typedef struct ndi_api_t {
    ndi_initialize_fn initialize;
    ndi_destroy_fn destroy;
    ndi_version_fn version;
    ndi_is_supported_cpu_fn is_supported_cpu;

    ndi_find_create_v2_fn find_create_v2;
    ndi_find_destroy_fn find_destroy;
    ndi_find_wait_for_sources_fn find_wait_for_sources;
    ndi_find_get_current_sources_fn find_get_current_sources;

    ndi_recv_create_v3_fn recv_create_v3;
    ndi_recv_destroy_fn recv_destroy;
    ndi_recv_connect_fn recv_connect;
    ndi_recv_capture_v3_fn recv_capture_v3;
    ndi_recv_free_video_v2_fn recv_free_video_v2;
    ndi_recv_free_audio_v3_fn recv_free_audio_v3;
    ndi_recv_free_metadata_fn recv_free_metadata;
    ndi_recv_get_no_connections_fn recv_get_no_connections;

    ndi_send_create_fn send_create;
    ndi_send_destroy_fn send_destroy;
    ndi_send_send_video_async_v2_fn send_send_video_async_v2;
    ndi_send_send_video_v2_fn send_send_video_v2;
    ndi_send_send_audio_v3_fn send_send_audio_v3;
    ndi_send_get_no_connections_fn send_get_no_connections;
    ndi_send_get_source_name_fn send_get_source_name;
} ndi_api_t;

// MARK: - Wrapper Handle Structs

struct AcidScopeNDIFinder {
    ndi_find_instance_t instance;
    acidscope_ndi_source_t *snapshot;
    char **snapshot_strings;
    uint32_t snapshot_count;
    uint32_t snapshot_string_count;
};

struct AcidScopeNDIReceiver {
    ndi_recv_instance_t instance;
    ndi_recv_destroy_fn destroy_fn;
    ndi_recv_connect_fn connect_fn;
    ndi_recv_capture_v3_fn capture_fn;
    ndi_recv_free_video_v2_fn free_video_fn;
    ndi_recv_free_audio_v3_fn free_audio_fn;
    ndi_recv_free_metadata_fn free_meta_fn;
    ndi_recv_get_no_connections_fn get_connections_fn;
    ndi_audio_frame_v3_t held_audio;
    bool has_held_audio;
    ndi_video_frame_v2_t held_video;
    bool has_held_video;
};

struct AcidScopeNDISender {
    ndi_send_instance_t instance;
    char source_name[512];
};

// MARK: - Global Runtime State

static pthread_mutex_t g_ndi_lock = PTHREAD_MUTEX_INITIALIZER;
static void *g_ndi_handle = NULL;
static char g_loaded_path[1024] = {0};
static int32_t g_init_refcount = 0;
static ndi_api_t g_api = {0};

static void write_err(char *buf, size_t len, const char *msg) {
    if (buf && len > 0) {
        snprintf(buf, len, "%s", msg ? msg : "unknown error");
    }
}

static char *dup_cstr(const char *s) {
    if (!s) return NULL;
    size_t len = strlen(s);
    char *copy = (char *)malloc(len + 1);
    if (!copy) return NULL;
    memcpy(copy, s, len + 1);
    return copy;
}

static bool try_open_path(const char *path) {
    if (!path || path[0] == '\0') return false;

    void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        return false;
    }

    ndi_api_t api = {0};
    api.initialize = (ndi_initialize_fn)dlsym(handle, "NDIlib_initialize");
    api.destroy = (ndi_destroy_fn)dlsym(handle, "NDIlib_destroy");
    api.version = (ndi_version_fn)dlsym(handle, "NDIlib_version");
    api.is_supported_cpu = (ndi_is_supported_cpu_fn)dlsym(handle, "NDIlib_is_supported_CPU");

    if (!api.initialize || !api.destroy || !api.version) {
        dlclose(handle);
        return false;
    }

    api.find_create_v2 = (ndi_find_create_v2_fn)dlsym(handle, "NDIlib_find_create_v2");
    api.find_destroy = (ndi_find_destroy_fn)dlsym(handle, "NDIlib_find_destroy");
    api.find_wait_for_sources = (ndi_find_wait_for_sources_fn)dlsym(handle, "NDIlib_find_wait_for_sources");
    api.find_get_current_sources = (ndi_find_get_current_sources_fn)dlsym(handle, "NDIlib_find_get_current_sources");

    api.recv_create_v3 = (ndi_recv_create_v3_fn)dlsym(handle, "NDIlib_recv_create_v3");
    api.recv_destroy = (ndi_recv_destroy_fn)dlsym(handle, "NDIlib_recv_destroy");
    api.recv_connect = (ndi_recv_connect_fn)dlsym(handle, "NDIlib_recv_connect");
    api.recv_capture_v3 = (ndi_recv_capture_v3_fn)dlsym(handle, "NDIlib_recv_capture_v3");
    api.recv_free_video_v2 = (ndi_recv_free_video_v2_fn)dlsym(handle, "NDIlib_recv_free_video_v2");
    api.recv_free_audio_v3 = (ndi_recv_free_audio_v3_fn)dlsym(handle, "NDIlib_recv_free_audio_v3");
    api.recv_free_metadata = (ndi_recv_free_metadata_fn)dlsym(handle, "NDIlib_recv_free_metadata");
    api.recv_get_no_connections = (ndi_recv_get_no_connections_fn)dlsym(handle, "NDIlib_recv_get_no_connections");

    api.send_create = (ndi_send_create_fn)dlsym(handle, "NDIlib_send_create");
    api.send_destroy = (ndi_send_destroy_fn)dlsym(handle, "NDIlib_send_destroy");
    api.send_send_video_async_v2 = (ndi_send_send_video_async_v2_fn)dlsym(handle, "NDIlib_send_send_video_async_v2");
    api.send_send_video_v2 = (ndi_send_send_video_v2_fn)dlsym(handle, "NDIlib_send_send_video_v2");
    api.send_send_audio_v3 = (ndi_send_send_audio_v3_fn)dlsym(handle, "NDIlib_send_send_audio_v3");
    api.send_get_no_connections = (ndi_send_get_no_connections_fn)dlsym(handle, "NDIlib_send_get_no_connections");
    api.send_get_source_name = (ndi_send_get_source_name_fn)dlsym(handle, "NDIlib_send_get_source_name");

    g_ndi_handle = handle;
    g_api = api;
    snprintf(g_loaded_path, sizeof(g_loaded_path), "%s", path);
    return true;
}

static bool load_unlocked(const char *explicit_path, char *error_out, size_t error_out_len) {
    if (g_ndi_handle) {
        return true;
    }

    if (explicit_path && explicit_path[0] != '\0') {
        if (try_open_path(explicit_path)) return true;
        char msg[1280];
        const char *dlerr = dlerror();
        snprintf(msg, sizeof(msg), "Failed to load NDI dylib at '%s': %s", explicit_path, dlerr ? dlerr : "unknown");
        write_err(error_out, error_out_len, msg);
        return false;
    }

    const char *env_path = getenv("ACIDSCOPE_NDI_DYLIB_PATH");
    if (env_path && try_open_path(env_path)) return true;

    char exe_buf[1024];
    uint32_t exe_size = sizeof(exe_buf);
    if (_NSGetExecutablePath(exe_buf, &exe_size) == 0) {
        char exe_copy[1024];
        snprintf(exe_copy, sizeof(exe_copy), "%s", exe_buf);
        const char *exe_dir = dirname(exe_copy);
        if (exe_dir) {
            char fw_candidate[1280];
            snprintf(fw_candidate, sizeof(fw_candidate), "%s/../Frameworks/libndi.dylib", exe_dir);
            if (access(fw_candidate, F_OK) == 0 && try_open_path(fw_candidate)) {
                return true;
            }
        }
    }

    if (try_open_path("@rpath/libndi.dylib")) return true;
    if (try_open_path("libndi.dylib")) return true;

    const char *fallbacks[] = {
        "ThirdParty/NDI/libndi.dylib",
        "../../ThirdParty/NDI/libndi.dylib",
        "/Library/NDI SDK for Apple/lib/macOS/libndi.dylib",
        "/Applications/NDI Scan Converter.app/Contents/Frameworks/libndi.dylib",
        "/Applications/NDI Virtual Input.app/Contents/Frameworks/libndi.dylib"
    };
    for (size_t i = 0; i < sizeof(fallbacks) / sizeof(fallbacks[0]); ++i) {
        if (access(fallbacks[i], F_OK) == 0 && try_open_path(fallbacks[i])) {
            return true;
        }
    }

    write_err(error_out, error_out_len, "Could not locate or load libndi.dylib in any standard path");
    return false;
}

static void finder_clear_snapshot(struct AcidScopeNDIFinder *finder) {
    if (!finder) return;
    if (finder->snapshot_strings) {
        for (uint32_t i = 0; i < finder->snapshot_string_count; ++i) {
            free(finder->snapshot_strings[i]);
        }
        free(finder->snapshot_strings);
        finder->snapshot_strings = NULL;
    }
    free(finder->snapshot);
    finder->snapshot = NULL;
    finder->snapshot_count = 0;
    finder->snapshot_string_count = 0;
}

// MARK: - Core Runtime API

bool acidscope_ndi_load(const char *explicit_path, char *error_out, size_t error_out_len) {
    pthread_mutex_lock(&g_ndi_lock);
    bool ok = load_unlocked(explicit_path, error_out, error_out_len);
    pthread_mutex_unlock(&g_ndi_lock);
    return ok;
}

bool acidscope_ndi_is_loaded(void) {
    pthread_mutex_lock(&g_ndi_lock);
    bool loaded = (g_ndi_handle != NULL);
    pthread_mutex_unlock(&g_ndi_lock);
    return loaded;
}

const char *acidscope_ndi_loaded_path(void) {
    _Thread_local static char tls_loaded_path[1024];
    pthread_mutex_lock(&g_ndi_lock);
    snprintf(tls_loaded_path, sizeof(tls_loaded_path), "%s", g_loaded_path);
    pthread_mutex_unlock(&g_ndi_lock);
    return tls_loaded_path;
}

bool acidscope_ndi_initialize(void) {
    pthread_mutex_lock(&g_ndi_lock);
    if (!load_unlocked(NULL, NULL, 0) || !g_api.initialize) {
        pthread_mutex_unlock(&g_ndi_lock);
        return false;
    }
    if (g_init_refcount > 0) {
        g_init_refcount += 1;
        pthread_mutex_unlock(&g_ndi_lock);
        return true;
    }
    bool ok = g_api.initialize();
    if (ok) {
        g_init_refcount = 1;
    }
    pthread_mutex_unlock(&g_ndi_lock);
    return ok;
}

void acidscope_ndi_destroy(void) {
    pthread_mutex_lock(&g_ndi_lock);
    if (g_init_refcount <= 0) {
        pthread_mutex_unlock(&g_ndi_lock);
        return;
    }
    g_init_refcount -= 1;
    if (g_init_refcount == 0 && g_api.destroy) {
        g_api.destroy();
    }
    pthread_mutex_unlock(&g_ndi_lock);
}

const char *acidscope_ndi_version(void) {
    pthread_mutex_lock(&g_ndi_lock);
    ndi_version_fn fn = g_api.version;
    pthread_mutex_unlock(&g_ndi_lock);
    if (!fn) {
        return "";
    }
    const char *ver = fn();
    return ver ? ver : "";
}

bool acidscope_ndi_is_supported_cpu(void) {
    pthread_mutex_lock(&g_ndi_lock);
    bool loaded = load_unlocked(NULL, NULL, 0);
    ndi_is_supported_cpu_fn fn = loaded ? g_api.is_supported_cpu : NULL;
    pthread_mutex_unlock(&g_ndi_lock);
    return fn ? fn() : false;
}

// MARK: - NDI Finder API

acidscope_ndi_finder_t acidscope_ndi_finder_create(
    bool show_local_sources,
    const char *groups,
    const char *extra_ips
) {
    pthread_mutex_lock(&g_ndi_lock);
    ndi_find_create_v2_fn create_fn = g_ndi_handle ? g_api.find_create_v2 : NULL;
    bool has_all = create_fn && g_api.find_destroy && g_api.find_wait_for_sources && g_api.find_get_current_sources;
    pthread_mutex_unlock(&g_ndi_lock);
    if (!has_all) {
        return NULL;
    }

    ndi_find_create_t settings = {0};
    settings.show_local_sources = show_local_sources;
    settings.p_groups = (groups && groups[0] != '\0') ? groups : NULL;
    settings.p_extra_ips = (extra_ips && extra_ips[0] != '\0') ? extra_ips : NULL;

    ndi_find_instance_t instance = create_fn(&settings);
    if (!instance) {
        return NULL;
    }

    struct AcidScopeNDIFinder *finder = (struct AcidScopeNDIFinder *)calloc(1, sizeof(struct AcidScopeNDIFinder));
    if (!finder) {
        g_api.find_destroy(instance);
        return NULL;
    }
    finder->instance = instance;
    return finder;
}

void acidscope_ndi_finder_destroy(acidscope_ndi_finder_t finder) {
    if (!finder) return;
    finder_clear_snapshot(finder);
    pthread_mutex_lock(&g_ndi_lock);
    ndi_find_destroy_fn destroy_fn = g_api.find_destroy;
    pthread_mutex_unlock(&g_ndi_lock);
    if (finder->instance && destroy_fn) {
        destroy_fn(finder->instance);
        finder->instance = NULL;
    }
    free(finder);
}

bool acidscope_ndi_finder_wait(acidscope_ndi_finder_t finder, uint32_t timeout_ms) {
    if (!finder || !finder->instance) return false;
    pthread_mutex_lock(&g_ndi_lock);
    ndi_find_wait_for_sources_fn wait_fn = g_api.find_wait_for_sources;
    pthread_mutex_unlock(&g_ndi_lock);
    if (!wait_fn) return false;
    return wait_fn(finder->instance, timeout_ms);
}

const acidscope_ndi_source_t *acidscope_ndi_finder_get_sources(
    acidscope_ndi_finder_t finder,
    uint32_t *out_count
) {
    if (out_count) *out_count = 0;
    if (!finder || !finder->instance) return NULL;

    finder_clear_snapshot(finder);

    pthread_mutex_lock(&g_ndi_lock);
    ndi_find_get_current_sources_fn get_fn = g_api.find_get_current_sources;
    pthread_mutex_unlock(&g_ndi_lock);
    if (!get_fn) return NULL;

    uint32_t count = 0;
    const ndi_source_t *raw = get_fn(finder->instance, &count);
    if (!raw || count == 0) {
        return NULL;
    }

    acidscope_ndi_source_t *snap = (acidscope_ndi_source_t *)calloc(count, sizeof(acidscope_ndi_source_t));
    char **strings = (char **)calloc((size_t)count * 2u, sizeof(char *));
    if (!snap || !strings) {
        free(snap);
        free(strings);
        return NULL;
    }

    uint32_t str_idx = 0;
    uint32_t out_idx = 0;
    for (uint32_t i = 0; i < count; ++i) {
        if (!raw[i].p_ndi_name) continue;
        char *name_copy = dup_cstr(raw[i].p_ndi_name);
        if (!name_copy) continue;
        strings[str_idx++] = name_copy;

        char *url_copy = NULL;
        if (raw[i].p_url_address && raw[i].p_url_address[0] != '\0') {
            url_copy = dup_cstr(raw[i].p_url_address);
            if (url_copy) {
                strings[str_idx++] = url_copy;
            }
        }

        snap[out_idx].name = name_copy;
        snap[out_idx].url_address = url_copy;
        out_idx += 1;
    }

    finder->snapshot = snap;
    finder->snapshot_strings = strings;
    finder->snapshot_count = out_idx;
    finder->snapshot_string_count = str_idx;
    if (out_count) *out_count = out_idx;
    return snap;
}

// MARK: - NDI Receiver API (Audio-Only)

acidscope_ndi_receiver_t acidscope_ndi_receiver_create_audio_only(
    const char *source_name,
    const char *source_url,
    const char *receiver_name
) {
    pthread_mutex_lock(&g_ndi_lock);
    bool has_all = g_ndi_handle
        && g_api.recv_create_v3
        && g_api.recv_destroy
        && g_api.recv_capture_v3
        && g_api.recv_free_audio_v3;
    ndi_recv_create_v3_fn create_fn = g_api.recv_create_v3;
    ndi_recv_destroy_fn destroy_fn = g_api.recv_destroy;
    ndi_recv_connect_fn connect_fn = g_api.recv_connect;
    ndi_recv_capture_v3_fn capture_fn = g_api.recv_capture_v3;
    ndi_recv_free_video_v2_fn free_video_fn = g_api.recv_free_video_v2;
    ndi_recv_free_audio_v3_fn free_audio_fn = g_api.recv_free_audio_v3;
    ndi_recv_free_metadata_fn free_meta_fn = g_api.recv_free_metadata;
    ndi_recv_get_no_connections_fn get_connections_fn = g_api.recv_get_no_connections;
    pthread_mutex_unlock(&g_ndi_lock);
    if (!has_all) {
        return NULL;
    }

    ndi_recv_create_v3_t settings = {0};
    settings.source_to_connect_to.p_ndi_name = (source_name && source_name[0] != '\0') ? source_name : NULL;
    settings.source_to_connect_to.p_url_address = (source_url && source_url[0] != '\0') ? source_url : NULL;
    settings.color_format = AS_NDI_RECV_COLOR_FASTEST;
    settings.bandwidth = AS_NDI_RECV_BANDWIDTH_AUDIO_ONLY;
    settings.allow_video_fields = false;
    settings.p_ndi_recv_name = (receiver_name && receiver_name[0] != '\0') ? receiver_name : "AcidScope Audio";

    ndi_recv_instance_t instance = create_fn(&settings);
    if (!instance) {
        return NULL;
    }

    struct AcidScopeNDIReceiver *receiver = (struct AcidScopeNDIReceiver *)calloc(1, sizeof(struct AcidScopeNDIReceiver));
    if (!receiver) {
        destroy_fn(instance);
        return NULL;
    }
    receiver->instance = instance;
    receiver->destroy_fn = destroy_fn;
    receiver->connect_fn = connect_fn;
    receiver->capture_fn = capture_fn;
    receiver->free_video_fn = free_video_fn;
    receiver->free_audio_fn = free_audio_fn;
    receiver->free_meta_fn = free_meta_fn;
    receiver->get_connections_fn = get_connections_fn;
    return receiver;
}

acidscope_ndi_receiver_t acidscope_ndi_receiver_create_video(
    const char *source_name,
    const char *source_url,
    const char *receiver_name,
    bool prefer_bgra
) {
    pthread_mutex_lock(&g_ndi_lock);
    bool has_all = g_ndi_handle
        && g_api.recv_create_v3
        && g_api.recv_destroy
        && g_api.recv_capture_v3
        && g_api.recv_free_video_v2;
    ndi_recv_create_v3_fn create_fn = g_api.recv_create_v3;
    ndi_recv_destroy_fn destroy_fn = g_api.recv_destroy;
    ndi_recv_connect_fn connect_fn = g_api.recv_connect;
    ndi_recv_capture_v3_fn capture_fn = g_api.recv_capture_v3;
    ndi_recv_free_video_v2_fn free_video_fn = g_api.recv_free_video_v2;
    ndi_recv_free_audio_v3_fn free_audio_fn = g_api.recv_free_audio_v3;
    ndi_recv_free_metadata_fn free_meta_fn = g_api.recv_free_metadata;
    ndi_recv_get_no_connections_fn get_connections_fn = g_api.recv_get_no_connections;
    pthread_mutex_unlock(&g_ndi_lock);
    if (!has_all) {
        return NULL;
    }

    ndi_recv_create_v3_t settings = {0};
    settings.source_to_connect_to.p_ndi_name = (source_name && source_name[0] != '\0') ? source_name : NULL;
    settings.source_to_connect_to.p_url_address = (source_url && source_url[0] != '\0') ? source_url : NULL;
    settings.color_format = prefer_bgra ? AS_NDI_RECV_COLOR_BGRX_BGRA : AS_NDI_RECV_COLOR_UYVY_BGRA;
    settings.bandwidth = AS_NDI_RECV_BANDWIDTH_HIGHEST;
    settings.allow_video_fields = false;
    settings.p_ndi_recv_name = (receiver_name && receiver_name[0] != '\0') ? receiver_name : "AcidScope Video";

    ndi_recv_instance_t instance = create_fn(&settings);
    if (!instance) {
        return NULL;
    }

    struct AcidScopeNDIReceiver *receiver = (struct AcidScopeNDIReceiver *)calloc(1, sizeof(struct AcidScopeNDIReceiver));
    if (!receiver) {
        destroy_fn(instance);
        return NULL;
    }
    receiver->instance = instance;
    receiver->destroy_fn = destroy_fn;
    receiver->connect_fn = connect_fn;
    receiver->capture_fn = capture_fn;
    receiver->free_video_fn = free_video_fn;
    receiver->free_audio_fn = free_audio_fn;
    receiver->free_meta_fn = free_meta_fn;
    receiver->get_connections_fn = get_connections_fn;
    return receiver;
}

void acidscope_ndi_receiver_connect(
    acidscope_ndi_receiver_t receiver,
    const char *source_name,
    const char *source_url
) {
    if (!receiver || !receiver->instance) return;
    ndi_recv_connect_fn connect_fn = receiver->connect_fn;
    if (!connect_fn) return;

    if (source_name && source_name[0] != '\0') {
        ndi_source_t src = {0};
        src.p_ndi_name = source_name;
        src.p_url_address = (source_url && source_url[0] != '\0') ? source_url : NULL;
        connect_fn(receiver->instance, &src);
    } else {
        connect_fn(receiver->instance, NULL);
    }
}

void acidscope_ndi_receiver_free_audio(acidscope_ndi_receiver_t receiver) {
    if (!receiver || !receiver->instance || !receiver->has_held_audio) return;
    ndi_recv_free_audio_v3_fn free_audio_fn = receiver->free_audio_fn;
    if (free_audio_fn) {
        free_audio_fn(receiver->instance, &receiver->held_audio);
    }
    memset(&receiver->held_audio, 0, sizeof(receiver->held_audio));
    receiver->has_held_audio = false;
}

void acidscope_ndi_receiver_free_video(acidscope_ndi_receiver_t receiver) {
    if (!receiver || !receiver->instance || !receiver->has_held_video) return;
    ndi_recv_free_video_v2_fn free_video_fn = receiver->free_video_fn;
    if (free_video_fn) {
        free_video_fn(receiver->instance, &receiver->held_video);
    }
    memset(&receiver->held_video, 0, sizeof(receiver->held_video));
    receiver->has_held_video = false;
}

void acidscope_ndi_receiver_destroy(acidscope_ndi_receiver_t receiver) {
    if (!receiver) return;
    if (receiver->has_held_audio) {
        acidscope_ndi_receiver_free_audio(receiver);
    }
    if (receiver->has_held_video) {
        acidscope_ndi_receiver_free_video(receiver);
    }
    ndi_recv_destroy_fn destroy_fn = receiver->destroy_fn;
    if (receiver->instance && destroy_fn) {
        destroy_fn(receiver->instance);
        receiver->instance = NULL;
    }
    free(receiver);
}

int32_t acidscope_ndi_receiver_get_connections(acidscope_ndi_receiver_t receiver) {
    if (!receiver || !receiver->instance) return 0;
    ndi_recv_get_no_connections_fn fn = receiver->get_connections_fn;
    return fn ? (int32_t)fn(receiver->instance) : 0;
}

acidscope_ndi_capture_result_t acidscope_ndi_receiver_capture_audio(
    acidscope_ndi_receiver_t receiver,
    uint32_t timeout_ms,
    acidscope_ndi_audio_frame_t *out_frame
) {
    if (out_frame) {
        memset(out_frame, 0, sizeof(*out_frame));
    }
    if (!receiver || !receiver->instance) return ACIDSCOPE_NDI_CAPTURE_ERROR;

    if (receiver->has_held_audio) {
        acidscope_ndi_receiver_free_audio(receiver);
    }

    ndi_recv_capture_v3_fn capture_fn = receiver->capture_fn;
    ndi_recv_free_video_v2_fn free_video_fn = receiver->free_video_fn;
    ndi_recv_free_audio_v3_fn free_audio_fn = receiver->free_audio_fn;
    ndi_recv_free_metadata_fn free_meta_fn = receiver->free_meta_fn;

    if (!capture_fn || !free_audio_fn) return ACIDSCOPE_NDI_CAPTURE_ERROR;

    ndi_video_frame_v2_t video_frame = {0};
    ndi_audio_frame_v3_t audio_frame = {0};
    ndi_metadata_frame_t meta_frame = {0};

    int32_t kind = capture_fn(receiver->instance, &video_frame, &audio_frame, &meta_frame, timeout_ms);
    switch (kind) {
        case AS_NDI_FRAME_TYPE_NONE:
            return ACIDSCOPE_NDI_CAPTURE_NONE;

        case AS_NDI_FRAME_TYPE_AUDIO:
            if (audio_frame.FourCC == AS_NDI_FOURCC_AUDIO_FLTP
                && audio_frame.p_data != NULL
                && audio_frame.no_channels > 0
                && audio_frame.no_samples > 0
                && audio_frame.sample_rate > 0
                && audio_frame.channel_stride_in_bytes >= (int)(audio_frame.no_samples * (int)sizeof(float))) {
                receiver->held_audio = audio_frame;
                receiver->has_held_audio = true;
                if (out_frame) {
                    out_frame->sample_rate = (int32_t)audio_frame.sample_rate;
                    out_frame->channels = (int32_t)audio_frame.no_channels;
                    out_frame->sample_count = (int32_t)audio_frame.no_samples;
                    out_frame->channel_stride_bytes = (int32_t)audio_frame.channel_stride_in_bytes;
                    out_frame->planar_data = (const float *)audio_frame.p_data;
                }
                return ACIDSCOPE_NDI_CAPTURE_AUDIO;
            }
            free_audio_fn(receiver->instance, &audio_frame);
            return ACIDSCOPE_NDI_CAPTURE_OTHER;

        case AS_NDI_FRAME_TYPE_VIDEO:
            if (free_video_fn) {
                free_video_fn(receiver->instance, &video_frame);
            }
            return ACIDSCOPE_NDI_CAPTURE_OTHER;

        case AS_NDI_FRAME_TYPE_METADATA:
            if (free_meta_fn) {
                free_meta_fn(receiver->instance, &meta_frame);
            }
            return ACIDSCOPE_NDI_CAPTURE_OTHER;

        case AS_NDI_FRAME_TYPE_STATUS_CHANGE:
        case AS_NDI_FRAME_TYPE_SOURCE_CHANGE:
            return ACIDSCOPE_NDI_CAPTURE_STATUS_CHANGE;

        case AS_NDI_FRAME_TYPE_ERROR:
            return ACIDSCOPE_NDI_CAPTURE_ERROR;

        default:
            return (kind >= 100) ? ACIDSCOPE_NDI_CAPTURE_STATUS_CHANGE : ACIDSCOPE_NDI_CAPTURE_OTHER;
    }
}

acidscope_ndi_capture_result_t acidscope_ndi_receiver_capture_video(
    acidscope_ndi_receiver_t receiver,
    uint32_t timeout_ms,
    acidscope_ndi_video_frame_t *out_frame
) {
    if (out_frame) {
        memset(out_frame, 0, sizeof(*out_frame));
    }
    if (!receiver || !receiver->instance) return ACIDSCOPE_NDI_CAPTURE_ERROR;

    if (receiver->has_held_video) {
        acidscope_ndi_receiver_free_video(receiver);
    }

    ndi_recv_capture_v3_fn capture_fn = receiver->capture_fn;
    ndi_recv_free_video_v2_fn free_video_fn = receiver->free_video_fn;
    ndi_recv_free_audio_v3_fn free_audio_fn = receiver->free_audio_fn;
    ndi_recv_free_metadata_fn free_meta_fn = receiver->free_meta_fn;

    if (!capture_fn || !free_video_fn) return ACIDSCOPE_NDI_CAPTURE_ERROR;

    ndi_video_frame_v2_t video_frame = {0};
    ndi_audio_frame_v3_t audio_frame = {0};
    ndi_metadata_frame_t meta_frame = {0};

    int32_t kind = capture_fn(receiver->instance, &video_frame, &audio_frame, &meta_frame, timeout_ms);
    switch (kind) {
        case AS_NDI_FRAME_TYPE_NONE:
            return ACIDSCOPE_NDI_CAPTURE_NONE;

        case AS_NDI_FRAME_TYPE_VIDEO: {
            bool supported_fmt = (video_frame.FourCC == AS_NDI_FOURCC_VIDEO_UYVY
                || video_frame.FourCC == AS_NDI_FOURCC_VIDEO_BGRA
                || video_frame.FourCC == AS_NDI_FOURCC_VIDEO_BGRX);
            if (supported_fmt
                && video_frame.p_data != NULL
                && video_frame.xres > 0
                && video_frame.yres > 0
                && video_frame.line_stride_in_bytes > 0) {
                receiver->held_video = video_frame;
                receiver->has_held_video = true;
                if (out_frame) {
                    out_frame->width = (int32_t)video_frame.xres;
                    out_frame->height = (int32_t)video_frame.yres;
                    out_frame->line_stride_bytes = (int32_t)video_frame.line_stride_in_bytes;
                    out_frame->fps_num = (int32_t)video_frame.frame_rate_N;
                    out_frame->fps_den = (int32_t)video_frame.frame_rate_D;
                    out_frame->pixel_format = (video_frame.FourCC == AS_NDI_FOURCC_VIDEO_UYVY)
                        ? ACIDSCOPE_NDI_PIXEL_UYVY
                        : ACIDSCOPE_NDI_PIXEL_BGRA;
                    out_frame->data = (const uint8_t *)video_frame.p_data;
                }
                return ACIDSCOPE_NDI_CAPTURE_VIDEO;
            }
            free_video_fn(receiver->instance, &video_frame);
            return ACIDSCOPE_NDI_CAPTURE_OTHER;
        }

        case AS_NDI_FRAME_TYPE_AUDIO:
            if (free_audio_fn) {
                free_audio_fn(receiver->instance, &audio_frame);
            }
            return ACIDSCOPE_NDI_CAPTURE_OTHER;

        case AS_NDI_FRAME_TYPE_METADATA:
            if (free_meta_fn) {
                free_meta_fn(receiver->instance, &meta_frame);
            }
            return ACIDSCOPE_NDI_CAPTURE_OTHER;

        case AS_NDI_FRAME_TYPE_STATUS_CHANGE:
        case AS_NDI_FRAME_TYPE_SOURCE_CHANGE:
            return ACIDSCOPE_NDI_CAPTURE_STATUS_CHANGE;

        case AS_NDI_FRAME_TYPE_ERROR:
            return ACIDSCOPE_NDI_CAPTURE_ERROR;

        default:
            return (kind >= 100) ? ACIDSCOPE_NDI_CAPTURE_STATUS_CHANGE : ACIDSCOPE_NDI_CAPTURE_OTHER;
    }
}

// MARK: - NDI Sender API

acidscope_ndi_sender_t acidscope_ndi_sender_create(
    const char *stream_name,
    const char *groups,
    bool clock_video,
    bool clock_audio
) {
    pthread_mutex_lock(&g_ndi_lock);
    bool has_all = g_ndi_handle
        && g_api.send_create
        && g_api.send_destroy
        && g_api.send_send_video_async_v2;
    ndi_send_create_fn create_fn = g_api.send_create;
    ndi_send_destroy_fn destroy_fn = g_api.send_destroy;
    ndi_send_get_source_name_fn get_name_fn = g_api.send_get_source_name;
    pthread_mutex_unlock(&g_ndi_lock);
    if (!has_all) {
        return NULL;
    }

    ndi_send_create_t settings = {0};
    settings.p_ndi_name = (stream_name && stream_name[0] != '\0') ? stream_name : "AcidScope";
    settings.p_groups = (groups && groups[0] != '\0') ? groups : NULL;
    settings.clock_video = clock_video;
    settings.clock_audio = clock_audio;

    ndi_send_instance_t instance = create_fn(&settings);
    if (!instance) {
        return NULL;
    }

    struct AcidScopeNDISender *sender = (struct AcidScopeNDISender *)calloc(1, sizeof(struct AcidScopeNDISender));
    if (!sender) {
        destroy_fn(instance);
        return NULL;
    }
    sender->instance = instance;

    if (get_name_fn) {
        const ndi_source_t *src = get_name_fn(instance);
        if (src && src->p_ndi_name) {
            snprintf(sender->source_name, sizeof(sender->source_name), "%s", src->p_ndi_name);
        }
    }
    return sender;
}

void acidscope_ndi_sender_destroy(acidscope_ndi_sender_t sender) {
    if (!sender) return;
    pthread_mutex_lock(&g_ndi_lock);
    ndi_send_send_video_async_v2_fn async_fn = g_api.send_send_video_async_v2;
    ndi_send_destroy_fn destroy_fn = g_api.send_destroy;
    pthread_mutex_unlock(&g_ndi_lock);

    if (sender->instance) {
        // Always flush any in-flight async video buffer before destroying.
        if (async_fn) {
            async_fn(sender->instance, NULL);
        }
        if (destroy_fn) {
            destroy_fn(sender->instance);
        }
        sender->instance = NULL;
    }
    free(sender);
}

const char *acidscope_ndi_sender_get_source_name(acidscope_ndi_sender_t sender) {
    if (!sender) return "";
    return sender->source_name;
}

int32_t acidscope_ndi_sender_get_connections(acidscope_ndi_sender_t sender, uint32_t timeout_ms) {
    if (!sender || !sender->instance) return 0;
    pthread_mutex_lock(&g_ndi_lock);
    ndi_send_get_no_connections_fn fn = g_api.send_get_no_connections;
    pthread_mutex_unlock(&g_ndi_lock);
    return fn ? (int32_t)fn(sender->instance, timeout_ms) : 0;
}

bool acidscope_ndi_sender_send_video_async(
    acidscope_ndi_sender_t sender,
    const uint8_t *data,
    int32_t width,
    int32_t height,
    int32_t line_stride_bytes,
    acidscope_ndi_pixel_format_t pixel_format,
    int32_t fps_num,
    int32_t fps_den
) {
    if (!sender || !sender->instance) return false;
    pthread_mutex_lock(&g_ndi_lock);
    ndi_send_send_video_async_v2_fn async_fn = g_api.send_send_video_async_v2;
    pthread_mutex_unlock(&g_ndi_lock);
    if (!async_fn) return false;

    if (!data) {
        async_fn(sender->instance, NULL);
        return true;
    }
    if (width <= 0 || height <= 0 || line_stride_bytes <= 0 || fps_num <= 0 || fps_den <= 0) {
        return false;
    }

    ndi_video_frame_v2_t frame = {0};
    frame.xres = (int)width;
    frame.yres = (int)height;
    frame.FourCC = (pixel_format == ACIDSCOPE_NDI_PIXEL_BGRA)
        ? AS_NDI_FOURCC_VIDEO_BGRA
        : AS_NDI_FOURCC_VIDEO_UYVY;
    frame.frame_rate_N = (int)fps_num;
    frame.frame_rate_D = (int)fps_den;
    frame.picture_aspect_ratio = (float)width / (float)height;
    frame.frame_format_type = AS_NDI_FRAME_FORMAT_PROGRESSIVE;
    frame.timecode = AS_NDI_TIMECODE_SYNTHESIZE;
    frame.p_data = (uint8_t *)data;
    frame.line_stride_in_bytes = (int)line_stride_bytes;
    frame.p_metadata = NULL;
    frame.timestamp = 0;

    async_fn(sender->instance, &frame);
    return true;
}

bool acidscope_ndi_sender_send_audio_planar_f32(
    acidscope_ndi_sender_t sender,
    const float *planar_data,
    int32_t sample_rate,
    int32_t channels,
    int32_t sample_count,
    int32_t channel_stride_bytes
) {
    if (!sender || !sender->instance || !planar_data) return false;
    if (sample_rate <= 0 || channels <= 0 || sample_count <= 0) return false;
    if (channel_stride_bytes < (int32_t)(sample_count * (int32_t)sizeof(float))) return false;

    pthread_mutex_lock(&g_ndi_lock);
    ndi_send_send_audio_v3_fn send_audio_fn = g_api.send_send_audio_v3;
    pthread_mutex_unlock(&g_ndi_lock);
    if (!send_audio_fn) return false;

    ndi_audio_frame_v3_t frame = {0};
    frame.sample_rate = (int)sample_rate;
    frame.no_channels = (int)channels;
    frame.no_samples = (int)sample_count;
    frame.timecode = AS_NDI_TIMECODE_SYNTHESIZE;
    frame.FourCC = AS_NDI_FOURCC_AUDIO_FLTP;
    frame.p_data = (uint8_t *)planar_data;
    frame.channel_stride_in_bytes = (int)channel_stride_bytes;
    frame.p_metadata = NULL;
    frame.timestamp = 0;

    send_audio_fn(sender->instance, &frame);
    return true;
}
