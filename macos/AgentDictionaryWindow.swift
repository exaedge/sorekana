import AppKit
import UniformTypeIdentifiers

final class AgentDictionaryWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private var store: AgentDictionaryStore?
    private let sources = NSPopUpButton()
    private let submissions = NSPopUpButton()
    private let enabled = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let automatic = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let table = NSTableView()
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let approve = NSButton()
    private let reject = NSButton()
    private let exclude = NSButton()
    private let rollback = NSButton()
    private let remove = NSButton()
    private var sourceList: [AgentDictionaryStore.Source] = []
    private var pendingList: [AgentDictionaryStore.Submission] = []
    private var visible: [AgentDictionaryStore.VisibleEntry] = []
    private var caseVariants: Set<[String]> = []
    private var selectedSource: AgentDictionaryStore.Source? { sources.indexOfSelectedItem >= 0 && sourceList.indices.contains(sources.indexOfSelectedItem) ? sourceList[sources.indexOfSelectedItem] : nil }
    private var selectedSubmission: AgentDictionaryStore.Submission? {
        let index = submissions.indexOfSelectedItem - 1
        return pendingList.indices.contains(index) ? pendingList[index] : nil
    }
    private func t(_ key: String) -> String { InterfaceLanguage.current.text(key) }

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 730, height: 550), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = t("dictionary.title")
        window.minSize = NSSize(width: 620, height: 460)
        window.isReleasedWhenClosed = false
        let importButton = NSButton(title: t("dictionary.import"), target: self, action: #selector(importFile))
        let refresh = NSButton(title: t("dictionary.refresh"), target: self, action: #selector(refreshSources))
        let copy = NSButton(title: t("dictionary.copy_mcp"), target: self, action: #selector(copyConfiguration))
        let close = NSButton(title: t("common.close"), target: window, action: #selector(NSWindow.performClose(_:)))
        enabled.title = t("dictionary.enabled")
        automatic.title = t("dictionary.automatic")
        for control in [enabled, automatic] { control.target = self; control.action = #selector(savePolicy) }
        for (button, key, action) in [(approve, "dictionary.approve", #selector(approveImport)), (reject, "dictionary.reject", #selector(rejectImport)),
                                     (exclude, "dictionary.exclude", #selector(toggleExclusion)), (rollback, "dictionary.rollback", #selector(restore)),
                                     (remove, "dictionary.remove", #selector(deleteSource))] {
            button.title = t(key); button.target = self; button.action = action; button.bezelStyle = .rounded
        }
        sources.target = self; sources.action = #selector(changeSource)
        submissions.target = self; submissions.action = #selector(changeSubmission)
        sources.setAccessibilityLabel(t("dictionary.source")); submissions.setAccessibilityLabel(t("dictionary.revision"))
        sources.widthAnchor.constraint(greaterThanOrEqualToConstant: 190).isActive = true
        submissions.widthAnchor.constraint(greaterThanOrEqualToConstant: 135).isActive = true
        for (key, title, width) in [("reading", "common.reading", 120.0), ("surface", "history.candidate", 145.0),
                                   ("variant", "dictionary.case_variant", 90.0), ("count", "dictionary.count", 55.0),
                                   ("date", "dictionary.last_seen", 100.0), ("excluded", "dictionary.excluded", 55.0), ("change", "dictionary.change", 80.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key))
            column.title = t(title); column.width = width; table.addTableColumn(column)
        }
        table.dataSource = self; table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true; scroll.documentView = table; scroll.borderType = .bezelBorder
        summary.textColor = .secondaryLabelColor; message.textColor = .secondaryLabelColor
        summary.maximumNumberOfLines = 3; message.maximumNumberOfLines = 2
        let first = NSStackView(views: [NSTextField(labelWithString: t("dictionary.source")), sources, refresh, importButton])
        let second = NSStackView(views: [enabled, automatic])
        let third = NSStackView(views: [NSTextField(labelWithString: t("dictionary.revision")), submissions, approve, reject])
        let fourth = NSStackView(views: [exclude, rollback, remove])
        let footer = NSStackView(views: [copy, close])
        let content = NSStackView(views: [first, second, third, summary, scroll, fourth, message, footer])
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 10
        guard let host = window.contentView else { return }
        host.addSubview(content); content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([content.topAnchor.constraint(equalTo: host.topAnchor, constant: 18),
                                     content.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -18),
                                     content.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 18),
                                     content.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -18),
                                     scroll.widthAnchor.constraint(equalTo: content.widthAnchor), scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
                                     summary.widthAnchor.constraint(equalTo: content.widthAnchor), message.widthAnchor.constraint(equalTo: content.widthAnchor)])
    }
    required init?(coder: NSCoder) { nil }

    func present(in parent: NSWindow) {
        if window?.isVisible != true { window?.center() }
        reload()
        showWindow(nil)
        window?.makeKeyAndOrderFront(parent)
    }
    private func perform(_ operation: () throws -> Void) {
        do {
            if store == nil { store = try AgentDictionaryStore() }
            try operation(); message.stringValue = ""
        } catch { message.stringValue = t("dictionary.operation_failed") + " (\((error as? DictionaryFailure)?.code ?? "failed"))" }
    }
    private func reload(source preferred: String? = nil, submission preferredSubmission: String? = nil) {
        let id = preferred ?? selectedSource?.id
        perform {
            sourceList = try store?.sources() ?? []
            sources.removeAllItems()
            for source in sourceList { sources.addItem(withTitle: source.id) }
            if let id, let index = sourceList.firstIndex(where: { $0.id == id }) { sources.selectItem(at: index) }
            reloadSubmissions(preferredSubmission)
        }
    }
    private func reloadSubmissions(_ preferred: String? = nil) {
        pendingList = (try? selectedSource.map { try store?.pending($0.id) ?? [] }) ?? []
        submissions.removeAllItems()
        submissions.addItem(withTitle: t("dictionary.active"))
        for item in pendingList { submissions.addItem(withTitle: "\(item.revision) · \(t("dictionary.pending"))") }
        if let preferred, let index = pendingList.firstIndex(where: { $0.id == preferred }) { submissions.selectItem(at: index + 1) }
        updateView()
    }
    private func updateView() {
        let source = selectedSource
        let item = selectedSubmission
        table.tableColumns.first { $0.identifier.rawValue == "change" }?.isHidden = item == nil
        enabled.state = source?.enabled == true ? .on : .off
        automatic.state = source?.automatic == true ? .on : .off
        enabled.isEnabled = source != nil; automatic.isEnabled = source?.enabled == true && (source?.active ?? 0) > 0 && source?.deleted == false
        approve.isEnabled = item != nil && source?.enabled == true
        reject.isEnabled = item != nil
        rollback.isEnabled = source.map { $0.active > 0 && $0.previous >= 0 } ?? false
        remove.isEnabled = source != nil && source?.deleted == false
        visible = (try? source.map { try store?.visibleEntries($0.id, submission: item?.id) ?? [] }) ?? []
        let groups = AgentDictionarySnapshot.caseVariantGroups(visible.filter { $0.change != "removed" && !$0.excluded }.map(\.entry))
        caseVariants = Set(groups.flatMap { $0.map { [$0.reading, $0.surface] } })
        table.tableColumns.first { $0.identifier.rawValue == "variant" }?.isHidden = groups.isEmpty
        summary.stringValue = source.map {
            var text = String(format: t("dictionary.summary"), $0.active, $0.accepted, visible.count)
            if let item, let diff = try? JSONDecoder().decode([String: Int].self, from: Data(item.diff.utf8)) {
                text += "\n" + String(format: t("dictionary.diff"), diff["added"] ?? 0, diff["updated"] ?? 0, diff["removed"] ?? 0, diff["excluded"] ?? 0)
            }
            if !groups.isEmpty { text += "\n" + String(format: t("dictionary.case_variant_summary"), groups.count) }
            return text
        } ?? t("dictionary.empty")
        table.reloadData(); table.deselectAll(nil); exclude.isEnabled = false; exclude.title = t("dictionary.exclude")
    }
    @objc private func refreshSources() { reload(submission: selectedSubmission?.id) }
    @objc private func changeSource() { reloadSubmissions() }
    @objc private func changeSubmission() { updateView() }
    @objc private func savePolicy() {
        guard let source = selectedSource else { return }
        perform { try store?.setPolicy(source.id, enabled: enabled.state == .on, automatic: automatic.state == .on); reload(source: source.id, submission: selectedSubmission?.id) }
    }
    @objc private func importFile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            guard let store else { return }
            let data = try store.snapshot(store.load(url))
            let result = try store.preview(data)
            reload(source: data.source, submission: result["import_id"] as? String)
        }
    }
    @objc private func approveImport() {
        guard let item = selectedSubmission, let source = selectedSource else { return }
        let alert = NSAlert(); alert.messageText = t("dictionary.approve_question"); alert.informativeText = summary.stringValue
        alert.addButton(withTitle: t("dictionary.approve")); alert.addButton(withTitle: t("common.cancel"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = t("dictionary.automatic")
        alert.suppressionButton?.state = source.automatic ? .on : .off
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        perform { _ = try store?.apply(item.id, manually: true, automatic: alert.suppressionButton?.state == .on); reload(source: item.source) }
    }
    @objc private func rejectImport() {
        guard let item = selectedSubmission else { return }
        perform { try store?.reject(item.id); reload(source: item.source) }
    }
    @objc private func toggleExclusion() {
        guard let source = selectedSource, visible.indices.contains(table.selectedRow), visible[table.selectedRow].change != "removed" else { return }
        let item = visible[table.selectedRow]
        perform { try store?.exclude(source.id, reading: item.entry.reading, surface: item.entry.surface, excluded: !item.excluded); updateView() }
    }
    @objc private func restore() {
        guard let source = selectedSource, confirm("dictionary.rollback_question") else { return }
        perform { try store?.rollback(source.id); reload(source: source.id) }
    }
    @objc private func deleteSource() {
        guard let source = selectedSource, confirm("dictionary.delete_question") else { return }
        perform { try store?.delete(source.id); reload(source: source.id) }
    }
    private func confirm(_ key: String) -> Bool {
        let alert = NSAlert(); alert.messageText = t(key); alert.addButton(withTitle: t("dictionary.confirm")); alert.addButton(withTitle: t("common.cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
    @objc private func copyConfiguration() {
        guard let executable = Bundle.main.executableURL?.path,
              let data = try? JSONSerialization.data(withJSONObject: ["mcpServers": ["sorekana": ["command": executable, "args": ["mcp", "serve"]]]], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
        message.stringValue = t("dictionary.copied")
    }
    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard visible.indices.contains(row), let column = tableColumn else { return nil }
        let item = visible[row]
        let value: String
        switch column.identifier.rawValue {
        case "reading": value = item.entry.reading
        case "surface": value = item.entry.surface
        case "variant": value = !item.excluded && item.change != "removed" && caseVariants.contains([item.entry.reading, item.entry.surface]) ? "✓" : ""
        case "count": value = String(item.entry.count)
        case "date": value = item.entry.lastSeen ?? "–"
        case "change": value = item.change.map { t("dictionary." + $0) } ?? ""
        default: value = item.excluded ? "✓" : ""
        }
        return NSTextField(labelWithString: value)
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        let index = table.selectedRow
        exclude.isEnabled = visible.indices.contains(index) && visible[index].change != "removed"
        exclude.title = t(visible.indices.contains(index) && visible[index].excluded ? "dictionary.include" : "dictionary.exclude")
    }
}
