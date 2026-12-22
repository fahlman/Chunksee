import Accessibility
import AppKit
import ChunkseeKit
import ChunkseeIndex
import SwiftUI

struct WorldView: View {
    static let minimumContentSize = CGSize(width: 640, height: 420)

    @Bindable var session: WorldSession
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var sidebarDisclosure = SidebarDisclosure()
    @State private var sidebarScroll: SidebarScroll?
    /// A revealed row whose location group may still be preparing its rows.
    @State private var awaitedSidebarRow: SidebarItem?
    @FocusState private var isSearchFocused: Bool
    @FocusState private var isSidebarFocused: Bool
    @State private var sidebarModifiers: EventModifiers = []

    var body: some View {
        @Bindable var search = session.search
        let nameRequest = session.names.request(for: session.players)
        NavigationSplitView {
            ScrollViewReader { proxy in
                List(selection: sidebarSelection) {
                    if search.isActive {
                        SearchResultsSection(session: session, isExpanded: sectionExpanded(.searchResults))
                    }
                    Section("World", isExpanded: sectionExpanded(.world)) {
                        Label("World Info", systemImage: WorldInfoView.symbol)
                            .tag(SidebarItem.worldInfo)
                            .repeatSidebarSelection(.worldInfo, in: session.selection)
                            .help("Show the world’s settings, time, weather and game rules")
                        Label("Storage", systemImage: StorageView.symbol)
                            .tag(SidebarItem.storage)
                            .repeatSidebarSelection(.storage, in: session.selection)
                            .help("Show totals of the items stored in this dimension’s containers")
                        MapVisibilityRow(isShown: $session.visibility.showsTimeSpent) {
                            Label("Time Spent", systemImage: "clock.fill")
                        }
                        .help("Color the map by how long players spent near each chunk")
                        MapVisibilityRow(isShown: $session.visibility.showsSlimeChunks) {
                            Label("Slime Chunks", systemImage: "square.grid.3x3.fill")
                        }
                        .disabled(!session.slimeChunks.isAvailable)
                        .help("Mark Overworld chunks where slimes can spawn below Y 40")
                        MapVisibilityRow(isShown: Binding {
                            session.map?.showsDarkSpots ?? false
                        } set: { session.setDarkSpots($0) }) {
                            Label("Dark Spots", systemImage: DarkSpots.symbol)
                        }
                        .disabled(session.map == nil)
                        .help(DarkSpots.explanation)
                        MapVisibilityRow(isShown: $session.visibility.showsGrid) {
                            Label("Grid", systemImage: "grid")
                        }
                        .help("Show block, chunk and region lines; block lines appear from \(ZoomPercentage.text(MapGrid.minimumBlockSpacing)) zoom")
                        MapVisibilityRow(isShown: session.presentation.limitedWorldBorder == nil ? .constant(false) : $session.visibility.showsWorldBorder) {
                            Label("World Border", systemImage: "square.dashed")
                        }
                        .disabled(session.presentation.limitedWorldBorder == nil)
                        .help("Show the saved world border when it is smaller than the default limit")
                    }
                    if !session.savedSearches.all.isEmpty {
                        SavedSearchesSection(session: session, isExpanded: sectionExpanded(.savedSearches),
                                             expanded: $sidebarDisclosure.savedSearches)
                    }
                    let index = session.presentation.selectedIndex
                    if !index.structures.isEmpty {
                        Section("Structures", isExpanded: sectionExpanded(.structures)) {
                            LocationGroups(session: session, locations: index.structuresByGroup,
                                           shown: $session.visibility.structures, expanded: $sidebarDisclosure.structures,
                                           awaitedRow: awaitedSidebarRow, rowListed: awaitedRowListed) { .structure($0.id) }
                        }
                    }
                    Section("Places", isExpanded: sectionExpanded(.places)) {
                        SavedPlacesGroup(session: session, isExpanded: $sidebarDisclosure.showsSavedPlaces)
                        LocationGroups(session: session, locations: index.placeCatalog.byGroup,
                                       shown: $session.visibility.places, expanded: $sidebarDisclosure.places,
                                       awaitedRow: awaitedSidebarRow, rowListed: awaitedRowListed) { .place($0.id) }
                    }
                    if !index.mobTypes.special.isEmpty {
                        Section("Creatures", isExpanded: sectionExpanded(.creatures)) {
                            LocationGroups(session: session, locations: index.mobTypes.special,
                                           shown: $session.visibility.creatures, expanded: $sidebarDisclosure.creatures,
                                           awaitedRow: awaitedSidebarRow, rowListed: awaitedRowListed) { .creature($0.id) }
                        }
                    }
                    if !index.mobTypes.kinds.isEmpty {
                        Section("Mobs", isExpanded: sectionExpanded(.mobs)) {
                            LocationGroups(session: session, mobs: index.mobTypes,
                                           shown: $session.visibility.mobTypes, expanded: $sidebarDisclosure.mobTypes,
                                           awaitedRow: awaitedSidebarRow, rowListed: awaitedRowListed)
                        }
                    }
                    // Every biome the dimension can have, once it's been read, so one not found yet shows 0.
                    if !index.biomeAreas.isEmpty || !session.presentation.possibleBiomes.isEmpty {
                        Section("Biomes", isExpanded: sectionExpanded(.biomes)) {
                            LocationGroups(session: session, locations: index.areasByBiome,
                                           shown: $session.visibility.biomes, expanded: $sidebarDisclosure.biomes,
                                           allGroups: session.presentation.possibleBiomes,
                                           awaitedRow: awaitedSidebarRow, rowListed: awaitedRowListed) { .biome($0.id) }
                        }
                    }
                    if !session.presentation.inGameMaps.isEmpty {
                        Section("In-Game Maps", isExpanded: sectionExpanded(.inGameMaps)) {
                            ForEach(session.presentation.inGameMaps, id: \.id) { map in
                                InGameMapRow(session: session, map: map)
                            }
                        }
                    }
                    if !session.presentation.listedPlayers.isEmpty {
                        Section("Players", isExpanded: sectionExpanded(.players)) {
                            if session.presentation.hasUnnamedPlayers {
                                SidebarActionRow(help: "Choose how Chunksee finds player names in Settings") {
                                    SettingsLink {
                                        Label("Find Player Names…", systemImage: "gearshape.fill")
                                    }
                                }
                            }
                            ForEach(session.presentation.listedPlayers, id: \.uuid) { player in
                                PlayerRow(session: session, player: player)
                            }
                        }
                    }
                }
                .focused($isSidebarFocused)
                .onModifierKeysChanged(mask: [.command, .shift, .control, .option]) { _, modifiers in
                    sidebarModifiers = modifiers
                }
                .environment(\.sidebarPlainClick, sidebarModifiers.isEmpty)
                // Clicking the selected row need not change the List binding, but must still
                // move keyboard input from the map to the sidebar. Keep native row/control actions.
                .simultaneousGesture(TapGesture().onEnded { isSidebarFocused = true })
                // A new dimension can receive its jump before this view appears.
                .onChange(of: session.selection.sidebarRevealRequest, initial: true) {
                    guard session.selection.sidebarRevealRequest != nil, let item = session.selection.sidebarSelection else { return }
                    withAnimation(.default, completionCriteria: .removed) {
                        sidebarDisclosure.reveal(item, in: session)
                    } completion: {
                        finishSidebarReveal(item)
                    }
                }
                .onChange(of: sidebarScroll) {
                    switch sidebarScroll?.target {
                    case .row(let item)?: proxy.scrollTo(item, anchor: .center)
                    case .heading(let id)?: proxy.scrollTo(id)
                    case nil: break
                    }
                }
                .contextMenu(forSelectionType: SidebarItem.self) { _ in } primaryAction: { items in
                    if let item = items.first { session.selection.choose(item) }
                }
                // Names come from the chosen Minecraft folder and, when allowed, from Mojang; look again
                // whenever either setting changes.
                .task(id: nameRequest) {
                    await session.names.load(nameRequest)
                }
            }
            .frame(minWidth: 180, idealWidth: 220)
            .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            if session.presentation.isSavedBeforeReadableFormat {
                ContentUnavailableView {
                    Label {
                        if let version = session.world.level.versionName {
                            Text("Saved by Minecraft \(version)")
                        } else {
                            Text("Older World Format")
                        }
                    } icon: { Image(systemName: "clock.arrow.circlepath") }
                } description: {
                    Text("This world uses a format Chunksee cannot display. To update it, select it in Minecraft’s world list and choose Upgrade and Play if Minecraft offers it, then return to the list. Select it again, choose Edit, then Optimize World, and open it here again.")
                }
                .navigationSubtitle(session.presentation.displayName)
            } else if let map = session.map {
                let content = MapContent(session: session)
                MapView(session: session, map: map, content: content, portalStatus: { session.presentation.linkStatus(for: $0) },
                        onSelect: selectOnMap)
                    .id(map.dimension.id)
                    .safeAreaInset(edge: .top, spacing: 0) { WorldVersionBanner(resources: session.resources) }
                    // Edit ▸ Copy copies the map as shown, while the map has focus.
                    .copyable([SharedMapImage { [session, colorScheme, locale, contrast] in MapImage.render(session: session, colorScheme: colorScheme, locale: locale, contrast: contrast) }])
                    // Remember the position a second after the map stops moving.
                    .task(id: map.viewport) {
                        try? await Task.sleep(for: .seconds(1))
                        if !Task.isCancelled { session.saveView() }
                    }
                    .toolbar {
                        ToolbarItem {
                            Menu {
                                ShareLink(item: SharedMapImage { [session, colorScheme, locale, contrast] in MapImage.render(session: session, colorScheme: colorScheme, locale: locale, contrast: contrast) },
                                          preview: SharePreview(session.presentation.mapTitle(in: map.dimension.id, locale: locale), image: Image(systemName: ItemAppearance.mapSymbol))) {
                                    Text("Share Current View")
                                }
                                Button("Create Map Image…") { session.presentSheet(.imageExport) }
                            } label: {
                                Label("Share Map Image", systemImage: "square.and.arrow.up")
                            }
                            .help("Share the current view or create an image of a larger area")
                            .accessibilityIdentifier("map-share-menu")
                        }
                    }
                    // The document's folder names the window, so the subtitle names the world.
                    .navigationSubtitle(session.presentation.displayName)
            } else {
                ContentUnavailableView("No Dimensions", systemImage: "questionmark.folder",
                                       description: Text("This world has no saved terrain yet."))
            }
        }
        .searchable(text: $search.text, placement: .toolbar, prompt: Text("Find items, signs and pets"))
        .searchFocused($isSearchFocused)
        .searchSuggestions {
            // Filters that search one sidebar layer, offered while the first word is typed.
            if !search.text.contains(":") && !search.text.contains(" ") {
                ForEach(LayerFilter.allCases.filter { $0.rawValue.hasPrefix(search.text.lowercased()) }, id: \.self) { filter in
                    // One line: a suggestion that wraps makes AppKit's suggestions window ask for
                    // constraint passes until it throws, crashing the app (fahlman/Chunksee#81).
                    Label(filter.prompt, systemImage: filter.symbol)
                        .lineLimit(1)
                        .searchCompletion(filter.rawValue + ":")
                }
            }
        }
        .sheet(item: $session.sheet) { sheet in
            WorldSheetView(session: session, sheet: sheet)
        }
        // The inspector adds its width to the navigation columns' minimum. The document scene
        // must forward that combined size instead of masking it with another outer frame.
        .frame(minWidth: Self.minimumContentSize.width)
        .modifier(WorldInspectorPresentation(session: session))
        .frame(minHeight: Self.minimumContentSize.height)
        .focusedSceneValue(\.worldSession, session.commandTarget)
        .focusedSceneValue(\.focusSearch, session.commandTarget == nil ? nil : SearchFocusAction { isSearchFocused = true })
        .background { WorldKeyboardShortcuts(session: session) }
        .modifier(WorldGameAssets(world: session.resources))
    }

