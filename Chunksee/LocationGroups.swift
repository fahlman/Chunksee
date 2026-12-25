import ChunkseeIndex
import SwiftUI

/// A sidebar group's name and symbol. `id` is also the heading's selection: a group with details of
/// its own uses their `SidebarItem`, and any other type leaves the heading unselectable.
struct LocationGroupHeading<GroupID: Hashable, ID: Hashable>: Identifiable {
    let id: ID
    let group: GroupID
    let name: String
    let symbol: String
}

/// The groups of one sidebar section: Structures, Places, Creatures, Mobs or Biomes. Each group can
/// be shown or hidden on the map, and expands into a list, nearest to the spawn point first, whose
/// rows are tagged with `item` for the sidebar's selection. What only some sections have, such as
/// groups without locations or with details of their own, comes in through `headings`.
struct LocationGroups<GroupID: Hashable & Sendable, Marker: MapLayerMarker & Sendable, HeadingID: Hashable>: View {
    typealias Heading = LocationGroupHeading<GroupID, HeadingID>

    let session: WorldSession
    let locations: GroupedLocations<GroupID, Marker>
    @Binding var shown: Set<GroupID>
    @Binding var expanded: Set<GroupID>
    /// A row to report through `rowListed` as soon as its open group lists it.
    let awaitedRow: SidebarItem?
    let rowListed: (SidebarItem) -> Void
    let item: (Marker) -> SidebarItem
    let headings: (GameNames, Locale) -> [Heading]
    @Environment(\.gameNames) private var gameNames
    @Environment(\.locale) private var locale

    var body: some View {
        ForEach(headings(gameNames, locale)) { heading in
            let count = locations.count(heading.group)
            let row = MapVisibilityRow(isShown: $shown.contains(heading.group)) {
                Label(CountedText.label(heading.name, count: count, locale: locale), systemImage: heading.symbol)
            }
            if count == 0 {
                row
            } else {
                LocationGroup(session: session, locations: locations, group: heading.group, heading: row,
                              isExpanded: $expanded.contains(heading.group),
                              awaitedRow: awaitedRow, rowListed: rowListed, item: item)
                    .tag(heading.id)
            }
        }
    }
}

extension LocationGroups where GroupID == Marker.Group, HeadingID == GroupID {
    /// Groups by the marker's own kind, listed by name. `allGroups` are listed even when they have
    /// no locations, with a count of 0.
    init(session: WorldSession, locations: GroupedLocations<GroupID, Marker>, shown: Binding<Set<GroupID>>,
         expanded: Binding<Set<GroupID>>, allGroups: [GroupID] = [], awaitedRow: SidebarItem?,
         rowListed: @escaping (SidebarItem) -> Void, item: @escaping (Marker) -> SidebarItem) {
        self.init(session: session, locations: locations, shown: shown, expanded: expanded,
                  awaitedRow: awaitedRow, rowListed: rowListed, item: item) { gameNames, _ in
            gameNames.layerGroups(locations.groups.union(allGroups)).map {
                Heading(id: $0, group: $0, name: $0.name(in: gameNames), symbol: $0.symbol)
            }
        }
    }
}

extension LocationGroups where GroupID == String, Marker == CreatureMarker, HeadingID == SidebarItem {
    /// Mobs by type. Choosing a type shows its counts and appearance choices in the inspector.
    init(session: WorldSession, mobs: MobTypes, shown: Binding<Set<String>>, expanded: Binding<Set<String>>,
         awaitedRow: SidebarItem?, rowListed: @escaping (SidebarItem) -> Void) {
        self.init(session: session, locations: mobs.byType, shown: shown, expanded: expanded,
                  awaitedRow: awaitedRow, rowListed: rowListed, item: { .mobCreature($0.id) }) { gameNames, locale in
            gameNames.mobKinds(in: mobs, locale: locale).map {
                Heading(id: .mobType($0.id), group: $0.id, name: $0.name, symbol: CreatureGroup.mob.symbol)
            }
        }
    }
}

private struct LocationGroup<GroupID: Hashable & Sendable, Marker: MapLayerMarker & Sendable, Heading: View>: View {
    let session: WorldSession
    let locations: GroupedLocations<GroupID, Marker>
    let group: GroupID
    let heading: Heading
    @Binding var isExpanded: Bool
    let awaitedRow: SidebarItem?
    let rowListed: (SidebarItem) -> Void
    let item: (Marker) -> SidebarItem
    @Environment(\.gameNames) private var gameNames
    /// The rows of the last request that finished. They stay listed while a newer save's rows are
    /// prepared, so an open group doesn't empty and lose its scroll position on every save.
    @State private var loaded: (request: Request, rows: [Row])?

    private struct Request: Equatable {
        let revision: UUID
        let origin: CGPoint
    }

    private struct Row: Identifiable {
        let id: SidebarItem
        let marker: Marker
    }

    var body: some View {
        let request = isExpanded ? Request(revision: locations.revision, origin: session.presentation.spawnPoint) : nil
        let rows = loaded?.rows ?? []
        // Rows kept from an older save don't count: the new ones can still push the row out of view.
        let listedRow = loaded?.request == request ? awaitedRow.flatMap { awaited in rows.contains { $0.id == awaited } ? awaited : nil } : nil
        DisclosureGroup(isExpanded: $isExpanded) {
            // The collection owns the same identity used by selection and scrolling.
            // An inner .id adds a dynamic row-list transformation for every marker.
            ForEach(rows) { row in
                // Conditional labels still contribute exactly one native List row.
                VStack(alignment: .leading, spacing: 0) {
                    if let creature = row.marker as? CreatureMarker {
                        MobLocationLabel(marker: creature)
                    } else {
                        LocationLabel(title: Text(row.marker.name(in: gameNames))) {
                            Image(systemName: row.marker.group.symbol)
                        }
                    }
                }
                .tag(row.id)
                .repeatSidebarSelection(row.id, in: session.selection)
                .help(LocationAvailability.available.help)
                .locationMenu(session: session, position: row.marker.position,
                              dimension: session.selectedDimensionID, y: row.marker.yCoordinate)
            }
        } label: {
            heading
        }
        .task(id: request) {
            guard let request, loaded?.request != request,
                  let markers = try? await locations.nearest(group, to: request.origin), !Task.isCancelled else { return }
            loaded = (request, markers.map { Row(id: item($0), marker: $0) })
        }
        .onChange(of: listedRow, initial: true) {
            if let listedRow { rowListed(listedRow) }
        }
    }
}
