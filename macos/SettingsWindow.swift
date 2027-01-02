import AppKit

final class SettingsWindow: NSWindowController, NSWindowDelegate {
    private(set) static var shared = SettingsWindow()
    static var appName: String { InterfaceLanguage.current.appName }
    static var settingsTitle: String {
        String.localizedStringWithFormat(InterfaceLanguage.current.text("settings.title"), appName)
    }
    private static var settingsApplication: NSRunningApplication?
    private static var launchingSettings = false

    private let language = NSPopUpButton()
    private let model = NSPopUpButton()
    private let number = NSPopUpButton()
    private let period = NSPopUpButton()
    private let comma = NSPopUpButton()
    private let candidateFontScale = NSPopUpButton()
    private let theme = NSPopUpButton()
    private let keyColor = NSColorWell()
    private let baseColor = NSColorWell()
    private let live = NSButton(checkboxWithTitle: InterfaceLanguage.current.text("settings.live"), target: nil, action: nil)
    private let learning = NSButton(checkboxWithTitle: InterfaceLanguage.current.text("settings.enable_learning"), target: nil, action: nil)
    private let historyButton = NSButton(title: InterfaceLanguage.current.text("settings.open_history"), target: nil, action: nil)
    private lazy var history = CandidateHistoryWindow()
    private let dictionaryButton = NSButton(title: InterfaceLanguage.current.text("settings.open_dictionary"), target: nil, action: nil)
    private lazy var agentDictionary = AgentDictionaryWindow()
    private let reportPrompts = NSButton(checkboxWithTitle: InterfaceLanguage.current.text("settings.enable_report_prompts"), target: nil, action: nil)
    private let reportsButton = NSButton(title: InterfaceLanguage.current.text("settings.open_reports"), target: nil, action: nil)
    private lazy var reports = CandidateReportWindow()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var savedPreferences: [String: String] = [:]
    private var preferenceControls: [NSControl] { [language, model, number, period, comma, candidateFontScale, theme, keyColor, baseColor, learning, live, reportPrompts] }

    @MainActor
    static func openFromInputMenu() {
        if let settingsApplication, !settingsApplication.isTerminated {
            settingsApplication.activate(options: [.activateAllWindows])
            return
        }
        guard !launchingSettings else { return }
        launchingSettings = true

        // The input method stays active while a regular application owns the settings window.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = ["--settings"]
        configuration.createsNewApplicationInstance = true
        configuration.activates = true
        configuration.addsToRecentItems = false
        var environment: [String: String] = [:]
        if let assets = ProcessInfo.processInfo.environment["LOCAL_IME_ASSETS"] {
            environment["LOCAL_IME_ASSETS"] = assets
        }
        if let port = LearningUndoChannel.start() {
            environment[LearningUndoChannel.environmentKey] = port
        }
        configuration.environment = environment
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { application, error in
            DispatchQueue.main.async {
                launchingSettings = false
                settingsApplication = application
                if let error {
                    NSLog("%@: settings launch failed: %@", appName, error.localizedDescription)
                    NSSound.beep()
                } else if let application {
                    // The input menu may still have held focus during the initial launch.
                    application.activate(options: [.activateAllWindows])
                }
            }
        }
    }

    init() {
        let minimumWidth: CGFloat = 440
        let height: CGFloat = CandidateReports.isAvailable ? 616 : 592
        let padding: CGFloat = 24
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: minimumWidth, height: height),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = Self.settingsTitle
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.isReleasedWhenClosed = false
        window.delegate = self

