import Foundation
import ChunkseeKit
import Observation
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

/// Balanced access that can outlive a cancelled read until that read actually finishes.
nonisolated final class WorldReadAccess: Sendable {
    let url: URL
    private let accessing: Mutex<Bool>

    init(_ url: URL) {
        self.url = url
        accessing = Mutex(url.startAccessingSecurityScopedResource())
    }

    func release() {
        accessing.withLock { active in
            if active { url.stopAccessingSecurityScopedResource() }
            active = false
        }
    }

    deinit { release() }
}

/// Only the small opening metadata is read here. Regions remain lazy, read by the session.
nonisolated struct WorldSnapshot: Sendable {
    let access: WorldReadAccess
    let world: World
    let dimensions: [ChunkseeKit.Dimension]
    /// Resolved document paths to dimension IDs, prepared off-main with the opening metadata.
    let dimensionDocuments: [String: String]
    let players: [PlayerInfo]
    let details: WorldDetails

    @concurrent
    static func read(_ url: URL) async throws -> WorldSnapshot {
        try readContents(url)
    }

    /// Outside the framework's initial read, coordinate access with the document's presenter.
    @concurrent
    static func read(_ url: URL, coordinator: sending NSFileCoordinator) async throws -> WorldSnapshot {
        var coordinationError: NSError?
        var result: Result<WorldSnapshot, any Error>?
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { coordinatedURL in
            result = Result { try readContents(coordinatedURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw WorldOpenError.unreadable }
        return try result.get()
    }

    static func readContents(_ url: URL,
                             readDimensions: @Sendable (World) -> [ChunkseeKit.Dimension] = { $0.dimensions() },
                             readPlayers: @Sendable (World) -> [PlayerInfo] = { $0.players() }) throws -> WorldSnapshot {
        let access = WorldReadAccess(url)
        do {
            try Task.checkCancellation()
            let world = try World(contentsOf: url)
            let dimensions = readDimensions(world)
            var documents: [String: String] = [:]
            for dimension in dimensions {
                let path = dimension.documentURL(inWorldAt: url).resolvingSymlinksInPath().path
                if documents[path] == nil { documents[path] = dimension.id }
            }
            // Definitions are composed once by WorldPreparation, after the selected game is
            // known. These saved facts do not depend on that selection.
            let details = WorldDetails(info: WorldInfoSnapshot.read(world, dimensions: dimensions).value,
                                       mapSnapshot: WorldMapSnapshot.read(world).value)
            let snapshot = WorldSnapshot(access: access, world: world, dimensions: dimensions, dimensionDocuments: documents,
                                         players: readPlayers(world), details: details)
            try Task.checkCancellation()
            return snapshot
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as WorldOpenError {
            throw error
        } catch WorldError.missingLevelDat {
            throw WorldOpenError.notAWorld
        } catch {
            throw WorldOpenError.unreadable
        }
    }
}

extension ChunkseeKit.Dimension {
    /// The folder that is this dimension's document. In the older layout the Overworld's files sit
    /// directly in the world folder, which isn't a document, so its region folder stands in.
    nonisolated func documentURL(inWorldAt world: URL) -> URL {
        url.standardizedFileURL == world.standardizedFileURL ? regionDirectory : url
    }
}

/// A dimension document's opening read: its world's metadata, read through the world's access.
nonisolated struct DimensionSnapshot: Sendable {
    enum Source: Sendable {
        case snapshot(WorldSnapshot)
        case opening(WorldOpening)
    }
    let source: Source
    let folder: WorldFolders.Folder
    let dimensionID: String
    let documentURL: URL

    @concurrent
    static func read(_ url: URL, folders: WorldFolders) async throws -> DimensionSnapshot {
        try readContents(url, folders: folders)
    }

    /// Outside the framework's initial read, coordinate access with the document's presenter.
    @concurrent
    static func read(_ url: URL, folders: WorldFolders, coordinator: sending NSFileCoordinator) async throws -> DimensionSnapshot {
        var coordinationError: NSError?
        var result: Result<DimensionSnapshot, any Error>?
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { coordinatedURL in
            result = Result { try readContents(coordinatedURL, folders: folders) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw WorldOpenError.unreadable }
        return try result.get()
    }

    private static func readContents(_ url: URL, folders: WorldFolders) throws -> DimensionSnapshot {
        guard let folder = folders.world(containing: url) else { throw WorldOpenError.needsWorldFolder }
        let world = try WorldSnapshot.readContents(folder.url)
        let path = url.resolvingSymlinksInPath().path
        guard let dimensionID = world.dimensionDocuments[path] else {
            world.access.release()
            throw WorldOpenError.notADimension
        }
        return DimensionSnapshot(source: .snapshot(world), folder: folder,
                                 dimensionID: dimensionID, documentURL: url)
    }

    @MainActor
    func discardUnused() {
        switch source {
        case .snapshot(let world): world.access.release()
        case .opening(let opening): opening.finish()
        }
    }

    /// Attach before finishing the opening, so closing the previous last view cannot end access.
    @MainActor
    func makeSession(in model: AppModel, reusing previous: WorldSession? = nil) async throws -> WorldSession {
        func attach(_ resources: WorldResources) -> WorldSession {
            if let previous, !previous.isClosed, previous.resources === resources,
               previous.selectedDimensionID == dimensionID { return previous }
            return WorldSession(resources: resources, dimensionID: dimensionID)
        }
        switch source {
        case .snapshot(let world):
            let resources: WorldResources
            if previous?.resources.settings.worldID == folder.id {
                resources = try await model.rereadResources(for: world, folder: folder)
            } else {
                resources = try await model.resources(for: world, folder: folder)
            }
            return attach(resources)
        case .opening(let opening):
            defer { opening.finish() }
            guard let resources = opening.resources, !resources.isClosed else { throw CancellationError() }
            return attach(resources)
        }
    }
}

/// Each dimension folder is a read-only URL document. DocumentGroup supplies the Open panel,
/// duplicate-open handling, recent documents, file coordination, window tabs and restoration.
/// Dimensions of one world share its resources, which close with the last of them.
@Observable
final class WorldDocument: ReadableDocument {
    nonisolated static let readableContentTypes: [UTType] = [.folder]
    let configuration: URLDocumentConfiguration
    private let model: AppModel
    private(set) var session: WorldSession?
    private(set) var openingFailure: String?
    @ObservationIgnored private var applyGeneration = UUID()
    /// World folders opened before the failed read began, so only a later one calls for another read.
    @ObservationIgnored private var openingsBeforeRead = 0
    /// Reads a world with this window's file coordinator. A shared read can outlive the window,
    /// so it keeps only the configuration.
    @ObservationIgnored var readWorld: @MainActor (URL) async throws -> WorldSnapshot

    init(configuration: URLDocumentConfiguration, model: AppModel) {
        self.configuration = configuration
        self.model = model
        readWorld = { try await WorldSnapshot.read($0, coordinator: configuration.makeFileCoordinator()) }
    }

    nonisolated struct Reader: DocumentReader {
        let folders: WorldFolders
        var model: AppModel?
        var reuseOpenWorld: @MainActor @Sendable () -> Bool = { true }
        var reportFailure: @MainActor @Sendable (URL, any Error) -> Void = { _, _ in }

        /// A world folder isn't itself a document: it holds one for each dimension. Reading it
        /// remembers the world's access and lists those, for its window to open instead.
        @concurrent
        func read(from source: sending URL, progress: consuming Subprogress) async throws -> sending FolderSnapshot {
            try await readFolder(source)
        }

        @concurrent
        func readFolder(_ source: URL) async throws -> FolderSnapshot {
            do { return try await readContents(source) }
            catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                await reportFailure(source, error)
                throw error
            }
        }

        @concurrent
        private func readContents(_ source: URL) async throws -> FolderSnapshot {
            try Task.checkCancellation()
            do {
                let world = try World(contentsOf: source)
                let dimensions = world.dimensions().map { $0.documentURL(inWorldAt: source) }
                try Task.checkCancellation()
                try folders.remember(source)
                return .world(dimensions: dimensions)
            } catch WorldError.missingLevelDat {
                do {
                    if let model {
                        guard let folder = folders.world(containing: source) else { throw WorldOpenError.needsWorldFolder }
                        let snapshot: DimensionSnapshot
                        if await reuseOpenWorld() {
                            snapshot = try await model.initialDimension(at: source, in: folder)
                        } else {
                            snapshot = try await model.rereadDimension(at: source, in: folder)
                        }
                        do { try Task.checkCancellation() }
                        catch { await snapshot.discardUnused(); throw error }
                        return .dimension(snapshot)
                    }
                    return .dimension(try await DimensionSnapshot.read(source, folders: folders))
                } catch WorldOpenError.needsWorldFolder {
                    // Without a containing world, an arbitrary folder isn't known to be a
                    // dimension. Ask for a world instead of diagnosing lost access to one.
                    throw WorldOpenError.notAWorld
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw WorldOpenError.unreadable
            }
        }
    }

    nonisolated enum FolderSnapshot: Sendable {
        case dimension(DimensionSnapshot)
        case world(dimensions: [URL])
    }

    /// The dimension documents to open in place of this one, when it's a world folder.
    private(set) var worldDimensions: [URL]?

    func reader(configuration: sending ReadConfiguration) -> sending Reader {
        makeReader()
    }

    func makeReader() -> Reader {
        let generation = UUID()
        applyGeneration = generation
        openingsBeforeRead = model.worldFolders.openedCount
        openingFailure = nil
        return Reader(folders: model.worldFolders, model: model, reuseOpenWorld: { [weak self] in
            guard let self else { return false }
            return self.session == nil
        }, reportFailure: { [weak self] source, error in
            self?.reportFailure(error, from: source, generation: generation)
        })
    }

    /// Whether the failure is this document's current one, and so was shown.
    @discardableResult
    private func reportFailure(_ error: any Error, from source: URL, generation: UUID) -> Bool {
        guard !(error is CancellationError), !Task.isCancelled,
              applyGeneration == generation, session == nil else { return false }
        if let currentURL = configuration.fileURL,
           currentURL.standardizedFileURL != source.standardizedFileURL { return false }
        // SwiftUI can retain a restored window after reading or applying throws. Preserve the
        // native error and make that state visible without replacing a newer or loaded session.
        openingFailure = error.localizedDescription
        return true
    }

    func apply(snapshot: sending FolderSnapshot, previous: sending FolderSnapshot?) async throws {
        let generation = UUID()
        applyGeneration = generation
        switch snapshot {
        case .dimension(let dimension):
            let source = configuration.fileURL ?? dimension.documentURL
            do { try await replaceSession(dimension, generation: generation) }
            catch {
                reportFailure(error, from: source, generation: generation)
                throw error
            }
        case .world(let dimensions):
            try Task.checkCancellation()
            worldDimensions = dimensions
        }
        if generation == applyGeneration { openingFailure = nil }
    }

    /// macOS can restore a window before its world's access exists, and then may not read that window
    /// again. While the window shows that failure, this reads it once each time its own world's folder
    /// is opened. Other worlds' folders neither start a read nor interrupt one.
    func readAgainWhenItsWorldOpens() async {
        // A move counts too, because it can end a read that was under way.
        let changes = Observations { [folders = model.worldFolders, configuration] in (folders.openedCount, configuration.fileURL) }
        for await (_, url) in changes {
            guard let url, let world = await model.worldFolders.worldOpened(after: openingsBeforeRead, containing: url) else { continue }
            // macOS may have read or moved the window meanwhile. A move is the next change here.
            guard !Task.isCancelled, session == nil, openingFailure != nil else { return }
            guard url == configuration.fileURL else { continue }
            await readAgain(at: url, in: world.folder, openings: world.turn)
            if session != nil { return }
        }
    }

    private func readAgain(at url: URL, in folder: WorldFolders.Folder, openings: Int) async {
        let generation = UUID()
        applyGeneration = generation
        do {
            // The world's other windows may be opening too; this shares their read.
            let snapshot = try await model.initialDimension(at: url, in: folder, read: readWorld)
            try await replaceSession(snapshot, generation: generation)
            if generation == applyGeneration { openingFailure = nil }
        } catch is CancellationError {
            // The window closed or its world moved. Its folder still counts as newly opened.
        } catch {
            // Only a failure that is still this window's own uses up the opening.
            if reportFailure(error, from: url, generation: generation) { openingsBeforeRead = openings }
        }
    }

    private func replaceSession(_ snapshot: DimensionSnapshot, generation: UUID) async throws {
        var current = snapshot
        var adopted = false
        defer { if !adopted { current.discardUnused() } }
        try Task.checkCancellation()
        while let url = configuration.fileURL,
              url.resolvingSymlinksInPath() != current.documentURL.resolvingSymlinksInPath() {
            // A move was reported while the snapshot was being read.
            current.discardUnused()
            guard let folder = model.worldFolders.world(containing: url) else { throw WorldOpenError.needsWorldFolder }
            current = try await model.rereadDimension(at: url, in: folder, read: readWorld)
            try Task.checkCancellation()
            guard generation == applyGeneration else { return }
        }
        guard generation == applyGeneration else { return }
        let oldSession = session
        let opened = try await current.makeSession(in: model, reusing: oldSession)
        adopted = true
        guard !Task.isCancelled, generation == applyGeneration else {
            if opened !== oldSession { opened.close(); await opened.waitUntilClosed() }
            try Task.checkCancellation()
            return
        }
        if opened !== oldSession {
            oldSession?.close()
            await oldSession?.waitUntilClosed()
            guard !Task.isCancelled, generation == applyGeneration else {
                opened.close(); await opened.waitUntilClosed()
                try Task.checkCancellation()
                return
            }
            session = opened
        }
    }

    /// macOS updates the document URL after a Finder move; lazy region readers need the new paths.
    func followFileURL() async throws {
        guard let url = configuration.fileURL, let dimension = session?.presentation.selectedDimension, let session,
              url.resolvingSymlinksInPath() != dimension.documentURL(inWorldAt: session.url).resolvingSymlinksInPath() else { return }
        let generation = UUID()
        applyGeneration = generation
        guard let folder = model.worldFolders.world(containing: url) else { throw WorldOpenError.needsWorldFolder }
        let snapshot = try await model.rereadDimension(at: url, in: folder, read: readWorld)
        try Task.checkCancellation()
        guard generation == applyGeneration else { snapshot.discardUnused(); return }
        try await replaceSession(snapshot, generation: generation)
    }

    isolated deinit { session?.close() }
}

struct WorldDocumentView: View {
    let document: WorldDocument
    @Environment(\.openDocument) private var openDocument
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let dimensions = document.worldDimensions {
                opening
                    .task { await openInstead(dimensions) }
            } else if let session = document.session {
                WorldView(session: session)
                    .background(DocumentWindowTitle(title: session.selectedDimensionID.map { session.presentation.dimensionName($0) } ?? session.presentation.displayName))
                    .id(ObjectIdentifier(session))
                    // Capture only the action: the session must not keep its own view or document alive.
                    .onAppear { session.routing.openDocument = { [openDocument] in try await openDocument(at: $0) } }
            } else if let failure = document.openingFailure {
                ContentUnavailableView {
                    Label("Couldn’t Read World", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Close", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                .frame(minWidth: WorldView.minimumContentSize.width, maxWidth: .infinity,
                       minHeight: WorldView.minimumContentSize.height, maxHeight: .infinity)
                .task { await document.readAgainWhenItsWorldOpens() }
            } else {
                opening
            }
        }
        .task(id: document.configuration.fileURL) {
            do { try await document.followFileURL() }
            catch is CancellationError {}
            catch { errorMessage = error.localizedDescription }
        }
        .alert("Couldn’t Read World", isPresented: Binding {
            errorMessage != nil || document.session?.routing.openFailure != nil
        } set: { if !$0 { errorMessage = nil; document.session?.routing.openFailure = nil } }) {
            Button("OK", role: .cancel) { if document.worldDimensions != nil { dismiss() } }
        } message: { Text(errorMessage ?? document.session?.routing.openFailure ?? "") }
    }

    private var opening: some View {
        ProgressView("Opening world…")
            .frame(minWidth: WorldView.minimumContentSize.width, maxWidth: .infinity,
                   minHeight: WorldView.minimumContentSize.height, maxHeight: .infinity)
    }

    /// Opens a world folder's dimensions, then closes the folder's own window. Opened last, the
    /// first dimension ends up in front.
    private func openInstead(_ dimensions: [URL]) async {
        do {
            for url in dimensions.reversed() { try await openDocument(at: url) }
            dismiss()
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
