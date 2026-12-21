import ChunkseeKitTestSupport
import ChunkseeIndex
import ChunkseeKit
import CoreGraphics
import Foundation
import Testing
@testable import ChunkseeTestHost

@Suite(.isolatedStores) struct RegionRefreshTests {
    private let overworld = "minecraft:overworld"

    @Test func aFirstPartialNotificationReadsTheWholeDimensionAndLaterEmptySelectionsReadNothing() async throws {
        let url = try TestWorld.make(chunks: [terrain(0), terrain(32)])
        defer { try? FileManager.default.removeItem(at: url) }
        let dimension = try #require(try World(contentsOf: url).dimension("overworld"))
        let reads = Reads()
        let reader = RegionReader(world: .init(try World(contentsOf: url)), dimension: dimension, cache: .off, read: { dimension, region, options in
            await reads.record(dimension.id, region)
            return try await RegionReader.scan(dimension, region: region, options: options)
        })
        let first = await DimensionContent.read(reader, previous: nil, change: .regions([.init(x: 0, z: 0)]))
        #expect(Set(await reads.requested) == ["\(overworld)@0,0", "\(overworld)@1,0"])
        #expect(first.storage.first?.count == 2 && first.regions.count == 2)
        await reads.reset()
        let unchanged = await DimensionContent.read(reader, previous: first, change: .regions([]))
        #expect(await reads.requested.isEmpty)
        #expect(unchanged.storage == first.storage && unchanged.containers == first.containers)
        await reader.close()
    }

    private func terrain(_ x: Int, count: Int32 = 1) throws -> TestWorld.ChunkSpec {
        var spec = TestWorld.chunk(x: x, z: 0, palette: ["minecraft:stone", "minecraft:diamond_ore"]) { bx, y, z in
            y == 3 && z == 0 && bx < Int(count) ? 1 : 0
        }
        var root = try #require(spec.nbt.compound)
        root["InhabitedTime"] = .long(2400)
        let blockX = Int32(x * 16)
        root["block_entities"] = .list([
            .compound(["id": .string("minecraft:chest"), "x": .int(blockX), "y": .int(64), "z": .int(0),
                       "Items": .list([.compound(["id": .string("minecraft:diamond"), "count": .int(count)])])]),
            .compound(["id": .string("minecraft:sign"), "x": .int(blockX), "y": .int(65), "z": .int(0),
                       "front_text": .compound(["messages": .list([.string("region \(x) version \(count)")])])]),
            .compound(["id": .string("minecraft:mob_spawner"), "x": .int(blockX), "y": .int(66), "z": .int(0),
                       "SpawnData": .compound(["entity": .compound(["id": .string(count == 1 ? "minecraft:zombie" : "minecraft:skeleton")])])]),
        ])
        root["structures"] = .compound(["starts": .compound(["minecraft:stronghold": .compound([
            "id": .string("minecraft:stronghold"), "ChunkX": .int(Int32(x)), "ChunkZ": .int(0),
            "Children": .list([.compound(["id": .string("minecraft:shstart"), "BB": .intArray([blockX, 64, 0, blockX + 9, 73, 9])])]),
        ])])])
        var sections = try #require(root["sections"]?.list)
        sections.append(.compound(["Y": .byte(-1), "biomes": .compound(["palette": .list([.string("minecraft:lush_caves")])])]))
        root["sections"] = .list(sections)
        spec.nbt = .compound(root)
        return spec
    }

