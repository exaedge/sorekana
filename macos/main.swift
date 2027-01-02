import AppKit
import Carbon
import InputMethodKit

@objc(LocalIMEController)
final class LocalIMEController: IMKInputController {
    private static let noReplacement = NSRange(location: NSNotFound, length: 0)
    private var composition = Composition()
    private let live = LiveConversion(isRegistered: AgentDictionaryStore.isRegistered)
    private var liveEnabled = false
    private weak var liveClient: AnyObject?
    private var running = false
    private var queued: ConversionRequest?
    private var candidateWindow: CandidatePanel?
    private var candidateListExpanded = false
    private var expandedCandidatesRequest: UUID? {
        didSet {
            if expandedCandidatesRequest != oldValue {
                columnSelections.removeAll()
                focusedColumn = nil
            }
        }
    }
    private var focusedColumn: Int?
    private var columnSelections: [Int: Int] = [:]
    private var candidatePalette = CandidatePalette(settings: [:])
    // IMK gives each input session its own controller. Client identifiers can change within that session.
    private var reportPrompt = CandidateReportPrompt()
    private enum ReportState { case available, saved, limitReached }
    private var reportState = ReportState.available
    private var allMarkedTextSelected = false
    private var suspended: SuspendedComposition?
    private var recentClientCommit: (draft: SuspendedComposition, time: TimeInterval)?
    private var numberWidth: NumberWidth = .halfwidth
    private var punctuation = PunctuationPreferences()
    private var temporaryPreference: TemporaryPreference?

    private struct TemporaryPreference {
        weak var sender: AnyObject?
        let clientID: String
        let candidate: LearnedCandidate
        let generation = CandidateHistory.preferenceGeneration
    }

    // Only retain the keys following a deferred confirmation, never the original NSEvent.
    private struct Key {
        let code: Int
        let shifted: Bool
        let character: Character?
        let timestamp: TimeInterval
        var printable: Bool {
            guard let character else { return false }
            return character.asciiValue.map { (33...126).contains($0) } == true
                || KeyboardSymbol.fullwidth(character) != nil || NumberWidth.digitValue(character) != nil
        }
    }
    private var following: [Key] = []

    private struct SuspendedComposition {
        let composition: Composition
        let expanded: Bool
        let expandedCandidatesRequest: UUID?
        let selectedAll: Bool
        let clientID: String
        weak var sender: AnyObject?
        let isSessionClient: Bool
        let range: NSRange
        let documentLength: Int
        let committed: String
    }

    override func menu() -> NSMenu! {
        InterfaceLanguage.reload()
        let menu = NSMenu(title: SettingsWindow.appName)
        menu.autoenablesItems = false
        menu.addItem(withTitle: "\(SettingsWindow.settingsTitle)…", action: #selector(showPreferences(_:)), keyEquivalent: "")
        return menu
    }

    override func showPreferences(_ sender: Any!) {
        DispatchQueue.main.async { SettingsWindow.openFromInputMenu() }
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event, event.type == .keyDown, let client = sender as? IMKTextInput else { return false }
        if liveEnabled && liveClient !== (client as AnyObject) { live.reset() }
        checkTemporaryPreferenceClient(client)
        recentClientCommit = nil
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" {
            temporaryPreference = nil
        }
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "a" {
            resumeIfNeeded(in: client)
            return selectAllMarkedText(in: client)
        }
        guard modifiers.intersection([.command, .control, .option]).isEmpty else { return false }
        resumeIfNeeded(in: client)

        let characters = event.characters
        let character = characters?.count == 1 ? characters?.first : nil
        let code = Int(event.keyCode)
        let backspace = code != kVK_ForwardDelete && (character == "\u{8}" || character == "\u{7F}")
        let key = Key(code: backspace ? kVK_Delete : code, shifted: event.modifierFlags.contains(.shift),
                      character: character, timestamp: event.timestamp)
        return handle(key, in: client)
    }

    private func handle(_ key: Key, in client: IMKTextInput) -> Bool {
        let keyCode = key.code
        if allMarkedTextSelected {
            if keyCode == kVK_Delete || keyCode == kVK_ForwardDelete {
                clear()
                mark(in: client)
                return true
            }
            allMarkedTextSelected = false
            mark(in: client)
            refreshCandidateWindow(in: client)
        }
        if composition.commitWhenReady {
            let editing = keyCode == kVK_Delete || keyCode == kVK_Escape
            if !editing || !following.isEmpty {
                let enter = keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter
                if following.count < 512, keyCode == kVK_Space || editing || enter || key.printable {
                    following.append(key)
                    return true
                }
                flush(to: client)
            }
        }
        switch keyCode {
        case kVK_Space:
            if key.shifted, composition.deferCommit(learning: .selected) {
                following.append(key)
                return true
            }
            if key.shifted || composition.isEmpty {
                commit(to: client, suffix: key.shifted ? " " : "\u{3000}", learning: .selected)
            } else if moveCandidate(by: 1, in: client) {
                return true
            } else if let request = composition.beginConversion(numberWidth: numberWidth, punctuation: punctuation,
                                                                context: { Self.leftContext(from: client) }) {
                candidateListExpanded = request.localCandidates != nil
                beginReportAttempt(request, in: client)
                convert(request, in: client)
            } else if composition.request == nil {
                NSSound.beep()
            }
            return true
        case kVK_UpArrow, kVK_DownArrow, kVK_Tab:
            if keyCode == kVK_Tab, !key.shifted, composition.togglePreeditReading() {
                mark(in: client)
                return true
            }
            let previous = keyCode == kVK_UpArrow || key.shifted
            if key.shifted, keyCode != kVK_Tab, candidateListExpanded,
               let request = composition.displayedRequest {
                let opening = !composition.showingCharacterForms && expandedCandidatesRequest != request.id
                if opening { openCategories(in: client) }
                let layout = candidateLayout
                let next = opening ? composition.selection :
                    layout.nextGroup(from: composition.selection, direction: keyCode == kVK_UpArrow ? -1 : 1)
                if !opening, layout.expanded, layout.active == 0, keyCode != kVK_UpArrow {
                    focusedColumn = layout.adjacentColumnIndex(1)
                }
                if opening || (next != composition.selection && composition.selectCandidate(at: next)) {
                    mark(in: client)
                    refreshCandidateWindow(in: client)
                }
                return true
            }
            let step = previous ? -1 : 1
            if moveCandidate(by: step, in: client) { return true }
            if keyCode == kVK_Tab { temporaryPreference = nil }
        case kVK_RightArrow, kVK_LeftArrow:
            let offset = keyCode == kVK_RightArrow ? 1 : -1
            let converting = composition.request != nil || composition.displayedRequest != nil
            if key.shifted, converting {
                if let request = composition.resizeConversionRange(by: offset) {
                    queueRangeConversion(request, in: client)
                }
                return true
            }
            if candidateListExpanded, expandedCandidatesRequest == composition.displayedRequest?.id, candidateLayout.expanded {
                let direction = candidateWindow?.expandsLeft == true ? -offset : offset
                let layout = candidateLayout
                if let column = layout.adjacentColumnIndex(direction),
                   composition.selectCandidate(at: layout.groups[column][layout.cursors[column]]) {
                    focusedColumn = column
                    mark(in: client)
                    refreshCandidateWindow(in: client)
                    return true
                }
                if direction < 0 {
                    expandedCandidatesRequest = nil
                    mark(in: client)
                    refreshCandidateWindow(in: client)
                    return true
                }
            }
            if composition.hasConversionRanges {
                if offset < 0, setCharacterForms(false, in: client) { return true }
                if let request = composition.moveConversionFocus(by: offset) {
                    queueRangeConversion(request, in: client)
                }
                return true
            }
            if candidateListExpanded, composition.hasCharacterForms {
                _ = setCharacterForms(keyCode == kVK_RightArrow, in: client)
                return true
            }
            if converting { return true }
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard !composition.isEmpty else { return false }
            // Space may still be computing the first candidate. Return accepts
            // the visible reading before a first result can replace it.
            if composition.request != nil && !composition.commitWhenReady && !composition.hasConversionRanges {
                commit(to: client, learning: .none, enterTime: key.timestamp)
            } else if !composition.deferCommit(learning: .confirmedByReturn) {
                commit(to: client, learning: .confirmedByReturn, enterTime: key.timestamp)
            }
            return true
        case kVK_Escape:
            guard !composition.isEmpty else { return false }
            if live.hasPreview {
                mark(in: client)
                return true
            }
            if setCharacterForms(false, in: client) { return true }
            let displayed = composition.displayedRequest?.id
            if composition.cancelConversion() {
                queued = nil
                reportPrompt.cancel(displayed)
                reportState = .available
                candidateWindow?.hide()
            } else {
                clear()
            }
            mark(in: client)
            return true
        case kVK_Delete:
            guard !composition.isEmpty else {
                temporaryPreference = nil
                return false
            }
            resetReportPrompt()
            composition.backspace()
            if queued != composition.request { queued = nil }
            candidateWindow?.hide()
            mark(in: client, editing: true)
            if composition.candidate != nil { refreshCandidateWindow(in: client) }
            return true
        default:
            break
        }

        guard let character = key.character else {
            if !composition.isEmpty { commit(to: client) }
            return false
        }

        // Reserve 1...9 for the numbered list. Zero always starts new input.
        if candidateListExpanded, !key.shifted, composition.candidate != nil || composition.request != nil,
           let digit = NumberWidth.digitValue(character), digit > 0 {
            let index = candidateLayout.shortcut(Int(digit) - 1)
            if index >= 0, composition.deferCommit(at: index, learning: .selected) { return true }
            if index >= 0, composition.selectCandidate(at: index) {
                commit(to: client, learning: .selected)
            } else {
                NSSound.beep()
            }
            return true
        }

        if key.printable {
            if composition.deferCommit(learning: .selected) {
                following.append(key)
                return true
            }
            if composition.candidate != nil { commit(to: client, learning: .selected) }
        }

        if !accepts(character), let symbol = KeyboardSymbol.fullwidth(character) {
            resetReportPrompt()
            if composition.appendTrailingSymbol(symbol) {
                mark(in: client, editing: true)
            } else {
                NSSound.beep()
            }
            return true
        }

        let uppercase = character.asciiValue.map { (65...90).contains($0) } ?? false
        let digit = NumberWidth.digitValue(character)
        if digit != nil || uppercase || accepts(character) {
            resetReportPrompt()
            let edited: Bool
            if let digit {
                edited = composition.appendLiteral(String(numberWidth.format(digit)))
            } else if uppercase {
                edited = composition.appendLiteral(String(character))
            } else if ",.".contains(character) {
                edited = composition.appendPunctuation(character, preferences: punctuation)
            } else {
                edited = composition.append(character) { keys in
                    CandidateHistory.preeditReading(for: keys, context: { Self.leftContext(from: client) })
                }
            }
            if edited {
                queued = nil
                mark(in: client, editing: true)
            } else {
                NSSound.beep()
            }
            return true
        }

        if !composition.isEmpty {
            commit(to: client)
        }
        return false
    }

