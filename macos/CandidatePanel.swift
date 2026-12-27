import AppKit

struct CandidateListLayout: Equatable {
    static let groupSize = Composition.primaryCandidateCount
    enum Category: Int, CaseIterable {
        case script, conversion, supplement

        var titleKey: String {
            switch self {
            case .script: return "candidates.script"
            case .conversion: return "candidates.conversion"
            case .supplement: return "candidates.supplement"
            }
        }
    }

    let count: Int
    let expanded: Bool
    let canExpand: Bool
    let formsStart: Int
    let groups: [[Int]]
    let cursors: [Int]
    let active: Int

    init(candidates: [String], selection: Int, expanded: Bool, supplements: Set<String> = [],
         remembered: [Int: Int] = [:], forms: Bool = false, preferredColumn: Int? = nil) {
        count = candidates.count
        canExpand = !forms && candidates.count > Self.groupSize
        self.expanded = expanded && canExpand
        formsStart = forms ? selection / Self.groupSize * Self.groupSize : 0
        guard self.expanded else {
            groups = []
            cursors = []
            active = 0
            return
        }
        var buckets = [Array(0..<Self.groupSize)] + [[Int]](repeating: [], count: Category.allCases.count)
        // The script column is an index of all spellings, including ranked hits.
        for (index, word) in candidates.enumerated() {
            let category: Category
            if word.unicodeScalars.allSatisfy({ scalar in
                switch scalar.value {
                case 0x20...0x7E, 0x30A0...0x30FF, 0xFF01...0xFF9F, 0x3099...0x309A: return true
                default: return false
                }
            }) {
                category = .script
            } else {
                guard index >= Self.groupSize else { continue }
                category = supplements.contains(word) ? .supplement : .conversion
            }
            buckets[category.rawValue + 1].append(index)
        }
        for column in buckets.indices.dropFirst() {
            buckets[column].sort { candidates[$0].unicodeScalars.lexicographicallyPrecedes(candidates[$1].unicodeScalars) }
        }
        groups = buckets
        if let preferredColumn, buckets.indices.contains(preferredColumn), buckets[preferredColumn].contains(selection) {
            active = preferredColumn
        } else {
            active = buckets.firstIndex { $0.contains(selection) } ?? 0
        }
        let focus = active
        cursors = buckets.enumerated().map { column, items in
            if column == focus { return items.firstIndex(of: selection) ?? 0 }
            return items.firstIndex(of: remembered[column] ?? -1) ?? 0
        }
    }

    var columns: Int { expanded ? groups.count : 1 }
    var rows: Int { expanded ? expandedRows : min(count - formsStart, Self.groupSize) }
    var expandedRows: Int {
        return Self.groupSize + 1
    }

    func heading(_ column: Int, language: InterfaceLanguage) -> String {
        if column == 0 { return language.text("candidates.primary") }
        let title = language.text(Category.allCases[column - 1].titleKey)
        let pages = (groups[column].count + Self.groupSize - 1) / Self.groupSize
        return pages > 1 ? "\(title)   \(cursors[column] / Self.groupSize + 1)/\(pages)" : title
    }

    func index(row: Int, column: Int) -> Int? {
        guard (0..<rows).contains(row), (0..<columns).contains(column) else { return nil }
        if !expanded { return formsStart + row }
        guard row > 0 else { return nil }
        let offset = cursors[column] / Self.groupSize * Self.groupSize + row - 1
        guard groups[column].indices.contains(offset) else { return nil }
        return groups[column][offset]
    }

    func position(of index: Int) -> (row: Int, column: Int) {
        if expanded, active > 0, groups[active][cursors[active]] == index {
            return (cursors[active] % Self.groupSize + 1, active)
        }
        if index < Self.groupSize { return (index + (expanded ? 1 : 0), 0) }
        guard expanded, let column = groups.firstIndex(where: { $0.contains(index) }),
              let offset = groups[column].firstIndex(of: index) else { return (index - formsStart, 0) }
        return (offset % Self.groupSize + 1, column)
    }

