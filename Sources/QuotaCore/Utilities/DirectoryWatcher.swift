import Foundation
import os

/// Lightweight directory watcher backed by `DispatchSourceFileSystemObject` with async debounce.
public final class DirectoryWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.quotabar.directorywatcher", qos: .utility)
    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    private struct State: @unchecked Sendable {
        var source: DispatchSourceFileSystemObject?
        var debounceTask: Task<Void, Never>?
    }

    public init() {}

    deinit {
        stop()
    }

    /// Starts watching `directoryURL` for file-system write/extend/rename events.
    /// Safe to call even if the directory doesn't exist yet (returns `false`).
    @discardableResult
    public func start(
        watching directoryURL: URL,
        debounceSeconds: TimeInterval = 1.5,
        onChange: @escaping @Sendable () -> Void
    ) -> Bool {
        stop()

        let fd = open(directoryURL.path, O_EVTONLY)
        guard fd >= 0 else {
            return false
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .attrib, .rename, .link],
            queue: queue
        )

        source.setEventHandler { [weak self] in
            guard let self else { return }
            let task = Task {
                try? await Task.sleep(for: .seconds(debounceSeconds))
                guard !Task.isCancelled else { return }
                onChange()
            }
            self.stateLock.withLock { state in
                state.debounceTask?.cancel()
                state.debounceTask = task
            }
        }

        source.setCancelHandler {
            close(fd)
        }

        stateLock.withLock { state in
            state.source = source
        }

        source.resume()
        return true
    }

    public func stop() {
        let sourceToCancel: DispatchSourceFileSystemObject? = stateLock.withLock { state in
            state.debounceTask?.cancel()
            state.debounceTask = nil
            let src = state.source
            state.source = nil
            return src
        }
        sourceToCancel?.cancel()
    }
}