    /// Only input through the native List binding navigates and requests sidebar focus.
    private var sidebarSelection: Binding<SidebarItem?> {
        Binding { session.selection.sidebarSelection } set: { item in
            if item != nil { isSidebarFocused = true }
            session.selection.choose(item)
        }
    }

    private func selectOnMap(_ target: MapTarget?, y: Double?) {
        let previousSelection = session.selection.sidebarSelection
        var selected: SidebarItem?
        withAnimation(.default, completionCriteria: .removed) {
            if sidebarDisclosure.selectOnMap(target, y: y, in: session) {
                selected = session.selection.sidebarSelection
            }
        } completion: {
            if let selected { finishSidebarReveal(selected) }
        }
        if previousSelection != nil, session.selection.sidebarSelection == nil {
            AccessibilityNotification.Announcement(String(localized: "Selection cleared")).post()
        }
    }

    private func finishSidebarReveal(_ item: SidebarItem) {
        // Expansion above the visible rows can preserve their scroll position. Reveal the
        // chosen row after that native adjustment, unless another action changed selection.
        guard !session.isClosed, session.selection.sidebarSelection == item else { return }
        guard let heading = SidebarDisclosure.locationGroupHeading(of: item, in: session) else {
            sidebarScroll = SidebarScroll(target: .row(item))
            return
        }
        // A location group reports the row once it's listed, which can be after it finishes opening.
        // The list prepares only what it shows, so bring the group into view or it may never start.
        awaitedSidebarRow = item
        sidebarScroll = SidebarScroll(target: .heading(heading))
    }