    func shortcut(_ digit: Int) -> Int {
        active == 0 ? formsStart + digit : index(row: digit + 1, column: active) ?? -1
    }

    func adjacentColumn(_ direction: Int) -> Int? {
        guard let column = adjacentColumnIndex(direction) else { return nil }
        return groups[column][cursors[column]]
    }

    func adjacentColumnIndex(_ direction: Int) -> Int? {
        guard expanded else { return nil }
        guard direction == -1 || direction == 1 else { return nil }
        var column = active + direction
        while groups.indices.contains(column) {
            if !groups[column].isEmpty { return column }
            column += direction
        }
        return nil
    }

    func step(by delta: Int) -> (column: Int, index: Int) {
        let offset = cursors[active] + delta
        if groups[active].indices.contains(offset) {
            return (active, groups[active][offset])
        }
        // Travel outwards on either side of the screen, skipping empty categories.
        let direction = delta > 0 ? 1 : -1
        let column = adjacentColumnIndex(direction) ?? (direction > 0 ? 0 : groups.lastIndex { !$0.isEmpty } ?? 0)
        let items = groups[column]
        return (column, direction > 0 ? items[0] : items[items.count - 1])
    }

    func nextGroup(from selection: Int, direction: Int) -> Int {
        guard expanded else { return min(count - 1, max(0, selection + direction * Self.groupSize)) }
        if active == 0 { return direction > 0 ? adjacentColumn(1) ?? selection : selection }
        guard !groups[active].isEmpty else { return selection }
        let target = cursors[active] + direction * Self.groupSize
        return groups[active][min(groups[active].count - 1, max(0, target))]
    }
}

enum CandidateTheme: String, CaseIterable {
    case system, facet, ledger, signal, atlas, studio, custom

    static let setting = "CandidateTheme"
    static let keySetting = "CandidateKeyColor"
    static let baseSetting = "CandidateBaseColor"

    var title: String { InterfaceLanguage.current.text("theme." + rawValue) }
}

enum CandidateFontScale: Int, CaseIterable {
    case small = 80, standard = 100, large = 120, larger = 140, largest = 160

    static let setting = "CandidateFontScale"

    init(settings: [String: String]) {
        self = settings[Self.setting].flatMap(Int.init).flatMap(Self.init(rawValue:)) ?? .standard
    }

    var title: String {
        let percentage = "\(rawValue)%"
        return self == .standard
            ? String.localizedStringWithFormat(InterfaceLanguage.current.text("settings.candidate_font_default"), percentage)
            : percentage
    }

    var factor: CGFloat { CGFloat(rawValue) / 100 }
    var font: NSFont { .systemFont(ofSize: NSFont.systemFontSize * factor) }
    var numberFont: NSFont { .monospacedDigitSystemFont(ofSize: (NSFont.smallSystemFontSize - 1) * factor, weight: .regular) }
    var widthFont: NSFont { .systemFont(ofSize: NSFont.smallSystemFontSize * factor) }
    var rowHeight: CGFloat { ceil(22 * factor) }
    var numberWidth: CGFloat { ceil(14 * factor) }
}

struct CandidatePalette {
    let theme: CandidateTheme
    let key: NSColor
    let base: NSColor
    let fontScale: CandidateFontScale

    init(settings: [String: String], appearance: NSAppearance? = NSApp?.effectiveAppearance) {
        theme = settings[CandidateTheme.setting].flatMap(CandidateTheme.init(rawValue:)) ?? .system
        fontScale = CandidateFontScale(settings: settings)
        let dark = appearance?.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        switch theme {
        case .system:
            key = .selectedContentBackgroundColor
            base = .textBackgroundColor
        // Accent and content colors from Runfacet's named themes.
        case .facet:
            key = Self.color(dark ? "#7046C8" : "#5736B6")!
            base = Self.color(dark ? "#171423" : "#F3F2FA")!
        case .ledger:
            key = Self.color(dark ? "#8C542D" : "#794827")!
            base = Self.color(dark ? "#201A15" : "#F5EFE5")!
        case .signal:
            key = Self.color(dark ? "#2162AC" : "#1555A5")!
            base = Self.color(dark ? "#111923" : "#EAF0F6")!
        case .atlas:
            key = Self.color(dark ? "#156F5B" : "#136553")!
            base = Self.color(dark ? "#101F1C" : "#EAF3EF")!
        case .studio:
            key = Self.color(dark ? "#964583" : "#843E7A")!
            base = Self.color(dark ? "#221823" : "#F6EEF4")!
        case .custom:
            key = Self.color(settings[CandidateTheme.keySetting]) ?? Self.color("#285DB5")!
            base = Self.color(settings[CandidateTheme.baseSetting]) ?? Self.color("#F7F7F9")!
        }
    }

