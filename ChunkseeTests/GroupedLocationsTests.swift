import ChunkseeKit
import CoreGraphics
import Foundation
import Testing
@testable import ChunkseeTestHost

@Suite(.isolatedStores, .timeLimit(.minutes(1))) struct GroupedLocationsTests {
    private func place(_ type: String, x: Int, y: Int = 64, z: Int = 0) -> PlaceMarker {
        PlaceMarker(PointOfInterest(type: type, x: x, y: y, z: z, freeTickets: 1))
    }

    @Test func groupsCountTheirLocationsAndListThemNearestFirst() async throws {
        let beds = [place("minecraft:home", x: 40), place("minecraft:home", x: -90), place("minecraft:home", x: 3)]
        let bell = place("minecraft:meeting", x: 1)
        let locations = GroupedLocations([beds[0], bell, beds[1], beds[2]])
        #expect(!locations.isEmpty && locations.groups == [beds[0].group, bell.group])
        #expect(locations.count(beds[0].group) == 3 && locations.count(bell.group) == 1)
        #expect(try await locations.nearest(beds[0].group, to: .zero).map(\.id) == [beds[2], beds[0], beds[1]].map(\.id))
        #expect(try await locations.nearest(beds[0].group, to: CGPoint(x: -80, y: 0)).map(\.id) == [beds[1], beds[2], beds[0]].map(\.id))
        #expect(locations.count(.spawner) == 0)
        #expect(try await locations.nearest(.spawner, to: .zero).isEmpty)
        #expect(GroupedLocations<PlaceGroup, PlaceMarker>().isEmpty)
    }

    /// Not every section's locations arrive in a fixed order. Biome areas can change theirs with each save.
    @Test func equalDistancesListInIDOrderHoweverTheSnapshotIsArranged() async throws {
        let stacked = [70, 12, 100].map { place("minecraft:home", x: 5, y: $0) }
        let near = place("minecraft:home", x: 1)
        let arrangements: [[PlaceMarker]] = [stacked + [near], [near] + stacked.reversed(), [stacked[1], near, stacked[2], stacked[0]]]
        for arrangement in arrangements {
            let ids = try await GroupedLocations(arrangement).nearest(near.group, to: .zero).map(\.id)
            #expect(ids == [near.id] + stacked.map(\.id).sorted())
        }
    }

    /// Two saves of the same places are still two snapshots, so an open group prepares its rows again.
    @Test func eachSnapshotIsItsOwnRevisionAndACancelledSortStops() async throws {
        let beds = [70, 12, 100].map { place("minecraft:home", x: 5, y: $0) }
        let locations = GroupedLocations(beds), again = GroupedLocations(beds)
        #expect(locations.revision != again.revision)
        let cancelled = Task { try await locations.nearest(beds[0].group, to: .zero) }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }
}