    private func awaitedRowListed(_ item: SidebarItem) {
        guard awaitedSidebarRow == item else { return }
        awaitedSidebarRow = nil
        guard !session.isClosed, session.selection.sidebarSelection == item else { return }
        sidebarScroll = SidebarScroll(target: .row(item))
    }

    private func sectionExpanded(_ section: SidebarSection) -> Binding<Bool> {
        Binding { !sidebarDisclosure.collapsedSections.contains(section) } set: {
            if $0 { sidebarDisclosure.collapsedSections.remove(section) }
            else { sidebarDisclosure.collapsedSections.insert(section) }
        }
    }

    static func inspectorBinding(for session: WorldSession,
                                 isSelectedTab: @escaping () -> Bool,
                                 acceptsPresentationChange: @escaping () -> Bool) -> Binding<Bool> {
        Binding { isSelectedTab() && session.selection.isInspectorShown } set: {
            // A retained binding can receive native reconciliation writes after another tab
            // becomes main. Query its window now, rather than capturing an appearance value.
            guard acceptsPresentationChange() else { return }
            session.commandTarget?.selection.isInspectorShown = $0
        }
    }

}

/// One request to scroll the sidebar. Each is new, so a row the user scrolled away from or collapsed
/// can be revealed again.
private struct SidebarScroll: Equatable {
    enum Target {
        case row(SidebarItem)
        case heading(any Hashable & Sendable)
    }