    var text: NSColor { theme == .system ? .labelColor : Self.foreground(on: base) }
    var selectedText: NSColor { theme == .system ? .alternateSelectedControlTextColor : Self.foreground(on: key) }

    static func color(_ value: String?) -> NSColor? {
        guard let value, value.count == 7, value.first == "#", let rgb = UInt32(value.dropFirst(), radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static func hex(_ color: NSColor) -> String? {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        return String(format: "#%02X%02X%02X", Int((rgb.redComponent * 255).rounded()),
                      Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
    }

    private static func foreground(on color: NSColor) -> NSColor {
        guard let rgb = color.usingColorSpace(.sRGB) else { return .labelColor }
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.179 ? .black : .white
    }
}

final class CandidatePanel: NSPanel, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let separators = CandidateListLayout.Category.allCases.map { _ in CandidateColumnSeparator() }
    private var dividerPositions: [NSLayoutConstraint] = []
    private(set) var expandsLeft = false
    private let reportButton = NSButton(title: "", target: nil, action: nil)
    private let expandButton = NSButton(title: "", target: nil, action: nil)
    private let formsButton = NSButton(title: "", target: nil, action: nil)
    private let actionBackground = NSView()
    private lazy var actions = NSStackView(views: [expandButton, formsButton])
    private var reportHeight: NSLayoutConstraint?
    private var actionsHeight: NSLayoutConstraint?
    private var expandWidth: NSLayoutConstraint?
    private let header = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: 0, height: 22))
    private var font = CandidateFontScale.standard.font
    private var numberFont = CandidateFontScale.standard.numberFont
    private var widthFont = CandidateFontScale.standard.widthFont
    private var candidates: [String] = []
    private var widths: [CandidateWidth?] = []
    private var includesKatakanaWidths = false
    private var layout = CandidateListLayout(candidates: [], selection: 0, expanded: false)
    private var selection = 0
    private var palette = CandidatePalette(settings: [:])
    private var actionTitle: String?
    private var captionTitle: String?
    private var reportTitle: String?
    private var language = InterfaceLanguage.current
    private var preferredWidth: CGFloat = 112
    private var sideWidth: CGFloat = 0
    private let onChoose: (Int) -> Void
    var onExpand: (() -> Void)?
    var onForms: (() -> Void)?
    var onReport: (() -> Void)?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(onChoose: @escaping (Int) -> Void) {
        self.onChoose = onChoose
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .popUpMenu
        hidesOnDeactivate = false
        worksWhenModal = true
        hasShadow = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        table.addTableColumn(NSTableColumn(identifier: .init("candidate-0")))
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.allowsColumnResizing = false
        table.headerView = nil
        table.style = .plain
        table.rowHeight = CandidateFontScale.standard.rowHeight
        table.intercellSpacing = .init(width: 0, height: 1)
        table.selectionHighlightStyle = .none
        table.setAccessibilityLabel(language.text("candidates.title"))
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(chooseClickedCell)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false

        for button in [expandButton, formsButton, reportButton] {
            button.refusesFirstResponder = true
            button.bezelStyle = .inline
            button.target = self
            button.isHidden = true
        }
        expandButton.action = #selector(expandClicked)
        formsButton.action = #selector(formsClicked)
        reportButton.action = #selector(reportClicked)
        actions.orientation = .horizontal
        actions.distribution = .fill
        actions.spacing = 4
        actions.detachesHiddenViews = true
        let content = NSView()
        for view in [scroll, actionBackground, actions, reportButton] as [NSView] + separators {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        for divider in separators {
            divider.isHidden = true
            let x = divider.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor)
            dividerPositions.append(x)
            NSLayoutConstraint.activate([
                x, divider.widthAnchor.constraint(equalToConstant: 1),
                divider.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
                divider.bottomAnchor.constraint(equalTo: scroll.contentView.bottomAnchor),
            ])
        }
        let actionHeight = actions.heightAnchor.constraint(equalToConstant: 0)
        actionsHeight = actionHeight
        let footer = reportButton.heightAnchor.constraint(equalToConstant: 0)
        reportHeight = footer
        NSLayoutConstraint.activate([
            actionBackground.topAnchor.constraint(equalTo: actions.topAnchor),
            actionBackground.bottomAnchor.constraint(equalTo: actions.bottomAnchor),
            actionBackground.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            actionBackground.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: actions.topAnchor),
            actions.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4),
            actions.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -4),
            actions.bottomAnchor.constraint(equalTo: reportButton.topAnchor),
            reportButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4),
            reportButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
            reportButton.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            actionHeight, footer,
        ])
        contentView = content
    }

    func show(_ candidates: [String], selection: Int, near anchor: NSRect,
              expanded: Bool = false, palette: CandidatePalette = CandidatePalette(settings: [:]),
              action: String? = nil, caption: String? = nil, report: String? = nil, reportEnabled: Bool = true,
              includesKatakanaWidths: Bool = false, presentation: CandidateListLayout? = nil) {
        guard candidates.indices.contains(selection),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor.origin) }) ?? NSScreen.main else {
            hide()
            return
        }
        update(candidates, selection: selection, near: anchor, in: screen.visibleFrame.insetBy(dx: 4, dy: 4),
               expanded: expanded, palette: palette, action: action, caption: caption, report: report,
               reportEnabled: reportEnabled, includesKatakanaWidths: includesKatakanaWidths, presentation: presentation)
        if !isVisible { orderFrontRegardless() }
    }

    func update(_ candidates: [String], selection: Int, near anchor: NSRect, in area: NSRect,
                expanded: Bool = false, palette: CandidatePalette = CandidatePalette(settings: [:]),
                action: String? = nil, caption: String? = nil, report: String? = nil, reportEnabled: Bool = true,
                includesKatakanaWidths: Bool = false, presentation: CandidateListLayout? = nil) {
        guard candidates.indices.contains(selection) else { return }
        let newLayout = presentation ?? CandidateListLayout(candidates: candidates, selection: selection,
            expanded: expanded || selection >= CandidateListLayout.groupSize, forms: includesKatakanaWidths)
        let languageChanged = language != InterfaceLanguage.current
        if languageChanged {
            language = InterfaceLanguage.current
            table.setAccessibilityLabel(language.text("candidates.title"))
        }
        let captionChanged = captionTitle != caption
        if captionChanged {
            captionTitle = caption
            table.tableColumns.first?.title = caption ?? ""
            table.headerView = caption == nil ? nil : header
            header.needsDisplay = true
        }
        let scaleChanged = self.palette.fontScale != palette.fontScale
        let paletteChanged = self.palette.theme != palette.theme || self.palette.key != palette.key || self.palette.base != palette.base
        let rowsChanged = languageChanged || self.candidates != candidates || self.layout != newLayout
            || self.includesKatakanaWidths != includesKatakanaWidths || paletteChanged || scaleChanged
        let actionChanged = self.candidates.isEmpty || actionTitle != action || languageChanged
            || layout.canExpand != newLayout.canExpand || layout.expanded != newLayout.expanded
        let reportChanged = reportTitle != report
        let oldSelection = self.selection
        self.selection = selection
        self.palette = palette
        if scaleChanged {
            font = palette.fontScale.font
            numberFont = palette.fontScale.numberFont
            widthFont = palette.fontScale.widthFont
            table.rowHeight = palette.fontScale.rowHeight
        }
        backgroundColor = palette.base
        actionBackground.wantsLayer = true
        actionBackground.layer?.backgroundColor = bandColor.cgColor
        table.backgroundColor = palette.base
        for divider in separators {
            divider.color = palette.base.blended(withFraction: 0.18, of: palette.text) ?? .separatorColor
            divider.isHidden = !newLayout.expanded
        }
        scroll.backgroundColor = palette.base
        for button in [expandButton, formsButton, reportButton] { button.contentTintColor = palette.text }
        if reportChanged {
            reportTitle = report
            reportButton.title = report ?? ""
            reportButton.isHidden = report == nil
            reportHeight?.constant = report == nil ? 0 : 26
        }
        reportButton.isEnabled = reportEnabled
        if actionChanged {
            actionTitle = action
            let openTitle = language.text("candidates.expand")
            let closeTitle = language.text("candidates.collapse")
            expandButton.title = newLayout.expanded ? closeTitle : openTitle
            let buttonFont = expandButton.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
            let titleWidth = max(textWidth(openTitle, font: buttonFont), textWidth(closeTitle, font: buttonFont))
            if expandWidth == nil {
                expandWidth = expandButton.widthAnchor.constraint(equalToConstant: 0)
                expandWidth?.isActive = true
            }
            expandWidth?.constant = ceil(titleWidth) + 20
            expandButton.isHidden = !newLayout.canExpand
            formsButton.title = action ?? ""
            formsButton.isHidden = action == nil
            actionsHeight?.constant = newLayout.canExpand || action != nil ? 24 : 0
        }
        if rowsChanged {
            self.candidates = candidates
            self.includesKatakanaWidths = includesKatakanaWidths
            widths = candidates.map { CandidateWidth($0, includesKatakana: includesKatakanaWidths) }
            layout = newLayout
            while table.numberOfColumns < newLayout.columns {
                table.addTableColumn(NSTableColumn(identifier: .init("candidate-\(table.numberOfColumns)")))
            }
            while table.numberOfColumns > newLayout.columns, let last = table.tableColumns.last {
                table.removeTableColumn(last)
            }
        }
        if rowsChanged || captionChanged || reportChanged || actionChanged {
            let padding = 30 + palette.fontScale.numberWidth
            func measuredWidth(_ indices: Range<Int>, minimum: CGFloat) -> CGFloat {
                let longest = indices.map { i in
                    let annotation = widths[i].map { textWidth($0.annotation, font: widthFont) + 10 } ?? 0
                    return ceil(textWidth(candidates[i], font: font) + annotation) + padding
                }.max() ?? 0
                return min(max(minimum, longest), 420 * palette.fontScale.factor)
            }
            let end = min(layout.formsStart + CandidateListLayout.groupSize, candidates.count)
            let primary = measuredWidth(layout.formsStart..<end, minimum: 112)
            let otherWidths = [caption, report].compactMap { $0 }.map { textWidth($0, font: CandidateFontScale.standard.font) + 44 }
            let buttons = [expandButton, formsButton].filter { !$0.isHidden }
            let actionWidth = buttons.reduce(CGFloat(12)) { width, button in
                width + (button === expandButton ? expandWidth?.constant ?? 0 : button.intrinsicContentSize.width) + actions.spacing
            }
            preferredWidth = ceil(max(primary, otherWidths.max() ?? 0, actionWidth))
            sideWidth = layout.expanded ? measuredWidth(candidates.indices, minimum: 148 * palette.fontScale.factor) : 0
        }
        // Place the ranked list independently of the width and page of the extra candidates.
        let primaryWidth = min(preferredWidth, area.width)
        let primaryX = min(max(floor(anchor.minX), area.minX), area.maxX - primaryWidth)
        let right = area.maxX - primaryX - primaryWidth
        let left = primaryX - area.minX
        let sideCount = CGFloat(layout.columns - 1)
        let openLeft = layout.expanded && right < sideWidth * sideCount && left > right
        let directionChanged = expandsLeft != openLeft
        expandsLeft = openLeft
        let extra = floor(min(sideWidth * sideCount, max(0, openLeft ? left : right)))
        let width = primaryWidth + extra
        let x = openLeft ? primaryX - extra : primaryX
        let widthChanged = frame.width != width
        let rowHeight = CGFloat(layout.rows) * (table.rowHeight + table.intercellSpacing.height)
        let footerHeight: CGFloat = report == nil ? 0 : 26
        let actionHeight: CGFloat = layout.canExpand || action != nil ? 24 : 0
        let height = min(rowHeight + (table.headerView?.frame.height ?? 0) + footerHeight + actionHeight, area.height)
        // Allow for the extra row of category headings when opening above the caret.
        let reserve = layout.canExpand ? CGFloat(layout.expandedRows - layout.rows) * (table.rowHeight + table.intercellSpacing.height) : 0
        let below = anchor.minY - height - 2
        let top = below - reserve >= area.minY ? anchor.minY - 2 : anchor.maxY + 2 + height + reserve
        let y = min(max(top - height, area.minY), area.maxY - height)
        let nextFrame = NSRect(x: x, y: y, width: width, height: height)
        if frame != nextFrame { setFrame(nextFrame, display: true) }
        if rowsChanged || widthChanged || directionChanged || captionChanged || actionChanged || reportChanged {
            contentView?.layoutSubtreeIfNeeded()
            let available = scroll.contentSize.width
            let primary = min(primaryWidth, available)
            let side = floor((available - primary) / max(1, sideCount))
            var leading: CGFloat = 0
            for (i, column) in table.tableColumns.enumerated() {
                column.minWidth = 0
                column.maxWidth = max(1000, available)
                // Keep rounding differences in the final category, including when mirrored.
                let logical = logicalColumn(i)
                if logical == 0 {
                    column.width = primary
                } else if logical == layout.columns - 1 {
                    column.width = available - primary - side * (sideCount - 1)
                } else {
                    column.width = side
                }
                leading += column.width
                if i < dividerPositions.count { dividerPositions[i].constant = leading - 1 }
            }
            // Build the cells at their final widths. Newly added columns initially use
            // AppKit's default width, which can leave width badges beside short labels.
            if rowsChanged || widthChanged || directionChanged { table.reloadData() }
        }
        let position = layout.position(of: selection)
        table.selectRowIndexes(IndexSet(integer: position.row), byExtendingSelection: false)
        table.scrollRowToVisible(position.row)
        if !rowsChanged && !directionChanged {
            updateCell(at: oldSelection)
            updateCell(at: selection)
        }
    }

    private func logicalColumn(_ column: Int) -> Int {
        expandsLeft ? layout.columns - 1 - column : column
    }

    private func updateCell(at index: Int) {
        guard candidates.indices.contains(index) else { return }
        let position = layout.position(of: index)
        if let cell = table.view(atColumn: logicalColumn(position.column), row: position.row, makeIfNecessary: false) as? CandidateCellView {
            cell.apply(palette, selected: index == selection)
        }
    }

    func hide() {
        orderOut(nil)
        if !candidates.isEmpty {
            candidates.removeAll()
            widths.removeAll()
            layout = CandidateListLayout(candidates: [], selection: 0, expanded: false)
            actionTitle = nil
            table.reloadData()
        }
    }

    private var bandColor: NSColor {
        palette.base.blended(withFraction: 0.07, of: palette.text) ?? palette.base
    }

    func numberOfRows(in tableView: NSTableView) -> Int { layout.rows }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let physical = table.tableColumns.firstIndex(of: tableColumn) else { return nil }
        let column = logicalColumn(physical)
        if layout.expanded && row == 0 {
            let title = NSTextField(labelWithString: layout.heading(column, language: language))
            title.font = .systemFont(ofSize: widthFont.pointSize, weight: .medium)
            title.textColor = palette.text.withAlphaComponent(0.8)
            let view = NSView()
            view.wantsLayer = true
            view.layer?.backgroundColor = bandColor.cgColor
            title.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(title)
            NSLayoutConstraint.activate([
                title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
                title.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                title.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -4),
            ])
            return view
        }
        guard let index = layout.index(row: row, column: column) else { return nil }
        let cell = CandidateCellView()
        let numbered = !layout.expanded || column == layout.active
        let numberLabel = cell.numberLabel
        numberLabel.stringValue = numbered ? String(column == 0 ? index % CandidateListLayout.groupSize + 1 : row) : ""
        numberLabel.font = numberFont
        numberLabel.alignment = .center
        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(numberLabel)
        let label = NSTextField(labelWithString: candidates[index])
        label.toolTip = candidates[index]
        label.font = font
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        // Reserve the same gutter even when the shortcut is blank.
        var constraints = [
            numberLabel.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            numberLabel.widthAnchor.constraint(equalToConstant: palette.fontScale.numberWidth),
            // The smaller digit glyphs sit slightly high when the label frames are centered.
            numberLabel.centerYAnchor.constraint(equalTo: label.centerYAnchor, constant: 1),
            label.leadingAnchor.constraint(equalTo: numberLabel.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ]
        if let width = widths[index] {
            let annotation = NSTextField(labelWithString: width.annotation)
            annotation.font = widthFont
            annotation.setAccessibilityLabel(width.accessibilityLabel)
            annotation.setContentCompressionResistancePriority(.required, for: .horizontal)
            annotation.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(annotation)
            cell.widthAnnotation = annotation
            constraints += [
                label.trailingAnchor.constraint(equalTo: annotation.leadingAnchor, constant: -10),
                annotation.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                annotation.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            ]
        } else {
            constraints.append(label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8))
        }
        NSLayoutConstraint.activate(constraints)
        cell.apply(palette, selected: index == selection && column == layout.active)
        return cell
    }

    private func textWidth(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    @objc private func chooseClickedCell() {
        if let index = layout.index(row: table.clickedRow, column: logicalColumn(table.clickedColumn)) { onChoose(index) }
    }

    @objc private func expandClicked() { onExpand?() }
    @objc private func formsClicked() { onForms?() }
    @objc private func reportClicked() { onReport?() }
}