    override func commitComposition(_ sender: Any!) {
        temporaryPreference = nil
        guard !composition.isEmpty else { return }
        if let client = sender as? IMKTextInput {
            if let draft = draftForResume(in: client) {
                recentClientCommit = (draft, ProcessInfo.processInfo.systemUptime)
            }
            flush(to: client)
        } else {
            clear()
        }
    }

    override func deactivateServer(_ sender: Any!) {
        temporaryPreference = nil
        resetReportPrompt()
        if let client = sender as? IMKTextInput {
            let justCommitted = recentClientCommit.flatMap { entry in
                ProcessInfo.processInfo.systemUptime - entry.time < 0.25 ? entry.draft : nil
            }
            if let draft = draftForResume(in: client) ?? justCommitted {
                suspended = draft
            }
            flush(to: client)
        } else {
            clear()
        }
        recentClientCommit = nil
        candidateWindow?.hide()
        super.deactivateServer(sender)
    }

    override func activateServer(_ sender: Any!) {
        temporaryPreference = nil
        super.activateServer(sender)
        resetReportPrompt()
        (numberWidth, punctuation) = LocalConversion.typingPreferences()
        live.reset()
        let settings = (try? LocalConversion.settingsSnapshot()) ?? [:]
        liveEnabled = settings["LiveConversion"] == "enabled" && (settings["Model"] ?? LocalConversion.defaultModel) == LocalConversion.defaultModel
        candidatePalette = CandidatePalette(settings: settings)
        if settings["CandidateLearning"] == "enabled" {
            CandidateHistory.refreshPreeditReadings()
        } else {
            CandidateHistory.invalidatePreferences()
        }
        LocalConversion.primaryQueue.async { LocalConversion.preparePrimary() }
    }

    override func didCommand(by selector: Selector!, client sender: Any!) -> Bool {
        guard let client = sender as? IMKTextInput else { return false }
        checkTemporaryPreferenceClient(client)
        guard selector == NSSelectorFromString("selectAll:") else { return false }
        recentClientCommit = nil
        resumeIfNeeded(in: client)
        return selectAllMarkedText(in: client)
    }

    private func checkTemporaryPreferenceClient(_ client: IMKTextInput) {
        guard let preference = temporaryPreference else { return }
        if preference.sender !== (client as AnyObject) || client.uniqueClientIdentifierString() != preference.clientID {
            temporaryPreference = nil
        }
    }

    private static let weakFragments: Set<String> = [
        "", "は", "が", "を", "に", "で", "と", "の", "も", "へ", "や", "から", "まで",
        "あと", "それと", "それから", "では", "あの", "えっと"
    ]

    private static func lacksContext(_ context: String, after choice: String) -> Bool {
        let separators = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let text = context.trimmingCharacters(in: separators)
        if weakFragments.contains(text) { return true }
        // The previous confirmation itself adds no new cue for the next conversion.
        guard let previous = text.range(of: choice, options: .backwards) else { return false }
        let before = String(text[..<previous.lowerBound]).trimmingCharacters(in: separators)
        let after = String(text[previous.upperBound...]).trimmingCharacters(in: separators)
        return weakFragments.contains(before) && weakFragments.contains(after)
    }

    private func takeTemporaryPreference(for request: ConversionRequest, in client: IMKTextInput) -> String? {
        checkTemporaryPreferenceClient(client)
        guard let preference = temporaryPreference, preference.generation == CandidateHistory.preferenceGeneration,
              preference.candidate.reading == request.reading,
              CandidateHistory.canLearn(request), composition.canUseTemporaryPreference else { return nil }
        temporaryPreference = nil
        guard CandidateHistory.isEnabled, Self.lacksContext(request.context, after: preference.candidate.text) else { return nil }
        return preference.candidate.text
    }

    private func selectAllMarkedText(in client: IMKTextInput) -> Bool {
        guard !composition.isEmpty else { return false }
        resetReportPrompt()
        allMarkedTextSelected = true
        candidateWindow?.hide()
        mark(in: client)
        return true
    }

    private func draftForResume(in client: IMKTextInput) -> SuspendedComposition? {
        guard !composition.isEmpty, !composition.commitWhenReady, following.isEmpty,
              let clientID = client.uniqueClientIdentifierString(), !clientID.isEmpty else { return nil }
        let marked = client.markedRange()
        let length = client.length()
        guard length != NSNotFound, marked.location != NSNotFound, marked.location >= 0,
              marked.length > 0, marked.location <= length,
              marked.length <= length - marked.location else { return nil }
        var copy = composition
        let text = live.committing(composition.markedText, finalized: copy.commit())
        guard !text.isEmpty else { return nil }
        let sender = client as AnyObject
        return SuspendedComposition(composition: composition, expanded: candidateListExpanded,
                                    expandedCandidatesRequest: expandedCandidatesRequest,
                                    selectedAll: allMarkedTextSelected, clientID: clientID,
                                    sender: sender, isSessionClient: (self.client() as AnyObject?) === sender,
                                    range: NSRange(location: marked.location, length: text.utf16.count),
                                    documentLength: length - marked.length + text.utf16.count, committed: text)
    }

    private func resumeIfNeeded(in client: IMKTextInput) {
        // Activation can arrive before the client has restored its original caret.
        guard composition.isEmpty, let draft = suspended else { return }
        let sender = client as AnyObject
        // AppKit can change the client identifier when the same input session regains focus.
        guard client.uniqueClientIdentifierString() == draft.clientID || draft.sender === sender
                || (draft.isSessionClient && (self.client() as AnyObject?) === sender) else { return }
        suspended = nil
        let marked = client.markedRange()
        let selected = client.selectedRange()
        guard marked.location == NSNotFound || marked.length == 0,
              selected.location == NSMaxRange(draft.range), selected.length == 0,
              client.length() == draft.documentLength else { return }
        var actual = draft.range
        guard let text = client.string(from: draft.range, actualRange: &actual), actual == draft.range,
              text == draft.committed else { return }

        composition = draft.composition
        candidateListExpanded = draft.expanded
        expandedCandidatesRequest = draft.expandedCandidatesRequest
        allMarkedTextSelected = draft.selectedAll
        mark(in: client, replacing: draft.range)
        if let request = composition.request { convert(request, in: client) }
        else { refreshCandidateWindow(in: client) }
    }

    private func accepts(_ character: Character) -> Bool {
        "abcdefghijklmnopqrstuvwxyz-,.".contains(character)
            || (character == "'" && composition.acceptsApostrophe)
    }

