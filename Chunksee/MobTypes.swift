import ChunkseeKit
import ChunkseeIndex
import CoreGraphics
import Foundation

/// A presentation key keeps every independently readable appearance field. Two fish with the
/// same pattern but different colors, for example, remain separate inspector/filter rows.
nonisolated struct MobAppearance: Hashable, Sendable {
    struct Trait: Hashable, Sendable {
        let name: String
        let value: String
    }

    let variant: String?
    let markings: String?
    let traits: [Trait]

    init(_ appearance: CreatureAppearance?) {
        variant = appearance?.variant
        markings = appearance?.markings
        traits = (appearance?.traits ?? [:]).sorted { $0.key < $1.key }.map { Trait(name: $0.key, value: $0.value) }
    }

    var saved: CreatureAppearance {
        CreatureAppearance(variant: variant, markings: markings,
            traits: traits.isEmpty ? nil : Dictionary(uniqueKeysWithValues: traits.map { ($0.name, $0.value) }))
    }

    fileprivate var ordering: [String] { [variant ?? "", markings ?? ""] + traits.flatMap { [$0.name, $0.value] } }
}

/// The sidebar's type/appearance projection is prepared once with each immutable creature
/// snapshot. Every list of mobs is in ID order, so equal positions keep one order across saves.
nonisolated struct MobTypes: Sendable {
    struct Variant: Identifiable, Sendable {
        let appearance: MobAppearance
        let count: Int
        var id: MobAppearance { appearance }
    }

    struct Kind: Identifiable, Sendable {
        let id: String
        let variants: [Variant]
        var count: Int { variants.reduce(0) { $0 + $1.count } }

        func contains(_ appearance: MobAppearance) -> Bool { variants.contains { $0.appearance == appearance } }
    }

    let kinds: [Kind]
    let points: PointMarkers<CreatureMarker>
    /// The Mobs section: every mob, by type.
    let byType: GroupedLocations<String, CreatureMarker>
    /// The Creatures section: named mobs, pets and villagers, which the Mobs section lists too.
    let special: GroupedLocations<CreatureGroup, CreatureMarker>
    private let markerOffsets: [String: Int]
    private let kindOffsets: [String: Int]

    init(_ unordered: [CreatureMarker] = []) {
        let markers = unordered.sorted { $0.id < $1.id }
        points = PointMarkers(markers)
        byType = GroupedLocations(markers) { $0.creature.id }
        special = GroupedLocations(markers.filter { $0.group != .mob })
        var appearances: [String: [MobAppearance: Int]] = [:], offsets: [String: Int] = [:]
        for (offset, marker) in markers.enumerated() {
            offsets[marker.id] = offsets[marker.id] ?? offset
            appearances[marker.creature.id, default: [:]][MobAppearance(marker.creature.appearance), default: 0] += 1
        }
        markerOffsets = offsets
        kinds = appearances.sorted { $0.key < $1.key }.map { id, counts in
            let variants = counts.map { Variant(appearance: $0.key, count: $0.value) }.sorted {
                $0.appearance.ordering.lexicographicallyPrecedes($1.appearance.ordering)
            }
            return Kind(id: id, variants: variants)
        }
        kindOffsets = Dictionary(uniqueKeysWithValues: kinds.enumerated().map { ($0.element.id, $0.offset) })
    }

    var specialCreatures: [CreatureMarker] { special.markers }
    func marker(_ id: String) -> CreatureMarker? { markerOffsets[id].map { points.all[$0] } }
    func kind(_ id: String) -> Kind? { kindOffsets[id].map { kinds[$0] } }

    func nearest(_ id: String, to origin: CGPoint) async throws -> [CreatureMarker] {
        try await byType.nearest(id, to: origin)
    }
}