    private let id = UUID()
    let target: Target

    static func == (first: Self, second: Self) -> Bool { first.id == second.id }
}

/// The native window query stays at the inspector boundary; SelectionModel owns visibility.
private struct WorldInspectorPresentation: ViewModifier {
    let session: WorldSession
    @State private var window = InspectorWindow()

    func body(content: Content) -> some View {
        let isSelectedTab = window.isSelectedTab
        content.inspector(isPresented: WorldView.inspectorBinding(for: session, isSelectedTab: { isSelectedTab }) {
            window.acceptsPresentationChange
        }) {
            WorldInspector(session: session)
                // Capped so a wide row can't push the inspector past the window's edge.
                .inspectorColumnWidth(min: 320, ideal: 340, max: 420)
        }
        .background {
            InspectorWindowReader(reference: window)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// AppKit owns tab selection; this projection only invalidates the inspector modifier.
/// SelectionModel retains the user's choice while its tab is hidden. Presenting false for
/// that hidden tab gives SwiftUI a presentation change when the tab becomes selected again.
@Observable
private final class InspectorWindow {
    @ObservationIgnored weak var view: NSView?
    private(set) var isSelectedTab = true

    func updateSelection(from view: NSView) {
        guard self.view === view else { return }
        let selected = Self.isSelected(view.window)
        if selected != isSelectedTab { isSelectedTab = selected }
    }

    var acceptsPresentationChange: Bool {
        guard let window = view?.window else { return false }
        return NSApp.isActive && window.isMainWindow && Self.isSelected(window)
    }

    private static func isSelected(_ window: NSWindow?) -> Bool {
        guard let selected = window?.tabGroup?.selectedWindow else { return true }
        return selected === window
    }
}

private struct InspectorWindowReader: NSViewRepresentable {
    let reference: InspectorWindow

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        view.reference = reference
        reference.view = view
        return view
    }

    func updateNSView(_ view: WindowView, context: Context) {}

    static func dismantleNSView(_ view: WindowView, coordinator: ()) {
        view.detach()
    }

    final class WindowView: NSView {
        weak var reference: InspectorWindow?
        private weak var observedGroup: NSWindowTabGroup?
        private var selectionObservation: NSKeyValueObservation?
        private var windowUpdate: NotificationCenter.ObservationToken?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            selectionObservation = nil
            observedGroup = nil
            windowUpdate = nil
            if let window {
                windowUpdate = NotificationCenter.default.addObserver(of: window, for: .didUpdate) { [weak self] _ in
                    self?.observeGroup()
                }
            }
            observeGroup()
            publishSelection()
        }

        func detach() {
            selectionObservation = nil
            observedGroup = nil
            windowUpdate = nil
            if reference?.view === self { reference?.view = nil }
            reference = nil
        }

        private func observeGroup() {
            let group = window?.tabGroup
            guard observedGroup !== group else { return }
            observedGroup = group
            // selectedWindow supports KVO. The window's group can change when tabs are
            // joined or separated, so native window updates also refresh this attachment.
            selectionObservation = group?.observe(\.selectedWindow) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    reference?.updateSelection(from: self)
                }
            }
            publishSelection()
        }