    private static func leftContext(from client: IMKTextInput) -> String? {
        let marked = client.markedRange()
        guard marked.location != NSNotFound, marked.location >= 0, marked.length > 0 else { return nil }
        if marked.location == 0 { return "" }
        let length = min(marked.location, 128)
        let range = NSRange(location: marked.location - length, length: length)
        var actual = range
        guard let text = client.string(from: range, actualRange: &actual),
              actual.location >= range.location, actual.location <= marked.location,
              actual.length == marked.location - actual.location else { return nil }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let scalars = normalized.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
            if CharacterSet.newlines.contains(scalar) { return "\n" }
            switch scalar.properties.generalCategory {
            case .control, .privateUse, .surrogate: return nil
            default: return scalar.value == 0xFFFD ? nil : scalar
            }
        }
        return String(String.UnicodeScalarView(scalars.suffix(64)))
    }

    private func moveCandidate(by offset: Int, in client: IMKTextInput) -> Bool {
        if composition.deferMovement(by: offset) {
            candidateListExpanded = true
            return true
        }
        let layout = candidateLayout
        if candidateListExpanded, expandedCandidatesRequest == composition.displayedRequest?.id, layout.expanded {
            let next = layout.step(by: offset)
            guard composition.selectCandidate(at: next.index) else { return false }
            focusedColumn = next.column
        } else {
            guard composition.moveCandidate(by: offset) != nil else { return false }
        }
        candidateListExpanded = true
        mark(in: client)
        refreshCandidateWindow(in: client)
        return true
    }

    private var candidateLayout: CandidateListLayout {
        let expanded = composition.displayedRequest.map { $0.id == expandedCandidatesRequest } ?? false
        return CandidateListLayout(candidates: composition.candidates, selection: composition.selection,
                                   expanded: expanded || composition.selection >= CandidateListLayout.groupSize,
                                   supplements: composition.supplementalCandidates,
                                   remembered: expanded ? columnSelections : [:], forms: composition.showingCharacterForms,
                                   preferredColumn: expanded ? focusedColumn : nil)
    }

    private func openCategories(in client: IMKTextInput) {
        expandedCandidatesRequest = composition.displayedRequest?.id
        let layout = candidateLayout
        guard layout.expanded, layout.active == 0, let column = layout.adjacentColumnIndex(1),
              let first = layout.groups[column].first else { return }
        columnSelections[0] = composition.selection
        focusedColumn = column
        if composition.selectCandidate(at: first) { mark(in: client) }
    }

    private func refreshCandidateWindow(in client: IMKTextInput) {
        guard !allMarkedTextSelected, candidateListExpanded, composition.displayedRequest != nil else { return }
        let wrapped = composition.consumePrimaryWrap()
        if wrapped {
            openCategories(in: client)
        } else if !composition.showingCharacterForms, composition.selection >= CandidateListLayout.groupSize {
            expandedCandidatesRequest = composition.displayedRequest?.id
        }
        if candidateWindow == nil {
            candidateWindow = CandidatePanel { [weak self] row in
                guard let self, let client = self.client() else { return }
                if self.composition.selectCandidate(at: row) {
                    self.commit(to: client, learning: .selected)
                }
            }
            candidateWindow?.onExpand = { [weak self] in
                guard let self, let client = self.client() else { return }
                if self.candidateLayout.expanded {
                    let original = self.columnSelections[0] ?? 0
                    if self.composition.selection != original { _ = self.composition.selectCandidate(at: original) }
                    self.expandedCandidatesRequest = nil
                    self.mark(in: client)
                } else {
                    self.openCategories(in: client)
                }
                self.refreshCandidateWindow(in: client)
            }
            candidateWindow?.onForms = { [weak self] in
                guard let self, let client = self.client() else { return }
                _ = self.setCharacterForms(!self.composition.showingCharacterForms, in: client)
            }
            candidateWindow?.onReport = { [weak self] in self?.saveCandidateReport() }
        }
        var anchor = NSRect.zero
        let index = composition.displayedPrefix.utf16.count
        _ = client.attributes(forCharacterIndex: index, lineHeightRectangle: &anchor)
        if anchor.height <= 0 {
            let marked = client.markedRange()
            if marked.location != NSNotFound, index <= marked.length {
                anchor = client.firstRect(forCharacterRange: NSRange(location: marked.location + index, length: 0), actualRange: nil)
            }
        }
        guard anchor.height > 0 else { candidateWindow?.hide(); return }
        let action: String?
        if composition.hasCharacterForms {
            if composition.showingCharacterForms {
                action = InterfaceLanguage.current.text("candidates.back_to_conversion")
            } else {
                action = composition.hasConversionRanges ? InterfaceLanguage.current.text("candidates.character_forms")
                    : InterfaceLanguage.current.text("candidates.character_forms_shortcut")
            }
        } else {
            action = nil
        }
        let reportKey: String
        switch reportState {
        case .available: reportKey = "candidates.report_missing"
        case .saved: reportKey = "candidates.report_saved"
        case .limitReached: reportKey = "candidates.report_limit"
        }
        let report = reportPrompt.visible && !composition.showingCharacterForms
            ? InterfaceLanguage.current.text(reportKey) : nil
        let caption = composition.activeConversionSegment.map { segment in
            String.localizedStringWithFormat(InterfaceLanguage.current.text("candidates.segment"), segment.number, segment.count, segment.reading)
        }
        let layout = candidateLayout
        if layout.expanded {
            focusedColumn = layout.active
            columnSelections[layout.active] = composition.selection
        }
        candidateWindow?.show(composition.candidates, selection: composition.selection, near: anchor,
                              expanded: layout.expanded, palette: candidatePalette, action: action,
                              caption: caption, report: report, reportEnabled: reportState == .available,
                              includesKatakanaWidths: composition.showingCharacterForms, presentation: layout)
    }

    private func beginReportAttempt(_ request: ConversionRequest, in client: IMKTextInput) {
        guard CandidateReports.isAvailable else { return }
        let offset = client.markedRange().location
        guard CandidateHistory.canLearn(request), offset != NSNotFound, offset >= 0,
              (try? LocalConversion.settingsSnapshot()[CandidateReports.promptSetting]) == "enabled" else {
            resetReportPrompt()
            return
        }
        reportState = .available
        let location = CandidateReportPrompt.Location(offset: offset, reading: request.reading, context: request.context)
        reportPrompt.begin(request.id, at: location, now: ProcessInfo.processInfo.systemUptime)
    }

    private func saveCandidateReport() {
        guard CandidateReports.isAvailable, reportPrompt.visible, reportState == .available, let request = composition.displayedRequest,
              let client = client(),
              (try? LocalConversion.settingsSnapshot()[CandidateReports.promptSetting]) == "enabled" else { return }
        do {
            try CandidateReports.create(reading: request.reading)
            reportState = .saved
            refreshCandidateWindow(in: client)
        } catch CandidateReports.StoreError.limitReached {
            reportState = .limitReached
            refreshCandidateWindow(in: client)
        } catch {
            NSSound.beep()
        }
    }

    private func resetReportPrompt() {
        reportPrompt = CandidateReportPrompt()
        reportState = .available
    }

    private func setCharacterForms(_ show: Bool, in client: IMKTextInput) -> Bool {
        guard candidateListExpanded, composition.setCharacterForms(show) else { return false }
        mark(in: client)
        refreshCandidateWindow(in: client)
        return true
    }

    private func queueRangeConversion(_ request: ConversionRequest, in client: IMKTextInput) {
        resetReportPrompt()
        candidateListExpanded = true
        candidateWindow?.hide()
        mark(in: client)
        convert(request, in: client)
    }

    private func convert(_ request: ConversionRequest, in client: IMKTextInput) {
        live.reset()
        if let local = request.localCandidates, request.typoKeys == nil {
            queued = nil
            _ = composition.finishConversion(request, candidates: local)
            mark(in: client)
            refreshCandidateWindow(in: client)
        } else {
            queued = request
            startQueuedConversion()
        }
    }

    private func startQueuedConversion() {
        guard !running, let request = queued else { return }
        queued = nil
        guard request == composition.request else { return }
        running = true
        LocalConversion.primaryQueue.async { [weak self] in
            guard DispatchQueue.main.sync(execute: { self?.composition.request == request }) else {
                DispatchQueue.main.async { [weak self] in
                    self?.primaryFinished(request, candidate: nil, ranked: [], alternate: nil)
                }
                return
            }
            if let local = request.localCandidates {
                LocalConversion.alternativesQueue.async { [weak self] in
                    guard DispatchQueue.main.sync(execute: { self?.composition.request == request }) else {
                        DispatchQueue.main.async { [weak self] in
                            self?.localFinished(request, candidates: local, corrections: [])
                        }
                        return
                    }
                    let pool = request.correctionPool(excluding: Array(local.prefix(1)))
                    let preferred = local.first.map { TypoDecision.preferred(context: request.context, original: $0, pool: pool) } ?? []
                    let corrections = preferred + Array(local.dropFirst()) + pool.candidates
                    DispatchQueue.main.async { [weak self] in
                        self?.localFinished(request, candidates: local, corrections: corrections)
                    }
                }
                return
            }
            let result = try? LocalConversion.primary(for: request)
            let candidate = result?.primary
            let ranking = candidate.map { CandidateHistory.rankedConversion(
                for: request, primary: $0.text, isRegistered: AgentDictionaryStore.isRegistered) }
            let dictionary = AgentDictionaryStore.rank(reading: request.reading, context: request.context,
                                                       ordinary: ranking?.candidates ?? [], learned: ranking?.hasLearnedPreference ?? false)
            var ranked = request.initialCandidates(dictionary.candidates, hasPreference: dictionary.hasPreference)
            let supplements = Set(ranked).subtracting(ranking?.candidates ?? [])
            let alternate = result?.alternate.flatMap { ranked.contains($0) ? nil : $0 }
            if let alternate {
                ranked.insert(alternate, at: 1)
            }
            DispatchQueue.main.async { [weak self, ranked] in
                self?.primaryFinished(request, candidate: candidate, ranked: ranked, alternate: alternate,
                                      hasLearnedPreference: dictionary.hasPreference, supplements: supplements,
                                      registered: dictionary.registered)
            }
        }
    }

    private func localFinished(_ request: ConversionRequest, candidates: [String], corrections: [String]) {
        running = false
        defer { startQueuedConversion() }
        guard composition.finishConversion(request, candidates: Array(candidates.prefix(1)),
                                           initialCorrections: corrections) else { return }
        guard let client = client() else { clear(); return }
        if composition.commitWhenReady {
            let learning = composition.deferredLearning
            if composition.requestedIndex == nil || composition.resolveNumber() {
                commitAndContinue(to: client, learning: learning)
            } else {
                NSSound.beep()
                mark(in: client)
                refreshCandidateWindow(in: client)
                replayFollowing(in: client)
            }
        } else {
            mark(in: client)
            refreshCandidateWindow(in: client)
        }
    }

    private func primaryFinished(_ request: ConversionRequest, candidate: LocalConversion.PrimaryResult?, ranked: [String],
                                 alternate: String?, hasLearnedPreference: Bool = false, supplements: Set<String> = [],
                                 registered: Set<String> = []) {
        running = false
        defer { startQueuedConversion() }
        guard composition.request == request else { return }
        guard let client = client() else { clear(); return }
        let preference = ranked.isEmpty ? nil : takeTemporaryPreference(for: request, in: client)
        let promoted = preference == ranked.first ? nil : preference
        let ranked = promoted.map { text in [text] + ranked.filter { $0 != text } } ?? ranked
        let hasLearnedPreference = hasLearnedPreference || promoted != nil
        guard composition.finishConversion(request, candidates: ranked,
                                           alternateCandidate: alternate == promoted ? nil : alternate,
                                           temporaryCandidate: promoted, supplements: supplements, registered: registered) else { return }
        let waitForNumber = composition.requestedIndex.map { !composition.candidates.indices.contains($0) } ?? false
        if composition.commitWhenReady, candidate == nil || !waitForNumber {
            let learning = composition.deferredLearning
            let hasRequestedNumber = composition.requestedIndex != nil
            let resolved = composition.resolveNumber()
            commitAndContinue(to: client, learning: !hasRequestedNumber || resolved ? learning : .none)
        } else if let candidate {
            if !composition.commitWhenReady {
                if reportPrompt.present(request.id, now: ProcessInfo.processInfo.systemUptime) {
                    candidateListExpanded = true
                }
                mark(in: client)
                refreshCandidateWindow(in: client)
            }
            LocalConversion.alternativesQueue.async { [weak self] in
                guard DispatchQueue.main.sync(execute: { self?.composition.displayedRequest == request }) else { return }
                let alternatives = (try? LocalConversion.groupedAlternatives(for: request.modelReading, context: request.context, after: candidate)) ?? (words: [], dictionary: Set<String>())
                let alternateCandidates = (try? LocalConversion.alternateAlternatives(after: candidate)) ?? []
                guard DispatchQueue.main.sync(execute: { self?.composition.displayedRequest == request }) else { return }
                let pool = request.correctionPool(excluding: ranked)
                let preferred = ranked.first.map {
                    TypoDecision.preferred(context: request.context, original: $0, pool: pool,
                                           hasLearnedPreference: hasLearnedPreference)
                } ?? []
                let corrections = preferred + request.correctionSuggestions() + pool.candidates
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.composition.displayedRequest == request else { return }
                    let ordinaryChanged = self.composition.addAlternatives(alternatives.words, for: request, alternate: alternateCandidates,
                                                                           dictionary: alternatives.dictionary)
                    let correctionsChanged = self.composition.addCorrections(corrections, for: request, limit: 30)
                    if self.composition.requestedIndex != nil {
                        guard let client = self.client() else { self.clear(); return }
                        let learning = self.composition.deferredLearning
                        if self.composition.resolveNumber() {
                            self.commitAndContinue(to: client, learning: learning)
                        } else {
                            NSSound.beep()
                            self.mark(in: client)
                            self.refreshCandidateWindow(in: client)
                            self.replayFollowing(in: client)
                        }
                    } else if ordinaryChanged || correctionsChanged, let client = self.client() {
                        self.refreshCandidateWindow(in: client)
                    }
                }
            }
        } else if !ranked.isEmpty {
            mark(in: client)
            refreshCandidateWindow(in: client)
        } else {
            if composition.hasConversionRanges {
                mark(in: client)
                refreshCandidateWindow(in: client)
            }
            NSSound.beep()
        }
    }

    private func mark(in client: IMKTextInput, editing: Bool = false, replacing replacement: NSRange = LocalIMEController.noReplacement) {
        let raw = composition.markedText
        let text: String
        if liveEnabled && editing && composition.request == nil && composition.displayedRequest == nil && !allMarkedTextSelected {
            liveClient = client as AnyObject
            let id = client.uniqueClientIdentifierString()
            text = live.update(raw, context: { Self.leftContext(from: client) }) { [weak self] result in
                guard let self, let target = self.client(), self.liveClient === (target as AnyObject),
                      self.composition.markedText == raw, target.uniqueClientIdentifierString() == id,
                      target.markedRange().location != NSNotFound else { return }
                target.setMarkedText(result, selectionRange: NSRange(location: result.utf16.count, length: 0),
                                     replacementRange: Self.noReplacement)
                self.live.didDisplay(result)
            }
        } else {
            live.reset()
            text = raw
        }
        let selectedAll = allMarkedTextSelected ? NSRange(location: 0, length: text.utf16.count) : nil
        guard let active = composition.activeSelection else {
            client.setMarkedText(text, selectionRange: selectedAll ?? NSRange(location: text.utf16.count, length: 0),
                                 replacementRange: replacement)
            live.didDisplay(text)
            return
        }
        let marked = NSMutableAttributedString(string: text, attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue])
        for (index, clause) in composition.conversionClauses.enumerated() {
            marked.addAttribute(.markedClauseSegment, value: index, range: clause)
        }
        marked.addAttribute(.underlineStyle, value: NSUnderlineStyle.thick.rawValue, range: active)
        client.setMarkedText(marked, selectionRange: selectedAll ?? active, replacementRange: replacement)
    }

    private func commitAndContinue(to client: IMKTextInput, learning: Composition.Learning = .none) {
        commit(to: client, learning: learning)
        replayFollowing(in: client)
    }

    private func replayFollowing(in client: IMKTextInput) {
        let keys = following
        following.removeAll()
        for key in keys {
            if !handle(key, in: client), key.printable, let character = key.character {
                client.insertText(String(character), replacementRange: Self.noReplacement)
            }
        }
    }

    private func flush(to client: IMKTextInput) {
        // Before a client change, finish each queued segment locally, even if inference is pending.
        repeat { commitAndContinue(to: client) } while !composition.isEmpty
    }

    private func commit(to client: IMKTextInput, suffix: String = "", learning: Composition.Learning = .none,
                        enterTime: TimeInterval? = nil) {
        guard !composition.isEmpty || !suffix.isEmpty else { return }
        resetReportPrompt()
        var choices = composition.choicesToLearn(learning)
        if let candidate = composition.choiceToPreferOnce(learning), CandidateHistory.isEnabled,
           let clientID = client.uniqueClientIdentifierString(), !clientID.isEmpty {
            temporaryPreference = TemporaryPreference(sender: client as AnyObject, clientID: clientID, candidate: candidate)
        }
        let raw = composition.markedText
        let confirmed = live.committing(raw, finalized: composition.commit(), enterTime: enterTime)
        if enterTime != nil, choices.isEmpty, let choice = live.confirmedChoice(reading: raw, text: confirmed) {
            choices.append(choice)
        }
        let text = confirmed + suffix
        live.reset()
        allMarkedTextSelected = false
        queued = nil
        candidateWindow?.hide()
        client.insertText(text, replacementRange: Self.noReplacement)
        CandidateHistory.record(choices)
    }

    private func clear() {
        live.reset()
        temporaryPreference = nil
        resetReportPrompt()
        composition.cancel()
        allMarkedTextSelected = false
        following.removeAll()
        queued = nil
        candidateWindow?.hide()
    }
}

