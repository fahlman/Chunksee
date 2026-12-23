import ChunkseeKit
import Foundation
import Observation

/// Preferences shared by all documents, and the worlds whose dimensions are open. macOS owns
/// open documents and Open Recent.
@Observable
final class AppModel {
    let names: PlayerNames
    let savedSearches: SavedSearches
    let worldFolders: WorldFolders
    @ObservationIgnored private var openWorlds: [UUID: WeakResources] = [:]
    private var openingReads: [UUID: OpeningRead] = [:]
    private let defaults: UserDefaults
    private let cacheRoot: URL?
    private let readWorld: @Sendable (URL) async throws -> WorldSnapshot
    private let readRegion: RegionReader.Read

    private enum ReadPurpose { case opening, catalog, replacement }

    /// One read of a world, shared by the documents that ask for it meanwhile.
    private final class OpeningRead {
        struct Request {
            let documentURL: URL
            /// A first opening accepts any newer read of the same world. An explicit reread is over
            /// once a newer one replaces it.
            let follows: Bool
        }
        let url: URL
        let id: UUID
        let task: Task<WorldOpening, any Error>
        var requests: [UUID: Request]
        /// The newer read of the same folder that replaced this one.
        var successor: OpeningRead?

        init(url: URL, id: UUID, task: Task<WorldOpening, any Error>, requests: [UUID: Request]) {
            self.url = url
            self.id = id
            self.task = task
            self.requests = requests
        }
    }

    private final class WeakResources {
        weak var value: WorldResources?
        init(_ value: WorldResources) { self.value = value }
    }

    init(defaults: UserDefaults, cacheRoot: URL?,
         readWorld: @escaping @Sendable (URL) async throws -> WorldSnapshot = { try await WorldSnapshot.read($0) },
         readRegion: @escaping RegionReader.Read = RegionReader.scan) {
        self.defaults = defaults
        self.cacheRoot = cacheRoot
        self.readWorld = readWorld
        self.readRegion = readRegion
        names = PlayerNames(defaults: defaults)
        savedSearches = SavedSearches(defaults: defaults)
        worldFolders = WorldFolders(defaults: defaults)
    }

    /// The open resources of a snapshot's world, which its other dimensions share, or new ones.
    func resources(for snapshot: WorldSnapshot, folder: WorldFolders.Folder) async throws -> WorldResources {
        try await resources(for: snapshot, folder: folder, purpose: .opening)
    }

    func rereadResources(for snapshot: WorldSnapshot, folder: WorldFolders.Folder) async throws -> WorldResources {
        try await resources(for: snapshot, folder: folder, purpose: .replacement)
    }

    private func resources(for snapshot: WorldSnapshot, folder: WorldFolders.Folder,
                           purpose: ReadPurpose) async throws -> WorldResources {
        var adopted = false
        defer { if !adopted { snapshot.access.release() } }
        try Task.checkCancellation()
        openWorlds = openWorlds.filter { $0.value.value.map { !$0.isClosed } ?? false }
        let key = folder.id
        if purpose != .replacement, let open = openWorlds[key]?.value,
           open.url.resolvingSymlinksInPath() == snapshot.access.url.resolvingSymlinksInPath(),
           Set(snapshot.dimensions.map(\.id)).isSubset(of: Set(open.dimensions.map(\.id))) {
            return open
        }
        let prepared = try await WorldPreparation.read(snapshot, minecraft: names.minecraft)
        try Task.checkCancellation()
        // Another document may have finished opening this world while game data was loading.
        // Reuse it before creating any readers or starting another index.
        if let open = openWorlds[key]?.value, !open.isClosed {
            if purpose == .replacement || open.url.resolvingSymlinksInPath() != snapshot.access.url.resolvingSymlinksInPath() {
                try open.replaceSource(with: prepared)
                adopted = true
                guard !open.isClosed else { throw CancellationError() }
            } else {
                open.includeDimensions(from: prepared)
            }
            return open
        }
        let resources = WorldResources(prepared: prepared, names: names, savedSearches: savedSearches,
                                       settings: WorldSettings(folder: folder, defaults: defaults), cacheRoot: cacheRoot,
                                       readRegion: readRegion)
        openWorlds[key] = WeakResources(resources)
        adopted = true
        return resources
    }

    /// Normal Quit flushes the live views before their debounced SwiftUI tasks are cancelled.
    func saveViews() {
        for world in openWorlds.values { world.value?.saveViews() }
    }

    /// URLs are resolved by the reader off the main actor, before looking up shared resources.
    func initialDimension(at documentURL: URL, in folder: WorldFolders.Folder) async throws -> DimensionSnapshot {
        try await initialDimension(at: documentURL, in: folder, read: readWorld)
    }

