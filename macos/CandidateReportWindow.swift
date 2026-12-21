import AppKit
import UniformTypeIdentifiers

final class CandidateReportWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let reading = NSTextField(wrappingLabelWithString: "")
    private let expected = NSTextField()
    private let context = NSTextField()
    private let summary = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: InterfaceLanguage.current.text("reports.save_draft"), target: nil, action: nil)
    private let deleteButton = NSButton(title: InterfaceLanguage.current.text("reports.delete_selected"), target: nil, action: nil)
    private let exportButton = NSButton(title: InterfaceLanguage.current.text("reports.export_completed"), target: nil, action: nil)
    private let deleteExportedButton = NSButton(title: InterfaceLanguage.current.text("reports.delete_exported"), target: nil, action: nil)
    private var reports: [CandidateReport] = []

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 390),
                              styleMask: [.titled], backing: .buffered, defer: false)
        super.init(window: window)
        let language = InterfaceLanguage.current
        window.title = language.text("reports.title")
        window.isReleasedWhenClosed = false

        for (id, title, width) in [("report", language.text("reports.report"), 214.0),
                                   ("state", language.text("reports.state"), 98.0)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.setAccessibilityLabel(window.title)
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder

        reading.maximumNumberOfLines = 2
        reading.isSelectable = true
        expected.placeholderString = language.text("reports.expected")
        context.placeholderString = language.text("reports.context_placeholder")
        let fields: [(String, NSView)] = [(language.text("common.reading"), reading),
                                          (language.text("reports.expected"), expected),
                                          (language.text("reports.context"), context)]
        let form = NSGridView(views: fields.map { label, field in
            field.setAccessibilityLabel(label)
            return [NSTextField(labelWithString: label), field]
        })
        form.column(at: 0).xPlacement = .trailing
        form.column(at: 1).xPlacement = .fill
        form.columnSpacing = 8
        form.column(at: 0).width = 118
        form.column(at: 1).width = 212
        form.rowSpacing = 12

        saveButton.target = self
        saveButton.action = #selector(save(_:))
        deleteButton.target = self
        deleteButton.action = #selector(deleteReport(_:))
        exportButton.target = self
        exportButton.action = #selector(exportReports(_:))
        deleteExportedButton.target = self
        deleteExportedButton.action = #selector(deleteExportedReports(_:))
        let close = NSButton(title: language.text("common.close"), target: self, action: #selector(closeSheet(_:)))
        close.keyEquivalent = "\u{1B}"

        let editActions = NSStackView(views: [NSView(), deleteButton, saveButton])
        editActions.alignment = .centerY
        let footer = NSStackView(views: [exportButton, deleteExportedButton, NSView(), close])
        footer.alignment = .centerY
        status.maximumNumberOfLines = 2
        summary.textColor = .secondaryLabelColor
        let separator = NSBox()
        separator.boxType = .separator

        guard let content = window.contentView else { return }
        for view in [scroll, form, editActions, summary, status, separator, footer] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            scroll.widthAnchor.constraint(equalToConstant: 330),
            scroll.heightAnchor.constraint(equalToConstant: 222),
            form.leadingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: 20),
            form.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            form.topAnchor.constraint(equalTo: scroll.topAnchor),
            editActions.leadingAnchor.constraint(equalTo: form.leadingAnchor),
            editActions.trailingAnchor.constraint(equalTo: form.trailingAnchor),
            editActions.topAnchor.constraint(equalTo: form.bottomAnchor, constant: 14),
            summary.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            summary.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            summary.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),
            status.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: form.trailingAnchor),
            status.topAnchor.constraint(equalTo: summary.bottomAnchor, constant: 5),
            separator.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: form.trailingAnchor),
            separator.topAnchor.constraint(greaterThanOrEqualTo: status.bottomAnchor, constant: 8),
            footer.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 10),
            footer.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: form.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func present(in parent: NSWindow) {
        guard let window, parent.attachedSheet == nil else { return }
        reload()
        parent.beginSheet(window)
    }

    private var selection: CandidateReport? {
        reports.indices.contains(table.selectedRow) ? reports[table.selectedRow] : nil
    }

    private var hasUnsavedEdits: Bool {
        guard let report = selection else { return false }
        return expected.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) != report.expected
            || context.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) != report.leftContext
    }

    private func reload(keeping id: UUID? = nil) {
        do {
            reports = try CandidateReports.all()
            status.stringValue = reports.isEmpty ? InterfaceLanguage.current.text("reports.empty") : InterfaceLanguage.current.text("reports.review_to_export")
        } catch {
            reports = []
            status.stringValue = InterfaceLanguage.current.text("reports.load_failed")
        }
        table.reloadData()
        if !reports.isEmpty {
            let index = id.flatMap { id in reports.firstIndex { $0.id == id } } ?? 0
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        } else {
            table.deselectAll(nil)
        }
        displaySelection()
        let exportedCount = reports.filter(\.isExported).count
        summary.stringValue = String.localizedStringWithFormat(InterfaceLanguage.current.text("reports.summary"),
                                                               reports.count, CandidateReports.maximumCount, exportedCount)
        exportButton.isEnabled = reports.contains { !$0.expected.isEmpty }
        deleteExportedButton.isEnabled = exportedCount > 0
    }

    func numberOfRows(in tableView: NSTableView) -> Int { reports.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let report = reports[row]
        let value: String
        if tableColumn?.identifier.rawValue == "state" {
            let key = report.isExported ? "reports.state_exported" : report.expected.isEmpty ? "reports.state_draft" : "reports.state_ready"
            value = InterfaceLanguage.current.text(key)
        } else {
            value = report.expected.isEmpty ? report.reading : "\(report.reading) → \(report.expected)"
        }
        let label = NSTextField(labelWithString: value)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = value
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        displaySelection()
    }

    private func displaySelection() {
        let report = selection
        reading.stringValue = report?.reading ?? ""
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

    static func exportPanel(at date: Date = Date()) -> NSSavePanel {
        let panel = NSSavePanel()
        if let jsonLines = UTType(filenameExtension: "jsonl") { panel.allowedContentTypes = [jsonLines] }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        // NSSavePanel adds the configured extension when saving.
        panel.nameFieldStringValue = "Sorekana-conversion-reports-\(formatter.string(from: date))"
        return panel
    }

    @objc private func exportReports(_ sender: Any?) {
        guard let window else { return }
        guard !hasUnsavedEdits else {
            status.stringValue = InterfaceLanguage.current.text("reports.save_first")
            return
        }
        let reviewed = reports.filter { !$0.expected.isEmpty }
        guard !reviewed.isEmpty else { return }
        let selectedID = selection?.id
        let panel = Self.exportPanel()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do {
                let result = try CandidateReports.export(reviewed, to: url)
                self.reload(keeping: selectedID)
                let language = InterfaceLanguage.current
                self.status.stringValue = result.marked == result.written
                    ? String.localizedStringWithFormat(language.text("reports.exported_count"), result.written)
                    : String.localizedStringWithFormat(language.text("reports.exported_mark_failed"), result.written, result.written - result.marked)
            } catch {
                self.status.stringValue = InterfaceLanguage.current.text("reports.export_failed")
            }
        }
    }

    @objc private func deleteExportedReports(_ sender: Any?) {
        guard let window else { return }
        guard !hasUnsavedEdits else {
            status.stringValue = InterfaceLanguage.current.text("reports.save_first")
            return
        }
        let exported = reports.filter(\.isExported)
        guard !exported.isEmpty else { return }
        let selectedID = selection?.id
        let language = InterfaceLanguage.current
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String.localizedStringWithFormat(language.text("reports.confirm_delete_exported"), exported.count)
        alert.informativeText = language.text("reports.confirm_delete_exported_detail")
        alert.addButton(withTitle: language.text("common.cancel"))
        alert.addButton(withTitle: language.text("common.delete"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            let deleted = CandidateReports.deleteExported(exported)
            self.reload(keeping: selectedID)
            self.status.stringValue = deleted == exported.count
                ? String.localizedStringWithFormat(language.text("reports.deleted_count"), deleted)
                : String.localizedStringWithFormat(language.text("reports.delete_partial"), deleted, exported.count - deleted)
        }
    }

    @objc private func closeSheet(_ sender: Any?) {
        if let window { window.sheetParent?.endSheet(window) }
    }
}
