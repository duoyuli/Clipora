//
//  ScreenInfoTests.swift
//  ServicesTests
//

import Foundation
import AppKit
import Testing
@testable import CliporaCore

@Suite("Screen info provider")
struct ScreenInfoTests {

    @Test("screens() is non-empty, has exactly one main screen and sane geometry")
    func screensNonEmpty() {
        let provider = SystemScreenInfoProvider()
        let screens = provider.screens()
        #expect(!screens.isEmpty)
        let mainScreens = screens.filter(\.isMain)
        #expect(mainScreens.count == 1)
        #expect(Set(screens.map(\.id)).count == screens.count)
        for screen in screens {
            #expect(!screen.id.isEmpty)
            #expect(Int(screen.id) != nil)
            #expect(screen.frame.width > 0)
            #expect(screen.frame.height > 0)
            #expect(screen.backingScaleFactor > 0)
            // Visible frame (menu bar / Dock excluded) stays within the screen frame.
            #expect(screen.frame.insetBy(dx: -1, dy: -1).contains(screen.visibleFrame))
        }
        let main = mainScreens[0]
        #expect(main.frame.width > 0)
        #expect(screens.first?.isMain == true || screens.contains(where: \.isMain))
    }

    @Test("screenUnderMouse returns a valid screen containing the mouse or the main fallback")
    func screenUnderMouse() {
        let provider = SystemScreenInfoProvider()
        let screens = provider.screens()
        let under = provider.screenUnderMouse()
        #expect(under != nil)
        guard let under else { return }
        #expect(screens.contains(under))
        let mouse = NSEvent.mouseLocation
        if screens.contains(where: { $0.frame.contains(mouse) }) {
            #expect(under.frame.contains(mouse))
        } else {
            #expect(under.isMain)
        }
    }
}
