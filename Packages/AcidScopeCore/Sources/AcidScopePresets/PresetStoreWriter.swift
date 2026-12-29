import Foundation
import Synchronization

/// Serialized, coalescing atomic writer for `preset-library.json`.
/// Guarantees strictly ordered disk writes (never clobbering newer edits with older snapshots)
/// and supports asynchronous coalesced writes for responsive UI mutations plus synchronous `flush()`.
final class PresetStoreWriter: @unchecked Sendable {
    private let storeURL: URL
    private let asyncMode: Bool
    private let queue = DispatchQueue(label: "com.acidscope.presets.store", qos: .utility)
    private let pendingBox = Mutex<PresetLibraryStoreData?>(nil)

    init(storeURL: URL, asyncMode: Bool) {
        self.storeURL = storeURL
        self.asyncMode = asyncMode
    }

    deinit {
        flush()
    }

    func save(_ data: PresetLibraryStoreData) {
        if asyncMode {
            let shouldSchedule = pendingBox.withLock { pending -> Bool in
                let wasNil = (pending == nil)
                pending = data
                return wasNil
            }
            if shouldSchedule {
                queue.async { [weak self] in
                    self?.drainPending()
                }
            }
        } else {
            queue.sync {
                pendingBox.withLock { $0 = nil }
                PresetStore.save(data, to: storeURL)
            }
        }
    }

    func flush() {
        queue.sync {
            drainPending()
        }
    }

    private func drainPending() {
        while let next = pendingBox.withLock({ pending -> PresetLibraryStoreData? in
            let current = pending
            pending = nil
            return current
        }) {
            PresetStore.save(next, to: storeURL)
        }
    }
}
