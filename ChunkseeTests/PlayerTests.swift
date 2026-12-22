import CoreGraphics
import Foundation
import ChunkseeKit
import ChunkseeKitTestSupport
import Observation
import SwiftUI
import Testing
@testable import ChunkseeTestHost

@Suite(.isolatedStores) struct PlayerMarkerTests {
    let you = UUID(uuidString: "52DFB519-DE9C-47E6-BC6C-BB053CC423E7")!
    let friend = UUID(uuidString: "06D119DA-BC79-410F-8F7B-062CE442A86D")!
    let legacy = UUID(uuidString: "11C0E607-2120-4B62-A7E5-938F830B3CE7")!

    func pos(_ x: Double, _ z: Double) -> NBT { .list([.double(x), .double(64), .double(z)]) }

    var playerData: [(uuid: UUID, data: NBT)] {
        [
            (you, .compound([
                "DataVersion": .int(5023), "Dimension": .string("minecraft:overworld"), "Pos": pos(-2806.6, -3895.2),
                "LastDeathLocation": .compound(["dimension": .string("minecraft:the_nether"), "pos": .intArray([10, 70, 20])]),
                "respawn": .compound(["dimension": .string("minecraft:overworld"), "pos": .intArray([-2811, 48, -3918])]),
            ])),
            (friend, .compound(["DataVersion": .int(2730), "Dimension": .string("minecraft:overworld"), "Pos": pos(99, -68)])),
            (legacy, .compound(["Dimension": .int(0), "Pos": pos(-12, 241)])),
        ]
    }

    var players: [PlayerInfo] { playerData.map { PlayerInfo(uuid: $0.uuid, nbt: $0.data) } }

    @Test func markersForTheOverworld() {
        let markers = PlayerPresentation.markers(for: players, in: "minecraft:overworld", singleplayerUUID: you, worldDataVersion: 5023)
        // You (position + respawn), the friend and a legacy numeric-dimension player; death is in the Nether.
        #expect(markers.count == 4)
        let mine = markers.first { $0.kind == .player && GameNames.unavailable.playerMarker($0) == "You" }
        #expect(mine?.position == CGPoint(x: -2806.6, y: -3895.2))
        #expect(mine?.isOutdated == false)
        #expect(markers.contains { $0.kind == .respawn && GameNames.unavailable.playerMarker($0) == "Your respawn point" })
        let theirs = markers.first { GameNames.unavailable.playerMarker($0) == "Player 06d119da" }
        #expect(theirs?.isOutdated == true)  // file predates the world's version
        #expect(markers.contains { $0.position == CGPoint(x: -12, y: 241) })
    }

