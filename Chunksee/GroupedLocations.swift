import CoreGraphics
import Foundation

/// One sidebar section's locations by group, prepared once with each immutable snapshot. Member
/// offsets share the marker array instead of copying every location into each view.
nonisolated struct GroupedLocations<GroupID: Hashable & Sendable, Marker: MapLayerMarker & Sendable>: Sendable {
    /// Tells apart snapshots, so rows prepared from an older one are prepared again.
    let revision = UUID()
    let markers: [Marker]
    private let members: [GroupID: [Int]]

    init(_ markers: [Marker], by group: (Marker) -> GroupID) {
        self.markers = markers
        members = Dictionary(grouping: markers.indices) { group(markers[$0]) }
    }

    var isEmpty: Bool { markers.isEmpty }
    var groups: Set<GroupID> { Set(members.keys) }
    func count(_ group: GroupID) -> Int { members[group]?.count ?? 0 }

    /// A group asks for its rows only once it's open. Sorting stays off the main actor. Rows at equal
    /// distances are in ID order, so they keep their places even if a save lists them differently.
    @concurrent
    func nearest(_ group: GroupID, to origin: CGPoint) async throws -> [Marker] {
        try Task.checkCancellation()
        let ordered = (members[group] ?? []).map { offset in
            let position = markers[offset].position
            return (offset: offset, distance: hypot(position.x - origin.x, position.y - origin.y))
        }.sorted {
            $0.distance == $1.distance ? markers[$0.offset].id < markers[$1.offset].id : $0.distance < $1.distance
        }
        try Task.checkCancellation()
        return ordered.map { markers[$0.offset] }
    }
}

extension GroupedLocations where GroupID == Marker.Group {
    nonisolated init(_ markers: [Marker] = []) { self.init(markers, by: \.group) }
}
