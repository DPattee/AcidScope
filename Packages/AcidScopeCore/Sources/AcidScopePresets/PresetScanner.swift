import AcidScopeProtocol
import CryptoKit
import Foundation

/// Pure filesystem & metadata scanner for `.milk` presets.
/// Decoupled from `PresetManager`'s locked mutable state so disk scanning runs completely
/// lock-free and never clobbers concurrent favorite/tag/quarantine mutations.
enum PresetScanner {
    struct ScannedFile: Sendable {
        let id: String
        let title: String
        let author: String?
        let folder: String
        let fileName: String
        let fileURL: URL
    }

    struct UserFolderRecord: Sendable {
        let url: URL
        let label: String
        let exists: Bool
    }

    struct ScanOutput: Sendable {
        let files: [ScannedFile]
        let userFolderRecords: [UserFolderRecord]
        let configuredUserFolders: [URL]
    }

    static func scan(
        bundledFolder: URL?,
        accessProvider: any PresetFolderAccessProvider
    ) -> ScanOutput {
        let configuredUserFolders = deduplicatedFolderURLs(accessProvider.currentFolders())
        var discovered: [ScannedFile] = []
        var seenIds = Set<String>()
        let fm = FileManager.default

        func scanRoot(label rootLabel: String, url rootURL: URL) {
            let resolvedRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
            guard let enumerator = fm.enumerator(
                at: resolvedRoot,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            let canonicalRootPrefix = resolvedRoot.path.hasSuffix("/")
                ? resolvedRoot.path
                : resolvedRoot.path + "/"

            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension.lowercased() == "milk" else { continue }
                let standardizedFile = fileURL.standardizedFileURL
                let targetURL = standardizedFile.resolvingSymlinksInPath()
                guard let values = try? targetURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }

                let relativePath: String
                if standardizedFile.path.hasPrefix(canonicalRootPrefix) {
                    relativePath = String(standardizedFile.path.dropFirst(canonicalRootPrefix.count))
                } else if targetURL.path.hasPrefix(canonicalRootPrefix) {
                    relativePath = String(targetURL.path.dropFirst(canonicalRootPrefix.count))
                } else {
                    relativePath = standardizedFile.lastPathComponent
                }
                let fileSize = values.fileSize ?? 0
                let id = stablePresetId(relativePath: "\(rootLabel)/\(relativePath)", fileSize: fileSize)
                guard seenIds.insert(id).inserted else { continue }

                let parsed = parseFileName(standardizedFile.deletingPathExtension().lastPathComponent)
                let relDir = (relativePath as NSString).deletingLastPathComponent
                let folderName = relDir.isEmpty ? rootLabel : "\(rootLabel)/\(relDir)"

                discovered.append(
                    ScannedFile(
                        id: id,
                        title: parsed.title,
                        author: parsed.author,
                        folder: folderName,
                        fileName: standardizedFile.lastPathComponent,
                        fileURL: targetURL
                    )
                )
            }
        }

        var usedLabels = Set<String>()
        if let bundledFolder, fm.fileExists(atPath: bundledFolder.resolvingSymlinksInPath().path) {
            usedLabels.insert("starter")
            scanRoot(label: "Starter", url: bundledFolder)
        }

        var userFolderRecords: [UserFolderRecord] = []
        userFolderRecords.reserveCapacity(configuredUserFolders.count)
        for folderURL in configuredUserFolders {
            let label = uniqueRootLabel(for: folderURL, usedLowercased: &usedLabels)
            var exists = false
            try? accessProvider.withAccessSync(to: folderURL) { accessibleURL in
                let standardized = accessibleURL.standardizedFileURL
                let resolved = standardized.resolvingSymlinksInPath()
                exists = fm.fileExists(atPath: standardized.path) || fm.fileExists(atPath: resolved.path)
                if exists {
                    scanRoot(label: label, url: resolved)
                }
            }
            userFolderRecords.append(UserFolderRecord(url: folderURL, label: label, exists: exists))
        }

