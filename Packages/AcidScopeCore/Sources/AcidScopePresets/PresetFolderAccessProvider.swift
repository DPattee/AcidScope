import Foundation

/// Abstraction isolating user preset directory access (Profile A: direct filesystem vs. Profile B: security-scoped bookmarks).
public protocol PresetFolderAccessProvider: Sendable {
    func configuredFolders() async -> [URL]
    func currentFolders() -> [URL]
    func addFolder(_ url: URL) async throws
    func removeFolder(_ url: URL) async throws
    func withAccess<T: Sendable>(to folder: URL, _ operation: @Sendable (URL) async throws -> T) async throws -> T
    func withAccessSync<T>(to folder: URL, _ operation: (URL) throws -> T) throws -> T
    func beginPersistentAccess(to folder: URL) -> URL?
    func endPersistentAccess(for folder: URL)
}

public extension PresetFolderAccessProvider {
    func beginPersistentAccess(to folder: URL) -> URL? {
        folder
    }

    func endPersistentAccess(for folder: URL) {}
}
