#include "CNDIBridge.h"

#include <dlfcn.h>
#include <libgen.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef bool (*ndi_initialize_fn)(void);
typedef void (*ndi_destroy_fn)(void);
typedef const char *(*ndi_version_fn)(void);
typedef bool (*ndi_is_supported_cpu_fn)(void);

static pthread_mutex_t g_ndi_lock = PTHREAD_MUTEX_INITIALIZER;
static void *g_ndi_handle = NULL;
static char g_loaded_path[1024] = {0};
static ndi_initialize_fn g_initialize = NULL;
static ndi_destroy_fn g_destroy = NULL;
static ndi_version_fn g_version = NULL;
static ndi_is_supported_cpu_fn g_is_supported_cpu = NULL;

static void write_err(char *buf, size_t len, const char *msg) {
    if (buf && len > 0) {
        snprintf(buf, len, "%s", msg ? msg : "unknown error");
    }
}

static bool try_open_path(const char *path) {
    if (!path || path[0] == '\0') return false;

    void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        return false;
    }

    ndi_initialize_fn init_fn = (ndi_initialize_fn)dlsym(handle, "NDIlib_initialize");
    ndi_destroy_fn destroy_fn = (ndi_destroy_fn)dlsym(handle, "NDIlib_destroy");
    ndi_version_fn version_fn = (ndi_version_fn)dlsym(handle, "NDIlib_version");
    ndi_is_supported_cpu_fn cpu_fn = (ndi_is_supported_cpu_fn)dlsym(handle, "NDIlib_is_supported_CPU");

    if (!init_fn || !destroy_fn || !version_fn) {
        dlclose(handle);
        return false;
    }

    g_ndi_handle = handle;
    g_initialize = init_fn;
    g_destroy = destroy_fn;
    g_version = version_fn;
    g_is_supported_cpu = cpu_fn;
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
    bool loaded = load_unlocked(NULL, NULL, 0);
    ndi_initialize_fn fn = loaded ? g_initialize : NULL;
    pthread_mutex_unlock(&g_ndi_lock);
    return fn ? fn() : false;
}

void acidscope_ndi_destroy(void) {
    pthread_mutex_lock(&g_ndi_lock);
    ndi_destroy_fn fn = g_destroy;
    pthread_mutex_unlock(&g_ndi_lock);
    if (fn) {
        fn();
    }
}

const char *acidscope_ndi_version(void) {
    pthread_mutex_lock(&g_ndi_lock);
    ndi_version_fn fn = g_version;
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
    ndi_is_supported_cpu_fn fn = loaded ? g_is_supported_cpu : NULL;
    pthread_mutex_unlock(&g_ndi_lock);
    return fn ? fn() : false;
}