private func runReportPromptSelfTest() -> Bool {
    let location = CandidateReportPrompt.Location(offset: 3, reading: "こうほ", context: "この")
    var prompt = CandidateReportPrompt()
    let unshown = UUID()
    prompt.begin(unshown, at: location, now: 0)
    prompt.cancel(unshown)
    for now in [1.0, 2.0] {
        let request = UUID()
        prompt.begin(request, at: location, now: now)
        guard !prompt.present(request, now: now), !prompt.present(request, now: now), !prompt.visible else {
            return false
        }
        prompt.cancel(request)
    }
    let third = UUID()
    prompt.begin(third, at: location, now: 3)
    guard prompt.present(third, now: 3), prompt.visible, !prompt.present(third, now: 3) else { return false }
    prompt.cancel(third)
    prompt.begin(third, at: location, now: 4)
    guard !prompt.present(third, now: 4), !prompt.visible else { return false }
    let other = CandidateReportPrompt.Location(offset: 3, reading: "こうほ", context: "その")
    prompt.begin(third, at: other, now: 5)
    guard !prompt.present(third, now: 5) else { return false }
    prompt.cancel(third)
    prompt.begin(third, at: other, now: 6)
    guard !prompt.present(third, now: 6) else { return false }
    prompt.cancel(third)
    prompt.begin(third, at: other, now: 65)
    return !prompt.present(third, now: 65) && !prompt.visible
}

private func testEditedLatinCandidates() -> Bool {
    // Synthetic spellings exercise different key sequences for the same kana.
    for (keys, ending) in [("shokikouho", "ho"), ("syokikouho", "ho"), ("shokikou", "u"),
                           ("kanji", "ji"), ("kitte", "te"), ("vpnkitta", "ta")] {
        var input = Composition()
        for key in keys { guard input.append(key) else { return false } }
        let original = input.markedText
        guard let first = input.beginConversion(),
              input.finishConversion(first, candidates: ["例"]) else { return false }
        input.backspace()
        guard input.markedText == String(original.dropLast(1)) else { return false }
        for key in ending { guard input.append(key) else { return false } }
        guard let retry = input.beginConversion(), retry.reading == first.reading,
              retry.latin?.text == keys, retry.latin?.prefix == "",
              input.finishConversion(retry, candidates: ["例"]),
              input.selectCandidate(keys), input.commit() == keys else {
            return false
        }
    }
    var edited = Composition()
    guard edited.appendLiteral("123") else { return false }
    for key in "kanako" { guard edited.append(key) else { return false } }
    guard let first = edited.beginConversion(), edited.finishConversion(first, candidates: ["123例"]),
          edited.cancelConversion() else { return false }
    edited.backspace()
    edited.backspace()
    for key in "ki" { guard edited.append(key) else { return false } }
    guard let retry = edited.beginConversion(), retry.prefix.isEmpty, retry.reading == "123かき",
          retry.latin == LiteralCandidate(text: "kaki", prefix: "123"),
          edited.finishConversion(retry, candidates: ["123柿"]), edited.setCharacterForms(true),
          edited.selectCandidate("KAKI"), edited.commit() == "123KAKI" else { return false }
    return true
}

private func testExpandedScriptColumn() -> Bool {
    for target in ["カイギメイ", "kaigimei"] {
        var input = Composition()
        for key in "kaigimei" { guard input.append(key) else { return false } }
        guard let first = input.beginConversion(), input.finishConversion(first, candidates: ["会議名"]) else { return false }
        input.backspace()
        guard input.append("i"), let retry = input.beginConversion(),
              input.finishConversion(retry, candidates: ["会議名"]),
              input.addAlternatives((1...7).map { "例\($0)" }, for: retry) else { return false }
        let words = input.candidates
        let layout = CandidateListLayout(candidates: words, selection: 0, expanded: true)
        guard let index = words.firstIndex(of: target), index < 9,
              layout.groups[1].contains(index) else {
            print("Missing primary script candidate in expanded column")
            return false
        }
        guard layout.active == 0, layout.groups[1].count == 2,
              layout.index(row: index + 1, column: 0) == index,
              let column = layout.adjacentColumnIndex(1), column == 1,
              let script = layout.adjacentColumn(1), input.selectCandidate(at: script) else { return false }
        let side = CandidateListLayout(candidates: words, selection: script, expanded: true, preferredColumn: column)
        guard side.active == 1, side.position(of: script).column == 1,
              side.index(row: 1, column: 1) == script,
              side.adjacentColumn(-1) == 0, side.step(by: 1).index == side.shortcut(1),
              let row = side.groups[1].firstIndex(of: index),
              input.selectCandidate(at: side.shortcut(row)), input.commit() == target else { return false }
    }
    return true
}

private func testRankedCandidateWrap() -> Bool {
    // Synthetic ranking: the tenth hit sorts seventh in the script column.
    let results = ["ミシン", "みしん", "misinn", "MISINN", "Misinn", "ミキサー", "ミサイル", "ミドリ", "ミニ",
                   "ミゾ", "ミルク", "ミヤ", "ミホ"]
    for deferred in [false, true] {
        var input = Composition()
        for key in "misinn" { guard input.append(key) else { return false } }
        guard let request = input.beginConversion() else { return false }
        if deferred {
            for _ in 1...9 { guard input.deferMovement(by: 1) else { return false } }
        }
        guard input.finishConversion(request, candidates: results) else { return false }
        if !deferred {
            for expected in results[1...8] {
                guard input.moveCandidate(by: 1) == expected else { return false }
            }
            _ = input.moveCandidate(by: 1)
        }
        guard input.selection == 0, input.consumePrimaryWrap(), !input.consumePrimaryWrap() else { return false }
        let layout = CandidateListLayout(candidates: input.candidates, selection: input.selection, expanded: true)
        guard layout.active == 0, layout.index(row: 7, column: 1) == 9,
              layout.step(by: 1).index == 1,
              let first = layout.adjacentColumn(1), first != 9, input.selectCandidate(at: first),
              input.commit() == results[first] else { return false }
    }
    return true
}