    @Test func eachDimensionListsThePlayersLastSeenInIt() async throws {
        let url = try TestWorld.make(chunks: [])
        defer { try? FileManager.default.removeItem(at: url) }
        for id in ["the_nether", "the_end"] {
            try FileManager.default.createDirectory(at: url.appendingPathComponent("dimensions/minecraft/\(id)/region"), withIntermediateDirectories: true)
        }
        let playerDirectory = url.appendingPathComponent("players/data")
        let missingID = UUID(), missingData = NBT.compound([
            "Dimension": .string("example:missing"), "Pos": pos(1, 2),
        ])
        let missing = PlayerInfo(uuid: missingID, nbt: missingData)
        for (uuid, data) in playerData + [(missingID, missingData)] {
            try Fixtures.writeGzippedNBT(data, to: playerDirectory.appendingPathComponent(uuid.uuidString.lowercased() + ".dat"))
        }
        let defaults = TestDefaults.make()
        let resources = try await WorldResources(snapshot: try await WorldSnapshot.read(url), names: PlayerNames(defaults: defaults),
                                       savedSearches: SavedSearches(defaults: defaults), defaults: defaults, cacheRoot: nil)
        let overworld = WorldSession(resources: resources, dimensionID: "minecraft:overworld")
        let nether = WorldSession(resources: resources, dimensionID: "minecraft:the_nether")
        #expect(Set(overworld.presentation.listedPlayers.map(\.uuid)) == [you, friend, legacy, missingID])
        #expect(nether.presentation.listedPlayers.isEmpty) // a death marker does not move the player's row
        #expect(!overworld.routing.canFocus(missing))
        for player in resources.players {
            #expect(overworld.presentation.listedPlayers.contains { $0.uuid == player.uuid }
                    == overworld.presentation.lists(PlayerPresentation.position(of: player)?.dimension))
        }
        #expect(MapContent(session: nether).players.contains { $0.playerID == you && $0.kind == .death })
        nether.selection.mapClicked(.row(.player(you)), y: nil)
        #expect(nether.selection.inspector == .player(you))
        nether.visibility.hiddenPlayers.insert(you)
        #expect(!MapContent(session: nether).players.contains { $0.playerID == you })
        nether.selection.mapClicked(.row(.player(you)), y: nil)
        #expect(nether.selection.inspector == nil)
        overworld.close(); nether.close()
        await overworld.waitUntilClosed(); await nether.waitUntilClosed()
    }

    @Test func inspectorAndMarkersShareValidLocationsWithoutLosingMissingDimensionDetails() {
        let locations = PlayerPresentation.locations(of: players[0])
        #expect(locations.map(\.kind) == [.player, .death, .respawn])
        #expect(locations.map { GameNames.unavailable.playerLocation($0.kind) } == ["Last Location", "Last Death", "Respawn Point"])
        #expect(locations.map(\.isBlockPosition) == [false, true, true])
        #expect(PlayerPresentation.locations(of: players[2]).map(\.kind) == [.player])
        let invalid = PlayerInfo(uuid: UUID(), nbt: .compound([
            "Dimension": .string("minecraft:overworld"), "Pos": pos(.nan, 0),
            "LastDeathLocation": .compound(["dimension": .string("example:missing"), "pos": .intArray([1, 64, 2])]),
        ]))
        let valid = PlayerPresentation.locations(of: invalid)
        #expect(valid.map(\.kind) == [.death])
        #expect(valid.first?.position.dimension == "example:missing")
        #expect(PlayerPresentation.position(of: invalid) == nil)
        #expect(GameNames.unavailable.absentPlayer(friend, knownName: nil) == "Player 06d119da (not in this world)")
        #expect(GameNames.unavailable.absentPlayer(friend, knownName: "Friend") == "Friend")
    }

    @Test func deathMarkerAppearsInItsOwnDimension() {
        let nether = PlayerPresentation.markers(for: players, in: "minecraft:the_nether", singleplayerUUID: you, worldDataVersion: 5023)
        #expect(nether.map(\.kind) == [.death])
        #expect(nether.first?.position == CGPoint(x: 10, y: 20))
        #expect(nether.first.map { GameNames.unavailable.playerMarker($0) } == "Where you last died")
        let named = PlayerPresentation.markers(for: players, in: "minecraft:the_nether", singleplayerUUID: you,
                                               worldDataVersion: 5023, knownName: { _ in "You" })
        #expect(named.first.map { GameNames.unavailable.playerMarker($0) } == "Where You last died")
    }
}

@Suite(.isolatedStores) struct PlayerNameTests {
    let friend = UUID(uuidString: "06D119DA-BC79-410F-8F7B-062CE442A86D")!
    let you = UUID(uuidString: "52DFB519-DE9C-47E6-BC6C-BB053CC423E7")!
    let other = UUID(uuidString: "11C0E607-2120-4B62-A7E5-938F830B3CE7")!

    /// A fake Mojang that records requests and answers from a table.
    nonisolated final class FakeMojang: @unchecked Sendable {  // state guarded by `lock`
        var requests: [URL] = []
        var answers: [String: (String, Int)] = [:]
        let lock = NSLock()

        var profiles: MojangProfiles {
            MojangProfiles(fetch: { url in
                self.lock.withLock {
                    self.requests.append(url)
                    let (body, status) = self.answers[url.lastPathComponent] ?? ("", 404)
                    return (Data(body.utf8), status)
                }
            })
        }
    }

    /// A clock that moves only when a test moves it.
    final class HandClock {
        private(set) var elapsed = Duration.zero
        private let start = ContinuousClock.now
        private var waits: [UUID: (until: Duration, continuation: CheckedContinuation<Void, Never>)] = [:]
        private let plans: AsyncStream<Duration>
        private let plan: AsyncStream<Duration>.Continuation