        private func publishSelection() {
            // Attachment can occur during a SwiftUI update. Read current AppKit state on
            // the next actor turn; a retired view cannot publish into a newer attachment.
            Task { @MainActor [weak self] in
                guard let self else { return }
                reference?.updateSelection(from: self)
            }
        }
    }
}

/// A player in the sidebar. Choosing one shows their details and, when it's known, their last
/// position on the map, as choosing a pet does.
private struct PlayerRow: View {
    let session: WorldSession
    let player: PlayerInfo

    var body: some View {
        let availability = session.routing.availability(of: player)
        let isOutdated = session.presentation.isOutdated(player)
        MapVisibilityRow(isShown: visibility) {
            LocationLabel(title: Text(session.presentation.name(of: player)),
                          isDimmed: !availability.canNavigate || isOutdated) {
                Image(systemName: MarkerStyle.playerAppearance(.player).symbol)
            }
            .repeatSidebarSelection(.player(player.uuid), in: session.selection)
        } commands: {
            if let location = PlayerPresentation.position(of: player) {
                LocationMenu(session: session, position: CGPoint(x: location.x, y: location.z),
                             dimension: location.dimension, y: location.y)
            }
        }
        .tag(SidebarItem.player(player.uuid))
        .id(SidebarItem.player(player.uuid))
        .help(help(availability: availability, isOutdated: isOutdated))
    }

    private var isShown: Bool { !session.visibility.hiddenPlayers.contains(player.uuid) }
    private var visibility: Binding<Bool> { Binding { isShown } set: { setShown($0) } }

    private func setShown(_ shown: Bool) {
        if shown { session.visibility.hiddenPlayers.remove(player.uuid) }
        else { session.visibility.hiddenPlayers.insert(player.uuid) }
    }

    private func help(availability: LocationAvailability, isOutdated: Bool) -> String {
        guard availability.canNavigate else { return availability.help }
        if isOutdated {
            return String(localized: "This player hasn’t joined since the world was upgraded, so this is an old location")
        }
        return String(localized: "Show this player’s details and center the map on their last location")
    }
}