private func testNumericReadings() -> Bool {
    // Exercise the same literal-digit and romaji paths as printable key events.
    for (keys, prefix, reading, result, expected) in [
        ("1gatsu9ka", "", "1がつ9か", "1月9日", "1月9日"),
        ("2026nenn1gatu9niti", "", "2026ねん1がつ9にち", "2026年1月9日", "2026年1月9日"),
        ("1gatu9kanikaigi", "", "1がつ9かにかいぎ", "1月9日に会議", "1月9日に会議"),
        ("１gatu０９niti", "", "１がつ０９にち", "1月09日", "１月０９日"),
        ("09ji05funn", "", "09じ05ふん", "09時05分", "09時05分"),
        ("3mann5sennenn", "", "3まん5せんえん", "3万5千円", "3万5千円"),
        ("dai2kai", "", "だい2かい", "第2回", "第2回"),
        ("1gatu9", "", "1がつ9", "1月9", "1月9"),
        ("ABC1gatu9ka", "ABC", "1がつ9か", "1月9日", "ABC1月9日"),
        ("1gatu9ka.", "", "1がつ9か。", "1月9日", "1月9日。"),
        ("1.5jikann", "1。", "5じかん", "5時間", "1。5時間"),
        ("3gatumikka", "", "3がつみっか", "3月3日", "3月3日"),
        ("3gatumikkani09ji", "", "3がつみっかに09じ", "3月3日に09時", "3月3日に09時"),
        ("1gatutuitati", "", "1がつついたち", "1月1日", "1月1日")
    ] {
        var input = Composition()
        for key in keys {
            if NumberWidth.digitValue(key) != nil || key.isUppercase {
                guard input.appendLiteral(String(key)) else { return false }
            } else if key == "." {
                guard input.appendPunctuation(key) else { return false }
            } else if !input.append(key) { return false }
        }
        guard let request = input.beginConversion(context: { "前" }), request.prefix == prefix,
              request.reading == reading, request.context == "前" + prefix, request.localCandidates == nil,
              input.finishConversion(request, candidates: [result]), input.markedText == expected,
              input.cancelConversion(), input.markedText == prefix + reading,
              let retry = input.beginConversion(), retry.reading == reading,
              input.finishConversion(retry, candidates: [result]), input.commit() == expected else {
            print("Numeric conversion regression:", keys)
            return false
        }
    }
    var input = Composition()
    guard input.appendLiteral("ABC123"), let serial = input.beginConversion(), serial.prefix == "ABC",
          serial.localCandidates?.contains("百二十三") == true,
          input.finishConversion(serial, candidates: serial.localCandidates ?? []),
          input.selectCandidate("１２３"), input.commit() == "ABC１２３" else { return false }
    let invalid = ["1月9日", "01月9日", "01月10日", "09月01日", "0109日", "月日", "01月09日2"]
    guard input.appendLiteral("０１がつ09にち"), let request = input.beginConversion(),
          input.finishConversion(request, candidates: invalid + ["01月09日"]),
          input.candidate == "０１月09日",
          input.addAlternatives(invalid + ["01月09日", "01月09日付"], for: request),
          input.candidates.filter({ $0 == "０１月09日" }).count == 1,
          input.candidates.contains("０１月09日付"), input.candidates.contains(request.reading),
          !input.candidates.contains(where: invalid.contains),
          !input.addCorrections(invalid, for: request), input.commit() == "０１月09日" else { return false }
    guard input.appendLiteral("1がつ9か"), let fallback = input.beginConversion(),
          input.finishConversion(fallback, candidates: ["1月19日"]), input.markedText == "1がつ9か",
          input.addAlternatives(["1月9日"], for: fallback), input.selectCandidate("1月9日"),
          input.commit() == "1月9日" else { return false }
    return true
}

private func testJoinedLatinInput() -> Bool {
    var input = Composition()
    for key in "stop" { guard input.append(key) else { return false } }
    guard input.appendTrailingSymbol("＆"), input.markedText == "stop&" else { return false }
    for key in "resume" { guard input.append(key) else { return false } }
    guard input.markedText == "stop&resume", let request = input.beginConversion(),
          request.prefix.isEmpty, request.localCandidates?.first == "stop&resume",
          input.finishConversion(request, candidates: request.localCandidates ?? []),
          input.setCharacterForms(true), input.candidates.contains("STOP&RESUME"),
          input.cancelConversion(), input.markedText == "stop&resume" else { return false }
    input.backspace()
    guard input.append("e"), input.commit() == "stop&resume" else { return false }
    for key in "kana" { guard input.append(key) else { return false } }
    guard input.appendTrailingSymbol("＆"), input.commit() == "かな＆" else { return false }
    return true
}

