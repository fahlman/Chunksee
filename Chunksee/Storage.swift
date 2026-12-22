import ChunkseeIndex
import ChunkseeKit
import Foundation
import SwiftUI

nonisolated enum StorageText {
    static func summary(kinds: Int, containers: Int, locale: Locale = .current) -> String {
        String(localized: "\(kinds) kinds of items in \(containers) containers", locale: locale)
    }
}

/// One kind of item stored in a dimension's containers: how many in all, and in how many
/// containers. Shulker boxes and bundles count with what's inside them.
nonisolated struct StoredItem: Identifiable, Equatable, Sendable {
    /// Item id, e.g. `minecraft:iron_ingot`.
    var id: String
    var name: String
    var count: Int
    var containers: Int

    /// The chosen item while the search still names it.
    static func selection(_ id: ID?, in items: [Self], searchingFor text: String) -> ID? {
        items.contains { $0.id == id && $0.name == text } ? id : nil
    }
}

/// The inspector's storage summary for the selected dimension. Choosing an item searches for it,
/// so its containers show in the sidebar and on the map.
struct StorageView: View {
    static let symbol = "archivebox.fill"
    let session: WorldSession
    @Environment(\.locale) private var locale
    @Environment(\.gameNames) private var gameNames
    @State private var sortOrder = [KeyPathComparator(\StoredItem.count, order: .reverse)]
    @State private var selection: StoredItem.ID?

    var body: some View {
        let items = gameNames.storedItems(session.presentation.selectedIndex.storage)
        VStack(alignment: .leading, spacing: 8) {
            InspectorHeading(title: Text("Storage"), symbol: Self.symbol)
            if session.search.isIndexing && items.isEmpty {
                ProgressView("Reading containers…").controlSize(.small)
            } else if items.isEmpty {
                Text("Nothing is stored in this dimension’s containers.").foregroundStyle(.secondary)
            } else {
                Text(StorageText.summary(kinds: items.count, containers: session.presentation.selectedIndex.containers.count, locale: locale))
                    .font(.callout).foregroundStyle(.secondary)
                Table(items.sorted(using: sortOrder), selection: $selection, sortOrder: $sortOrder) {
                    TableColumn("Item", value: \.name) { ItemLabel(id: $0.id, title: Text($0.name)) }
                    TableColumn("Count", value: \.count) { Text($0.count, format: .number).monospacedDigit() }
                        .width(min: 50, ideal: 70)
                    TableColumn("Containers", value: \.containers) { Text($0.containers, format: .number).monospacedDigit() }
                        .width(min: 50, ideal: 80)
                }
                .help("Choose an item to find where it’s stored")
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(StoredItemSearch(search: session.search, items: items, selection: $selection))
    }
}

/// Keeps the chosen row and the search field together. It has its own body, so typing in the search
/// field doesn't rebuild and sort the table.
private struct StoredItemSearch: ViewModifier {
    let search: SearchModel
    let items: [StoredItem]
    @Binding var selection: StoredItem.ID?

    func body(content: Content) -> some View {
        content
            .onChange(of: selection) {
                guard let id = selection, let item = items.first(where: { $0.id == id }) else { return }
                search.text = item.name
            }
            // A choice lasts as long as its search. Otherwise the row stays selected after the search
            // is cleared, and choosing the same item again changes nothing. Compare the text as it is
            // now: with fast arrow keys, the next choice can already have changed it again.
            .onChange(of: search.text) {
                selection = StoredItem.selection(selection, in: items, searchingFor: search.text)
            }
    }
}
