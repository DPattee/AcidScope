import Foundation
import Synchronization

/// Serialized, coalescing atomic writer for `preset-library.json`.
/// Guarantees strictly ordered disk writes (never clobbering newer edits with older snapshots)
/// and supports asynchronous coalesced writes for responsive UI mutations plus synchronous `flush()`.
final class PresetStoreWriter: @unchecked Sendable {
    private struct PendingState {
        var latestGeneration: Int = -1
        var pending: PresetLibraryStoreData?
    }

    private let storeURL: URL
    private let asyncMode: Bool
    private let queue = DispatchQueue(label: "com.acidscope.presets.store", qos: .utility)
    private let pendingBox = Mutex<PendingState>(PendingState())

    init(storeURL: URL, asyncMode: Bool) {
        self.storeURL = storeURL
        self.asyncMode = asyncMode
    }

    deinit {
        flush()
    }

    func save(_ data: PresetLibraryStoreData, generation: Int) {
        if asyncMode {
            let shouldSchedule = pendingBox.withLock { state -> Bool in
                guard generation > state.latestGeneration else { return false }
                let wasNil = (state.pending == nil)
                state.latestGeneration = generation
                state.pending = data
                return wasNil
            }
            if shouldSchedule {
                queue.async { [weak self] in
                    self?.drainPending()
                }
            }
        } else {
            queue.sync {
                let shouldWrite = pendingBox.withLock { state -> Bool in
                    guard generation > state.latestGeneration else { return false }
                    state.latestGeneration = generation
                    state.pending = nil
                    return true
                }
                if shouldWrite {
                    PresetStore.save(data, to: storeURL)
                }
            }
        }
    }

    func flush() {
        queue.sync {
            drainPending()
        }
    }

    private func drainPending() {
        while let next = pendingBox.withLock({ state -> PresetLibraryStoreData? in
            let current = state.pending
            state.pending = nil
            return current
        }) {
            PresetStore.save(next, to: storeURL)
        }
    }
}