    func initialDimension(at documentURL: URL, in folder: WorldFolders.Folder,
                          read: @escaping @MainActor (URL) async throws -> WorldSnapshot) async throws -> DimensionSnapshot {
        let opening = try await openingWorld(folder, documentURL: documentURL, purpose: .opening, read: read)
        do {
            try Task.checkCancellation()
            guard let resources = opening.resources else { throw CancellationError() }
            guard let dimensionID = resources.dimensionDocuments[documentURL.resolvingSymlinksInPath().path] else {
                // Discover additions through the same read coordinator, without retiring
                // existing readers. A move or explicit reread still supersedes this read.
                opening.finish()
                return try await dimensionSnapshot(at: documentURL, in: folder, purpose: .catalog, read: read)
            }
            return DimensionSnapshot(source: .opening(opening), folder: folder,
                                     dimensionID: dimensionID, documentURL: documentURL)
        } catch {
            opening.finish()
            throw error
        }
    }

    func rereadDimension(at documentURL: URL, in folder: WorldFolders.Folder) async throws -> DimensionSnapshot {
        try await rereadDimension(at: documentURL, in: folder, read: readWorld)
    }

    func rereadDimension(at documentURL: URL, in folder: WorldFolders.Folder,
                         read: @escaping @MainActor (URL) async throws -> WorldSnapshot) async throws -> DimensionSnapshot {
        try await dimensionSnapshot(at: documentURL, in: folder, purpose: .replacement, read: read)
    }

    private func dimensionSnapshot(at documentURL: URL, in folder: WorldFolders.Folder, purpose: ReadPurpose,
                                   read: @escaping @MainActor (URL) async throws -> WorldSnapshot) async throws -> DimensionSnapshot {
        let opening = try await openingWorld(folder, documentURL: documentURL, purpose: purpose, read: read)
        do {
            try Task.checkCancellation()
            guard let resources = opening.resources else { throw CancellationError() }
            guard let id = resources.dimensionDocuments[documentURL.resolvingSymlinksInPath().path] else {
                throw WorldOpenError.notADimension
            }
            return DimensionSnapshot(source: .opening(opening), folder: folder, dimensionID: id, documentURL: documentURL)
        } catch {
            opening.finish()
            throw error
        }
    }

    private func openingWorld(_ folder: WorldFolders.Folder, documentURL: URL, purpose: ReadPurpose,
                              read: @escaping @MainActor (URL) async throws -> WorldSnapshot) async throws -> WorldOpening {
        try Task.checkCancellation()
        let url = folder.url, key = folder.id
        var replaced: OpeningRead?
        if let previous = openingReads[key] {
            let isSameFolder = previous.url.resolvingSymlinksInPath() == url.resolvingSymlinksInPath()
            if purpose == .replacement || !isSameFolder {
                previous.task.cancel()
                openingReads[key] = nil
                if isSameFolder { replaced = previous }
            }
        }
        if openingReads[key] == nil, purpose == .opening,
           let open = openWorlds[key]?.value, !open.isClosed,
           open.url.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() { return try open.opening() }
        let pending: OpeningRead
        if let existing = openingReads[key] { pending = existing }
        else {
            let id = UUID()
            // The task's result holds one opening until every awaiting requester has received
            // its own. A canceled requester therefore cannot close a sibling's new resources.
            let task = Task {
                defer { completeOpeningRead(key: key, generation: id) }
                let snapshot = try await read(url)
                do {
                    try Task.checkCancellation()
                    guard let waiting = openingReads[key], waiting.id == id else { throw CancellationError() }
                    let paths = Set(snapshot.dimensionDocuments.keys)
                    // An invalid folder must not start background indexing just to be rejected.
                    guard waiting.requests.values.contains(where: { paths.contains($0.documentURL.resolvingSymlinksInPath().path) }) else { throw WorldOpenError.notADimension }
                }
                catch { snapshot.access.release(); throw error }
                return try await self.resources(for: snapshot, folder: folder, purpose: purpose).opening()
            }
            // Documents still opening move to the newer read, so its own requester leaving can't end it.
            pending = OpeningRead(url: url, id: id, task: task, requests: replaced?.requests.filter(\.value.follows) ?? [:])
            replaced?.successor = pending
            openingReads[key] = pending
        }
        let request = UUID(), follows = purpose != .replacement
        pending.requests[request] = .init(documentURL: documentURL, follows: follows)
        return try await withTaskCancellationHandler {
            defer { finishOpeningRead(request, key: key) }
            var current = pending
            while true {
                do {
                    let holding = try await current.task.value
                    try Task.checkCancellation()
                    guard let resources = holding.resources else { throw CancellationError() }
                    return try resources.opening()
                } catch {
                    try Task.checkCancellation()
                    guard follows, let newer = current.successor else { throw error }
                    current = newer
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishOpeningRead(request, key: key) }
        }
    }

    /// A request belongs to one read at a time: the current one, or a retired one that no longer counts it.
    private func finishOpeningRead(_ request: UUID, key: UUID) {
        guard let current = openingReads[key], current.requests.removeValue(forKey: request) != nil,
              current.requests.isEmpty else { return }
        current.task.cancel()
        openingReads[key] = nil
    }

    private func completeOpeningRead(key: UUID, generation: UUID) {
        if openingReads[key]?.id == generation { openingReads[key] = nil }
    }
}
