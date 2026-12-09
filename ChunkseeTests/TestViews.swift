import AppKit

/// Native views of the requested type, including the root when it matches.
func nativeViews<View: NSView>(of type: View.Type, in root: NSView) -> [View] {
    let own = (root as? View).map { [$0] } ?? []
    return own + root.subviews.flatMap { nativeViews(of: type, in: $0) }
}