enum CandidateWidth {
    case fullwidth, halfwidth

    var annotation: String {
        self == .fullwidth ? InterfaceLanguage.current.text("width.full_badge") : InterfaceLanguage.current.text("width.half_badge")
    }
    var accessibilityLabel: String {
        self == .fullwidth ? InterfaceLanguage.current.text("width.full") : InterfaceLanguage.current.text("width.half")
    }

    init?(_ text: String, includesKatakana: Bool = false) {
        var width: Self?
        for scalar in text.unicodeScalars {
            let next: Self
            switch scalar.value {
            case 0x20...0x7E, 0xFF61...0xFF65: next = .halfwidth
            case 0xFF66...0xFF9F where includesKatakana: next = .halfwidth
            case 0xFF01...0xFF5E, 0x3000...0x3002, 0x3008...0x300F, 0x301C, 0x30FB:
                next = .fullwidth
            case 0x30A1...0x30FA, 0x30FC, 0x3099...0x309A:
                guard includesKatakana else { return nil }
                next = .fullwidth
            default: return nil
            }
            if let width, width != next { return nil }
            width = next
        }
        guard let width else { return nil }
        self = width
    }
}

private final class CandidateColumnSeparator: NSView {
    var color: NSColor = .separatorColor {
        didSet { if oldValue != color { needsDisplay = true } }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        dirtyRect.intersection(bounds).fill()
    }
}

private final class CandidateCellView: NSTableCellView {
    let numberLabel = NSTextField(labelWithString: "")
    var widthAnnotation: NSTextField?
    private var palette = CandidatePalette(settings: [:])
    private var selected = false

    func apply(_ palette: CandidatePalette, selected: Bool) {
        self.palette = palette
        self.selected = selected
        textField?.textColor = selected ? palette.selectedText : palette.text
        numberLabel.textColor = (selected ? palette.selectedText : palette.text).withAlphaComponent(0.70)
        widthAnnotation?.textColor = selected ? palette.selectedText : palette.text
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if selected {
            palette.key.setFill()
            // AppKit can supply a dirty rect that extends into adjacent cells.
            dirtyRect.intersection(bounds).fill()
        }
    }
}