        init() { (plans, plan) = AsyncStream.makeStream() }

        var clock: RetryClock {
            RetryClock(now: { self.start + self.elapsed }, wait: { await self.wait(until: self.start.duration(to: $0)) })
        }

        private func wait(until time: Duration) async {
            plan.yield(time)
            guard time > elapsed else { return }
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { waits[id] = (time, $0) }
            } onCancel: {
                Task { @MainActor in self.waits.removeValue(forKey: id)?.continuation.resume() }
            }
        }

        /// Waits until a retry is planned for this time.
        func waitForRetry(at seconds: Int) async throws {
            for await time in plans where time == .seconds(seconds) { return }
            try Task.checkCancellation()   // the time limit cancels the test, which ends the stream
            Issue.record("No retry was planned for \(seconds) seconds")
        }

        func advance(to seconds: Int) {
            elapsed = .seconds(seconds)
            for (id, wait) in waits where wait.until <= elapsed {
                waits[id] = nil
                wait.continuation.resume()
            }
        }
    }

    /// A fake Mojang that gives each player's answers in order and records when each request was sent.
    final class TimedMojang {
        enum Answer { case name(String), status(Int), noConnection }
        let time = HandClock()
        private(set) var requests: [String] = []
        private var answers: [URL: (player: String, answers: [Answer])] = [:]

        init(_ players: [(name: String, uuid: UUID, answers: [Answer])]) {
            for player in players { answers[MojangProfiles.profileURL(for: player.uuid)] = (player.name, player.answers) }
        }

        var profiles: MojangProfiles { MojangProfiles(fetch: { try await self.answer($0) }) }

        private func answer(_ url: URL) throws -> (Data, Int) {
            let player = try #require(answers[url]?.player)
            requests.append("\(player) \(time.elapsed.components.seconds)")
            try #require(answers[url]?.answers.isEmpty == false, "\(player) was asked about too often")
            switch answers[url]!.answers.removeFirst() {
            case .name(let name): return (Data(#"{"name":"\#(name)"}"#.utf8), 200)
            case .status(let status): return (Data(), status)
            case .noConnection: throw URLError(.notConnectedToInternet)
            }
        }
    }

    func onlineNames(_ mojang: TimedMojang) -> PlayerNames {
        let names = PlayerNames(defaults: freshDefaults(), mojang: mojang.profiles)
        names.clock = mojang.time.clock
        names.looksUpOnline = true
        return names
    }

    func freshDefaults() -> UserDefaults {

        let defaults = TestDefaults.make()

        return defaults
    }

    @Test func mojangProfileURLAndResponses() async throws {
        #expect(MojangProfiles.profileURL(for: friend).absoluteString
                == "https://sessionserver.mojang.com/session/minecraft/profile/06d119dabc79410f8f7b062ce442a86d")
        let fake = FakeMojang()
        fake.answers["06d119dabc79410f8f7b062ce442a86d"] = (#"{"id":"06d119dabc79410f8f7b062ce442a86d","name":"Friend"}"#, 200)
        fake.answers["52dfb519de9c47e6bc6cbb053cc423e7"] = ("", 500)
        #expect(try await fake.profiles.name(for: friend) == "Friend")
        await #expect(throws: MojangProfiles.LookupError.unexpectedStatus(500)) { try await fake.profiles.name(for: you) }
        #expect(try await fake.profiles.name(for: UUID()) == nil)  // 404: no such profile
    }

    @Test func onlineLookupIsOffByDefaultAndSendsNothing() async {
        let fake = FakeMojang()
        let names = PlayerNames(defaults: freshDefaults(), mojang: fake.profiles)
        #expect(!names.looksUpOnline)
        await names.lookUp([friend])
        #expect(fake.requests.isEmpty)
        #expect(names.name(for: friend) == nil)
    }

    @Test func onlineLookupFindsRemembersAndDoesNotRepeat() async {
        let fake = FakeMojang()
        fake.answers["06d119dabc79410f8f7b062ce442a86d"] = (#"{"name":"Friend"}"#, 200)
        let defaults = freshDefaults()
        let names = PlayerNames(defaults: defaults, mojang: fake.profiles)
        names.looksUpOnline = true
        await names.lookUp([friend, you])  // `you` answers 404
        await names.lookUp([friend, you])
        #expect(names.name(for: friend) == "Friend")
        #expect(fake.requests.count == 2)  // each UUID asked once
        // Remembered across launches, without asking again.
        let relaunched = PlayerNames(defaults: defaults, mojang: FakeMojang().profiles)
        #expect(relaunched.name(for: friend) == "Friend")
        #expect(relaunched.looksUpOnline)
    }

    /// Waits for the retry's own work, which no caller holds.
    func waitForOnlineNames(_ count: Int, in names: PlayerNames) async throws {
        while names.online.count < count {
            let (changes, changed) = AsyncStream.makeStream(of: Void.self)
            _ = withObservationTracking { names.online } onChange: { changed.yield(()) }
            var hasChanged = false
            for await _ in changes {
                hasChanged = true
                break
            }
            try Task.checkCancellation()   // the time limit cancels the test, which ends the stream
            try #require(hasChanged, "The stream ended before every name arrived")
        }
    }

    @Test(.timeLimit(.minutes(1))) func aRateLimitStopsTheBatchAndEveryPlayerIsAskedAboutAgain() async throws {
        let mojang = TimedMojang([("friend", friend, [.status(429), .name("Friend")]), ("you", you, [.name("You")])])
        let names = onlineNames(mojang)
        await names.lookUp([friend, you])
        #expect(mojang.requests == ["friend 0"])   // `you` isn't asked into the limit
        #expect(names.online.isEmpty)
        names.looksUpOnline = false
        names.looksUpOnline = true
        await names.lookUp([friend, you])
        #expect(mojang.requests == ["friend 0"])   // the limit is Mojang's, so turning lookups off and on doesn't end it

        mojang.time.advance(to: 60)
        try await waitForOnlineNames(2, in: names)
        #expect(names.name(for: friend) == "Friend" && names.name(for: you) == "You")
        #expect(mojang.requests == ["friend 0", "friend 60", "you 60"])
    }

    @Test(.timeLimit(.minutes(1))) func aRateLimitHoldsBackEveryDocument() async throws {
        let fake = FakeMojang(), friendAnswers = AsyncReadGate<(Data, Int)>(), time = HandClock()
        fake.answers["11c0e60721204b62a7e5938f830b3ce7"] = (#"{"name":"Other"}"#, 200)
        fake.answers["52dfb519de9c47e6bc6cbb053cc423e7"] = (#"{"name":"You"}"#, 200)
        let recorded = fake.profiles, friendURL = MojangProfiles.profileURL(for: friend)
        let names = PlayerNames(defaults: freshDefaults(), mojang: MojangProfiles(fetch: { url in
            let answer = try await recorded.fetch(url)
            guard url == friendURL else { return answer }
            return await friendAnswers.read("friend")
        }))
        names.clock = time.clock
        names.looksUpOnline = true
        let first = Task { await names.lookUp([friend, you]) }
        await friendAnswers.waitForRequest("friend")
        let second = Task.immediate { await names.lookUp([other, you]) }   // while the first request is still out
        await friendAnswers.finish("friend", with: (Data(), 429))
        await first.value
        await second.value
        await names.lookUp([other])   // a third document opens during the pause
        #expect(fake.requests == [friendURL])

        time.advance(to: 60)
        await friendAnswers.waitForRequest("friend", count: 2)
        await friendAnswers.finish("friend", with: (Data(#"{"name":"Friend"}"#.utf8), 200))
        try await waitForOnlineNames(3, in: names)
        #expect(fake.requests.count == 4)
    }

    @Test(.timeLimit(.minutes(1))) func aFailureJustBeforeAnotherPlayersRetryGetsItsOwnFullPause() async throws {
        let mojang = TimedMojang([("friend", friend, [.status(503), .status(503), .name("Friend")]),
                                  ("you", you, [.status(503), .name("You")])])
        let names = onlineNames(mojang)
        await names.lookUp([friend])
        mojang.time.advance(to: 60)
        try await mojang.time.waitForRetry(at: 360)
        mojang.time.advance(to: 359)
        await names.lookUp([you])
        mojang.time.advance(to: 360)
        try await waitForOnlineNames(1, in: names)
        try await mojang.time.waitForRetry(at: 419)
        mojang.time.advance(to: 419)
        try await waitForOnlineNames(2, in: names)
        #expect(mojang.requests == ["friend 0", "friend 60", "you 359", "friend 360", "you 419"])
    }

    /// One long session: a server error, a rate limit, a lost connection and a new request, with every
    /// player at a different retry.
    @Test(.timeLimit(.minutes(1))) func everyPlayerKeepsTheirOwnScheduleThroughMixedFailures() async throws {
        let mojang = TimedMojang([
            ("friend", friend, [.status(503), .status(503), .noConnection, .status(503), .name("Friend")]),
            ("other", other, [.status(503), .name("Other")]),
            ("you", you, [.status(429), .name("You")]),
        ])
        let time = mojang.time, names = onlineNames(mojang)
        await names.lookUp([friend])
        time.advance(to: 60)
        try await time.waitForRetry(at: 360)
        time.advance(to: 310)
        await names.lookUp([other])   // due at 370
        time.advance(to: 355)
        await names.lookUp([you])     // the rate limit lasts until 415, past the other two players' times
        try await time.waitForRetry(at: 415)
        time.advance(to: 414)
        time.advance(to: 415)
        // The connection is lost on `friend`'s third retry, and on the first retry of the two behind it.
        try await time.waitForRetry(at: 715)
        time.advance(to: 715)
        try await waitForOnlineNames(2, in: names)
        time.advance(to: 800)
        await names.lookUp([friend])  // asked at once, with its retries renewed, instead of at 1,315
        try await time.waitForRetry(at: 860)
        time.advance(to: 860)
        try await waitForOnlineNames(3, in: names)
        await names.waitForOnlineWork()
        #expect(mojang.requests == ["friend 0", "friend 60", "other 310", "you 355", "friend 415", "other 715", "you 715",
                                    "friend 800", "friend 860"])
    }

    @Test(.timeLimit(.minutes(1))) func aPlayerWhoseRetriesRanOutWaitsUntilRequestedAgain() async throws {
        let mojang = TimedMojang([("friend", friend, Array(repeating: .status(503), count: 8)), ("you", you, [.name("You")])])
        let names = onlineNames(mojang)
        await names.lookUp([friend])
        for time in [60, 360, 1260] {   // 1, then 5, then 15 minutes later
            try await mojang.time.waitForRetry(at: time)
            mojang.time.advance(to: time)
        }
        await names.waitForOnlineWork()
        #expect(mojang.requests == ["friend 0", "friend 60", "friend 360", "friend 1260"])

        for unrelated in [[], [you]] {   // a world without players, then one with somebody else
            await names.lookUp(unrelated)
            await names.waitForOnlineWork()
        }
        #expect(names.name(for: you) == "You")
        #expect(mojang.requests.dropFirst(4) == ["you 1260"])

        await names.lookUp([friend])
        for time in [1320, 1620, 2520] {
            try await mojang.time.waitForRetry(at: time)
            mojang.time.advance(to: time)
        }
        await names.waitForOnlineWork()
        #expect(mojang.requests.dropFirst(5) == ["friend 1260", "friend 1320", "friend 1620", "friend 2520"])
    }

    @Test(.timeLimit(.minutes(1))) func aServerErrorForOnePlayerIsRetriedWithoutHoldingUpTheOthers() async throws {
        let mojang = TimedMojang([("friend", friend, [.status(500), .status(500), .status(500), .name("Friend")]),
                                  ("you", you, [.name("You")])])
        let names = onlineNames(mojang)
        await names.lookUp([friend, you])
        #expect(names.online == [you: "You"])
        for time in [60, 360, 1260] {
            try await mojang.time.waitForRetry(at: time)
            mojang.time.advance(to: time)
        }
        try await waitForOnlineNames(2, in: names)
        #expect(names.name(for: friend) == "Friend")
        #expect(mojang.requests == ["friend 0", "you 0", "friend 60", "friend 360", "friend 1260"])
    }

    @Test(.timeLimit(.minutes(1))) func aLaterRequestAsksAgainWithoutWaitingAndTurningLookupOffEndsRetries() async {
        let mojang = TimedMojang([("friend", friend, [.status(503), .status(503), .name("Friend")])])
        let names = onlineNames(mojang)
        await names.lookUp([friend])
        mojang.time.advance(to: 30)
        await names.lookUp([friend])   // another world with the same player opens
        #expect(mojang.requests == ["friend 0", "friend 30"])

        names.looksUpOnline = false
        await names.waitForOnlineWork()   // nothing is left waiting
        names.looksUpOnline = true
        await names.lookUp([friend])
        #expect(names.name(for: friend) == "Friend")
        #expect(mojang.requests == ["friend 0", "friend 30", "friend 30"])
    }

    @Test func localCachesWinAndAreReadFromTheChosenFolder() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ChunkseeNames-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("vanilla/release"), withIntermediateDirectories: true)
        try Data(#"[{"uuid":"52dfb519-de9c-47e6-bc6c-bb053cc423e7","name":"fahlman","expiresOn":"2026-11-09 21:40:44 -0500"}]"#.utf8)
            .write(to: folder.appendingPathComponent("vanilla/release/usercache.json"))
        let fake = FakeMojang()
        let names = PlayerNames(defaults: freshDefaults(), mojang: fake.profiles)
        await names.chooseMinecraftFolder(folder)
        names.looksUpOnline = true
        await names.lookUp([you])
        #expect(names.name(for: you) == "fahlman")
        #expect(fake.requests.isEmpty)  // known locally, so not sent online
        let name = GameNames.PlayerName(playerID: you, singleplayerUUID: you, knownName: names.name(for: you))
        #expect(GameNames.unavailable.player(name) == "fahlman")
        names.forgetMinecraftFolder()
        #expect(names.name(for: you) == nil)
    }
}

@Suite(.isolatedStores) struct PlayerLayerTests {
    @Test func hiddenPlayersLoseTheirMarkersAndStayHidden() async throws {
        let world = try TestWorld.make(chunks: [])
        defer { try? FileManager.default.removeItem(at: world) }
        let players = world.appendingPathComponent("players/data")
        try FileManager.default.createDirectory(at: players, withIntermediateDirectories: true)
        let uuid = UUID()
        let nbt = NBT.compound(["DataVersion": .int(5023), "Dimension": .string("minecraft:overworld"),
                                "Pos": .list([.double(1), .double(64), .double(2)])])
        try Data(Compression.deflate(nbt.serialized(), gzip: true)).write(to: players.appendingPathComponent(uuid.uuidString.lowercased() + ".dat"))
        let defaults = TestDefaults.make()
        let first = try await WorldSession.open(world, names: PlayerNames(defaults: defaults), defaults: defaults, cacheRoot: nil)
        #expect(!MapContent(session: first).players.isEmpty)
        first.visibility.hiddenPlayers.insert(uuid)
        #expect(MapContent(session: first).players.isEmpty)
        first.close()
        let second = try await WorldSession.open(world, names: PlayerNames(defaults: defaults), defaults: defaults, cacheRoot: nil)
        defer { second.close() }
        #expect(second.visibility.hiddenPlayers == [uuid] && MapContent(session: second).players.isEmpty)
    }
}

@Suite(.isolatedStores) struct ItemAppearanceTests {
    @Test func symbolsAndTintsByCategoryAndMaterial() {
        #expect(ItemAppearance.symbol(for: "minecraft:diamond_pickaxe") == "hammer.fill")
        #expect(ItemAppearance.symbol(for: "minecraft:iron_chestplate") == "tshirt.fill")
        #expect(ItemAppearance.symbol(for: "minecraft:golden_apple") == "fork.knife")
        #expect(ItemAppearance.symbol(for: "minecraft:filled_map") == "map.fill")
        #expect(ItemAppearance.symbol(for: "minecraft:cobblestone") == "cube.fill")
        #expect(ItemAppearance.tint(for: "minecraft:redstone_torch") == .red)
        #expect(ItemAppearance.tint(for: "minecraft:stone_axe") == .gray)
    }

    @Test func slotsDescriptionsAndEnchantments() throws {
        let swordNBT = NBT.compound(["id": .string("minecraft:diamond_sword"), "count": .int(1), "Slot": .byte(10), "components": .compound([
            "minecraft:custom_name": .string("Excalibur"), "minecraft:enchantments": .compound(["minecraft:sharpness": .int(5)]),
        ])])
        let player = PlayerInfo(uuid: UUID(), nbt: .compound([
            "Inventory": .list([swordNBT, .compound(["id": .string("minecraft:torch"), "count": .int(64), "Slot": .byte(0)])]),
        ]))
        let hotbar = player.inventorySlots(in: .hotbar), storage = player.inventorySlots(in: .storage)
        let sword = try #require(storage[1]), torches = try #require(hotbar[0])
        #expect(GameNames.unavailable.itemDescription(of: sword) == "Diamond Sword “Excalibur”, enchanted")
        #expect(GameNames.unavailable.itemDescription(of: torches) == "64 Torch")
        #expect(hotbar.count == 9 && hotbar[0]?.id == "minecraft:torch" && hotbar.compactMap(\.self).count == 1)
        #expect(storage.count == 27 && storage[1]?.id == "minecraft:diamond_sword")
        #expect(player.inventorySlots(in: .enderChest).count == 27 && player.inventorySlots(in: .enderChest).allSatisfy { $0 == nil })
        #expect(!ItemAppearance.isEnchanted(torches))
    }
}

@Suite(.isolatedStores) struct PlayerRecordsTests {
    @Test func namesRankingsAndDistances() {
        #expect(GameNames.unavailable.name("minecraft:aviate_one_cm", in: "stat") == "Aviate One Cm")
        #expect(GameNames.unavailable.name("minecraft:boat_one_cm", in: "stat") == "Boat One Cm")
        #expect(GameNames.unavailable.advancement("minecraft:story/mine_diamond", title: nil) == "Story Mine Diamond")
        let records = PlayerRecords(statistics: PlayerStatistics(values: [
            "minecraft:custom": ["minecraft:walk_one_cm": 250_000, "minecraft:boat_one_cm": 2_087_548_000, "minecraft:crouch_one_cm": 5_000],
            "minecraft:mined": ["minecraft:stone": 900, "minecraft:dirt": 1200, "minecraft:sand": 5],
        ]))
        #expect(records.distances.map { GameNames.unavailable.statistic($0) } == ["Boat One Cm", "Walk One Cm"])   // crouching, under 100 m, is left out
        #expect(records.distances.first?.value == 2_087_548_000)
        #expect(records.top("minecraft:mined", count: 2).map { GameNames.unavailable.statistic($0) } == ["Dirt", "Stone"])
        #expect(records.rows.count == 6 && records.rows.contains { GameNames.unavailable.statisticCategory($0.categoryID) == "General" && GameNames.unavailable.statistic($0) == "Walk One Cm" })
    }

    @Test func summaryAndTableShareReadableStatistics() throws {
        let records = PlayerRecords(statistics: PlayerStatistics(dataVersion: 5023, values: [
            "minecraft:custom": ["minecraft:play_time": 72_000, "minecraft:mob_kills": 3, "minecraft:deaths": 1,
                                 "minecraft:walk_one_cm": 250_000, "minecraft:crouch_one_cm": 25,
                                 "minecraft:damage_taken": 155, "mod:walk_one_cm": 999],
        ]))
        let english = StatisticRow.ValueStyle().locale(Locale(identifier: "en_US"))
        #expect(records.summaryStatistics.map { GameNames.unavailable.statistic($0) } == ["Play Time", "Mob Kills", "Deaths", "Walk One Cm"])
        for summary in records.summaryStatistics {
            let table = try #require(records.rows.first { $0.id == summary.id })
            #expect(GameNames.unavailable.statistic(summary) == GameNames.unavailable.statistic(table)
                    && summary.value == table.value && summary.unit == table.unit)
            #expect(english.format(summary) == english.format(table))
        }
        let play = try #require(records.summaryStatistics.first)
        #expect(english.format(play).contains("1 hour") && !english.format(play).contains("72,000"))
        let walk = try #require(records.distances.first)
        #expect(english.format(walk).contains("2.5") && english.format(walk).contains("km"))
        let french = StatisticRow.ValueStyle().locale(Locale(identifier: "fr_FR"))
        #expect(french.format(walk).contains("2,5") && french.format(walk).contains("km"))
        let crouch = try #require(records.rows.first { $0.statisticID == "minecraft:crouch_one_cm" })
        #expect(english.format(crouch).contains("25") && english.format(crouch).contains("cm"))
        let damage = try #require(records.rows.first { $0.statisticID == "minecraft:damage_taken" })
        #expect(english.format(damage) == "7.75 hearts")
        let unknown = try #require(records.rows.first { $0.statisticID == "mod:walk_one_cm" })
        #expect(english.format(unknown) == "999" && unknown.value == 999)
    }

    @Test func statisticsKeepRawIdentityAndNumericSortValues() throws {
        let records = PlayerRecords(statistics: PlayerStatistics(values: [
            "minecraft:custom": ["minecraft:play_one_minute": 40, "minecraft:walk_one_cm": 100_000],
            "minecraft:mined": ["mod_a:stone": 2, "mod_b:stone": 10],
        ]))
        let rows = records.rows
        #expect(Set(rows.map(\.id)).count == 4)
        let stones = records.top("minecraft:mined")
        #expect(stones.map { GameNames.unavailable.statistic($0) } == ["Stone", "Stone"] && stones.map(\.value) == [10, 2])
        #expect(stones[0].id != stones[1].id)
        #expect(records.summaryStatistics.first.map { GameNames.unavailable.statistic($0) } == "Play Time")
        #expect(records.summaryStatistics.first?.unit == .ticks)
        let legacyTime = try #require(rows.first { $0.statisticID == "minecraft:play_one_minute" })
        let summaryTime = try #require(records.summaryStatistics.first)
        let style = StatisticRow.ValueStyle().locale(Locale(identifier: "en_US"))
        #expect(summaryTime.value == legacyTime.value && style.format(summaryTime) == style.format(legacyTime))
        #expect(legacyTime.statisticID == "minecraft:play_one_minute" && summaryTime.statisticID == "minecraft:play_time")
        #expect(rows.sorted(using: KeyPathComparator(\StatisticRow.value)).map(\.value) == [2, 10, 40, 100_000])
        for values in [[:], ["minecraft:play_time": -1], ["minecraft:play_one_minute": -1],
                       ["minecraft:play_time": 80, "minecraft:play_one_minute": 40]] {
            let statistics = PlayerStatistics(values: ["minecraft:custom": values])
            let summary = PlayerRecords(statistics: statistics).summaryStatistics
            if let time = statistics.playTime, time >= 0 {
                #expect(summary.map(\.value) == [time])
            } else {
                #expect(summary.isEmpty)
            }
        }
    }

    @Test func readsUUIDFilesAndFallsBackToNameKeyedStatistics() async throws {
        let worldURL = try TestWorld.make(chunks: [])
        defer { try? FileManager.default.removeItem(at: worldURL) }
        let uuid = UUID()
        let stats = worldURL.appendingPathComponent("players/stats")
        let advancements = worldURL.appendingPathComponent("players/advancements")
        try FileManager.default.createDirectory(at: stats, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: advancements, withIntermediateDirectories: true)
        try Data(#"{"stat.playOneMinute":144000}"#.utf8).write(to: stats.appendingPathComponent("PlayerTwo.json"))
        try Data(#"{"minecraft:story/mine_stone":{"criteria":{"get_stone":"2012-01-01 10:00:00 +0000"},"done":true},"minecraft:recipes/misc/x":{"criteria":{},"done":true},"DataVersion":5023}"#.utf8)
            .write(to: advancements.appendingPathComponent(uuid.uuidString.lowercased() + ".json"))
        let world = try World(contentsOf: worldURL)
        let records = try await PlayerRecords.load(from: world, uuid: uuid, name: "PlayerTwo", library: nil).value
        #expect(records.statistics?.playTime == 144_000)
        #expect(records.completedAdvancements.map(\.id) == ["minecraft:story/mine_stone"])
        try Data("{".utf8).write(to: stats.appendingPathComponent(uuid.uuidString.lowercased() + ".json"))
        let fallback = try await PlayerRecords.load(from: world, uuid: uuid, name: "PlayerTwo", library: nil)
        #expect(fallback.value.statistics == records.statistics)
        #expect(fallback.isComplete)
        #expect(try await PlayerRecords.load(from: world, uuid: UUID(), name: nil, library: nil).value.statistics == nil)
    }
}