        discovered.sort { lhs, rhs in
            if lhs.folder != rhs.folder {
                return compareFolderPaths(lhs.folder, rhs.folder)
            }
            let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if titleOrder != .orderedSame {
                return titleOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        return ScanOutput(
            files: discovered,
            userFolderRecords: userFolderRecords,
            configuredUserFolders: configuredUserFolders
        )
    }

    static func initialUserFolderRecords(
        bundledFolder: URL?,
        folders: [URL]
    ) -> [UserFolderRecord] {
        let fm = FileManager.default
        var usedLabels = Set<String>()
        if let bundledFolder,
           fm.fileExists(atPath: bundledFolder.resolvingSymlinksInPath().path) {
            usedLabels.insert("starter")
        }
        return deduplicatedFolderURLs(folders).map { url in
            UserFolderRecord(
                url: url,
                label: uniqueRootLabel(for: url, usedLowercased: &usedLabels),
                exists: fm.fileExists(atPath: url.resolvingSymlinksInPath().path)
            )
        }
    }

    // MARK: - Path, ID, Filename & Tag Utilities

    static func folder(_ presetFolder: String, matches filterFolder: String) -> Bool {
        presetFolder == filterFolder || presetFolder.hasPrefix(filterFolder + "/")
    }

    static func normalizedFolderURL(_ url: URL) -> URL {
        URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: true)
    }

    static func normalizedFolderPath(_ rawPath: String) -> String {
        URL(fileURLWithPath: rawPath, isDirectory: true).standardizedFileURL.path
    }

    static func deduplicatedFolderURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        result.reserveCapacity(urls.count)
        for url in urls {
            let normalized = normalizedFolderURL(url)
            if seen.insert(normalized.path).inserted {
                result.append(normalized)
            }
        }
        return result
    }

    static func uniqueRootLabel(for folderURL: URL, usedLowercased: inout Set<String>) -> String {
        let standardized = folderURL.standardizedFileURL
        let rawBase = standardized.lastPathComponent
        let baseName = (rawBase.isEmpty || rawBase == "/") ? "Folder" : rawBase
        if usedLowercased.insert(baseName.lowercased()).inserted {
            return baseName
        }

        let parentName = standardized.deletingLastPathComponent().lastPathComponent
        if !parentName.isEmpty && parentName != "/" {
            let parentQualified = "\(baseName) (\(parentName))"
            if usedLowercased.insert(parentQualified.lowercased()).inserted {
                return parentQualified
            }
        }

        var suffix = 2
        while true {
            let candidate = "\(baseName) (\(suffix))"
            if usedLowercased.insert(candidate.lowercased()).inserted {
                return candidate
            }
            suffix += 1
        }
    }

    static func compareFolderPaths(_ lhs: String, _ rhs: String) -> Bool {
        let leftParts = lhs.split(separator: "/")
        let rightParts = rhs.split(separator: "/")
        let commonCount = min(leftParts.count, rightParts.count)
        for index in 0..<commonCount {
            let order = leftParts[index].localizedCaseInsensitiveCompare(rightParts[index])
            if order != .orderedSame {
                return order == .orderedAscending
            }
        }
        return leftParts.count < rightParts.count
    }

    static func makeSearchText(for info: PresetInfo) -> String {
        "\(info.title) \(info.slug) \(info.author ?? "") \(info.fileName) \(info.folder) \(info.tags.joined(separator: " "))".lowercased()
    }

    static func stablePresetId(relativePath: String, fileSize: Int) -> String {
        let input = "\(relativePath)|\(fileSize)"
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func normalizeTag(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("#") {
            trimmed.removeFirst()
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let collapsed = trimmed
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
        return collapsed.isEmpty ? nil : collapsed
    }

    static func normalizeTags(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(raw.count)
        for item in raw {
            guard let normalized = normalizeTag(item), seen.insert(normalized).inserted else { continue }
            result.append(normalized)
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Parses standard MilkDrop `Author - Preset Name` filenames.
    /// Deliberately returns `tags: []` (filename tokens are preserved verbatim in `title`).
    static func parseFileName(_ stem: String) -> (author: String?, title: String, tags: [String]) {
        let author: String?
        let title: String
        if let range = stem.range(of: " - ") {
            let parsedAuthor = String(stem[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let parsedTitle = String(stem[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !parsedAuthor.isEmpty && !parsedTitle.isEmpty {
                author = parsedAuthor
                title = parsedTitle
            } else {
                author = nil
                title = stem.trimmingCharacters(in: .whitespaces)
            }
        } else {
            author = nil
            title = stem.trimmingCharacters(in: .whitespaces)
        }
        return (author, title, [])
    }
}
