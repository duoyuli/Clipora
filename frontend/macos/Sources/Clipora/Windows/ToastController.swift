//
//  ToastController.swift
//  Clipora
//
//  Floating, non-activating toast panel shown at the top-center of the current screen.
//  It stays visible after the shelf closes (paste/copy/delete notices, undo action,
//  "打开系统设置" entry) and its buttons accept the first click without activating the app.
//

import AppKit
import CliporaCore

final class ToastPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Flipped content view with a rounded background and optional buttons.
private final class ToastContentView: NSView {
    override var isFlipped: Bool { true }
    var message = NSAttributedString() { didSet { needsDisplay = true } }
    var textSize = NSSize.zero
    var buttons: [PillButton] = [] { didSet { buttons.forEach { addSubview($0) } } }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 16, yRadius: 16)
        Palette.cardBoxBackground.withAlphaComponent(0.98).setFill()
        path.fill()
        Palette.cardBoxBorder.setStroke()
        path.lineWidth = 1
        path.stroke()
        let size = textSize == .zero ? message.size() : textSize
        message.draw(in: NSRect(x: 16, y: (bounds.height - size.height) / 2 + 0.5, width: ceil(size.width), height: ceil(size.height) + 1))
    }

    override func layout() {
        super.layout()
        let size = textSize == .zero ? message.size() : textSize
        var x = 16 + ceil(size.width) + (buttons.isEmpty ? 0 : 10)
        for button in buttons {
            let bSize = button.intrinsicContentSize
            button.frame = NSRect(x: x, y: (bounds.height - bSize.height) / 2, width: bSize.width, height: bSize.height)
            x += bSize.width + 6
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // `point` is expressed in the superview's coordinate system.
        let local = convert(point, from: superview)
        for button in buttons {
            let converted = button.convert(local, from: self)
            if button.bounds.contains(converted) { return button }
        }
        return nil
    }
}

final class ToastController {
    weak var app: CliporaAppController?

    private var panel: ToastPanel?
    private var hideTimer: Timer?
    private var token = 0
    private(set) var lastMessage: String?
    private(set) var lastDetail: String?
    private(set) var lastActionLabel: String?
    private(set) var lastSettingsLabel: String?

    var isVisible: Bool { panel?.isVisible ?? false }
    var panelWindow: NSWindow? { panel }

    /// Show a toast. Keep `duration` generous (7s for undo). Buttons: optional primary action
    /// (e.g. 「撤销」) plus an optional system-settings entry (「打开系统设置」).
    func show(_ text: String,
              detail: String? = nil,
              duration: TimeInterval = 2.6,
              actionLabel: String? = nil,
              settingsLabel: String? = nil,
              onAction: (() -> Void)? = nil,
              onSettings: (() -> Void)? = nil) {
        hideTimer?.invalidate()
        token += 1
        let myToken = token
        lastMessage = text
        lastDetail = detail
        lastActionLabel = actionLabel
        lastSettingsLabel = settingsLabel

        let full = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byWordWrapping
        full.append(NSAttributedString(string: text, attributes: [
            .font: Fonts.system(13, .medium),
            .foregroundColor: Palette.textPrimary,
            .paragraphStyle: paragraph
        ]))
        if let detail, !detail.isEmpty {
            full.append(NSAttributedString(string: "\n" + detail, attributes: [
                .font: Fonts.system(11.5, .regular),
                .foregroundColor: Palette.textSecondary,
                .paragraphStyle: paragraph
            ]))
        }
        let textArea = full.boundingRect(with: NSSize(width: 520, height: 400), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let textSize = NSSize(width: ceil(textArea.width), height: ceil(textArea.height))

        var buttons: [PillButton] = []
        if let actionLabel {
            let button = PillButton(title: actionLabel, style: .toast, target: self, action: #selector(actionTapped(_:)))
            button.sizeToFit()
            button.tag = 1
            buttons.append(button)
        }
        if let settingsLabel {
            let button = PillButton(title: settingsLabel, style: .toast, target: self, action: #selector(settingsTapped(_:)))
            button.sizeToFit()
            button.tag = 2
            buttons.append(button)
        }

        var totalWidth = 16 + textSize.width + (buttons.isEmpty ? 0 : 10)
        for button in buttons {
            let size = button.intrinsicContentSize
            totalWidth += size.width + 6
        }
        totalWidth += 16 - (buttons.isEmpty ? 0 : 6)
        let width = max(120, min(totalWidth, 640))
        let height = max(42, textSize.height + 18)

        let screen = app.map { ScreenFinder.currentScreen(services: $0.services) } ?? nil
        let frame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = frame.midX - width / 2
        let y = frame.maxY - height - 14

        let panel = self.panel ?? ToastPanel(contentRect: NSRect(x: x, y: y, width: width, height: height),
                                             styleMask: [.borderless, .nonactivatingPanel],
                                             backing: .buffered,
                                             defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 30)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = .overlay
        panel.ignoresMouseEvents = false
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)

        let content = ToastContentView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        content.autoresizingMask = [.width, .height]
        content.message = full
        content.textSize = textSize
        content.buttons = buttons
        panel.contentView = content
        panel.orderFrontRegardless()
        content.layout()
        content.needsDisplay = true
        self.panel = panel

        self.actionHandler = onAction
        self.settingsHandler = onSettings

        let timer = Timer(timeInterval: duration, repeats: false) { [weak self] _ in
            guard let self, self.token == myToken else { return }
            self.hide()
        }
        RunLoop.main.add(timer, forMode: .common)
        hideTimer = timer
    }

    private var actionHandler: (() -> Void)?
    private var settingsHandler: (() -> Void)?

    @objc private func actionTapped(_ sender: Any?) {
        let handler = actionHandler
        hide()
        handler?()
    }

    @objc private func settingsTapped(_ sender: Any?) {
        let handler = settingsHandler
        hide()
        handler?()
    }

    func hide() {
        hideTimer?.invalidate()
        hideTimer = nil
        panel?.orderOut(nil)
    }

    /// Hide only if the currently visible toast belongs to `token` (used by undo timers).
    func hideIfToken(_ expected: Int) {
        if token == expected { hide() }
    }

    var currentToken: Int { token }
}
