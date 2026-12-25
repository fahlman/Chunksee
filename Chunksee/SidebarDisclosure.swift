import ChunkseeIndex
import ChunkseeKit
import Foundation

enum SidebarSection: Hashable {
    case searchResults, world, savedSearches, structures, places, creatures, mobs, biomes, inGameMaps, players
}

/// Disclosure state belongs to this dimension's view. Revealing a marker opens just its ancestors.
struct SidebarDisclosure {
    var collapsedSections: Set<SidebarSection> = []
    var structures: Set<StructureGroup> = []
    var places: Set<PlaceGroup> = []
    var creatures: Set<CreatureGroup> = []
    var mobTypes: Set<String> = []
    var biomes: Set<BiomeGroup> = []
    var savedSearches: Set<UUID> = []
    var showsSavedPlaces = true

    /// The view and tests share this complete map-origin selection/reveal action.
    @discardableResult mutating func selectOnMap(_ target: MapTarget?, y: Double?, in session: WorldSession) -> Bool {
        guard let item = session.selection.mapClicked(target, y: y) else { return false }
        reveal(item, in: session)
        return true
    }

    /// The heading of the location group that lists a row, as `LocationGroups` identifies it, or nil
    /// for a row outside one. Such a group prepares its rows only after it opens.
    static func locationGroupHeading(of item: SidebarItem, in session: WorldSession) -> (any Hashable & Sendable)? {
        switch session.selection.resolve(item) {
        case .structure(let marker)?: return marker.group
        case .place(let marker)?: return marker.group
        case .biome(let marker)?: return marker.group
        case .creature(let selection)?:
            switch selection.list {
            case .mobs(let id): return SidebarItem.mobType(id)
            case .creatures(let group): return group
            }
        case .mobType?, .hit?, .inGameMap?, .savedPlace?, .player?, .worldInfo?, .storage?, nil: return nil
        }
    }

    mutating func reveal(_ item: SidebarItem, in session: WorldSession) {
        switch session.selection.resolve(item) {
        case .structure(let marker)?:
            collapsedSections.remove(.structures)
            structures.insert(marker.group)
        case .place(let marker)?:
            collapsedSections.remove(.places)
            places.insert(marker.group)
        case .creature(let selection)?:
            switch selection.list {
            case .mobs(let id):
                collapsedSections.remove(.mobs)
                mobTypes.insert(id)
            case .creatures(let group):
                collapsedSections.remove(.creatures)
                creatures.insert(group)
            }
        case .mobType?: collapsedSections.remove(.mobs)
        case .biome(let marker)?:
            collapsedSections.remove(.biomes)
            biomes.insert(marker.group)
        case .hit?:
            guard case .hit(let query, _) = item else { return }
            if session.search.isActive && query == session.search.text {
                collapsedSections.remove(.searchResults)
            } else if let saved = session.savedSearches.all.first(where: { $0.query == query }) {
                collapsedSections.remove(.savedSearches)
                savedSearches.insert(saved.id)
            }
        case .inGameMap?: collapsedSections.remove(.inGameMaps)
        case .savedPlace?:
            collapsedSections.remove(.places)
            showsSavedPlaces = true
        case .player?: collapsedSections.remove(.players)
        case .worldInfo?, .storage?: collapsedSections.remove(.world)
        case nil: break
        }
    }
}
