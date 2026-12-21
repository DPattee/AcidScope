import CNDIBridge
import Foundation

public enum NDIBridgeError: Error, Sendable {
    case loadFailed(String)
}

/// Safe Swift wrapper around `CNDIBridge` for runtime-loaded NDI v6 operations.
public enum NDIBridge: Sendable {
    public static func load(explicitPath: String? = nil) throws {
        var errorBuffer = [CChar](repeating: 0, count: 1024)
        let ok: Bool
        if let explicitPath {
            ok = acidscope_ndi_load(explicitPath, &errorBuffer, errorBuffer.count)
        } else {
            ok = acidscope_ndi_load(nil, &errorBuffer, errorBuffer.count)
        }
        guard ok else {
            let msg = String(decoding: errorBuffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            throw NDIBridgeError.loadFailed(msg)
        }
    }

    public static var isLoaded: Bool {
        acidscope_ndi_is_loaded()
    }

    public static var loadedPath: String {
        guard let cStr = acidscope_ndi_loaded_path() else { return "" }
        return String(cString: cStr)
    }

    public static func initialize() -> Bool {
        acidscope_ndi_initialize()
    }

    public static func destroy() {
        acidscope_ndi_destroy()
    }

    public static func version() -> String {
        guard let cStr = acidscope_ndi_version() else { return "" }
        return String(cString: cStr)
    }

    public static func isSupportedCPU() -> Bool {
        acidscope_ndi_is_supported_cpu()
    }
}