/// Places matching the search, most items first. Choosing one shows it on the map.
private struct SearchResultsSection: View {
    let session: WorldSession
    @Binding var isExpanded: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        let search = session.search
        let hits = search.listedHits(for: search.text, where: session.presentation.lists)
        Section(isExpanded: $isExpanded) {
            SidebarActionRow(help: "Keep this search in the sidebar") {
                Button("Save Search", systemImage: "plus.circle") { session.search.saveSearch() }
                    .disabled(!session.search.canSaveSearch)
            }
            HitList(session: session, query: search.text)
        } header: {
            Text(CountedText.label(String(localized: "Search Results", locale: locale),
                                  count: search.isIndexing || search.isSearching ? nil : hits.total,
                                  shown: hits.rows.count, locale: locale))
        }
    }
}

/// Searches kept in the sidebar. Each lists its results when expanded and pins them on the map
/// while its eye is open.
private struct SavedSearchesSection: View {
    let session: WorldSession
    @Binding var isExpanded: Bool
    @Binding var expanded: Set<UUID>
    @Environment(\.locale) private var locale

    var body: some View {
        Section("Saved Searches", isExpanded: $isExpanded) {
            ForEach(session.savedSearches.all) { saved in
                let hits = session.search.listedHits(for: saved.query, where: session.presentation.lists)
                let visibility = Binding {
                    session.savedSearches.all.first { $0.id == saved.id }?.isShown ?? false
                } set: { session.savedSearches.setShown(saved.id, $0) }
                DisclosureGroup(isExpanded: $expanded.contains(saved.id)) {
                    HitList(session: session, query: saved.query)
                } label: {
                    MapVisibilityRow(isShown: visibility) {
                        Label(CountedText.label(saved.query, count: session.search.isIndexing || session.search.isSearching ? nil : hits.total,
                                                shown: hits.rows.count, locale: locale), systemImage: "magnifyingglass")
                    } commands: {
                        Button("Search for This") { session.search.text = saved.query }
                        Button("Remove", role: .destructive) { session.savedSearches.remove(saved.id) }
                    }
                }
            }
        }
    }
}

/// A search's results; selection shares details and navigation with the item's other entry points.
private struct HitList: View {
    let session: WorldSession
    let query: String
    @Environment(\.gameNames) private var gameNames
    var body: some View {
        let search = session.search
        let hits = session.search.listedHits(for: query, where: session.presentation.lists)
        let farther = search.isSearchingFarther(for: query)
        if !search.hasOreDefinitions(for: query) {
            Text("The selected Minecraft files do not provide an ore list.")
                .foregroundStyle(.secondary)
        }
        if (search.isIndexing || search.isSearching) && hits.rows.isEmpty {
            ProgressView(farther ? LocalizedStringKey("Searching farther away…") : LocalizedStringKey("Searching the world…"))
                .controlSize(.small)
                .foregroundStyle(.secondary)
        } else if hits.rows.isEmpty {
            Text("No matches").foregroundStyle(.secondary)
        } else {
            ForEach(hits.rows) { hit in
                let availability = session.routing.availability(of: hit.position.map { Coordinates($0, y: hit.y.map(Double.init)) },
                                                                in: hit.dimension)
                LocationLabel(title: Text(hit.title(in: gameNames)), isDimmed: !availability.canNavigate) {
                    Image(systemName: MarkerStyle.search.symbol.name)
                }
                .tag(SidebarItem.hit(query: query, id: hit.id))
                .repeatSidebarSelection(.hit(query: query, id: hit.id), in: session.selection)
                .id(SidebarItem.hit(query: query, id: hit.id))
                .help(help(for: hit, availability: availability))
                .locationMenu(session: session, position: hit.position, dimension: hit.dimension,
                              y: hit.y.map(Double.init))
            }
            if farther {
                ProgressView("Searching farther away…")
                    .controlSize(.small)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func help(for hit: SearchHit, availability: LocationAvailability) -> String {
        if case .enderChest = hit.source {
            return String(localized: "Show this player’s details; an Ender Chest has no single location")
        }
        return availability.help
    }
}
