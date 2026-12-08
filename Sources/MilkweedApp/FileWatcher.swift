import Foundation

/// Watches one file with a vnode dispatch source and calls `onChange` once per burst of writes. A file replaced by
/// rename (how most editors and git save) is followed to the new file at the same path.
final class FileWatcher {
    private let onChange: () -> Void
    private var url: URL?
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    func watch(_ url: URL?) {
        stop()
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

    func stop() {
        pending?.cancel()
        source?.cancel()
        source = nil
    }

    private func fired() {
        let events = source?.data ?? []
        let replaced = !events.isDisjoint(with: [.delete, .rename, .revoke])
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if replaced { self.watch(self.url) }
                self.onChange()
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
}
