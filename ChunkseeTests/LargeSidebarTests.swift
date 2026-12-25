import AppKit
import ApplicationServices
import ChunkseeKit
import ChunkseeKitTestSupport
import SwiftUI
import Testing
@testable import ChunkseeTestHost

// Share the serialized native-window suite so its zoom/inspector cases cannot cover this window.
extension DocumentWindowTests {
    private struct SpawnerSidebar {
        let session: WorldSession
        let markers: [PlaceMarker]
        let controller: NSViewController
        let window: NSWindow
        let outline: NSOutlineView
        let group: (row: Int, cell: NSButtonCell, view: NSView)
        let collapsedRows: Int

        var isGroupOpen: Bool { outline.item(atRow: group.row).map { outline.isItemExpanded($0) } == true }
    }

    @Test func elevenThousandSpawnersExpandAndSelectWithoutFreezing() async throws {
        // Match the native probe: 42 full chunks and 248 entries in the last.
        let count = 11_000
        try await withSpawnerSidebar(count: count) { sidebar in
            let (session, window, outline, group) = (sidebar.session, sidebar.window, sidebar.outline, sidebar.group)
            let nearest = try #require(sidebar.markers.first {
                $0.blockPosition == BlockPosition(blockX: 0, blockY: 12, blockZ: 0)
            })
            try await layoutStep("expand 11,000 spawners", window: window, action: {
                group.cell.performClick(group.view)
            }, ready: {
                sidebar.isGroupOpen && outline.numberOfRows == sidebar.collapsedRows + count
                    && outline.rowView(atRow: group.row + 1, makeIfNecessary: false) != nil
            })
            try requireVisibleWindow(window)
            let parentLevel = outline.level(forRow: group.row)
            for row in (group.row + 1)...(group.row + count) {
                try #require(outline.level(forRow: row) == parentLevel + 1)
            }
            if group.row + count + 1 < outline.numberOfRows {
                try #require(outline.level(forRow: group.row + count + 1) <= parentLevel)
            }

