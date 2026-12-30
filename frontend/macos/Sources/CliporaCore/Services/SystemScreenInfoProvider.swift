//
//  SystemScreenInfoProvider.swift
//  CliporaCore
//
//  NSScreen information for the shelf placement (E-13). Global Cocoa coordinates.
//

import Foundation
import AppKit

public final class SystemScreenInfoProvider: ScreenInfoProviding {
    public init() {}

    public func screens() -> [ScreenInfo] {
        let nsScreens = NSScreen.screens
        let mainScreen = NSScreen.main ?? nsScreens.first
        return nsScreens.enumerated().map { index, screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let id = number.map { String($0.intValue) } ?? "\(index)"
            return ScreenInfo(
                id: id,
                frame: screen.frame,
                visibleFrame: screen.visibleFrame,
                backingScaleFactor: screen.backingScaleFactor,
                isMain: screen == mainScreen
            )
        }
    }

    public func screenUnderMouse() -> ScreenInfo? {
        let all = screens()
        guard !all.isEmpty else { return nil }
        let mouse = NSEvent.mouseLocation
        if let hit = all.first(where: { $0.frame.contains(mouse) }) {
            return hit
        }
        return all.first(where: \.isMain) ?? all.first
    }
}
