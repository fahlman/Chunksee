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
    /// Players to ask about, in order. One task sends every document's requests, one at a time, so a
    /// rate limit or a lost connection stops them all.
    @ObservationIgnored private var queue: [UUID] = []
    @ObservationIgnored private var sender: Task<Void, Never>?
    /// Players Mojang has no profile for.
    @ObservationIgnored private var withoutProfile: Set<UUID> = []
    /// Players whose request failed or was held back, asked about again together after the pause.
    @ObservationIgnored private var unanswered: Set<UUID> = []
    /// Pauses each unanswered player has waited through since a document last requested that player.
    @ObservationIgnored private var retries: [UUID: Int] = [:]
    /// Nothing at all is sent during a rate limit's pause.
    @ObservationIgnored private var pause: (task: Task<Void, Never>, isRateLimit: Bool)?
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
    /// answer: that player is asked about again after a pause, or when a document requests that player
    /// again, which also renews the player's retries. During a rate limit, new requests wait too.
    func lookUp(_ uuids: [UUID]) async {
        guard looksUpOnline, !Task.isCancelled else { return }
        var queued = Set(queue)
        for uuid in uuids where name(for: uuid) == nil && !withoutProfile.contains(uuid) {
            retries[uuid] = 0
            unanswered.remove(uuid)
            if queued.insert(uuid).inserted { queue.append(uuid) }
        }
        sendRequests()
        // The names must still arrive if this caller closes, since another document may be waiting
        // for them. Permission and source changes cancel through the owner.
        await sender?.value
    }

    /// Turning lookups off or clearing the names cancels this task, so its answer isn't saved.
    private func sendRequests() {
        guard sender == nil, pause?.isRateLimit != true, !queue.isEmpty else { return }
        let mojang = mojang
        sender = onlineWork.start(priority: nil) { [weak self] in
            while !Task.isCancelled, let self, let uuid = self.queue.first {
                guard self.name(for: uuid) == nil else {   // found in the local caches meanwhile
                    self.queue.removeFirst()
                    self.retries[uuid] = nil
                    continue
                }
                let answer: Result<String?, any Error>
                do { answer = .success(try await mojang.name(for: uuid)) } catch { answer = .failure(error) }
                guard !Task.isCancelled else { return }
                self.receive(answer)
            }
            guard !Task.isCancelled else { return }
            self?.sender = nil
        }
    }

    /// Takes the answer about the first player in the queue.
    private func receive(_ answer: Result<String?, any Error>) {
        switch answer {
        case .success(let found):
            let uuid = queue.removeFirst()
            retries[uuid] = nil
            guard let found else {
                withoutProfile.insert(uuid)
                return
            }
            online[uuid] = found
            defaults.set(Dictionary(uniqueKeysWithValues: online.map { ($0.key.uuidString, $0.value) }), forKey: Keys.online)
        case .failure(let error):
            let isRateLimit = error as? MojangProfiles.LookupError == .unexpectedStatus(429)
            // Without a connection or under a rate limit, asking about the rest now would fail the same way.
            let failed = isRateLimit || error is URLError ? queue : Array(queue.prefix(1))
            queue.removeFirst(failed.count)
            for uuid in failed {
                if retries[uuid, default: 0] < Self.retryDelays.count { unanswered.insert(uuid) } else { retries[uuid] = nil }
            }
            if isRateLimit || !unanswered.isEmpty { startPause(isRateLimit: isRateLimit) }
        }
    }

    /// One shared pause at a time, however many documents asked, as long as the player with the most
    /// retries left needs. A rate limit always gets a full pause. A player's retries run out, so an
    /// offline Mac isn't asked for ever.
    private func startPause(isRateLimit: Bool) {
        guard pause == nil || isRateLimit else { return }
        pause?.task.cancel()
        let delay = Self.retryDelays[unanswered.compactMap { retries[$0] }.min() ?? 0], wait = waitBeforeRetry
        let task = onlineWork.start(priority: nil) { [weak self] in
            try? await wait(delay)
            guard !Task.isCancelled, let self else { return }
            self.pause = nil
            for uuid in self.unanswered { self.retries[uuid, default: 0] += 1 }
            self.queue += self.unanswered.sorted { $0.uuidString < $1.uuidString }
            self.unanswered = []
            self.sendRequests()
        }
        pause = task.map { (task: $0, isRateLimit: isRateLimit) }
    }

    /// Waits for the requests and pauses no caller holds, including ones they start.
    func waitForOnlineWork() async { await onlineWork.waitUntilFinished() }

    private func cancelOnline() {
        onlineWork.cancel()
        sender = nil
        pause = nil
        queue = []
        withoutProfile = []
        unanswered = []
        retries = [:]
    }

    func clearOnlineNames() {
        cancelOnline()
        online = [:]
        defaults.removeObject(forKey: Keys.online)
    }
}