            let firstRow = group.row + 1
            try await layoutStep("select a spawner in the large group", window: window, action: {
                outline.selectRowIndexes(IndexSet(integer: firstRow), byExtendingSelection: false)
            }, ready: {
                outline.selectedRow == firstRow && session.selection.sidebarSelection == .place(nearest.id)
                    && session.selection.isInspectorShown && session.visibility.places.contains(.spawner)
                    && sidebar.isGroupOpen && outline.numberOfRows == sidebar.collapsedRows + count
                    && nativeViews(of: NSSplitView.self, in: sidebar.controller.view)
                        .flatMap { ($0.delegate as? NSSplitViewController)?.splitViewItems ?? [] }
                        .contains { $0.behavior == .inspector && !$0.isCollapsed
                            && !$0.viewController.view.isHiddenOrHasHiddenAncestor }
            })
            try requireVisibleWindow(window)
            #expect(outline.visibleRect.intersects(outline.rect(ofRow: firstRow)))
        }
    }

    /// A closed group prepares its rows only after it opens, so scrolling to one has to wait for it.
    @Test func revealingARowOpensItsGroupAndASaveKeepsTheRowsListed() async throws {
        let count = 2_000
        try await withSpawnerSidebar(count: count) { sidebar in
            let (session, window, outline, group) = (sidebar.session, sidebar.window, sidebar.outline, sidebar.group)
            let farthest = try #require(sidebar.markers.max {
                hypot($0.position.x, $0.position.y) < hypot($1.position.x, $1.position.y)
            })
            try await layoutStep("reveal the last spawner of a closed group", window: window, action: {
                session.selection.choose(.place(farthest.id))
                session.selection.isInspectorShown = true
            }, ready: {
                let last = group.row + count
                return sidebar.isGroupOpen && outline.numberOfRows == sidebar.collapsedRows + count
                    && outline.selectedRow == last && outline.visibleRect.intersects(outline.rect(ofRow: last))
            })
            try requireVisibleWindow(window)

            // One more spawner, nearer than the selected one, as if the game saved while the group is open.
            let dimension = try #require(session.presentation.selectedDimension)
            let file = dimension.regionURL(at: .init(x: 0, z: 0))
            let saved = try TestWorld.regionFile(TestWorld.spawnerChunks(count: count + 1))
            let rows = SidebarRowCount(outline.numberOfRows)
            try await layoutStep("save while the group is open", window: window, action: {
                try Fixtures.write(saved, to: file)
                session.resources.worldChanged([file])
            }, ready: {
                rows.fewest = min(rows.fewest, outline.numberOfRows)
                return outline.numberOfRows == sidebar.collapsedRows + count + 1
                    && outline.selectedRow == group.row + count + 1
            })
            // The group never emptied while its new rows were prepared.
            #expect(rows.fewest == sidebar.collapsedRows + count)
            #expect(session.selection.sidebarSelection == .place(farthest.id))
        }
    }

    /// The rows are already listed, so the sidebar goes straight to the new one. Readiness is checked each time
    /// the window has drawn, so a heading that shows on the way is a jump someone could see.
    @Test func revealingAnotherRowOfAnOpenGroupDoesNotShowItsHeadingOnTheWay() async throws {
        let count = 2_000
        try await withSpawnerSidebar(count: count) { sidebar in
            let (session, window, outline, group) = (sidebar.session, sidebar.window, sidebar.outline, sidebar.group)
            func shows(_ row: Int) -> Bool { outline.visibleRect.intersects(outline.rect(ofRow: row)) }
            try await layoutStep("open the group", window: window, action: {
                group.cell.performClick(group.view)
            }, ready: { sidebar.isGroupOpen && outline.numberOfRows == sidebar.collapsedRows + count })
            try await layoutStep("scroll to the end of the open group", window: window, action: {
                outline.scrollRowToVisible(group.row + count)
            }, ready: { shows(group.row + count) && !shows(group.row) })
            try requireVisibleWindow(window)

            // Far from both the visible rows and the heading.
            let order = try await session.presentation.selectedIndex.placeCatalog.byGroup.nearest(.spawner, to: .zero)
            let chosen = count / 2, headingShown = SidebarHeadingWatch()
            try await layoutStep("reveal another spawner of the open group", window: window, action: {
                session.selection.choose(.place(order[chosen].id))
                session.selection.isInspectorShown = true
            }, ready: {
                headingShown.wasSeen = headingShown.wasSeen || shows(group.row)
                return outline.selectedRow == group.row + 1 + chosen && shows(group.row + 1 + chosen)
            })
            try requireVisibleWindow(window)
            #expect(!headingShown.wasSeen, "The sidebar showed the group's heading before the chosen row")
        }
    }

    /// The native list prepares only the rows near its visible part, so a heading scrolled far away
    /// can't prepare its group's rows until the sidebar goes there.
    @Test func revealingARowWorksWhenItsGroupIsScrolledOutOfView() async throws {
        let count = 300, savedCount = 100
        try await withSpawnerSidebar(count: count) { sidebar in
            let (session, window, outline) = (sidebar.session, sidebar.window, sidebar.outline)
            let farthest = try #require(sidebar.markers.max {
                hypot($0.position.x, $0.position.y) < hypot($1.position.x, $1.position.y)
            })
            // Saved searches are listed above every location group, under a heading of their own.
            let collapsedRows = sidebar.collapsedRows + savedCount + 1, heading = sidebar.group.row + savedCount + 1
            try await layoutStep("push the closed group out of view", window: window, action: {
                for number in 0..<savedCount { session.savedSearches.add("no such thing \(number)") }
            }, ready: {
                outline.numberOfRows == collapsedRows && outline.rowView(atRow: heading, makeIfNecessary: false) == nil
            })
            try await layoutStep("reveal its last spawner", window: window, action: {
                session.selection.choose(.place(farthest.id))
                session.selection.isInspectorShown = true
            }, ready: {
                let last = heading + count
                return outline.numberOfRows == collapsedRows + count && outline.selectedRow == last
                    && outline.visibleRect.intersects(outline.rect(ofRow: last))
            })
            try requireVisibleWindow(window)
            #expect(session.selection.sidebarSelection == .place(farthest.id))
        }
    }

    /// Opens a world of spawners in a real window, with the spawner group closed.
    private func withSpawnerSidebar(count: Int, _ body: (SpawnerSidebar) async throws -> Void) async throws {
        let root = try TestWorld.make(chunks: TestWorld.spawnerChunks(count: count))
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = TestDefaults.make()
        let names = PlayerNames(defaults: defaults)
        names.minecraft.usesGameArtwork = false
        let session = try await WorldSession.open(root, names: names, defaults: defaults, cacheRoot: nil)
        do {
            await session.search.waitForIndex()
            await session.resources.waitForRefresh()
            let markers = session.presentation.selectedIndex.places.filter { $0.group == .spawner }
            try #require(markers.count == count && Set(markers.map(\.id)).count == count)
            try #require(session.presentation.spawnPoint == .zero)
            session.visibility.places.remove(.spawner)
            session.map?.setLightingMode(.daylight)
            session.map?.setCastsShadows(false)

            // Use the same real WorldView/hosting path as SidebarWidthTests. SwiftUI has no
            // API for inspecting its backing outline's rows or driving its native disclosure.
            let controller = NSHostingController(rootView: WorldView(session: session)
                .environment(\.gameNames, session.resources.gameNames))
            let window = NSWindow(contentViewController: controller)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.tabbingMode = .disallowed
            window.setContentSize(CGSize(width: 900, height: 650))
            window.center()
            window.makeKeyAndOrderFront(nil)
            defer { window.close() }
            // The test host isn't necessarily the active app, and a new window's occlusion state
            // settles after layout. Ask once to come forward (activation can be declined; ordering
            // front works even while inactive), then let the observed state decide readiness.
            let unmet = SidebarWindowCondition()
            do {
                try await layoutStep("window setup (requires an unlocked, visible desktop)", window: window, action: {
                    NSApp.activate()
                    window.orderFrontRegardless()
                }, ready: {
                    unmet.problem = nativeViews(of: NSOutlineView.self, in: controller.view).isEmpty
                        ? "the sidebar outline does not exist yet" : sidebarWindowProblem(window)
                    return unmet.problem == nil
                })
            } catch {
                Issue.record("Window setup's last unmet condition: \(unmet.problem ?? "none")")
                throw error
            }
            try requireVisibleWindow(window)
            await session.map?.waitUntilIdle()

            // Materialize SwiftUI's own accessibility tree, as MapContextMenuTests does.
            let activation = await Task.detached {
                var windows: CFTypeRef?
                return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()),
                    kAXWindowsAttribute as CFString, &windows).rawValue
            }.value
            try #require(activation == AXError.success.rawValue, "The test host's accessibility tree is unavailable")
            let outlines = nativeViews(of: NSOutlineView.self, in: controller.view)
            try #require(outlines.count == 1)
            let outline = try #require(outlines.first)
            let group = try disclosure(in: outline, title: PlaceGroup.spawner.name(in: session.resources.gameNames))
            let item = try #require(outline.item(atRow: group.row))
            let collapsedRows = outline.numberOfRows
            try #require(!outline.isItemExpanded(item))
            try requireVisibleWindow(window)

            try await body(SpawnerSidebar(session: session, markers: markers, controller: controller, window: window,
                                          outline: outline, group: group, collapsedRows: collapsedRows))
        } catch {
            session.close()
            await session.waitUntilClosed()
            await names.minecraft.waitUntilIdle()
            throw error
        }
        session.close()
        await session.waitUntilClosed()
        await names.minecraft.waitUntilIdle()
    }

    private func disclosure(in outline: NSOutlineView, title: String) throws
        -> (row: Int, cell: NSButtonCell, view: NSView) {
        try #require(outline.numberOfRows > 0 && outline.numberOfRows <= 128)
        var matches: [(Int, NSButtonCell, NSView)] = []
        for row in 0..<outline.numberOfRows {
            guard let rowView = outline.rowView(atRow: row, makeIfNecessary: false) else { continue }
            var nodes: [AnyObject] = [], pending: [AnyObject] = [rowView], seen: Set<ObjectIdentifier> = []
            while let node = pending.popLast() {
                guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
                try #require(nodes.count < 64, "The collapsed sidebar row's accessibility traversal was incomplete")
                nodes.append(node)
                pending += (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
            }
            guard nodes.contains(where: { ($0.accessibilityLabel?() ?? "").contains(title) }) else { continue }
            let disclosures = nodes.filter { $0.accessibilityRole?() == NSAccessibility.Role.disclosureTriangle }
            try #require(disclosures.count == 1)
            let cell = try #require(disclosures.first as? NSButtonCell)
            let view = try #require(cell.controlView)
            try #require(view.window === outline.window && outline.row(for: view) == row)
            try #require(cell.isEnabled && cell.action != nil)
            matches.append((row, cell, view))
        }
        try #require(matches.count == 1, "Expected one visible Monster Spawners disclosure control")
        return try #require(matches.first)
    }

    private func requireVisibleWindow(_ window: NSWindow) throws {
        let problem = sidebarWindowProblem(window)
        try #require(problem == nil,
                     "Sidebar test window is not usable on screen (\(problem ?? "")); check the unlocked desktop, awake display and open lid")
    }

    /// Large-sidebar steps share the native layout wait. The ceiling catches the minutes-long
    /// regression; the separate native run owns the one-second target.
    private func layoutStep(_ name: String, window: NSWindow, action: () throws -> Void,
                            ready: @escaping @MainActor () -> Bool,
                            sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await nativeLayoutStep("Large sidebar regression: \(name)", window: window, limit: .seconds(10),
                                   action: action, ready: ready, sourceLocation: sourceLocation)
    }
}

