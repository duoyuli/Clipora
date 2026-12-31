import AppKit
import CliporaCore

final class EmptyStateView: NSView {
    enum Action {
        case clearSearch
        case openPreferences
        case backToHistory
        case none
    }

    private let iconView = NSImageView()
    private let titleLabel: NSTextField
    private let subLabel: NSTextField
    private let actionButton: PillButton
    private let stack = NSStackView()
    private var action: Action = .none
    var onAction: ((Action) -> Void)?

    override init(frame frameRect: NSRect) {
        titleLabel = makeLabel("", font: Fonts.system(19, .semibold), color: Palette.textPrimary, lines: 1, alignment: .center)
        subLabel = makeLabel("", font: Fonts.system(12.5), color: Palette.textSecondary, lines: 0, alignment: .center)
        actionButton = PillButton(title: L("清除搜索", "Clear search"), style: .secondary, target: nil, action: nil)
        super.init(frame: frameRect)
        iconView.image = symbolImage("tray", pointSize: 44, weight: .regular)
        iconView.contentTintColor = Palette.textTertiary
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(iconView)
        stack.setCustomSpacing(8, after: iconView)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(subLabel)
        stack.setCustomSpacing(12, after: subLabel)
        stack.addArrangedSubview(actionButton)
        addSubview(stack)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 50),
            iconView.heightAnchor.constraint(equalToConstant: 50),
            subLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8)
        ])
        actionButton.target = self
        actionButton.action = #selector(buttonTapped(_:))
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, message: String, buttonTitle: String?, action: Action) {
        titleLabel.stringValue = title
        subLabel.stringValue = message
        self.action = action
        if let buttonTitle {
            actionButton.title = buttonTitle
            actionButton.isHidden = false
        } else {
            actionButton.isHidden = true
        }
    }

    @objc private func buttonTapped(_ sender: Any?) {
        onAction?(action)
    }
}
