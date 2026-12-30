import AppKit
import CliporaCore

/// One invocation owns one running instance, including through Quick Look and menus.
final class PasteTarget {
    let info: ExternalAppInfo
    private let process: NSRunningApplication
    private var observer: NSObjectProtocol?
    private var interrupted = false

    init?(_ info: ExternalAppInfo?) {
        guard let info, let process = NSRunningApplication(processIdentifier: info.pid),
              process.bundleIdentifier == info.bundleID, !process.isTerminated else { return nil }
        self.info = info
        self.process = process
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self, let active = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if active != .current && active != self.process { self.interrupted = true }
        }
    }

    deinit {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    var valid: Bool {
        guard !interrupted, !process.isTerminated else { return false }
        let active = NSWorkspace.shared.frontmostApplication
        return active == nil || active == .current || active == process
    }

    var focused: Bool {
        valid && process.isActive && NSWorkspace.shared.frontmostApplication == process
    }

    func restore(using automation: PasteAutomationService) -> Bool {
        valid && (focused || automation.activate(info))
    }
}