        for option in InterfaceLanguage.allCases { add(option.choiceTitle, value: option.rawValue, to: language) }
        select(InterfaceLanguage.current.rawValue, in: language)
        for name in LocalConversion.models { add(name, value: name, to: model) }
        let halfwidth = InterfaceLanguage.current.text("width.half")
        let fullwidth = InterfaceLanguage.current.text("width.full")
        add("\(halfwidth) 123", value: NumberWidth.halfwidth.rawValue, to: number)
        add("\(fullwidth) １２３", value: NumberWidth.fullwidth.rawValue, to: number)
        for style in PunctuationStyle.allCases {
            let label: String
            switch style {
            case .japanese: label = InterfaceLanguage.current.text("settings.punctuation_japanese")
            case .halfwidth: label = halfwidth
            case .fullwidth: label = fullwidth
            }
            add("\(label)  \(style.period)", value: style.rawValue, to: period)
            add("\(label)  \(style.comma)", value: style.rawValue, to: comma)
        }
        for scale in CandidateFontScale.allCases { add(scale.title, value: String(scale.rawValue), to: candidateFontScale) }
        for preset in CandidateTheme.allCases { add(preset.title, value: preset.rawValue, to: theme) }
        for well in [keyColor, baseColor] {
            well.colorWellStyle = .minimal
            well.supportsAlpha = false
            well.isContinuous = false
        }
        let fields: [(String, NSControl)] = [(InterfaceLanguage.current.text("settings.interface_language"), language),
                      (InterfaceLanguage.current.text("settings.model"), model), (InterfaceLanguage.current.text("settings.number_width"), number),
                      (InterfaceLanguage.current.text("settings.period"), period), (InterfaceLanguage.current.text("settings.comma"), comma),
                      (InterfaceLanguage.current.text("settings.candidate_font_scale"), candidateFontScale),
                      (InterfaceLanguage.current.text("settings.candidate_theme"), theme),
                      (InterfaceLanguage.current.text("settings.key_color"), keyColor),
                      (InterfaceLanguage.current.text("settings.base_color"), baseColor)]
        let form = NSGridView(views: fields.map { title, button in
            button.setAccessibilityLabel(title)
            return [NSTextField(labelWithString: title), button]
        })
        form.column(at: 0).xPlacement = .trailing
        form.rowSpacing = 10
        form.columnSpacing = 14
        historyButton.target = self
        historyButton.action = #selector(showHistory(_:))
        let learningControls = NSStackView(views: [learning, historyButton])
        learningControls.spacing = 12
        reportsButton.target = self
        reportsButton.action = #selector(showReports(_:))
        let reportControls = NSStackView(views: [reportPrompts, reportsButton])
        reportControls.spacing = 12
        dictionaryButton.target = self
        dictionaryButton.action = #selector(showAgentDictionary(_:))
        let options = NSStackView(views: CandidateReports.isAvailable ? [live, learningControls, reportControls, dictionaryButton] : [live, learningControls, dictionaryButton])
        options.orientation = .vertical
        options.alignment = .leading
        options.spacing = 8
        status.maximumNumberOfLines = 2
        status.textColor = .secondaryLabelColor
        for control in preferenceControls {
            control.target = self
            control.action = #selector(savePreference(_:))
        }
        let closeButton = NSButton(title: InterfaceLanguage.current.text("common.close"), target: window, action: #selector(NSWindow.performClose(_:)))
        let buttons = NSStackView(views: [closeButton])
        let versionLabel = NSTextField(labelWithString: "")
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           let build = Bundle.main.object(forInfoDictionaryKey: "SorekanaGitRevision") as? String {
            versionLabel.stringValue = String.localizedStringWithFormat(
                InterfaceLanguage.current.text("settings.version"), version, String(build.prefix(7))
            )
        }
        versionLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        versionLabel.textColor = .secondaryLabelColor
        let developerLabel = NSTextField(labelWithString: "Developed by")
        developerLabel.font = versionLabel.font
        developerLabel.textColor = .secondaryLabelColor
        let websiteTitle = InterfaceLanguage.current.text("settings.exaedge_website")
        let websiteButton = NSButton(title: websiteTitle, target: self, action: #selector(openExaEdgeWebsite(_:)))
        websiteButton.bezelStyle = .inline
        websiteButton.controlSize = .small
        websiteButton.setAccessibilityLabel(websiteTitle)
        websiteButton.toolTip = websiteTitle
        if let logoURL = Bundle.main.url(forResource: "ExaEdgeLogo", withExtension: "svg"),
           let logo = NSImage(contentsOf: logoURL), logo.size.width > 0 {
            let width: CGFloat = 112
            logo.size = NSSize(width: width, height: width * logo.size.height / logo.size.width)
            logo.isTemplate = true
            websiteButton.image = logo
            websiteButton.imagePosition = .imageOnly
            websiteButton.isBordered = false
            websiteButton.contentTintColor = .labelColor
            websiteButton.focusRingType = .exterior
        }
        let footer = NSStackView(views: [versionLabel, developerLabel, websiteButton])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 4

        guard let content = window.contentView else { return }
        let controlsWidth = max(form.fittingSize.width, options.fittingSize.width)
        window.setContentSize(NSSize(width: max(minimumWidth, ceil(controlsWidth) + 2 * padding), height: height))
        for view in [form, options, status, footer, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            form.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            form.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: padding),
            options.topAnchor.constraint(equalTo: form.bottomAnchor, constant: 14),
            options.leadingAnchor.constraint(equalTo: form.leadingAnchor),
            status.topAnchor.constraint(equalTo: options.bottomAnchor, constant: 14),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: padding),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -padding),
            buttons.topAnchor.constraint(greaterThanOrEqualTo: status.bottomAnchor, constant: 8),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -padding),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            footer.topAnchor.constraint(greaterThanOrEqualTo: status.bottomAnchor, constant: 8),
            footer.leadingAnchor.constraint(equalTo: status.leadingAnchor),
            footer.bottomAnchor.constraint(equalTo: buttons.bottomAnchor),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -12),
        ])
        loadPreferences()
    }

    required init?(coder: NSCoder) { nil }

    func present(savedStatus: String? = nil) {
        if window?.isVisible != true {
            if let savedStatus, !savedPreferences.isEmpty { status.stringValue = InterfaceLanguage.current.text(savedStatus) }
            window?.center()
        }
        showWindow(nil)
        if #available(macOS 14.0, *) { NSApplication.shared.activate() }
        else { NSApplication.shared.activate(ignoringOtherApps: true) }
        window?.orderFrontRegardless()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        NSApplication.shared.terminate(nil)
    }

    @objc private func showHistory(_ sender: Any?) {
        if let window { history.present(in: window) }
    }

    @objc private func showAgentDictionary(_ sender: Any?) {
        if let window { agentDictionary.present(in: window) }
    }

    @objc private func showReports(_ sender: Any?) {
        if CandidateReports.isAvailable, let window { reports.present(in: window) }
    }

    @objc private func openExaEdgeWebsite(_ sender: Any?) {
        guard let url = URL(string: "https://exaedge.ai/") else { return }
        NSWorkspace.shared.open(url)
    }

    private func add(_ title: String, value: String, to button: NSPopUpButton) {
        button.addItem(withTitle: title)
        button.lastItem?.representedObject = value
    }

    private func select(_ value: String, in button: NSPopUpButton) {
        button.selectItem(at: button.itemArray.firstIndex { $0.representedObject as? String == value } ?? 0)
    }

    private func loadPreferences() {
        do {
            let settings = try LocalConversion.settingsSnapshot()
            savedPreferences = settings
            displayPreferences(settings)
            savedPreferences = selectedPreferences()
            status.stringValue = InterfaceLanguage.current.text("settings.reselect_input_source")
        } catch {
            status.stringValue = InterfaceLanguage.current.text("settings.load_failed")
            for control in preferenceControls { control.isEnabled = false }
        }
    }

    private func displayPreferences(_ settings: [String: String]) {
        select(settings[InterfaceLanguage.setting] ?? InterfaceLanguage.current.rawValue, in: language)
        select(settings["Model"] ?? LocalConversion.defaultModel, in: model)
        select(settings["NumberWidth"] ?? "halfwidth", in: number)
        select(settings["PeriodStyle"] ?? "japanese", in: period)
        select(settings["CommaStyle"] ?? "japanese", in: comma)
        select(String(CandidateFontScale(settings: settings).rawValue), in: candidateFontScale)
        displayPalette(settings)
        live.state = settings["LiveConversion"] == "enabled" ? .on : .off
        learning.state = settings["CandidateLearning"] == "enabled" ? .on : .off
        reportPrompts.state = settings[CandidateReports.promptSetting] == "enabled" ? .on : .off
    }

    private func displayPalette(_ settings: [String: String]) {
        let palette = CandidatePalette(settings: settings)
        select(palette.theme.rawValue, in: theme)
        keyColor.color = palette.key
        baseColor.color = palette.base
    }

    private func selectedPreferences() -> [String: String] {
        let fields = [(InterfaceLanguage.setting, language), ("Model", model),
                      ("NumberWidth", number), ("PeriodStyle", period), ("CommaStyle", comma),
                      (CandidateFontScale.setting, candidateFontScale), (CandidateTheme.setting, theme)]
        var preferences = ["CandidateLearning": learning.state == .on ? "enabled" : "disabled"]
        preferences["LiveConversion"] = live.state == .on ? "enabled" : "disabled"
        if CandidateReports.isAvailable {
            preferences[CandidateReports.promptSetting] = reportPrompts.state == .on ? "enabled" : "disabled"
        }
        for (key, button) in fields { preferences[key] = button.selectedItem?.representedObject as? String }
        if preferences[CandidateTheme.setting] == CandidateTheme.custom.rawValue {
            preferences[CandidateTheme.keySetting] = CandidatePalette.hex(keyColor.color)
            preferences[CandidateTheme.baseSetting] = CandidatePalette.hex(baseColor.color)
        } else {
            preferences[CandidateTheme.keySetting] = savedPreferences[CandidateTheme.keySetting]
            preferences[CandidateTheme.baseSetting] = savedPreferences[CandidateTheme.baseSetting]
        }
        return preferences
    }

    @objc private func savePreference(_ sender: Any?) {
        guard !savedPreferences.isEmpty else { return }
        if (sender as? NSControl) === theme {
            var selection = savedPreferences
            selection[CandidateTheme.setting] = theme.selectedItem?.representedObject as? String
            displayPalette(selection)
        } else if (sender as? NSControl) === keyColor || (sender as? NSControl) === baseColor {
            select(CandidateTheme.custom.rawValue, in: theme)
        }
        let preferences = selectedPreferences()
        let changes = preferences.filter { savedPreferences[$0.key] != $0.value }
        guard !changes.isEmpty else { return }
        let typingStyleChanged = ["NumberWidth", "PeriodStyle", "CommaStyle", "LiveConversion"].contains { changes[$0] != nil }
        let savedStatus = typingStyleChanged ? "settings.saved_reselect_input_source" : "settings.saved"
        do {
            try LocalConversion.saveSettings(changes)
            savedPreferences = preferences
            if changes["CandidateLearning"] != nil { CandidateHistory.notifyPreeditChange() }
            if let selectedLanguage = changes[InterfaceLanguage.setting].flatMap(InterfaceLanguage.init(rawValue:)) {
                InterfaceLanguage.didSave(selectedLanguage)
                let replacement = SettingsWindow()
                Self.shared = replacement
                if window?.isVisible == true {
                    window?.orderOut(nil)
                    replacement.present(savedStatus: savedStatus)
                }
                return
            }
            status.stringValue = InterfaceLanguage.current.text(savedStatus)
        } catch ConversionError.unavailable {
            displayPreferences(savedPreferences)
            status.stringValue = InterfaceLanguage.current.text("settings.missing_model")
        } catch {
            displayPreferences(savedPreferences)
            status.stringValue = InterfaceLanguage.current.text("settings.save_failed")
        }
    }
}

