import Foundation
import ChunkseeKit
import Observation

/// Looks up a player's current name from Mojang's public profile service.
nonisolated struct MojangProfiles: Sendable {
    /// Fetches a URL; injectable so tests never touch the network.
    var fetch: @Sendable (URL) async throws -> (Data, Int) = { url in
        let (data, response) = try await URLSession.shared.data(from: url)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    enum LookupError: Error, Equatable {
        case unexpectedStatus(Int)
    }

    /// No network or a rate limit, so asking about the next player now would fail the same way.
    static func affectsEveryPlayer(_ error: any Error) -> Bool {
        error is URLError || error as? LookupError == .unexpectedStatus(429)
    }

    static func profileURL(for uuid: UUID) -> URL {
        let hex = uuid.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        return URL(string: "https://sessionserver.mojang.com/session/minecraft/profile/\(hex)")!
    }

    /// The player's current name, or `nil` when Mojang has no such profile (204/404).
    func name(for uuid: UUID) async throws -> String? {
        let (data, status) = try await fetch(Self.profileURL(for: uuid))
        switch status {
        case 200:
            struct Profile: Decodable { var name: String }
            return try JSONDecoder().decode(Profile.self, from: data).name
        case 204, 404:
            return nil
        default:
            throw LookupError.unexpectedStatus(status)
        }
    }
}

/// Inputs that require another name-source request; movement and inspector values do not.
struct PlayerNameRequest: Equatable {
    let folder: URL?
    let online: Bool
    let players: Set<UUID>
}

/// Player names shared by documents, with an app-wide work owner and independent source scopes.
/// Permissions and source identity still decide which results may be published.
@Observable
final class PlayerNames {
    private(set) var local: [UUID: String] = [:]
    private(set) var online: [UUID: String] = [:]
    let minecraft: MinecraftResources
    var minecraftFolder: URL? { minecraft.folder }

    /// Looking up a name sends that player's UUID to Mojang, only while this remains on.
    var looksUpOnline: Bool {
        didSet {
            defaults.set(looksUpOnline, forKey: Keys.looksUpOnline)
            if looksUpOnline != oldValue { cancelOnline() }
        }
    }

    private let defaults: UserDefaults
    private let mojang: MojangProfiles
    private let readCaches: @Sendable (URL) async -> [UUID: String]
    private let work: BackgroundWork
    private let localWork: BackgroundWork.Scope
    private let onlineWork: BackgroundWork.Scope
    @ObservationIgnored private var localGeneration = UUID()
    @ObservationIgnored private var localTask: Task<Void, Never>?
    @ObservationIgnored private var onlineGeneration = UUID()
    /// Players being asked about, or already answered: a name, or no such profile.
    @ObservationIgnored private var attempted: Set<UUID> = []
    /// Players whose request failed, asked about again together after a pause.
    @ObservationIgnored private var unanswered: Set<UUID> = []
    @ObservationIgnored private var retries = 0
    @ObservationIgnored private var isRetryScheduled = false
    static let retryDelays: [Duration] = [.seconds(60), .seconds(300), .seconds(900)]
    @ObservationIgnored var waitBeforeRetry: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    private enum Keys {
        static let looksUpOnline = "looksUpPlayerNamesOnline"
        static let online = "onlinePlayerNames"
    }

    init(defaults: UserDefaults, mojang: MojangProfiles = MojangProfiles(),
         readCaches: @escaping @Sendable (URL) async -> [UUID: String] = PlayerNames.readLocalCaches) {
        let work = BackgroundWork()
        self.work = work
        localWork = work.makeScope()
        onlineWork = work.makeScope()
        self.defaults = defaults
        minecraft = MinecraftResources(defaults: defaults)
        self.mojang = mojang
        self.readCaches = readCaches
        looksUpOnline = defaults.bool(forKey: Keys.looksUpOnline)
        if let saved = defaults.dictionary(forKey: Keys.online) as? [String: String] {
            online = Dictionary(uniqueKeysWithValues: saved.compactMap { key, name in UUID(uuidString: key).map { ($0, name) } })
        }
    }

    isolated deinit {
        work.close()
    }

    func name(for uuid: UUID) -> String? { local[uuid] ?? online[uuid] }

    func request(for players: [PlayerInfo]) -> PlayerNameRequest {
        PlayerNameRequest(folder: minecraftFolder, online: looksUpOnline, players: Set(players.map(\.uuid)))
    }

    func load(_ request: PlayerNameRequest) async {
        guard request.folder == minecraftFolder, request.online == looksUpOnline, !Task.isCancelled else { return }
        await reloadLocal()
        guard request.folder == minecraftFolder, request.online == looksUpOnline, !Task.isCancelled else { return }
        await lookUp(request.players.sorted { $0.uuidString < $1.uuidString })
    }

    func chooseMinecraftFolder(_ url: URL) async {
        clearLocal()
        minecraft.choose(url)
        await reloadLocal()
    }

    func forgetMinecraftFolder() {
        clearLocal()
        minecraft.forget()
    }

    private func clearLocal() {
        localGeneration = UUID()
        localWork.cancel()
        localTask = nil
        local = [:]
    }

    /// Pending reads belong to the shared source, including when a requesting view disappears.
    /// Only overlapping requests coalesce; a subsequent reload still rereads the local caches.
    func reloadLocal() async {
        guard let folder = minecraftFolder, let access = minecraft.access, !Task.isCancelled else { return }
        if let pending = localTask {
            await pending.value
            return
        }
        localGeneration = UUID()
        let id = localGeneration, read = readCaches
        guard let task = localWork.start(priority: nil, operation: { [weak self] in
            defer { if self?.localGeneration == id { self?.localTask = nil } }
            let names = await read(folder)
            withExtendedLifetime(access) {}
            guard !Task.isCancelled, let self, self.localGeneration == id, self.minecraftFolder == folder else { return }
            self.local = names
        }) else { return }
        localTask = task
        await task.value
    }

    @concurrent
    private nonisolated static func readLocalCaches(_ folder: URL) async -> [UUID: String] {
        guard !Task.isCancelled else { return [:] }
        return UserCache.names(under: folder).mapValues(\.name)
    }

    /// Asks once per permission session for each player Mojang answers about. A failed request is no
    /// answer: that player is asked about again after a pause, or when another request arrives.
    func lookUp(_ uuids: [UUID]) async {
        retries = 0
        await ask(about: uuids)
    }

    /// Each batch checks permission before sending the next request and before saving its answer,
    /// including after Clear Names.
    private func ask(about uuids: [UUID]) async {
        guard looksUpOnline, !Task.isCancelled else { return }
        let generation = onlineGeneration, mojang = mojang
        guard let task = onlineWork.start(priority: nil, operation: { [weak self] in
            for (index, uuid) in uuids.enumerated() {
                guard !Task.isCancelled, let self, self.looksUpOnline, self.onlineGeneration == generation else { return }
                guard self.name(for: uuid) == nil, self.attempted.insert(uuid).inserted else { continue }
                let answer: Result<String?, any Error>
                do { answer = .success(try await mojang.name(for: uuid)) } catch { answer = .failure(error) }
                guard self.onlineGeneration == generation else { return }
                guard !Task.isCancelled, self.looksUpOnline else {
                    self.attempted.remove(uuid)
                    return
                }
                switch answer {
                case .success(let found):
                    self.unanswered.remove(uuid)
                    guard let found else { continue }
                    self.online[uuid] = found
                    self.defaults.set(Dictionary(uniqueKeysWithValues: self.online.map { ($0.key.uuidString, $0.value) }),
                                      forKey: Keys.online)
                case .failure(let error):
                    self.attempted.remove(uuid)
                    guard MojangProfiles.affectsEveryPlayer(error) else {
                        self.unanswered.insert(uuid)
                        continue
                    }
                    self.unanswered.formUnion(uuids[index...])
                    self.retryUnanswered()
                    return
                }
            }
            self?.retryUnanswered()
        }) else { return }
        // Another document may already have skipped this UUID as attempted. Its name must still
        // arrive if this caller closes; permission/source changes cancel through the owner.
        await task.value
    }

    /// One shared pause at a time, however many documents asked. The pauses lengthen and then stop,
    /// so an offline Mac isn't asked for ever.
    private func retryUnanswered() {
        guard !unanswered.isEmpty, !isRetryScheduled, retries < Self.retryDelays.count else { return }
        let delay = Self.retryDelays[retries], generation = onlineGeneration, wait = waitBeforeRetry
        retries += 1
        isRetryScheduled = true
        onlineWork.start(priority: nil) { [weak self] in
            try? await wait(delay)
            guard !Task.isCancelled, let self, self.onlineGeneration == generation else { return }
            self.isRetryScheduled = false
            let players = self.unanswered.sorted { $0.uuidString < $1.uuidString }
            self.unanswered = []
            await self.ask(about: players)
        }
    }

    private func cancelOnline() {
        onlineGeneration = UUID()
        onlineWork.cancel()
        attempted = []
        unanswered = []
        retries = 0
        isRetryScheduled = false
    }

    func clearOnlineNames() {
        cancelOnline()
        online = [:]
        defaults.removeObject(forKey: Keys.online)
    }
}
