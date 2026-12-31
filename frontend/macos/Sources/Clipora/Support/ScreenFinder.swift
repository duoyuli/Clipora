import AppKit
import CliporaCore

enum ScreenFinder {
    /// Resolve the NSScreen matching a ScreenInfo frame (global Cocoa coordinates).
    static func nsScreen(for info: ScreenInfo?) -> NSScreen? {
        let screens = NSScreen.screens
        if let info {
            if let exact = screens.first(where: { $0.frame.equalTo(info.frame) }) { return exact }
            if let byID = screens.first(where: { screen in
                let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
                return number.map { String($0.intValue) } == info.id
            }) { return byID }
        }
        return NSScreen.main ?? screens.first
    }

    static func currentScreen(services: SystemServices) -> NSScreen? {
        let info = services.screens.screenUnderMouse()
        if let screen = nsScreen(for: info) { return screen }
        let all = services.screens.screens()
        if let main = all.first(where: \.isMain), let screen = nsScreen(for: main) { return screen }
        return nsScreen(for: all.first)
    }
}
