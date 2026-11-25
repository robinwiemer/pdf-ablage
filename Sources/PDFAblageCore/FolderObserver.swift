import Foundation
import CoreServices

private final class EventHandler {
    let changed: @Sendable () -> Void
    init(_ changed: @escaping @Sendable () -> Void) { self.changed = changed }
}

public final class FolderObserver: NSObject, NSFilePresenter, @unchecked Sendable {
    public let presentedItemOperationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    public var presentedItemURL: URL? { lock.lock(); defer { lock.unlock() }; return location }
    private let lock = NSLock()
    private var location: URL
    private var stream: FSEventStreamRef?
    private let changed: @Sendable () -> Void
    private let moved: @Sendable (URL) -> Void
    private var stopped = false

    public init(url: URL, changed: @escaping @Sendable () -> Void, moved: @escaping @Sendable (URL) -> Void) {
        self.location = url; self.changed = changed; self.moved = moved
        super.init()
        NSFileCoordinator.addFilePresenter(self)
        let handler = EventHandler(changed)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(handler).toOpaque(), retain: { pointer in
            guard let pointer else { return nil }
            _ = Unmanaged<EventHandler>.fromOpaque(pointer).retain()
            return UnsafeRawPointer(pointer)
        }, release: { pointer in
            if let pointer { Unmanaged<EventHandler>.fromOpaque(pointer).release() }
        }, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<EventHandler>.fromOpaque(info).takeUnretainedValue().changed()
        }, &context, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.6,
        FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "de.pdfablage.folder-events", qos: .utility))
            FSEventStreamStart(stream)
        }
    }

    public func stop() {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        stopped = true
        lock.unlock()
        NSFileCoordinator.removeFilePresenter(self)
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
        stream = nil
    }
    deinit { stop() }
    public func presentedItemDidChange() { changed() }
    public func presentedSubitemDidAppear(at url: URL) { changed() }
    public func presentedSubitemDidChange(at url: URL) { changed() }
    public func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { changed() }
    public func presentedItemDidMove(to newURL: URL) {
        lock.lock(); location = newURL; lock.unlock()
        moved(newURL)
    }
    public func accommodatePresentedItemDeletion(completionHandler: @escaping (Error?) -> Void) { completionHandler(nil); changed() }
    public func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping (Error?) -> Void) { completionHandler(nil); changed() }
}
