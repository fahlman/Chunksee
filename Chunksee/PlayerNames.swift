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

/// The time that retries follow, injectable so tests don't wait for real minutes.
struct RetryClock {
    var now: @MainActor () -> ContinuousClock.Instant = { .now }
    var wait: @MainActor (_ until: ContinuousClock.Instant) async throws -> Void = { try await ContinuousClock().sleep(until: $0) }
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
    /// When each player whose request failed or was held back is asked about again. Every player keeps
    /// their own time, so one failure neither shortens nor uses up another player's pause.
    @ObservationIgnored private var due: [UUID: ContinuousClock.Instant] = [:]
    /// Pauses each player has waited through since a document last requested that player.
    @ObservationIgnored private var retries: [UUID: Int] = [:]
    /// Nothing at all is sent before this time, even after lookups are turned off and on.
    @ObservationIgnored private var rateLimitEnd: ContinuousClock.Instant?
    /// The one wait for the next time something can be sent.
    @ObservationIgnored private var alarm: (time: ContinuousClock.Instant, task: Task<Void, Never>)?
    static let retryDelays: [Duration] = [.seconds(60), .seconds(300), .seconds(900)]
    @ObservationIgnored var clock = RetryClock()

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
        var queued = Set(queue), addsRequests = false
        for uuid in uuids where name(for: uuid) == nil && !withoutProfile.contains(uuid) {
            retries[uuid] = nil
            due[uuid] = nil
            guard queued.insert(uuid).inserted else { continue }
            queue.append(uuid)
            addsRequests = true
        }
        // A caller whose players are all being asked about already has nothing of its own to wait for.
        guard addsRequests else { return }
        sendRequests()
        setAlarm()
        // The names must still arrive if this caller closes, since another document may be waiting
        // for them. Permission and source changes cancel through the owner.
        await sender?.value
    }

    private var isRateLimited: Bool { rateLimitEnd.map { clock.now() < $0 } ?? false }

    /// The player to ask about now, if any. Every request passes here, so none is sent during a rate limit.
    private var nextPlayer: UUID? { isRateLimited ? nil : queue.first }

    /// Turning lookups off or clearing the names cancels this task, so its answer isn't saved.
    private func sendRequests() {
        guard sender == nil, nextPlayer != nil else { return }
        let mojang = mojang
        sender = onlineWork.start(priority: nil) { [weak self] in
            while !Task.isCancelled, let self, let uuid = self.nextPlayer {
                guard self.name(for: uuid) == nil else {   // found in the local caches meanwhile
                    self.queue.removeFirst()
                    self.retries[uuid] = nil
                    continue
                }
                let answer: Result<String?, any Error>
                do { answer = .success(try await mojang.name(for: uuid)) } catch { answer = .failure(error) }
                guard !Task.isCancelled else { return }
                self.receive(answer, about: uuid)
            }
            guard !Task.isCancelled else { return }
            self?.sender = nil
        }
    }

    /// Takes the answer about the first player in the queue.
    private func receive(_ answer: Result<String?, any Error>, about uuid: UUID) {
        switch answer {
        case .success(let found):
            queue.removeFirst()
            retries[uuid] = nil
            guard let found else {
                withoutProfile.insert(uuid)
                return
            }
            online[uuid] = found
            defaults.set(Dictionary(uniqueKeysWithValues: online.map { ($0.key.uuidString, $0.value) }), forKey: Keys.online)
        case .failure(let error):
            let now = clock.now(), isRateLimit = error as? MojangProfiles.LookupError == .unexpectedStatus(429)
            // A rate limit gets a full pause even when this player has no retry left.
            if isRateLimit { rateLimitEnd = now + (delay(for: uuid) ?? Self.retryDelays.last!) }
            // Without a connection or under a rate limit, asking about the rest now would fail the same way.
            let failed = isRateLimit || error is URLError ? queue : [uuid]
            queue.removeFirst(failed.count)
            for uuid in failed {
                due[uuid] = delay(for: uuid).map { now + $0 }
                if due[uuid] == nil { retries[uuid] = nil }
            }
            setAlarm()
        }
    }

    /// The player's next pause, or `nil` when their retries ran out, so an offline Mac isn't asked for ever.
    private func delay(for uuid: UUID) -> Duration? {
        let used = retries[uuid, default: 0]
        return used < Self.retryDelays.count ? Self.retryDelays[used] : nil
    }

    /// Wakes when the next player is due, or when the rate limit ends if anyone is waiting for that.
    private func setAlarm() {
        let isWaiting = !queue.isEmpty || !due.isEmpty
        let time = isRateLimited ? (isWaiting ? rateLimitEnd : nil) : due.values.min()
        guard alarm?.time != time else { return }
        alarm?.task.cancel()
        alarm = nil
        guard let time else { return }
        let wait = clock.wait
        let task = onlineWork.start(priority: nil) { [weak self] in
            try? await wait(time)
            guard !Task.isCancelled, let self else { return }
            self.alarm = nil
            self.queueDuePlayers()
            self.sendRequests()
            self.setAlarm()
        }
        alarm = task.map { (time: time, task: $0) }
    }

    private func queueDuePlayers() {
        let now = clock.now(), ready = due.filter { $0.value <= now }.keys.sorted { $0.uuidString < $1.uuidString }
        for uuid in ready {
            due[uuid] = nil
            retries[uuid, default: 0] += 1
        }
        queue += ready
    }

    /// Waits for the requests and pauses no caller holds, including ones they start.
    func waitForOnlineWork() async { await onlineWork.waitUntilFinished() }

    private func cancelOnline() {
        onlineWork.cancel()
        sender = nil
        alarm = nil
        queue = []
        withoutProfile = []
        due = [:]
        retries = [:]
    }

    func clearOnlineNames() {
        cancelOnline()
        online = [:]
        defaults.removeObject(forKey: Keys.online)
    }
}