private func runSelfTest() -> Bool {
    guard testJoinedLatinInput() else { return false }
    guard testNumericReadings() else { return false }
    guard testRankedCandidateWrap() else { return false }
    guard testExpandedScriptColumn() else { return false }
    guard testEditedLatinCandidates() else { return false }
    let quantity = ConversionRequest(prefix: "", reading: "かずはおおすぎでは")
    let choices = ["数は大杉では", "数は多すぎでは"]
    guard quantity.initialCandidates(choices, hasPreference: false) == Array(choices.reversed()),
          quantity.initialCandidates(choices, hasPreference: true) == choices,
          ConversionRequest.quantityPredicate(reading: "おおすぎさん", model: "大杉さん") == nil,
          ConversionRequest.quantityPredicate(reading: "おおすぎえき", model: "大杉駅") == nil,
          ConversionRequest.quantityPredicate(reading: "きたおおすぎでは", model: "北大杉では") == nil,
          ConversionRequest.quantityPredicate(reading: "おおすぎでは", model: "多すぎでは") == nil else { return false }
    if ReadingLexicon.shared != nil {
        var field = ConversionRequest(prefix: "", reading: "からむめいを")
        let names = ["絡明を", "カラム名を"]
        guard field.initialCandidates(names, hasPreference: false) == Array(names.reversed()),
              field.initialCandidates(names, hasPreference: true) == names else { return false }
        field.context = "次の"
        guard field.initialCandidates(names, hasPreference: false) == Array(names.reversed()),
              field.initialCandidates(names, hasPreference: true) == names else { return false }
        let middle = ConversionRequest(prefix: "", reading: "つぎにからむめいをかくにんする")
        let original = "次に絡明を確認する"
        guard middle.initialCandidates([original], hasPreference: false) == ["次にカラム名を確認する", original],
              middle.initialCandidates([original], hasPreference: true) == [original],
              middle.initialCandidates(["先に絡明を確認する"], hasPreference: false) == ["先に絡明を確認する"] else { return false }
        let kanji = ConversionRequest(prefix: "", reading: "このにゅうりょくらんをひらく")
        let old = "この入力量を開く"
        guard kanji.initialCandidates(["この乳力欄を開く"], hasPreference: false) == ["この入力欄を開く", "この乳力欄を開く"],
              kanji.initialCandidates([old], hasPreference: false) == [old] else { return false }
        let status = ConversionRequest(prefix: "", reading: "しょぶんせい")
        guard status.initialCandidates(["処分済"], hasPreference: false) == ["処分済"] else { return false }
        let phrase = ConversionRequest(prefix: "", reading: "からむめいをへんこうする")
        let model = "から無名を変更する"
        guard phrase.initialCandidates([model], hasPreference: false) == ["カラム名を変更する", model],
              phrase.initialCandidates([model], hasPreference: true) == [model],
              phrase.initialCandidates(["絡明が変更する"], hasPreference: false) == ["絡明が変更する"] else { return false }
        let management = ConversionRequest(prefix: "", reading: "たすくかんりをする")
        guard management.initialCandidates(["佑管理をする"], hasPreference: false) == ["タスク管理をする", "佑管理をする"],
              management.initialCandidates(["タスク管理をする"], hasPreference: false) == ["タスク管理をする"] else { return false }
        let ambiguous = ConversionRequest(prefix: "", reading: "きょうめいを")
        guard ambiguous.initialCandidates(["京明を"], hasPreference: false) == ["京明を"] else { return false }
    }
    let words = (0..<21).map { "変換\($0)" } + ["補正", "カナ", "ＡＢＣ", "abc", "かな", "追加"]
    let compact = CandidateListLayout(candidates: words, selection: 5, expanded: false)
    let expanded = CandidateListLayout(candidates: words, selection: 5, expanded: true, supplements: ["補正", "追加"])
    guard compact.columns == 1, compact.rows == 9, compact.canExpand,
          expanded.columns == 4, expanded.rows == 10, expanded.active == 0,
          expanded.groups.map(\.count) == [9, 3, 13, 2],
          expanded.heading(1, language: .japanese) == InterfaceLanguage.japanese.text("candidates.script"),
          expanded.heading(2, language: .english).hasPrefix(InterfaceLanguage.english.text("candidates.conversion")),
          expanded.heading(3, language: .japanese) == InterfaceLanguage.japanese.text("candidates.supplement"),
          expanded.groups.flatMap({ $0 }).sorted() == Array(words.indices),
          expanded.index(row: 0, column: 1) == nil,
          expanded.index(row: 0, column: 0) == nil, expanded.index(row: 9, column: 0) == 8,
          expanded.adjacentColumn(1) == expanded.groups[1].first else { return false }
    let last = expanded.groups[2][9]
    let page = CandidateListLayout(candidates: words, selection: last, expanded: true,
                                   supplements: ["補正", "追加"], remembered: [0: 5])
    let other = CandidateListLayout(candidates: words, selection: 21, expanded: true,
                                    supplements: ["補正", "追加"], remembered: [2: last])
    guard page.shortcut(0) == last, page.shortcut(4) == -1,
          page.adjacentColumn(-1) == expanded.groups[1].first, page.index(row: 1, column: 3) == expanded.index(row: 1, column: 3),
          other.adjacentColumn(-1) == last, other.shortcut(0) == 21,
          page.step(by: -1).index == expanded.groups[2][8],
          other.step(by: -1).index == expanded.groups[2].last,
          compact.position(of: 0).row == 0, expanded.position(of: 0).row == 1 else { return false }
    for row in 0..<compact.rows {
        guard compact.index(row: row, column: 0) == row, expanded.index(row: row + 1, column: 0) == row,
              page.index(row: row + 1, column: 0) == row, compact.shortcut(row) == expanded.shortcut(row) else { return false }
    }
    for index in words.indices {
        let visible = CandidateListLayout(candidates: words, selection: index, expanded: true, supplements: ["補正", "追加"])
        let position = visible.position(of: index)
        guard visible.index(row: position.row, column: position.column) == index else { return false }
    }
    var walk = CandidateListLayout(candidates: words, selection: 0, expanded: true, supplements: ["補正", "追加"])
    for column in expanded.groups.indices {
        for index in expanded.groups[column] {
            let next = walk.step(by: 1)
            if column == 0 && index == 0 { continue }
            guard next.column == column, next.index == index else { return false }
            walk = CandidateListLayout(candidates: words, selection: index, expanded: true,
                                       supplements: ["補正", "追加"], preferredColumn: column)
        }
    }
    guard walk.step(by: 1).column == 0, walk.step(by: 1).index == 0 else { return false }
    let forms = CandidateListLayout(candidates: words, selection: 10, expanded: false, forms: true)
    guard forms.index(row: 1, column: 0) == 10, forms.shortcut(1) == 10 else { return false }
    let sparse = CandidateListLayout(candidates: Array(words.prefix(9)) + ["カナ"], selection: 0, expanded: true)
    guard sparse.adjacentColumn(1) == 9, sparse.index(row: 1, column: 2) == nil,
          !CandidateListLayout(candidates: Array(words.prefix(9)), selection: 0, expanded: true).canExpand else { return false }
    let custom = CandidatePalette(settings: [CandidateTheme.setting: "custom", CandidateTheme.keySetting: "#FFFF00",
                                              CandidateTheme.baseSetting: "#101010"])
    let facet = CandidatePalette(settings: [CandidateTheme.setting: "facet"], appearance: NSAppearance(named: .darkAqua))
    guard CandidatePalette.hex(custom.key) == "#FFFF00", CandidatePalette.hex(custom.base) == "#101010",
          custom.selectedText == .black, custom.text == .white,
          CandidatePalette.hex(facet.key) == "#7046C8", CandidatePalette.hex(facet.base) == "#171423" else { return false }
    guard custom.fontScale == .standard,
          CandidateFontScale(settings: [CandidateFontScale.setting: "invalid"]) == .standard,
          CandidateFontScale(settings: [CandidateFontScale.setting: "0"]) == .standard,
          CandidateFontScale.allCases.map(\.rawValue) == [80, 100, 120, 140, 160] else { return false }
    for scale in CandidateFontScale.allCases {
        let palette = CandidatePalette(settings: [CandidateFontScale.setting: String(scale.rawValue)])
        guard palette.fontScale == scale,
              abs(scale.font.pointSize - NSFont.systemFontSize * scale.factor) < 0.01,
              abs(scale.numberFont.pointSize - (NSFont.smallSystemFontSize - 1) * scale.factor) < 0.01,
              abs(scale.widthFont.pointSize - NSFont.smallSystemFontSize * scale.factor) < 0.01,
              scale.rowHeight == ceil(22 * scale.factor), scale.numberWidth == ceil(14 * scale.factor) else { return false }
    }
    guard let controller = Bundle.main.object(forInfoDictionaryKey: "InputMethodServerControllerClass") as? String,
          NSClassFromString(controller) === LocalIMEController.self,
          Romaji.kana("konnnichiha", finalize: true) == "こんにちは",
          Romaji.kana("konnichiha", finalize: true, reuseSecondN: true) == "こんにちは",
          Romaji.kana("gakkou", finalize: true) == "がっこう",
          Romaji.kana("kin'en", finalize: true) == "きんえん",
          Romaji.kana("shinkansen", finalize: true) == "しんかんせん" else { return false }

    let kanaCases = [
        ("jye", "じぇ"), ("je", "じぇ"), ("zye", "じぇ"), ("jixe", "じぇ"),
        ("she", "しぇ"), ("sye", "しぇ"), ("che", "ちぇ"), ("tye", "ちぇ"), ("cye", "ちぇ"),
        ("thi", "てぃ"), ("dhi", "でぃ"), ("dwu", "どぅ"), ("tse", "つぇ"), ("whe", "うぇ"),
        ("dye", "ぢぇ"), ("vye", "ゔぇ"), ("le", "ぇ"), ("ltsu", "っ"),
        ("jyenere-ta-", "じぇねれーたー"), ("jjye", "っじぇ"), ("an'i", "あんい"), ("anni", "あんい"),
    ]
    for (keys, expected) in kanaCases {
        var input = Composition()
        for key in keys { guard input.append(key) else { return false } }
        guard input.markedText == expected, input.commit() == expected else { return false }
    }

    var typo = Composition()
    for key in "nihogno" { guard typo.append(key) else { return false } }
    guard let typoRequest = typo.beginConversion(), let typoCandidates = typoRequest.localCandidates,
          typo.finishConversion(typoRequest, candidates: typoCandidates), typo.candidates.first == "nihogno" else { return false }
    if Bundle.main.url(forResource: "words", withExtension: "sqlite3", subdirectory: "ja-lexicon") != nil {
        guard typoCandidates.dropFirst().prefix(4).contains("日本語"), typo.cancelConversion(),
              typo.markedText == "にほgの", let retry = typo.beginConversion(), let retryCandidates = retry.localCandidates,
              typo.finishConversion(retry, candidates: retryCandidates), typo.selectCandidate("日本語"),
              typo.choicesToLearn(.selected).isEmpty, typo.commit() == "日本語" else { return false }
    } else {
        guard typoCandidates == ["nihogno"], typo.commit() == "nihogno" else { return false }
    }
    for key in "nihongo" { guard typo.append(key) else { return false } }
    guard let correct = typo.beginConversion(), correct.reading == "にほんご", correct.localCandidates == nil else { return false }

    let hasLexicon = Bundle.main.url(forResource: "words", withExtension: "sqlite3", subdirectory: "ja-lexicon") != nil
    for (keys, expected, primary) in [
        ("eig", "英語", ""), ("ego", "英語", "エゴ"), ("nihogo", "日本語", "に保護"),
        ("iego", "英語", "家語"), ("nihonggo", "日本語", "日本っ語"), ("eio", "英語", "栄夫"),
        ("knaji", "漢字", ""), ("touykou", "東京", ""), ("gkakou", "学校", ""),
    ] {
        var input = Composition()
        for key in keys { guard input.append(key) else { return false } }
        let original = input.markedText
        guard let request = input.beginConversion() else { return false }
        if let local = request.localCandidates {
            guard primary.isEmpty, input.finishConversion(request, candidates: local), input.candidate == keys else { return false }
        } else {
            guard !primary.isEmpty, input.finishConversion(request, candidates: [primary]) else { return false }
            let initial = input.candidates
            let corrections = request.correctionSuggestions()
            _ = input.addCorrections(corrections, for: request)
            guard input.candidates.prefix(initial.count).elementsEqual(initial), input.candidate == primary else { return false }
        }
        if hasLexicon {
            guard input.candidates.prefix(5).contains(expected), input.selectCandidate(expected),
                  input.choicesToLearn(.selected).isEmpty, input.cancelConversion(), input.markedText == original,
                  !input.addCorrections([expected], for: request), let retry = input.beginConversion() else { return false }
            let repeated = retry.localCandidates ?? retry.correctionSuggestions()
            guard repeated.contains(expected) else { return false }
        } else {
            guard !input.candidates.contains(expected), request.correctionSuggestions().isEmpty else { return false }
        }
    }

    for (keys, expected) in [("nan'nohito", "何の人"), ("otokonohito", "男の人")] {
        var input = Composition()
        for key in keys { guard input.append(key) else { return false } }
        guard let request = input.beginConversion(),
              let result = LocalConversion.primaryQueue.sync(execute: { try? LocalConversion.primary(for: request) }),
              result.primary.text == expected, input.finishConversion(request, candidates: [result.primary.text]),
              input.commit() == expected else { return false }
    }

    for (keys, reading, alternate, spellings) in [
        ("koukannyou", "こうかんよう", "こうかんにょう", ["交換尿", "交換用"]),
        ("anni", "あんい", "あんに", ["安易"]),
        ("shinnyuu", "しんゆう", "しんにゅう", ["親友"]),
        ("kennyou", "けんよう", "けんにょう", ["検尿", "兼用"]),
    ] {
        var input = Composition()
        for key in keys { guard input.append(key) else { return false } }
        guard input.markedText == reading, let ambiguous = input.beginConversion(), ambiguous.reading == reading,
              ambiguous.alternateReading == alternate,
              let result = LocalConversion.primaryQueue.sync(execute: { try? LocalConversion.primary(for: ambiguous) }),
              let other = result.alternate, input.finishConversion(ambiguous, candidates: [result.primary.text, other], alternateCandidate: other),
              input.candidates.first == result.primary.text else { return false }
        if !Set(input.candidates).isSuperset(of: spellings) {
            let expanded = (try? LocalConversion.alternateAlternatives(after: result.primary)) ?? []
            _ = input.addAlternatives([], for: ambiguous, alternate: expanded)
        }
        guard Set(input.candidates).isSuperset(of: spellings), let expected = spellings.last,
              input.selectCandidate(expected), input.commit() == expected else { return false }
    }
    var composition = Composition()
    for key in "kennyou" { guard composition.append(key) else { return false } }
    guard composition.togglePreeditReading(), composition.markedText == "けんにょう",
          let revised = composition.beginConversion(), revised.reading == "けんにょう", revised.alternateReading == "けんよう",
          composition.cancelConversion(), composition.markedText == "けんにょう",
          composition.togglePreeditReading(), composition.commit() == "けんよう" else { return false }
    for (keys, expected) in [("annni", "あんに"), ("shinnnyou", "しんにょう"), ("kennnyou", "けんにょう"),
                             ("zannnyou", "ざんにょう"), ("ken'nyou", "けんにょう"), ("ken'you", "けんよう")] {
        for key in keys { guard composition.append(key) else { return false } }
        guard composition.markedText == expected, !composition.togglePreeditReading(),
              let request = composition.beginConversion(), request.reading == expected, request.alternateReading == nil else {
            return false
        }
        composition.cancel()
    }
    for key in "koukannyouwo" { guard composition.append(key) else { return false } }
    guard composition.markedText == "こうかんようを", composition.commit() == "こうかんようを" else { return false }
    for key in "koukan'you" { guard composition.append(key) else { return false } }
    guard let exact = composition.beginConversion(), exact.reading == "こうかんよう", exact.alternateReading == nil else { return false }
    composition.cancel()
    for key in "jye" { guard composition.append(key) else { return false } }
    guard let extendedKana = composition.beginConversion(), extendedKana.reading == "じぇ",
          composition.finishConversion(extendedKana, candidates: ["ジェ"]),
          composition.candidates.contains("jye"), composition.commit() == "ジェ" else { return false }
    for key in "henkannnotesuto" {
        guard composition.append(key) else { return false }
    }
    guard composition.markedText == "へんかんのてすと",
          let obsolete = composition.beginConversion(),
          composition.beginConversion() == nil else { return false }
    composition.backspace()
    guard !composition.finishConversion(obsolete, candidates: ["古い候補"]),
          composition.markedText == "へんかんのてす",
          composition.append("t"), composition.append("o"),
          let failure = composition.beginConversion(),
          composition.finishConversion(failure, candidates: []),
          composition.markedText == "へんかんのてすと",
          let request = composition.beginConversion() else { return false }

    let primary = LocalConversion.primaryQueue.sync { try? LocalConversion.primary(for: request.reading) }
    guard let primary, primary.text == "変換のテスト",
          composition.finishConversion(request, candidates: [primary.text]),
          composition.markedText == "変換のテスト",
          composition.candidates.contains("ヘンカンノテスト"),
          composition.selectCandidate("へんかんのてすと"),
          composition.commit() == "へんかんのてすと", composition.isEmpty else { return false }

    let speed = LocalConversion.primaryQueue.sync { try? LocalConversion.primary(for: "はやくなる") }
    guard speed?.text == "速くなる" else { return false }
    let counter = LocalConversion.primaryQueue.sync { try? LocalConversion.primary(for: "かい", context: "今日で三") }
    guard let counter, counter.text == "回",
          let alternatives = try? LocalConversion.alternatives(for: "かい", after: counter),
          alternatives.contains("回") else { return false }
    let screen = LocalConversion.primaryQueue.sync {
        try? LocalConversion.primary(for: "うつる", context: "画面に")
    }
    let model = (try? LocalConversion.settingsSnapshot()["Model"]) ?? LocalConversion.defaultModel
    guard let screen, (model == "jinen-v2-xsmall" || screen.text == "映る"),
          let homophones = try? LocalConversion.alternatives(for: "うつる", context: "画面に", after: screen),
          Set(homophones + [screen.text]).isSuperset(of: ["映る", "移る", "写る"]) else { return false }

    for (keys, reading, expected) in [("shikou", "しこう", "試行"), ("saishikou", "さいしこう", "再試行")] {
        var input = Composition()
        for key in keys { guard input.append(key) else { return false } }
        guard let request = input.beginConversion(), request.reading == reading,
              let first = LocalConversion.primaryQueue.sync(execute: { try? LocalConversion.primary(for: request.modelReading) }),
              input.finishConversion(request, candidates: [first.text]),
              let alternatives = try? LocalConversion.alternatives(for: request.modelReading, after: first) else { return false }
        _ = input.addAlternatives(alternatives, for: request)
        guard input.candidates.first == first.text, input.candidates.filter({ $0 == expected }).count == 1,
              input.selectCandidate(expected), input.commit() == expected else { return false }
    }

    if hasLexicon {
        let spellings = ["検討", "健闘", "見当", "剣闘", "献灯", "拳闘", "兼頭", "軒灯", "見藤", "賢答"]
        for keys in ["kentou", "kenntou"] {
            var input = Composition()
            for key in keys { guard input.append(key) else { return false } }
            guard let request = input.beginConversion(), request.reading == "けんとう",
                  request.correctionSuggestions().isEmpty,
                  let first = LocalConversion.primaryQueue.sync(execute: { try? LocalConversion.primary(for: request.modelReading) }),
                  input.finishConversion(request, candidates: [first.text]),
                  let alternatives = try? LocalConversion.alternatives(for: request.modelReading, after: first) else { return false }
            _ = input.addAlternatives(alternatives, for: request)
            guard input.candidates.first == first.text, Set(input.candidates).isSuperset(of: spellings),
                  input.selectCandidate("拳闘"), input.commit() == "拳闘" else { return false }
        }
        if Bundle.main.url(forResource: "student", withExtension: "mlmodelc", subdirectory: "typo-decision") != nil {
            var typo = Composition()
            for key in "nihogo" { guard typo.append(key) else { return false } }
            guard let request = typo.beginConversion(context: { "授業では毎日" }) else { return false }
            let pool = request.correctionPool(excluding: ["に保護"])
            let preferred = TypoDecision.preferred(context: request.context, original: "に保護", pool: pool)
            guard preferred.first == "日本語",
                  typo.finishConversion(request, candidates: ["に保護"]),
                  typo.addAlternatives(["二保護"], for: request),
                  typo.addCorrections(preferred + pool.candidates, for: request, limit: 30),
                  typo.candidate == "に保護", let ordinaryIndex = typo.candidates.firstIndex(of: "二保護"),
                  let correctionIndex = typo.candidates.firstIndex(of: "日本語"), ordinaryIndex < correctionIndex,
                  typo.selectCandidate("日本語"), typo.choicesToLearn(.selected).isEmpty,
                  typo.cancelConversion(), !typo.addCorrections(pool.candidates, for: request) else { return false }
            var normal = Composition()
            for key in "kentou" { guard normal.append(key) else { return false } }
            guard let correct = normal.beginConversion(context: { "ボクシングの競技で" }),
                  !correct.correctionPool(excluding: ["検討"]).candidates.contains("拳闘"),
                  TypoDecision.preferred(context: correct.context, original: "検討",
                                         pool: correct.correctionPool(excluding: ["検討"])).isEmpty else { return false }
            var all = Composition()
            for key in "zennkenn" { guard all.append(key) else { return false } }
            guard let allRequest = all.beginConversion(context: { "今回の" }), allRequest.reading == "ぜんけん" else { return false }
            let allPool = allRequest.correctionPool(excluding: ["全件"])
            guard allPool.normalSpellings.contains("全件"), allPool.candidates.contains("前年"),
                  TypoDecision.preferred(context: allRequest.context, original: "全件", pool: allPool).isEmpty,
                  all.finishConversion(allRequest, candidates: ["全件"]), all.candidate == "全件" else { return false }
            // Isolate the learning guard from the dictionary guard with a pool
            // in which the decision model would otherwise promote a correction.
            let unprotected = CorrectionPool(groups: allPool.groups, excluding: ["全件"])
            guard TypoDecision.preferred(context: allRequest.context, original: "全件", pool: unprotected).first == "前年",
                  TypoDecision.preferred(context: allRequest.context, original: "全件", pool: unprotected,
                                         hasLearnedPreference: true).isEmpty else { return false }
            // A correction remains an optional candidate even when the decision
            // model is confident about a different reading.
            for (keys, primary, suggested) in [("itte", "言って", "一定"), ("hasanda", "挟んだ", "狭田"),
                                                ("mougenkai", "もう限界", "無限回")] {
                var input = Composition()
                for key in keys { guard input.append(key) else { return false } }
                guard let request = input.beginConversion(), input.finishConversion(request, candidates: [primary]),
                      input.addCorrections([suggested], for: request), input.candidate == primary,
                      input.selectCandidate(suggested), input.choicesToLearn(.selected).isEmpty else { return false }
            }
            var literal = Composition()
            for key in "nihogno" { guard literal.append(key) else { return false } }
            guard let request = literal.beginConversion(), let local = request.localCandidates,
                  literal.deferMovement(by: 1), literal.finishConversion(request, candidates: Array(local.prefix(1)),
                                                                         initialCorrections: Array(local.dropFirst())),
                  literal.candidates.first == "nihogno", literal.candidate == local.dropFirst().first,
                  literal.choicesToLearn(.selected).isEmpty else { return false }
        }
    }

    for key in "kan" {
        guard composition.append(key) else { return false }
    }
    guard let canceled = composition.beginConversion(), canceled.reading == "かん" else { return false }
    composition.cancel()
    guard composition.isEmpty, !composition.finishConversion(canceled, candidates: ["漢"]) else { return false }

    guard composition.append("a"), let moved = composition.beginConversion(),
          composition.deferMovement(by: -1), composition.deferMovement(by: -1),
          composition.finishConversion(moved, candidates: ["亜"]),
          composition.commit() == "ア",
          composition.append("a"), let numbered = composition.beginConversion(),
          composition.deferCommit(at: 4),
          composition.finishConversion(numbered, candidates: ["亜"]),
          composition.addAlternatives(["阿"], for: numbered), composition.resolveNumber(),
          composition.commit() == "阿" else { return false }

    for key in "kan" {
        guard composition.append(key) else { return false }
    }
    guard let restored = composition.beginConversion(),
          composition.deferCommit(), composition.commitWhenReady,
          composition.finishConversion(restored, candidates: ["缶"]),
          composition.candidates == ["缶", "かん", "カン", "kan"],
          composition.selectCandidate(at: 1), composition.candidate == "かん",
          composition.addAlternatives(["勘", "缶"], for: restored),
          composition.candidates == ["缶", "かん", "カン", "kan", "勘"],
          composition.moveCandidate(by: 1) == "カン",
          composition.moveCandidate(by: -1) == "かん" else { return false }
    composition.backspace()
    guard composition.markedText == "か", !composition.commitWhenReady,
          !composition.addAlternatives(["勘"], for: restored) else { return false }
    composition.backspace()
    guard composition.markedText.isEmpty, composition.isEmpty else { return false }

    guard composition.appendLiteral("123"), let number = composition.beginConversion(),
          number.localCandidates == ["123", "１２３", "百二十三", "一二三"],
          composition.finishConversion(number, candidates: number.localCandidates ?? []),
          composition.selectCandidate(at: 2), composition.commit() == "百二十三",
          composition.appendLiteral("１０００５"), let wide = composition.beginConversion(numberWidth: .fullwidth),
          wide.localCandidates == ["１０００５", "10005", "一万五", "一〇〇〇五"],
          composition.finishConversion(wide, candidates: wide.localCandidates ?? []),
          composition.commit() == "１０００５" else { return false }

    for key in "google" { guard composition.append(key) else { return false } }
    guard let english = composition.beginConversion(), english.localCandidates == ["google"],
          composition.finishConversion(english, candidates: english.localCandidates ?? []),
          composition.setCharacterForms(true), composition.candidates.contains("GOOGLE"),
          composition.candidates.contains("ｇｏｏｇｌｅ"), composition.setCharacterForms(false),
          composition.commit() == "google" else { return false }

    guard composition.append("a"), composition.appendTrailingSymbol("？"),
          composition.markedText == "あ？", let question = composition.beginConversion(), question.reading == "あ",
          composition.finishConversion(question, candidates: ["亜"]), composition.markedText == "亜？",
          composition.appendTrailingSymbol("～"), composition.markedText == "亜？～" else { return false }
    composition.backspace()
    guard composition.candidate == "亜", composition.commit() == "亜？" else { return false }

    for key in "naze" {
        guard composition.append(key) else { return false }
    }
    guard composition.markedText == "なぜ",
          composition.appendPunctuation(","), composition.markedText == "なぜ、",
          composition.append("a"), composition.appendPunctuation("."),
          composition.commit() == "なぜ、あ。" else { return false }

    let punctuationCases: [(Character, [String])] = [(".", ["。", ".", "．"]), (",", ["、", ",", "，"])]
    for (key, forms) in punctuationCases {
        for form in forms {
            guard composition.appendPunctuation(key), let request = composition.beginConversion(),
                  request.localCandidates == forms, composition.finishConversion(request, candidates: forms),
                  composition.selectCandidate(form), composition.commit() == form else { return false }
        }
    }

    let widthCases: [(String, CandidateWidth?)] = [
        ("＠", .fullwidth), ("@", .halfwidth), ("「」", .fullwidth), ("[]", .halfwidth),
        ("。", .fullwidth), (".", .halfwidth), ("．", .fullwidth), ("｢｣", .halfwidth),
        ("１２３", .fullwidth), ("123", .halfwidth), ("Ｇｏｏｇｌｅ", .fullwidth), ("Google", .halfwidth),
        ("百二十三", nil), ("かな", nil), ("カタカナ", nil), ("！！?", nil), ("入力＠", nil),
    ]
    guard widthCases.allSatisfy({ CandidateWidth($0.0) == $0.1 }),
          CandidateWidth("ガ", includesKatakana: true) == .fullwidth,
          CandidateWidth("ｶﾞ", includesKatakana: true) == .halfwidth else { return false }

    for (key, wide) in zip("!@#$%^&?(){}:", "！＠＃＄％＾＆？（）｛｝：") {
        guard KeyboardSymbol.fullwidth(key) == wide, composition.appendTrailingSymbol(wide),
              let symbol = composition.beginConversion(), symbol.localCandidates == [String(wide), String(key)],
              composition.finishConversion(symbol, candidates: symbol.localCandidates ?? []),
              composition.selectCandidate(at: 1), composition.commit() == String(key) else { return false }
    }
    guard composition.appendTrailingSymbol("！"), composition.appendTrailingSymbol("？"),
          let symbolRun = composition.beginConversion(), symbolRun.localCandidates == ["！？", "!?"],
          composition.cancelConversion(), composition.markedText == "！？", composition.commit() == "！？" else { return false }
    let symbolCases: [(Character, [String])] = [
        ("[", ["「", "[", "『", "［", "｢"]), ("]", ["」", "]", "』", "］", "｣"]),
        ("/", ["・", "/", "／"]), ("~", ["～", "~", "〜"]),
        ("<", ["＜", "<", "〈", "《"]), (">", ["＞", ">", "〉", "》"]),
    ]
    for (key, forms) in symbolCases {
        for form in forms {
            guard let symbol = KeyboardSymbol.fullwidth(key), String(symbol) == forms[0],
                  composition.appendTrailingSymbol(symbol), composition.markedText == forms[0],
                  let request = composition.beginConversion(), request.localCandidates == forms,
                  composition.finishConversion(request, candidates: forms), composition.selectCandidate(form),
                  composition.commit() == form else { return false }
        }
    }
    for (count, ellipsis) in [(2, "‥"), (3, "…")] {
        for _ in 0..<count {
            guard composition.appendPunctuation(".") else { return false }
        }
        guard let request = composition.beginConversion(), let forms = request.localCandidates,
              forms.last == ellipsis, composition.finishConversion(request, candidates: forms),
              composition.selectCandidate(ellipsis), composition.commit() == ellipsis else { return false }
    }
    guard runReportPromptSelfTest() else { return false }
    guard KeyboardSymbol.fullwidth("｢") == "「", KeyboardSymbol.fullwidth("｣") == "」",
          composition.appendTrailingSymbol("「"), composition.appendTrailingSymbol("」"),
          let brackets = composition.beginConversion(), brackets.localCandidates == ["「」", "[]", "『』", "［］", "｢｣"],
          composition.finishConversion(brackets, candidates: brackets.localCandidates ?? []),
          composition.selectCandidate("『』"), composition.commit() == "『』" else { return false }
    guard composition.appendTrailingSymbol("「"), composition.append("k"), composition.append("a"),
          composition.append("n"), composition.append("a"), composition.appendTrailingSymbol("」"),
          composition.markedText == "「かな」", let quoted = composition.beginConversion(), quoted.reading == "かな",
          composition.finishConversion(quoted, candidates: ["仮名"]), composition.commit() == "「仮名」" else { return false }
    guard composition.append("a"), composition.appendPunctuation(","), composition.append("i"),
          composition.appendPunctuation("."), let punctuated = composition.beginConversion(),
          punctuated.localCandidates == nil, composition.finishConversion(punctuated, candidates: ["亜、伊"]),
          composition.candidates.prefix(3).elementsEqual(["亜、伊。", "亜,伊.", "亜，伊．"]),
          composition.addAlternatives(["阿、意｡"], for: punctuated),
          composition.candidates.contains("阿、意。"), composition.selectCandidate("亜,伊."),
          composition.commit() == "亜,伊." else { return false }

    let mixedPunctuation = PunctuationPreferences(period: .halfwidth, comma: .fullwidth)
    guard composition.appendPunctuation(",", preferences: mixedPunctuation), composition.markedText == "，",
          let customComma = composition.beginConversion(punctuation: mixedPunctuation),
          customComma.localCandidates == ["，", "、", ","],
          composition.finishConversion(customComma, candidates: customComma.localCandidates ?? []),
          composition.commit() == "，", composition.append("a"),
          composition.appendPunctuation(",", preferences: mixedPunctuation), composition.append("i"),
          composition.appendPunctuation(".", preferences: mixedPunctuation), composition.markedText == "あ，い.",
          let mixedSentence = composition.beginConversion(punctuation: mixedPunctuation), mixedSentence.modelReading == "あ、い。",
          composition.finishConversion(mixedSentence, candidates: ["亜、伊。"]),
          composition.candidates.prefix(4).elementsEqual(["亜，伊.", "亜、伊。", "亜,伊.", "亜，伊．"]),
          composition.commit() == "亜，伊." else { return false }

    guard composition.append("n"), composition.append("a") else { return false }
    guard let pending = composition.beginConversion(), composition.deferCommit() else { return false }
    composition.backspace()
    guard composition.isEmpty, !composition.commitWhenReady,
          !composition.finishConversion(pending, candidates: ["名"]),
          composition.appendLiteral("IME"), composition.append("h"), composition.append("a"),
          let mixed = composition.beginConversion(context: { "直前の文字" }),
          mixed.prefix == "IME", mixed.reading == "は", mixed.context == "直前の文字IME",
          composition.finishConversion(mixed, candidates: ["派"]), composition.markedText == "IME派",
          composition.commit() == "IME派" else { return false }

    for (keys, prefix, reading, converted) in [("vpnkitta", "vpn", "きった", "切った"),
                                               ("svntukau", "svn", "つかう", "使う"),
                                               ("vpkitta", "vp", "きった", "切った"),
                                               ("dnskitta", "dns", "きった", "切った"),
                                               ("httpkitta", "http", "きった", "切った"),
                                               ("vpnnihongo", "vpn", "にほんご", "日本語")] {
        for key in keys { guard composition.append(key) else { return false } }
        guard composition.markedText == prefix + reading,
              let request = composition.beginConversion(context: { "直前の文字" }),
              request.prefix == prefix, request.reading == reading, request.context == "直前の文字" + prefix,
              request.localCandidates == nil, request.typoKeys == nil,
              composition.finishConversion(request, candidates: [converted]),
              composition.markedText == prefix + converted, composition.candidates.contains(keys),
              composition.commit() == prefix + converted else { return false }
    }
    for key in "vpn" { guard composition.append(key) else { return false } }
    guard composition.markedText == "vpn", composition.commit() == "vpn" else { return false }
    for key in "vpnkitta" { guard composition.append(key) else { return false } }
    guard let request = composition.beginConversion(), composition.finishConversion(request, candidates: ["切った"]),
          composition.cancelConversion(), composition.markedText == "vpnきった",
          let retry = composition.beginConversion(), retry.prefix == "vpn", retry.reading == "きった",
          composition.finishConversion(retry, candidates: ["切った"]), composition.commit() == "vpn切った" else { return false }
    for keys in ["shtemukae", "tsgu", "tsguu", "sysin", "sykaen", "znmenn", "znkousha", "hnmenn", "hntai"] {
        for key in keys { guard composition.append(key) else { return false } }
        guard let request = composition.beginConversion(), request.localCandidates?.first == keys,
              request.typoKeys == keys else { return false }
        composition.cancel()
    }

    for key in "utsuru" { guard composition.append(key) else { return false } }
    guard let learning = composition.beginConversion(context: { "次の席に" }),
          composition.finishConversion(learning, candidates: ["映る", "移る"]),
          composition.choicesToLearn(.selected).isEmpty,
          composition.choicesToLearn(.confirmedByReturn) == [CandidateSelection(candidate: LearnedCandidate(reading: "うつる", text: "映る"),
                                                                               context: "次の席に")],
          composition.moveCandidate(by: 1) == "移る",
          composition.choicesToLearn(.selected) == [CandidateSelection(candidate: LearnedCandidate(reading: "うつる", text: "移る"),
                                                            context: "次の席に")],
          composition.cancelConversion(), composition.choicesToLearn(.selected).isEmpty,
          composition.commit() == "うつる" else { return false }

    guard composition.appendLiteral("😀") else { return false }
    for key in "kananihongo" {
        guard composition.append(key) else { return false }
    }
    guard let whole = composition.beginConversion(), whole.reading == "かなにほんご",
          composition.appendTrailingSymbol("？") else { return false }
    var shortened = whole
    for _ in 0..<4 {
        guard let next = composition.resizeConversionRange(by: -1) else { return false }
        shortened = next
    }
    guard shortened.reading == "かな", !composition.finishConversion(whole, candidates: ["古い候補"]),
          composition.finishConversion(shortened, candidates: ["仮名", "かな"]),
          composition.activeSelection == NSRange(location: 2, length: 2), composition.markedText == "😀仮名にほんご？",
          composition.conversionClauses == [NSRange(location: 2, length: 2), NSRange(location: 4, length: 4)],
          let segment = composition.activeConversionSegment, segment.number == 1, segment.count == 2, segment.reading == "かな",
          let right = composition.moveConversionFocus(by: 1), right.reading == "にほんご", right.context == "😀仮名",
          let split = composition.resizeConversionRange(by: -1), split.reading == "にほん",
          composition.finishConversion(split, candidates: ["日本"]), composition.markedText == "😀仮名日本ご？",
          let merged = composition.resizeConversionRange(by: 1), merged.reading == "にほんご",
          composition.finishConversion(merged, candidates: ["日本語"]),
          let left = composition.moveConversionFocus(by: -1), left.reading == "かな",
          composition.finishConversion(left, candidates: ["佳奈"]), composition.candidate == "仮名",
          composition.commit() == "😀仮名日本語？" else { return false }

    for key in "kana" { guard composition.append(key) else { return false } }
    guard composition.beginConversion() != nil, let split = composition.resizeConversionRange(by: -1),
          composition.cancelConversion(), composition.activeSelection == nil, composition.markedText == "かな",
          !composition.finishConversion(split, candidates: ["可"]) else { return false }
    return composition.commit() == "かな" && composition.isEmpty
}

