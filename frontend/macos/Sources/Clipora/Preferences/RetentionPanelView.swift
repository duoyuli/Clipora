import AppKit
import CliporaCore

struct RetentionPanelModel {
    let retentionDays: Int
    let diskQuotaMB: Int
    let usageBytes: Int64
    let totalCount: Int
    let pinnedCount: Int
}

/// History limits and usage. Uncommon values are entered through 自定义.
final class RetentionPanelView: NSStackView {
    static let dayPresets = [7, 30, 90, 365]
    static let quotaPresets = [1024, 2048, 5120, 10240]

    let daysPicker: SegmentedPicker
    let daysCustomRow: SettingsRow
    let daysCustomField = NSTextField(frame: .zero)
    let quotaPicker: SegmentedPicker
    let quotaCustomRow: SettingsRow
    let quotaCustomField = NSTextField(frame: .zero)
    private let usage: UsageSummary
    let clearButton = PillButton(title: L("清除历史…", "Clear History…"), style: .danger)

    var onDaysPresetSelected: ((Int?) -> Void)?
    var onDaysCustomApply: ((String) -> Void)?
    var onQuotaPresetSelected: ((Int?) -> Void)?
    var onQuotaCustomApply: ((String) -> Void)?
    var onLayoutChanged: (() -> Void)?

    init() {
        let custom = L("自定义", "Custom")
        let daysTitle = L("保留时间", "Keep history")
        let quotaTitle = L("存储上限", "Storage limit")
        daysPicker = SegmentedPicker(titles: Self.dayPresets.map { $0 == 365 ? L("1 年", "1 year") : L("\($0) 天", "\($0) days") } + [custom],
                                     label: daysTitle, target: nil, action: nil)
        quotaPicker = SegmentedPicker(titles: Self.quotaPresets.map(Preferences.formatQuota) + [custom],
                                      label: quotaTitle, target: nil, action: nil)
        let daysApply = PillButton(title: L("应用", "Apply"))
        let quotaApply = PillButton(title: L("应用", "Apply"))
        daysCustomRow = SettingsRow(title: L("自定义天数", "Custom days"),
                                    control: Self.customInput(daysCustomField, placeholder: "1–3650", unit: L("天", "days"), button: daysApply))
        quotaCustomRow = SettingsRow(title: L("自定义上限", "Custom limit"),
                                     control: Self.customInput(quotaCustomField, placeholder: "1–102400", unit: "MB", button: quotaApply))
        usage = UsageSummary(title: L("已用空间", "Storage used"), control: clearButton)
        super.init(frame: .zero)

        orientation = .vertical
        alignment = .leading
        spacing = 14
        detachesHiddenViews = true
        translatesAutoresizingMaskIntoConstraints = false

        SegmentedPicker.alignColumns([daysPicker, quotaPicker])
        let limits = SettingsCard([
            SettingsRow(title: daysTitle, control: daysPicker), daysCustomRow,
            SettingsRow(title: quotaTitle, control: quotaPicker), quotaCustomRow
        ])
        let footnote = SettingsPage.footnote(L("超出后从最旧的内容开始清理，钉起的内容始终保留。", "The oldest items are removed first. Pinned items are always kept."))
        for view in [SettingsCard([usage]), limits, footnote] {
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        setCustomSpacing(8, after: limits)

        for (control, selector) in [(daysPicker, #selector(daysChanged)), (quotaPicker, #selector(quotaChanged)),
                                    (daysCustomField, #selector(daysApplyTapped)), (daysApply, #selector(daysApplyTapped)),
                                    (quotaCustomField, #selector(quotaApplyTapped)), (quotaApply, #selector(quotaApplyTapped))] as [(NSControl, Selector)] {
            control.target = self
            control.action = selector
        }
        daysCustomRow.isHidden = true
        quotaCustomRow.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func customInput(_ field: NSTextField, placeholder: String, unit: String, button: PillButton) -> NSView {
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.font = Fonts.system(12.5)
        field.alignment = .right
        field.placeholderString = placeholder
        // Return applies; merely leaving the field must not change (or delete) anything.
        field.cell?.sendsActionOnEndEditing = false
        field.widthAnchor.constraint(equalToConstant: 84).isActive = true
        let row = NSStackView(views: [field, makeLabel(unit, font: Fonts.system(12.5), color: Palette.textSecondary), button])
        row.spacing = 8
        return row
    }

    func configure(_ model: RetentionPanelModel) {
        sync(daysPicker, daysCustomRow, daysCustomField, value: model.retentionDays, presets: Self.dayPresets)
        sync(quotaPicker, quotaCustomRow, quotaCustomField, value: model.diskQuotaMB, presets: Self.quotaPresets)
        daysCustomRow.setNote("")
        quotaCustomRow.setNote("")

        let quotaBytes = Int64(model.diskQuotaMB) * Preferences.bytesPerMB
        let over = model.usageBytes > quotaBytes
        usage.configure(
            used: Preferences.formatBytes(model.usageBytes),
            limit: Preferences.formatQuota(model.diskQuotaMB),
            fraction: quotaBytes > 0 ? Double(model.usageBytes) / Double(quotaBytes) : 0,
            detail: over
                ? L("已超出上限，请调高上限或手动删除内容", "Over limit. Raise it or delete some items.")
                : L("共 \(model.totalCount) 条，钉起 \(model.pinnedCount) 条", "\(model.totalCount) items, \(model.pinnedCount) pinned"),
            over: over)
    }

    private func sync(_ picker: SegmentedPicker, _ row: SettingsRow, _ field: NSTextField, value: Int, presets: [Int]) {
        let index = presets.firstIndex(of: value)
        // A periodic refresh must not close a custom field the user is typing in.
        if index != nil, field.currentEditor() != nil { return }
        picker.selectItem(at: index ?? presets.count)
        row.isHidden = index != nil
        if index == nil, field.currentEditor() == nil { field.stringValue = "\(value)" }
    }

    /// Ends custom editing so the next `configure` shows the saved values again.
    func endEditing() {
        for field in [daysCustomField, quotaCustomField] where field.currentEditor() != nil {
            field.abortEditing()
            window?.makeFirstResponder(nil)
        }
    }

    private func beginCustom(_ row: SettingsRow, _ field: NSTextField) {
        row.setNote("")
        row.isHidden = false
        onLayoutChanged?()
        window?.makeFirstResponder(field)
    }

    func setDaysError(_ message: String) { showError(message, in: daysCustomRow) }
    func setQuotaError(_ message: String) { showError(message, in: quotaCustomRow) }

    private func showError(_ message: String, in row: SettingsRow) {
        row.setNote(message, color: Palette.dangerRed)
        if !message.isEmpty { row.isHidden = false }
        onLayoutChanged?()
    }

    @objc private func daysChanged() {
        let index = daysPicker.indexOfSelectedItem
        if index == Self.dayPresets.count { return beginCustom(daysCustomRow, daysCustomField) }
        endEditing()
        onDaysPresetSelected?(Self.dayPresets[index])
    }

    @objc private func quotaChanged() {
        let index = quotaPicker.indexOfSelectedItem
        if index == Self.quotaPresets.count { return beginCustom(quotaCustomRow, quotaCustomField) }
        endEditing()
        onQuotaPresetSelected?(Self.quotaPresets[index])
    }

    @objc private func daysApplyTapped() {
        let text = daysCustomField.stringValue
        onDaysCustomApply?(text)
    }

    @objc private func quotaApplyTapped() {
        let text = quotaCustomField.stringValue
        onQuotaCustomApply?(text)
    }
}
