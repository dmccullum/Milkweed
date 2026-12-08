import Foundation

/// Watches one file with a vnode dispatch source and calls `onChange` once per burst of writes. A file replaced by
/// rename (how most editors and git save) is followed to the new file at the same path.
final class FileWatcher {
    private let onChange: () -> Void
    private var url: URL?
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    /// A delete, rename or revoke arrived in the current burst: the watch moves to the new file at the path.
    private var needsRewatch = false
    private var isStopped = false

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    isolated deinit {
        pending?.cancel()
        source?.cancel()
    }

    func watch(_ url: URL?) {
        guard !isStopped else { return }
        cancelSource()
        self.url = url
        guard let url else { return }
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename, .revoke], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.fired() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    /// Stops for good (the document closed): later `watch(_:)` calls, such as a late `fileURL` change, do nothing.
    func stop() {
        isStopped = true
        pending?.cancel()
        cancelSource()
    }

    private func cancelSource() {
        source?.cancel()
        source = nil
    }

    private func fired() {
        let events = source?.data ?? []
        // Sticky for the burst: a write right after the rename mustn't cancel following the new file.
        if !events.isDisjoint(with: [.delete, .rename, .revoke]) { needsRewatch = true }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isStopped else { return }
                if self.needsRewatch { self.needsRewatch = false; self.watch(self.url) }
                self.onChange()
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
}