    private func write(_ specs: [TestWorld.ChunkSpec], in dimension: ChunkseeKit.Dimension, folder: ChunkseeKit.Dimension.Folder, region: Int) throws -> URL {
        let directory = dimension.directory(folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("r.\(region).0.mca")
        try Data(TestWorld.regionFile(specs)).write(to: file, options: .atomic)
        return file
    }

    private func entities(_ x: Int, name: String) -> TestWorld.ChunkSpec {
        .init(x: x, z: 0, nbt: .compound(["DataVersion": .int(5023), "Entities": .list([Fixtures.mob([
            "id": .string("minecraft:wolf"), "UUID": .intArray([1, 2, 3, Int32(x)]),
            "Owner": .intArray([5, 6, 7, 8]), "Health": .float(8), "CustomName": .string(name),
            "Pos": .list([.double(Double(x * 16)), .double(64), .double(0)]),
        ])])]))
    }

    private func poi(_ x: Int, type: String = "minecraft:nether_portal") -> TestWorld.ChunkSpec {
        .init(x: x >> 4, z: 0, nbt: .compound(["DataVersion": .int(5023), "Sections": .compound([
            "4": .compound(["Valid": .byte(1), "Records": .list([64, 65].map { y in
                .compound(["type": .string(type), "pos": .intArray([Int32(x), Int32(y), 0]), "free_tickets": .int(0)])
            })]),
        ])]))
    }

    // These tests drive notifications explicitly. A real watcher would deliver them again after
    // its coalescing delay, making exact read counts depend on the test's speed.
    private func resources(_ url: URL, reads: Reads,
                           watchWorld: @escaping @MainActor (URL, @escaping ([URL]) -> Void) -> WorldWatcher? = { _, _ in nil }) async throws -> WorldResources {
        let defaults = TestDefaults.make()
        let resources = try await WorldResources(snapshot: try await WorldSnapshot.read(url), names: PlayerNames(defaults: defaults),
                                       savedSearches: SavedSearches(defaults: defaults), defaults: defaults, cacheRoot: nil, watchWorld: watchWorld,
                                       readRegion: { dimension, region, options in
                                           await reads.record(dimension.id, region)
                                           return try await RegionReader.scan(dimension, region: region, options: options)
                                       })
        resources.refreshDelay = .zero
        await resources.index.waitForIndex()
        return resources
    }

    private func changed(_ files: [URL], in resources: WorldResources) async {
        resources.worldChanged(files)
        await resources.waitForRefresh()
        await resources.index.waitForIndex()
    }

    private func matchesCompleteRead(_ resources: WorldResources, dimension: ChunkseeKit.Dimension) async throws {
        let definitions = resources.details.definitions
        let reader = RegionReader(world: resources.readSource, dimension: dimension, cache: .off,
            inputs: .init(dimensionID: dimension.id, definitions: definitions))
        let complete = await DimensionContent.read(reader, previous: nil, change: .all)
        await reader.close()
        let incremental = try #require(resources.index.index.dimensions[dimension.id])
        #expect(incremental.containers == complete.containers)
        #expect(incremental.storage == complete.storage)
        #expect(incremental.signs == complete.signs)
        #expect(incremental.structures == complete.structures)
        #expect(incremental.places == complete.places)
        #expect(incremental.creatures == complete.creatures)
        #expect(incremental.biomes == complete.biomes && incremental.caveBiomes == complete.caveBiomes)
        #expect(Set(incremental.biomeAreas.map(\.id)) == Set(complete.biomeAreas.map(\.id)))
        #expect(incremental.biomeAreas.map(\.chunkCount).sorted() == complete.biomeAreas.map(\.chunkCount).sorted())
        #expect(incremental.formats == complete.formats)
    }

    @Test func timeSpentIncludesLegacyChunksAndInvalidatesEarlierScanEntries() async throws {
        let legacy = TestWorld.ChunkSpec(x: 2, z: 3, nbt: .compound([
            "DataVersion": .int(1343),
            "Level": .compound(["xPos": .int(2), "zPos": .int(3), "InhabitedTime": .long(7200),
                                "Sections": .list([.compound(["Y": .byte(0),
                                    "Blocks": .byteArray([Int8](repeating: 1, count: 4096))])])])
        ]))
        let url = try TestWorld.make(chunks: [terrain(0), legacy])
        defer { try? FileManager.default.removeItem(at: url) }
        let dimension = try #require(World(contentsOf: url).dimension("overworld"))
        let data = try await RegionReader.scan(dimension, region: .init(x: 0, z: 0), options: RegionReader.options())
        #expect(data.inhabitedTimes[0] == 2400)
        #expect(data.inhabitedTimes[3 * 32 + 2] == 7200)
        #expect(data.inhabitedTimes[1] == 0)
        #expect(data.formats.legacy == 1)

        let root = url.appendingPathComponent("test-cache")
        let cache = ScanCache(directory: root)
        let region = RegionPosition(x: 0, z: 0)
        let old = try TestWorld.legacyCache([Int](repeating: 0, count: 1024), name: "inhabitedTimes.0.0.unchanged.v14", directory: root)
        let reader = RegionReader(world: .init(try World(contentsOf: url)), dimension: dimension, cache: cache)
        let times = try #require(await reader.facts(region)).inhabitedTimes
        #expect(times[3 * 32 + 2] == 7200)
        let saved = cache.load(.init(dimension: dimension, region: region, options: .init(RegionReader.options())))
        #expect(saved?.inhabitedTimes[3 * 32 + 2] == 7200)
        // Startup owns old-layout cleanup; a direct region write does not list this folder.
        #expect(FileManager.default.fileExists(atPath: old.path))
        await reader.close()
    }

    @Test(.timeLimit(.minutes(1))) func realFileNotificationsRefreshTheWorldWithoutInjectedChanges() async throws {
        let url = try TestWorld.make(chunks: [terrain(0)])
        defer { try? FileManager.default.removeItem(at: url) }
        let dimension = try #require(World(contentsOf: url).dimension("overworld"))
        let reads = Reads()
        let (events, continuation) = AsyncStream.makeStream(of: [URL].self)
        defer { continuation.finish() }
        var watching = false
        let resources = try await self.resources(url, reads: reads, watchWorld: { folder, notify in
            let watcher = WorldWatcher(folder: folder) { files in
                notify(files)
                continuation.yield(files)
            }
            watching = watcher != nil
            return watcher
        })
        defer { resources.close() }
        try #require(watching)
        #expect(resources.index.index.dimensions[overworld]?.storage.first?.count == 1)
        await reads.reset()
        let file = try write([terrain(0, count: 9)], in: dimension, folder: .terrain, region: 0)
        for await files in events {
            if files.contains(where: { $0.resolvingSymlinksInPath() == file.resolvingSymlinksInPath() }) { break }
        }
        await resources.waitForRefresh()
        await resources.index.waitForIndex()
        #expect(resources.index.index.dimensions[overworld]?.storage.first?.count == 9)
        #expect(await reads.requested.contains("\(overworld)@0,0"))
        resources.close()
        await resources.waitUntilClosed()
    }

    @Test func terrainEntitiesAndPOIReuseOtherRegionsAndPreserveWholeDimensionAggregates() async throws {
        let context = try PortalTestContext()
        let url = try TestWorld.make(chunks: [terrain(31), terrain(32)])
        defer { try? FileManager.default.removeItem(at: url) }
        let world = try World(contentsOf: url)
        let dimension = try #require(world.dimension("overworld"))
        _ = try write([entities(-33, name: "Entity-only pet")], in: dimension, folder: .entities, region: -2)
        _ = try write([entities(31, name: "Original")], in: dimension, folder: .entities, region: 0)
        _ = try write([poi(511)], in: dimension, folder: .pointsOfInterest, region: 0)
        _ = try write([poi(512)], in: dimension, folder: .pointsOfInterest, region: 1)
        _ = try write([poi(1536, type: "minecraft:meeting")], in: dimension, folder: .pointsOfInterest, region: 3)
        let netherURL = url.appendingPathComponent("dimensions/minecraft/the_nether/poi")
        try FileManager.default.createDirectory(at: netherURL, withIntermediateDirectories: true)
        let nether = try #require(World(contentsOf: url).dimension("the_nether"))
        _ = try write([poi(64)], in: nether, folder: .pointsOfInterest, region: 0)
        let reads = Reads(), resources = try await self.resources(url, reads: reads)
        let initial = try #require(resources.index.index.dimensions[overworld])
        #expect(initial.storage.first?.count == 2)
        #expect(initial.creatures.count == 2) // includes the negative entity-only region
        #expect(initial.places.contains { $0.group == .bell }) // includes a POI-only region
        #expect(initial.biomeAreas.filter { $0.chunkCount == 2 }.count == 2) // surface and cave join across x=512
        let portal = try #require(initial.places.first { $0.group == .portal }?.portal)
        #expect(portal.blocks.count == 4)
        #expect(PortalLinkStatus.status(of: portal, portals: resources.index.portals, dimensionTypes: context.types, borders: context.borders) == .linked)
        await reads.reset()
        let terrainFile = try write([terrain(32, count: 9)], in: dimension, folder: .terrain, region: 1)
        await changed([terrainFile], in: resources)
        #expect(await reads.requested == ["\(overworld)@1,0"])
        let updated = try #require(resources.index.index.dimensions[overworld])
        #expect(updated.storage.first?.count == 10)
        #expect(updated.places.contains { $0.mob == "minecraft:skeleton" })
        #expect(updated.signs.contains { $0.front.contains("region 32 version 9") })
        #expect(updated.formats.readable == 2 && updated.structures.count == 2)
        try await matchesCompleteRead(resources, dimension: dimension)
        await reads.reset()
        let entityFile = try write([entities(31, name: "Updated")], in: dimension, folder: .entities, region: 0)
        await changed([entityFile], in: resources)
        #expect(await reads.requested == ["\(overworld)@0,0"])
        #expect(resources.index.index.dimensions[overworld]?.creatures.contains { $0.name(in: resources.gameNames) == "Updated" } == true)
        try await matchesCompleteRead(resources, dimension: dimension)
        await reads.reset()
        let poiFile = try write([poi(512, type: "minecraft:home")], in: dimension, folder: .pointsOfInterest, region: 1)
        await changed([poiFile], in: resources)
        #expect(await reads.requested == ["\(overworld)@1,0"])
        #expect(resources.index.portals[overworld]?.first?.blocks.count == 2)
        #expect(resources.index.index.dimensions[overworld]?.places.contains { $0.group == .bed && $0.isClaimed } == true)
        #expect(resources.index.portals[nether.id]?.count == 1)
        try await matchesCompleteRead(resources, dimension: dimension)
        resources.close()
        await resources.waitUntilClosed()
    }

    @Test func addedDeletedAndBroadDirectoryRegionsReconcileIndexAndMap() async throws {
        let url = try TestWorld.make(chunks: [terrain(0)])
        defer { try? FileManager.default.removeItem(at: url) }
        let dimension = try #require(World(contentsOf: url).dimension("overworld"))
        let reads = Reads(), resources = try await self.resources(url, reads: reads)
        let session = WorldSession(resources: resources, dimensionID: overworld)
        await reads.reset()
        let file = try write([terrain(32, count: 3)], in: dimension, folder: .terrain, region: 1)
        await changed([file], in: resources)
        #expect(await reads.requested == ["\(overworld)@1,0"])
        #expect(session.map?.availableRegions.count == 2)
        #expect(resources.index.index.dimensions[overworld]?.storage.first?.count == 4)
        try await matchesCompleteRead(resources, dimension: dimension)
        await reads.reset()
        try FileManager.default.removeItem(at: file)
        await changed([file], in: resources)
        #expect(await reads.requested.isEmpty)
        #expect(resources.index.index.dimensions[overworld]?.formats.readable == 1)
        #expect(session.map?.availableRegions == [RegionPosition(x: 0, z: 0)])
        try await matchesCompleteRead(resources, dimension: dimension)
        let broadFile = try write([terrain(-32, count: 4)], in: dimension, folder: .terrain, region: -1)
        await changed([dimension.regionDirectory], in: resources)
        #expect(session.map?.availableRegions == [RegionPosition(x: -1, z: 0), RegionPosition(x: 0, z: 0)])
        try await matchesCompleteRead(resources, dimension: dimension)
        try FileManager.default.removeItem(at: broadFile)
        await changed([url], in: resources)
        #expect(session.map?.availableRegions == [RegionPosition(x: 0, z: 0)])
        try await matchesCompleteRead(resources, dimension: dimension)
        resources.close()
        await resources.waitUntilClosed()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true], [false, true])
    func unavailableWorldRetainsItsSnapshotButAvailableWorldAppliesFolderDeletion(wholeWorld: Bool, legacy: Bool) async throws {
        let url = try TestWorld.make(chunks: [terrain(0), terrain(32)])
        let parked = url.appendingPathExtension("unavailable")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: parked)
        }
        if legacy {
            try FileManager.default.moveItem(at: url.appendingPathComponent("dimensions/minecraft/overworld/region"),
                                             to: url.appendingPathComponent("region"))
            try FileManager.default.removeItem(at: url.appendingPathComponent("dimensions"))
        }
        let resources = try await self.resources(url, reads: Reads())
        let session = WorldSession(resources: resources, dimensionID: overworld)
        do {
            let dimension = try #require(resources.dimensions.first { $0.id == overworld })
            let map = try #require(session.map)
            map.viewport.center = CGPoint(x: 512, y: 8)
            map.requestTiles(visibleIn: CGSize(width: 800, height: 300), displayScale: 1)
            session.visibility.showsTimeSpent = true
            session.search.text = "block:diamond"
            await resources.waitForRefresh()
            await resources.blockCounts.waitForCounts()
            await session.search.waitForSearch()
            await map.waitUntilIdle()
            await session.heatMap.waitForReads()
            let regions = [RegionPosition(x: 0, z: 0), RegionPosition(x: 1, z: 0)]
            let tiles = try regions.map { try #require(map.tiles[$0]) }
            let heat = try regions.map { try #require(session.heatMap.visibleImages?[$0]) }
            #expect(resources.index.index.dimensions[overworld]?.storage.first?.count == 2)
            #expect(session.search.matches(for: session.search.text).hits.count == 2)

            // The same broad event must distinguish an unavailable source from a legitimate
            // deletion inside a still-readable world. No volume or real watcher is involved.
            let source = wholeWorld ? url : dimension.regionDirectory
            try FileManager.default.moveItem(at: source, to: parked)
            await changed([url], in: resources)
            // These can also be demanded without a watcher event. Retention cannot depend
            // solely on WorldResources declining the broad refresh above.
            map.regionsChanged()
            session.heatMap.load(reread: true)
            resources.index.rebuild(firstDimension: overworld)
            await resources.index.waitForIndex()
            await resources.blockCounts.waitForCounts()
            await session.search.waitForSearch()
            await map.waitUntilIdle()
            await session.heatMap.waitForReads()
            if wholeWorld {
                #expect(resources.index.index.dimensions[overworld]?.storage.first?.count == 2)
                #expect(map.availableRegions == Set(regions))
                #expect(session.search.matches(for: session.search.text).hits.count == 2)
                for (index, region) in regions.enumerated() {
                    #expect(map.tiles[region] === tiles[index])
                    #expect(session.heatMap.visibleImages?[region] === heat[index])
                }
            } else {
                #expect(resources.index.index.dimensions[overworld]?.storage.isEmpty == true)
                #expect(map.availableRegions.isEmpty && map.tiles.isEmpty)
                #expect(session.heatMap.visibleImages?.isEmpty != false)
                #expect(session.search.matches(for: session.search.text).hits.isEmpty)
            }

            try FileManager.default.moveItem(at: parked, to: source)
            _ = try write([terrain(0, count: 7)], in: dimension, folder: .terrain, region: 0)
            await changed([url], in: resources)
            await resources.blockCounts.waitForCounts()
            await session.search.waitForSearch()
            await map.waitUntilIdle()
            await session.heatMap.waitForReads()
            #expect(resources.index.index.dimensions[overworld]?.storage.first?.count == 8)
            #expect(map.availableRegions == Set(regions))
            #expect(regions.allSatisfy { map.tiles[$0] != nil && session.heatMap.visibleImages?[$0] != nil })
            #expect(session.search.matches(for: session.search.text).hits.map(\.count).sorted() == [1, 7])
        } catch {
            session.close(); resources.close(); await resources.waitUntilClosed()
            throw error
        }
        session.close(); resources.close(); await resources.waitUntilClosed()
    }

    @Test(arguments: [false, true]) func savedDataEventsKeepIndexTerrainAndHeatImages(legacy: Bool) async throws {
        let url = try TestWorld.make(chunks: [terrain(0), terrain(32)])
        defer { try? FileManager.default.removeItem(at: url) }
        if legacy {
            try FileManager.default.moveItem(at: url.appendingPathComponent("dimensions/minecraft/overworld/region"),
                                             to: url.appendingPathComponent("region"))
            try FileManager.default.removeItem(at: url.appendingPathComponent("dimensions"))
        }
        let reads = Reads(), resources = try await self.resources(url, reads: reads)
        let dimension = try #require(resources.dimensions.first { $0.id == overworld })
        let session = WorldSession(resources: resources, dimensionID: overworld)
        let map = try #require(session.map)
        map.viewport.center = CGPoint(x: 512, y: 8)
        map.requestTiles(visibleIn: CGSize(width: 800, height: 300), displayScale: 1)
        await map.waitUntilIdle()
        session.visibility.showsTimeSpent = true
        await session.heatMap.waitForReads()
        let regions = [RegionPosition(x: 0, z: 0), RegionPosition(x: 1, z: 0)]
        let tiles = try regions.map { try #require(map.tiles[$0]) }
        let heat = try regions.map { try #require(session.heatMap.visibleImages?[$0]) }
        for relative in ["data/minecraft/raids.dat", "data/minecraft/chunk_tickets.dat",
                         "data/minecraft/ender_dragon_fight.dat", "data",
                         "region/r.0.0.mca.tmp", "region/notes.txt"] {
            await reads.reset()
            await changed([dimension.url.appendingPathComponent(relative)], in: resources)
            await map.waitUntilIdle()
            await session.heatMap.waitForReads()
            #expect(await reads.requested.isEmpty, "Unconsumed file: \(relative)")
            for (i, region) in regions.enumerated() {
                #expect(map.tiles[region] === tiles[i], "Terrain retained after \(relative)")
                #expect(session.heatMap.visibleImages?[region] === heat[i], "Time Spent retained after \(relative)")
            }
        }
        resources.close()
        await resources.waitUntilClosed()
    }

    @Test(arguments: [false, true]) func mixedSavedDataAndTerrainEventsKeepOtherRegions(dataFirst: Bool) async throws {
        let url = try TestWorld.make(chunks: [terrain(0), terrain(32)])
        defer { try? FileManager.default.removeItem(at: url) }
        let reads = Reads(), resources = try await self.resources(url, reads: reads)
        let dimension = try #require(resources.dimensions.first { $0.id == overworld })
        let session = WorldSession(resources: resources, dimensionID: overworld)
        let map = try #require(session.map)
        map.viewport.center = CGPoint(x: 512, y: 8)
        map.requestTiles(visibleIn: CGSize(width: 800, height: 300), displayScale: 1)
        await map.waitUntilIdle()
        let unchanged = RegionPosition(x: 0, z: 0), changedRegion = RegionPosition(x: 1, z: 0)
        let firstTile = try #require(map.tiles[unchanged]), secondTile = try #require(map.tiles[changedRegion])
        let file = try write([terrain(32, count: 5)], in: dimension, folder: .terrain, region: 1)
        let data = dimension.url.appendingPathComponent("data/minecraft/raids.dat")
        await reads.reset()
        await changed(dataFirst ? [data, file] : [file, data], in: resources)
        await map.waitUntilIdle()
        #expect(await reads.requested == ["\(overworld)@1,0"])
        #expect(map.tiles[unchanged] === firstTile)
        #expect(map.tiles[changedRegion] !== secondTile)
        #expect(resources.index.index.dimensions[overworld]?.storage.first?.count == 6)
        try await matchesCompleteRead(resources, dimension: dimension)
        resources.close()
        await resources.waitUntilClosed()
    }

    @Test(arguments: ["world", "dimension", "region", "entities", "poi"])
    func exactDirectoryEventsStillReconcileIndexTerrainAndHeat(directory: String) async throws {
        let url = try TestWorld.make(chunks: [terrain(0), terrain(32)])
        defer { try? FileManager.default.removeItem(at: url) }
        let reads = Reads(), resources = try await self.resources(url, reads: reads)
        let dimension = try #require(resources.dimensions.first { $0.id == overworld })
        let session = WorldSession(resources: resources, dimensionID: overworld)
        let map = try #require(session.map)
        map.viewport.center = CGPoint(x: 512, y: 8)
        map.requestTiles(visibleIn: CGSize(width: 800, height: 300), displayScale: 1)
        await map.waitUntilIdle()
        session.visibility.showsTimeSpent = true
        await session.heatMap.waitForReads()
        let region = RegionPosition(x: 0, z: 0), unsaved = RegionPosition(x: 1, z: 0)
        let tile = try #require(map.tiles[region]), heat = try #require(session.heatMap.visibleImages?[region])
        let unsavedHeat = try #require(session.heatMap.visibleImages?[unsaved])
        let event = directory == "world" ? url : directory == "dimension" ? dimension.url : dimension.url.appendingPathComponent(directory)
        await reads.reset()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)],
                                              ofItemAtPath: dimension.regionURL(at: region).path)
        await changed([event], in: resources)
        await map.waitUntilIdle()
        await session.heatMap.waitForReads()
        #expect(Set(await reads.requested) == ["\(overworld)@0,0", "\(overworld)@1,0"])
        #expect(map.tiles[region] !== tile)
        // Time Spent compares the files, so the event rereads only the region saved again.
        #expect(session.heatMap.visibleImages?[region] !== heat)
        #expect(session.heatMap.visibleImages?[unsaved] === unsavedHeat)
        resources.close()
        await resources.waitUntilClosed()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func queuedRegionsMergeAndBroadChangesDominate(broad: Bool) async throws {
        let url = try TestWorld.make(chunks: [])
        defer { try? FileManager.default.removeItem(at: url) }
        let dimension = try #require(World(contentsOf: url).dimension("overworld"))
        let gate = AsyncReadGate<DimensionContent>(), requests = Changes()
        let index = WorldIndexStore(readers: [RegionReader(world: .init(try World(contentsOf: url)), dimension: dimension, cache: .off)], work: BackgroundWork(), firstDimension: nil, playerRoster: PlayerRoster([]),
                                    readDimension: { _, _, change in
                                        let key = await requests.record(change)
                                        return await gate.read(key)
                                    })
        await gate.waitForRequest("0")
        let a = RegionPosition(x: -1, z: 0), b = RegionPosition(x: 2, z: 3)
        index.rebuild(firstDimension: nil, changes: [overworld: .regions([a])])
        if broad { index.rebuild(firstDimension: nil, changes: [overworld: .all]) }
        index.rebuild(firstDimension: nil, changes: [overworld: .regions([b])])
        await gate.finish("0", with: DimensionContent())
        await gate.waitForRequest("1")
        #expect(await requests.values == [.all, broad ? .all : .regions([a, b])])
        await gate.finish("1", with: DimensionContent())
        await index.waitForIndex()
        index.cancel()
        await index.waitForTasks()
    }

    private actor Reads {
        private(set) var requested: [String] = []
        func record(_ dimension: String, _ region: RegionPosition) { requested.append("\(dimension)@\(region.x),\(region.z)") }
        func reset() { requested = [] }
    }

    private actor Changes {
        private(set) var values: [RegionChange] = []
        func record(_ change: RegionChange) -> String { values.append(change); return String(values.count - 1) }
    }
}
