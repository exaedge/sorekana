import AppKit
import UniformTypeIdentifiers

final class CandidateReportWindow: NSWindowController {
    private let picker = NSPopUpButton()
    private let expected = NSTextField()
    private let context = NSTextField()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: InterfaceLanguage.current.text("reports.save_draft"), target: nil, action: nil)
    private let deleteButton = NSButton(title: InterfaceLanguage.current.text("common.delete"), target: nil, action: nil)
    private let exportButton = NSButton(title: InterfaceLanguage.current.text("reports.export_completed"), target: nil, action: nil)
    private var reports: [CandidateReport] = []

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 228),
                              styleMask: [.titled], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = InterfaceLanguage.current.text("reports.title")
        window.isReleasedWhenClosed = false
        picker.target = self
        picker.action = #selector(selectReport(_:))
        saveButton.target = self
        saveButton.action = #selector(save(_:))
        deleteButton.target = self
        deleteButton.action = #selector(deleteReport(_:))
        exportButton.target = self
        exportButton.action = #selector(exportReports(_:))
        let closeButton = NSButton(title: InterfaceLanguage.current.text("common.close"), target: self, action: #selector(closeSheet(_:)))
        closeButton.keyEquivalent = "\u{1B}"
        let expectedTitle = InterfaceLanguage.current.text("reports.expected")
        expected.placeholderString = expectedTitle
        context.placeholderString = InterfaceLanguage.current.text("reports.context_placeholder")
        let fields: [(String, NSView)] = [(InterfaceLanguage.current.text("common.reading"), picker), (expectedTitle, expected),
                                          (InterfaceLanguage.current.text("reports.context"), context)]
        let form = NSGridView(views: fields.map { label, field in
            field.setAccessibilityLabel(label)
            return [NSTextField(labelWithString: label), field]
        })
        form.column(at: 0).xPlacement = .trailing
        form.column(at: 1).xPlacement = .fill
        form.rowSpacing = 10
        let actions = NSStackView(views: [saveButton, deleteButton, exportButton, closeButton])
        let layout = NSStackView(views: [form, status, actions])
        layout.orientation = .vertical
        layout.alignment = .leading
        layout.spacing = 14
        guard let content = window.contentView else { return }
        layout.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(layout)
        NSLayoutConstraint.activate([
            layout.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            layout.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            layout.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            layout.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16),
            form.widthAnchor.constraint(equalTo: layout.widthAnchor),
            status.widthAnchor.constraint(equalTo: layout.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func present(in parent: NSWindow) {
        guard let window, parent.attachedSheet == nil else { return }
        reload()
        parent.beginSheet(window)
    }

    private var selection: CandidateReport? {
        let index = picker.indexOfSelectedItem
        return reports.indices.contains(index) ? reports[index] : nil
    }

    private func reload(keeping id: UUID? = nil) {
        do {
            reports = try CandidateReports.all()
            status.stringValue = reports.isEmpty ? InterfaceLanguage.current.text("reports.empty") : InterfaceLanguage.current.text("reports.review_to_export")
        } catch {
            reports = []
            status.stringValue = InterfaceLanguage.current.text("reports.load_failed")
        }
        picker.removeAllItems()
        for (index, report) in reports.enumerated() {
            let label = report.expected.isEmpty ? report.reading : "\(report.reading) → \(report.expected)"
            picker.addItem(withTitle: "\(index + 1). \(label)")
        }
        if let id, let index = reports.firstIndex(where: { $0.id == id }) { picker.selectItem(at: index) }
        selectReport(nil)
        exportButton.isEnabled = reports.contains { !$0.expected.isEmpty }
    }

    @objc private func selectReport(_ sender: Any?) {
        let report = selection
        expected.stringValue = report?.expected ?? ""
        context.stringValue = report?.leftContext ?? ""
        expected.isEnabled = report != nil
        context.isEnabled = report != nil
        saveButton.isEnabled = report != nil
        deleteButton.isEnabled = report != nil
    }

    @objc private func save(_ sender: Any?) {
        guard var report = selection else { return }
        report.expected = expected.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        report.leftContext = context.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(report.expected.count), report.leftContext.count <= 128 else {
            status.stringValue = InterfaceLanguage.current.text("reports.length_limits")
            return
        }
        do {
            try CandidateReports.save(report)
            reload(keeping: report.id)
            status.stringValue = InterfaceLanguage.current.text("reports.saved")
        } catch {
            status.stringValue = InterfaceLanguage.current.text("reports.save_failed")
        }
    }

    @objc private func deleteReport(_ sender: Any?) {
        guard let report = selection else { return }
        do {
            try CandidateReports.delete(report)
            reload()
        } catch {
            status.stringValue = InterfaceLanguage.current.text("reports.delete_failed")
        }
    }

    @objc private func exportReports(_ sender: Any?) {
        guard let window else { return }
        let reviewed = reports.filter { !$0.expected.isEmpty }
        guard !reviewed.isEmpty else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Sorekana-conversion-reports.jsonl"
        if let jsonLines = UTType(filenameExtension: "jsonl") { panel.allowedContentTypes = [jsonLines] }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try CandidateReports.export(reviewed, to: url)
                self?.status.stringValue = String.localizedStringWithFormat(InterfaceLanguage.current.text("reports.exported_count"), reviewed.count)
            } catch {
                self?.status.stringValue = InterfaceLanguage.current.text("reports.export_failed")
            }
        }
    }

    @objc private func closeSheet(_ sender: Any?) {
        if let window { window.sheetParent?.endSheet(window) }
    }
}