if let command = CommandLine.arguments.dropFirst().first, ["dictionary", "mcp"].contains(command) {
    exit(AgentDictionaryCommands.execute(Array(CommandLine.arguments.dropFirst())))
}

if CommandLine.arguments.dropFirst().first == "--self-test" {
    let passed = runSelfTest()
    print(passed ? "Composition and bundled conversion passed." : "Composition or bundled conversion failed.")
    exit(passed ? EXIT_SUCCESS : EXIT_FAILURE)
}

if CommandLine.arguments.dropFirst().first == "--settings" {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    DispatchQueue.main.async { SettingsWindow.shared.present() }
    app.run()
    exit(EXIT_SUCCESS)
}

let bundle = Bundle.main
guard let connectionName = bundle.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String,
      let bundleIdentifier = bundle.bundleIdentifier,
      let server = IMKServer(name: connectionName, bundleIdentifier: bundleIdentifier) else {
    fputs("\(SettingsWindow.appName): InputMethodKit server initialization failed.\n", stderr)
    exit(EXIT_FAILURE)
}

withExtendedLifetime(server) {
    InterfaceLanguage.observeChanges()
    CandidateHistory.observePreeditChanges()
    LocalConversion.primaryQueue.async {
        LocalConversion.preparePrimary()
    }
    LocalConversion.alternativesQueue.async {
        TypoDecision.prepare()
    }
    NSApplication.shared.run()
}
