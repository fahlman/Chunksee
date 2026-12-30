import Foundation
import Observation
import Synchronization

/// How Chunksee saves read-only access to a folder the user chose. The caller stores the data.
nonisolated enum FolderBookmark {
    /// Call while the folder is accessible.
    static func make(for folder: URL) throws -> Data {
        try folder.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
    }

    /// Nil when the folder can't be found now. `connectingItsDisk` lets macOS connect the folder's
    /// disk first, which can take a while. Renew a stale bookmark while the folder is accessible.
    static func resolve(_ bookmark: Data, connectingItsDisk: Bool) -> (url: URL, isStale: Bool)? {
        var isStale = false, options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
        if !connectingItsDisk { options.insert(.withoutMounting) }
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: options,
                                 bookmarkDataIsStale: &isStale) else { return nil }
        return (url, isStale)
    }
}

/// The user's world bookmarks own persistent identity as well as read-only access. Resolving a
/// bookmark follows a folder move; a separately opened copy receives a different identity.
nonisolated final class WorldFolders: Observable, Sendable {
    struct Folder: Sendable {
        let id: UUID
        let url: URL
    }

    private struct Record {
        let id: UUID
        var bookmark: Data

        var stored: [String: Any] {
            ["id": id.uuidString, "bookmark": bookmark]
        }
    }

    // UserDefaults is thread-safe; this app-owned registry serializes whole read-modify-writes.
    nonisolated(unsafe) private let defaults: UserDefaults
    private let lock = Mutex(())
    private static let key = "worldFolderBookmarks"
    private let observers = ObservationRegistrar()

    /// A world folder opened since launch: its turn among all of them, and where the world is now.
    private struct Opening {
        var turn: Int
        var path: String
    }
    private let openings = Mutex<(count: Int, worlds: [UUID: Opening])>((0, [:]))

    /// Counts every world folder opened since launch. A window whose read failed watches this.
    var openedCount: Int {
        observers.access(self, keyPath: \.openedCount)
        return openings.withLock { $0.count }
    }

    /// The world that contains `url`, if its own folder was opened after the first `count` openings.
    /// Openings of other worlds are ruled out by path alone, so they resolve no bookmark.
    @concurrent
    func worldOpened(after count: Int, containing url: URL) async -> (folder: Folder, turn: Int)? {
        let path = url.resolvingSymlinksInPath().path
        guard openings.withLock({ $0.worlds.values.contains { $0.turn > count && Self.folder($0.path, contains: path) } }),
              let folder = world(containing: url),
              let turn = openings.withLock({ $0.worlds[folder.id]?.turn }), turn > count else { return nil }
        return (folder, turn)
    }

    private static func folder(_ parent: String, contains path: String) -> Bool { path.hasPrefix(parent + "/") }

    init(defaults: UserDefaults) { self.defaults = defaults }

    /// Call on the opening reader, while the folder chosen in the Open panel is accessible.
    @discardableResult
    func remember(_ world: URL) throws -> Folder {
        let bookmark = try FolderBookmark.make(for: world)
        let path = world.resolvingSymlinksInPath().path
        let folder = lock.withLock { _ in
            var records = resolved()
            let index: Int
            if let existing = records.firstIndex(where: { $0.url?.resolvingSymlinksInPath().path == path }) {
                index = existing
                records[index].record.bookmark = bookmark
            } else {
                index = records.count
                records.append((Record(id: UUID(), bookmark: bookmark), world))
            }
            defaults.set(records.map { $0.record.stored }, forKey: Self.key)
            let record = records[index].record
            return Folder(id: record.id, url: world)
        }
        // Count first: this runs off the main actor, so an observer told beforehand could read
        // the old count and never look again.
        openings.withLock {
            $0.count += 1
            $0.worlds[folder.id] = Opening(turn: $0.count, path: path)
        }
        observers.withMutation(of: self, keyPath: \.openedCount) {}
        return folder
    }

    /// The longest containing world wins when folders are nested. Keep temporarily unavailable
    /// bookmarks in storage so disconnecting a disk cannot erase its world's identity/settings.
    func world(containing url: URL) -> Folder? {
        lock.withLock { _ in
            let records = resolved()
            defaults.set(records.map { $0.record.stored }, forKey: Self.key)
            let path = url.resolvingSymlinksInPath().path
            var found: Folder?
            var parentLength = 0
            for (record, url) in records {
                guard let url else { continue }
                let parent = url.resolvingSymlinksInPath().path
                openings.withLock { $0.worlds[record.id]?.path = parent }   // bookmarks follow a moved world
                guard Self.folder(parent, contains: path), parent.count > parentLength else { continue }
                found = Folder(id: record.id, url: url)
                parentLength = parent.count
            }
            return found
        }
    }

    private func records() -> [Record] {
        (defaults.array(forKey: Self.key) ?? []).compactMap { value in
            guard let value = value as? [String: Any], let id = value["id"] as? String,
                  let id = UUID(uuidString: id), let bookmark = value["bookmark"] as? Data else { return nil }
            return Record(id: id, bookmark: bookmark)
        }
    }

    private func resolved() -> [(record: Record, url: URL?)] {
        records().map { original in
            var record = original
            guard let (url, isStale) = FolderBookmark.resolve(record.bookmark, connectingItsDisk: true) else { return (record, nil) }
            let access = WorldReadAccess(url)
            defer { access.release() }
            guard (try? url.checkResourceIsReachable()) == true else { return (record, nil) }
            if isStale, let renewed = try? FolderBookmark.make(for: url) { record.bookmark = renewed }
            // Canonical paths identify folders; the original bookmark URL carries read access.
            // Replacing it with a path-derived URL loses that scope after this access ends.
            return (record, url)
        }
    }
}
