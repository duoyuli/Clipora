import AppKit

extension NSWindow.CollectionBehavior {
    /// Shown over every Space, full-screen ones included. Never add `.stationary`: when any
    /// full-screen Space closes, macOS drops such a window from all Spaces but the current
    /// one, and from then on it orders in without ever becoming visible elsewhere.
    static let overlay: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
}

/// macOS beeps for every key press nothing handles; Clipora never makes a sound.
class SilentPanel: NSPanel {
    override func noResponder(for eventSelector: Selector) {}
}
