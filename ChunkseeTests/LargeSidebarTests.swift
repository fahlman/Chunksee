import AppKit
import ApplicationServices
import ChunkseeKit
import SwiftUI
import Synchronization
import Testing
@testable import ChunkseeTestHost

// Share the serialized native-window suite so its zoom/inspector cases cannot cover this window.
extension DocumentWindowTests {
    @Test func elevenThousandSpawnersExpandAndSelectWithoutFreezing() async throws {
        let count = 11_000
        // Match the native probe: 42 full chunks and 248 entries in the last.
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
            let nearest = try #require(markers.first {
                $0.blockPosition == BlockPosition(blockX: 0, blockY: 12, blockZ: 0)
            })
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

            try await layoutStep("expand 11,000 spawners", window: window, action: {
                group.cell.performClick(group.view)
            }, ready: {
                outline.item(atRow: group.row).map { outline.isItemExpanded($0) } == true
                    && outline.numberOfRows == collapsedRows + count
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
                    && outline.item(atRow: group.row).map { outline.isItemExpanded($0) } == true
                    && outline.numberOfRows == collapsedRows + count
                    && nativeViews(of: NSSplitView.self, in: controller.view)
                        .flatMap { ($0.delegate as? NSSplitViewController)?.splitViewItems ?? [] }
                        .contains { $0.behavior == .inspector && !$0.isCollapsed
                            && !$0.viewController.view.isHiddenOrHasHiddenAncestor }
            })
            try requireVisibleWindow(window)
            #expect(outline.visibleRect.intersects(outline.rect(ofRow: firstRow)))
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

    private func layoutStep(_ name: String, window: NSWindow, action: () throws -> Void,
                            ready: @escaping @MainActor () -> Bool,
                            sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let content = try #require(window.contentView)
        let completion = SidebarStepCompletion()
        let (results, result) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (armed, arm) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observer = try #require(CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault,
            CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { _, _ in
                // This observer is installed only on the main run loop. Force the real native
                // layout before testing readiness; a changed model or row count alone is insufficient.
                MainActor.assumeIsolated {
                    guard !completion.isFinished else { return }
                    content.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    if ready(), completion.finish() { result.yield(true); result.finish() }
                }
            })
        let start = ContinuousClock.now
        // This catches the minutes-long regression; the separate native run owns the one-second target.
        let limit = Duration.seconds(10)
        let deadline = start.advanced(by: limit)
        // A structured child keeps Swift Testing's task-local issue attribution. @concurrent
        // keeps its deadline independent of a blocked main actor; scope exit cancels and joins it.
        async let _: Void = Self.watchDeadline(name, deadline: deadline, limit: limit, completion: completion,
                                               arm: arm, result: result, sourceLocation: sourceLocation)
        for await _ in armed { break }
        try Task.checkCancellation()
        try #require(!completion.isFinished && ContinuousClock.now < deadline,
                     "The sidebar deadline expired before its action could start", sourceLocation: sourceLocation)
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer {
            _ = completion.finish()
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            CFRunLoopObserverInvalidate(observer)
            result.finish()
        }
        try action()
        for await completed in results {
            try #require(completed, "Native sidebar step exceeded its regression deadline", sourceLocation: sourceLocation)
            // Also catch a late completion if the deadline task itself was delayed by the host.
            try #require(ContinuousClock.now <= deadline, "Native sidebar step exceeded \(limit)", sourceLocation: sourceLocation)
            print("Large sidebar regression: \(name), elapsed=\(start.duration(to: .now))")
            return
        }
        throw CancellationError()
    }

    @concurrent nonisolated private static func watchDeadline(
        _ name: String, deadline: ContinuousClock.Instant, limit: Duration, completion: SidebarStepCompletion,
        arm: AsyncStream<Void>.Continuation, result: AsyncStream<Bool>.Continuation,
        sourceLocation: SourceLocation
    ) async {
        arm.yield(())
        arm.finish()
        do { try await ContinuousClock().sleep(until: deadline) }
        catch { return }
        guard completion.finish() else { return }
        // Record here, without hopping back to the main actor. AppKit's synchronous layout
        // cannot be safely interrupted; the test runner still owns the whole-process timeout.
        Issue.record("Large sidebar regression: \(name) did not finish within \(limit)", sourceLocation: sourceLocation)
        result.yield(false)
        result.finish()
    }
}

private nonisolated final class SidebarStepCompletion: Sendable {
    private let finished = Mutex(false)
    var isFinished: Bool { finished.withLock { $0 } }
    func finish() -> Bool {
        finished.withLock {
            guard !$0 else { return false }
            $0 = true
            return true
        }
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
