import Foundation
import Synchronization

/// Profile A (Non-Sandboxed) direct filesystem implementation of `PresetFolderAccessProvider`.
public final class DirectPresetFolderAccessProvider: PresetFolderAccessProvider, @unchecked Sendable {
    private let foldersBox: Mutex<[URL]>

    public init(initialFolders: [URL] = []) {
        self.foldersBox = Mutex(initialFolders)
    }

    public func configuredFolders() async -> [URL] {
        foldersBox.withLock { $0 }
    }

    public func addFolder(_ url: URL) async throws {
        let standardized = url.standardizedFileURL
        foldersBox.withLock { list in
            if !list.contains(standardized) {
                list.append(standardized)
            }
        }
    }

    public func removeFolder(_ url: URL) async throws {
        let standardized = url.standardizedFileURL
        foldersBox.withLock { list in
            list.removeAll { $0.standardizedFileURL == standardized }
        }
    }

    public func withAccess<T: Sendable>(to folder: URL, _ operation: @Sendable (URL) async throws -> T) async throws -> T {
        try await operation(folder)
    }
}
