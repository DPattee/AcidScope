#ifndef ACIDSCOPE_CNDI_BRIDGE_H
#define ACIDSCOPE_CNDI_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Loads `libndi.dylib` dynamically using `explicit_path` (if non-null) or standard search paths:
/// 1. `ACIDSCOPE_NDI_DYLIB_PATH` env var
/// 2. `<executable_dir>/../Frameworks/libndi.dylib`
/// 3. `@rpath/libndi.dylib` / `libndi.dylib`
/// 4. Repo-relative `ThirdParty/NDI/libndi.dylib`
/// 5. `/Library/NDI SDK for Apple/lib/macOS/libndi.dylib`
/// 6. `/Applications/NDI Virtual Input.app/Contents/Frameworks/libndi.dylib`
bool acidscope_ndi_load(const char *explicit_path, char *error_out, size_t error_out_len);

/// Returns true if `libndi.dylib` is loaded and core symbols were resolved.
bool acidscope_ndi_is_loaded(void);

/// Returns the filesystem path or install name used to load `libndi.dylib`, or "" if unloaded.
const char *acidscope_ndi_loaded_path(void);

/// Wraps `NDIlib_initialize()`. Loads the runtime automatically if not yet loaded.
bool acidscope_ndi_initialize(void);

/// Wraps `NDIlib_destroy()`.
void acidscope_ndi_destroy(void);

/// Wraps `NDIlib_version()`. Returns "" if unloaded or unavailable.
const char *acidscope_ndi_version(void);

/// Wraps `NDIlib_is_supported_CPU()`.
bool acidscope_ndi_is_supported_cpu(void);

#ifdef __cplusplus
}
#endif

#endif
