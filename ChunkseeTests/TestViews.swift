import AppKit
import Synchronization
import Testing

/// Native views of the requested type, including the root when it matches.
func nativeViews<View: NSView>(of type: View.Type, in root: NSView) -> [View] {
    let own = (root as? View).map { [$0] } ?? []
    return own + root.subviews.flatMap { nativeViews(of: type, in: $0) }
}

/// Runs `action`, then waits until real native layout makes `ready` true, failing after `limit`.
/// Readiness is checked each time the main run loop is about to wait, after forcing layout, so
/// a changed model alone can't pass. The deadline is watched off the main actor, so it still
/// fails while AppKit keeps the main actor busy. No sleeps or fixed yields.
@MainActor func nativeLayoutStep(_ name: String, window: NSWindow, limit: Duration, action: () throws -> Void,
                                 ready: @escaping @MainActor () -> Bool,
                                 sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let content = try #require(window.contentView, sourceLocation: sourceLocation)
    let completion = LayoutStepCompletion()
    let (results, result) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let (armed, arm) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let observer = try #require(CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault,
        CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { _, _ in
            // Installed only on the main run loop.
            MainActor.assumeIsolated {
                guard !completion.isFinished else { return }
                content.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                if ready(), completion.finish() { result.yield(true); result.finish() }
            }
        }, sourceLocation: sourceLocation)
    let start = ContinuousClock.now
    let deadline = start.advanced(by: limit)
    // A structured child keeps Swift Testing's task-local issue attribution. @concurrent
    // keeps its deadline independent of a blocked main actor; scope exit cancels and joins it.
    async let _: Void = watchLayoutDeadline(name, deadline: deadline, limit: limit, completion: completion,
                                            arm: arm, result: result, sourceLocation: sourceLocation)
    for await _ in armed { break }
    try Task.checkCancellation()
    try #require(!completion.isFinished && ContinuousClock.now < deadline,
                 "The \(name) deadline expired before its action could start", sourceLocation: sourceLocation)
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    defer {
        _ = completion.finish()
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        CFRunLoopObserverInvalidate(observer)
        result.finish()
    }
    try action()
    for await completed in results {
        try #require(completed, "Native layout step \(name) exceeded its deadline", sourceLocation: sourceLocation)
        // Also catch a late completion if the deadline task itself was delayed by the host.
        try #require(ContinuousClock.now <= deadline, "Native layout step \(name) exceeded \(limit)",
                     sourceLocation: sourceLocation)
        print("\(name), elapsed=\(start.duration(to: .now))")
        return
    }
    throw CancellationError()
}

@concurrent private nonisolated func watchLayoutDeadline(
    _ name: String, deadline: ContinuousClock.Instant, limit: Duration, completion: LayoutStepCompletion,
    arm: AsyncStream<Void>.Continuation, result: AsyncStream<Bool>.Continuation, sourceLocation: SourceLocation
) async {
    arm.yield(())
    arm.finish()
    do { try await ContinuousClock().sleep(until: deadline) }
    catch { return }
    guard completion.finish() else { return }
    // Record here, without hopping back to the main actor. AppKit's synchronous layout
    // cannot be safely interrupted; the test runner still owns the whole-process timeout.
    Issue.record("\(name) did not finish within \(limit)", sourceLocation: sourceLocation)
    result.yield(false)
    result.finish()
}

private nonisolated final class LayoutStepCompletion: Sendable {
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