/// The first reason the test window isn't usable on screen, or nil. Setup waits on this and
/// every later step asserts it, so both apply the same conditions.
@MainActor private func sidebarWindowProblem(_ window: NSWindow) -> String? {
    guard window.windowNumber > 0 else { return "the window has no window number" }
    guard window.isVisible else { return "the window is not visible" }
    guard !window.isMiniaturized else { return "the window is minimized" }
    guard window.isOnActiveSpace else { return "the window is not on the active Space" }
    guard window.occlusionState.contains(.visible) else { return "the window is occluded" }
    let listed = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber)) as? [[String: Any]]
    guard listed?.contains(where: { ($0[kCGWindowIsOnscreen as String] as? Bool) == true }) == true else {
        return "the window server does not list the window on screen"
    }
    return nil
}

/// The last unmet window-setup condition, kept so a setup timeout says which one it was.
@MainActor private final class SidebarWindowCondition {
    var problem: String? = "not yet checked"
}

/// Whether the group's heading was on screen at any time while a step waited.
@MainActor private final class SidebarHeadingWatch {
    var wasSeen = false
}

/// The fewest rows the sidebar listed while a step waited.
@MainActor private final class SidebarRowCount {
    var fewest: Int
    init(_ rows: Int) { fewest = rows }
}
