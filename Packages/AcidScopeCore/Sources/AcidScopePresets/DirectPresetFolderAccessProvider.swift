import Foundation
import Synchronization

/// Profile A (Non-Sandboxed) direct filesystem implementation of `PresetFolderAccessProvider`.
public final class DirectPresetFolderAccessProvider: PresetFolderAccessProvider, @unchecked Sendable {
    private let foldersBox: Mutex<[URL]>

    public init(initialFolders: [URL] = []) {
        self.foldersBox = Mutex(Self.deduplicatedNormalized(initialFolders))
    }

    public func configuredFolders() async -> [URL] {
        currentFolders()
    }

    public func currentFolders() -> [URL] {
        foldersBox.withLock { $0 }
    }

    public func addFolder(_ url: URL) async throws {
        let normalized = Self.normalizedFolderURL(url)
        foldersBox.withLock { list in
            if !list.contains(where: { $0.standardizedFileURL.path == normalized.path }) {
                list.append(normalized)
            }
        }
    }

    public func removeFolder(_ url: URL) async throws {
        let targetPath = Self.normalizedFolderURL(url).path
        foldersBox.withLock { list in
            list.removeAll { $0.standardizedFileURL.path == targetPath }
        }
    }

    public func withAccess<T: Sendable>(to folder: URL, _ operation: @Sendable (URL) async throws -> T) async throws -> T {
        try await operation(folder)
    }

    public func withAccessSync<T>(to folder: URL, _ operation: (URL) throws -> T) throws -> T {
        try operation(folder)
    }

    private static func normalizedFolderURL(_ url: URL) -> URL {
        URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: true)
    }

    private static func deduplicatedNormalized(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls {
            let normalized = normalizedFolderURL(url)
            if seen.insert(normalized.path).inserted {
                result.append(normalized)
            }
        }
        return result
    }
}