private final class CandidateHistoryWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let recent = NSTextField(labelWithString: "")
    private let undoButton = NSButton(title: InterfaceLanguage.current.text("history.undo"), target: nil, action: nil)
    private var displayedID: UUID?
    private var revision = 0
    private let requests = DispatchQueue(label: "Local-IME.history-controls")
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private let deleteButton = NSButton(title: InterfaceLanguage.current.text("history.delete_selected"), target: nil, action: nil)
    private var readingOrder: [CandidateHistory.HistoryEntry] = []
    private var entries: [CandidateHistory.HistoryEntry] = []
    private let dateTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("yyyyMMddHHmmss")
        return formatter
    }()
    private let legacyDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.setLocalizedDateFormatFromTemplate("yyyyMMdd")
        return formatter
    }()

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 610, height: 390),
                              styleMask: [.titled], backing: .buffered, defer: false)
        super.init(window: window)
        window.delegate = self
        window.title = InterfaceLanguage.current.text("history.title")
        window.isReleasedWhenClosed = false

        for (id, title) in [("reading", InterfaceLanguage.current.text("common.reading")),
                            ("candidate", InterfaceLanguage.current.text("history.candidate")),
                            ("recent", InterfaceLanguage.current.text("history.last_learned"))] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = id == "recent" ? 204 : 172
            if id != "candidate" {
                column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: id == "reading")
            }
            table.addTableColumn(column)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.setAccessibilityLabel(window.title)
        table.sortDescriptors = [NSSortDescriptor(key: "reading", ascending: true)]
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        recent.lineBreakMode = .byTruncatingTail
        recent.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        undoButton.target = self
        undoButton.action = #selector(undoLearning(_:))
        undoButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let last = NSStackView(views: [recent, undoButton])
        last.distribution = .fill
        deleteButton.target = self
        deleteButton.action = #selector(deleteEntry(_:))
        let close = NSButton(title: InterfaceLanguage.current.text("common.close"), target: self, action: #selector(closeSheet(_:)))
        close.keyEquivalent = "\u{1B}"
        let buttons = NSStackView(views: [deleteButton, close])
        guard let content = window.contentView else { return }
        for view in [last, scroll, status, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            last.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            last.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            last.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: last.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            status.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            status.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            status.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 10),
            buttons.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func present(in parent: NSWindow) {
        guard let window, parent.attachedSheet == nil else { return }
        reload()
        parent.beginSheet(window)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // The user may have confirmed another conversion while the sheet was open.
        refreshUndo()
    }

    private func refreshUndo() {
        revision += 1
        let current = revision
        displayedID = nil
        undoButton.isEnabled = false
        recent.stringValue = InterfaceLanguage.current.text("history.no_undo")
        recent.toolTip = nil
        requests.async { [weak self] in
            guard let data = LearningUndoChannel.request(),
                  let summary = try? JSONDecoder().decode(CandidateHistory.LastLearning.self, from: data) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, current == self.revision, self.window?.sheetParent != nil else { return }
                self.displayedID = summary.id
                let detail = summary.readings.joined() + " → " + summary.candidates.joined()
                self.recent.stringValue = detail
                self.recent.toolTip = detail
                self.undoButton.isEnabled = true
            }
        }
    }

    @objc private func undoLearning(_ sender: Any?) {
        guard let id = displayedID else { return }
        revision += 1
        displayedID = nil
        undoButton.isEnabled = false
        requests.async { [weak self] in
            let response = LearningUndoChannel.request(id)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reload()
                let key = response == Data([1]) ? "history.undone" :
                    (response == Data([0]) ? "history.expired" : "history.undo_failed")
                self.status.stringValue = InterfaceLanguage.current.text(key)
            }
        }
    }

    private func reload() {
        refreshUndo()
        do {
            readingOrder = try CandidateHistory.historyEntries()
            applyOrder()
            status.stringValue = entries.isEmpty ? InterfaceLanguage.current.text("history.empty") : InterfaceLanguage.current.text("history.select_to_delete")
        } catch {
            readingOrder = []
            entries = []
            status.stringValue = InterfaceLanguage.current.text("history.load_failed")
        }
        table.deselectAll(nil)
        table.reloadData()
        deleteButton.isEnabled = false
    }

    private func applyOrder() {
        guard let sort = table.sortDescriptors.first else { entries = readingOrder; return }
        if sort.key == "recent" {
            entries = CandidateHistory.HistoryEntry.ordered(readingOrder, newestFirst: !sort.ascending)
        } else {
            entries = sort.ascending ? readingOrder : Array(readingOrder.reversed())
        }
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        let selected = Set(table.selectedRowIndexes.map { entries[$0].candidate })
        applyOrder()
        table.reloadData()
        let indices = entries.indices.filter { selected.contains(entries[$0].candidate) }
        table.selectRowIndexes(IndexSet(indices), byExtendingSelection: false)
        if !entries.isEmpty { table.scrollRowToVisible(0) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = entries[row]
        switch tableColumn?.identifier.rawValue {
        case "reading": return NSTextField(labelWithString: entry.candidate.reading)
        case "candidate": return NSTextField(labelWithString: entry.candidate.text)
        default:
            if let ms = entry.milliseconds {
                return NSTextField(labelWithString: dateTime.string(from: Date(timeIntervalSince1970: Double(ms) / 1000)))
            }
            if let day = entry.day {
                return NSTextField(labelWithString: legacyDate.string(from: Date(timeIntervalSince1970: Double(day) * 86400)) + " UTC")
            }
            return NSTextField(labelWithString: "—")
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        deleteButton.isEnabled = table.numberOfSelectedRows > 0
    }

    @objc private func deleteEntry(_ sender: Any?) {
        let selected = table.selectedRowIndexes.compactMap { entries.indices.contains($0) ? entries[$0].candidate : nil }
        guard !selected.isEmpty else { return }
        do {
            try CandidateHistory.forget(selected)
            reload()
        } catch {
            status.stringValue = InterfaceLanguage.current.text("history.delete_failed")
        }
    }

    @objc private func closeSheet(_ sender: Any?) {
        if let window { window.sheetParent?.endSheet(window) }
    }
}

// The settings app runs separately. Keep the undo journal in the IME and pass a
// private, per-launch port name only to the settings instance it starts.
enum LearningUndoChannel {
    static let environmentKey = "LOCAL_IME_UNDO_PORT"
    private static let portName = "Sorekana.undo." + UUID().uuidString
    private static var server: CFMessagePort?

    static func start() -> String? {
        if let server, CFMessagePortIsValid(server) { return portName }
        guard let port = CFMessagePortCreateLocal(nil, portName as CFString, { _, _, payload, _ in
            let response = LearningUndoChannel.reply(to: (payload as Data?) ?? Data())
            return Unmanaged.passRetained(response as CFData)
        }, nil, nil) else { return nil }
        server = port
        CFMessagePortSetDispatchQueue(port, .main)
        return portName
    }

    private static func reply(to request: Data) -> Data {
        do {
            if request.isEmpty {
                return try JSONEncoder().encode(CandidateHistory.lastLearning())
            }
            guard let id = UUID(uuidString: String(decoding: request, as: UTF8.self)),
                  try CandidateHistory.undoLastLearning(id) else { return Data([0]) }
            CandidateHistory.invalidatePreferences()
            return Data([1])
        } catch {
            return Data()
        }
    }

    static func request(_ id: UUID? = nil) -> Data? {
        guard let name = ProcessInfo.processInfo.environment[environmentKey],
              let port = CFMessagePortCreateRemote(nil, name as CFString) else { return nil }
        var reply: Unmanaged<CFData>?
        let data = Data((id?.uuidString ?? "").utf8)
        let status = CFMessagePortSendRequest(port, 0, data as CFData, 0.25, 2,
                                              CFRunLoopMode.defaultMode.rawValue, &reply)
        let result = reply?.takeRetainedValue() as Data?
        return status == kCFMessagePortSuccess ? result : nil
    }
}
