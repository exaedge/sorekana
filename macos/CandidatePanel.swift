import AppKit

struct CandidateListLayout: Equatable {
    static let groupSize = 9
    let count: Int
    let expanded: Bool

    var columns: Int { expanded && count > Self.groupSize ? 2 : 1 }
    var canExpand: Bool { columns == 1 && count > Self.groupSize }
    var rows: Int {
        if columns == 1 { return min(count, Self.groupSize) }
        let blockSize = Self.groupSize * columns
        return count / blockSize * Self.groupSize + min(count % blockSize, Self.groupSize)
    }

    func index(row: Int, column: Int) -> Int? {
        guard (0..<rows).contains(row), (0..<columns).contains(column) else { return nil }
        let index = (row / Self.groupSize * columns + column) * Self.groupSize + row % Self.groupSize
        return index < count ? index : nil
    }

    func position(of index: Int) -> (row: Int, column: Int) {
        let group = index / Self.groupSize
        return (group / columns * Self.groupSize + index % Self.groupSize, group % columns)
    }

    func shortcut(_ digitIndex: Int, selection: Int) -> Int {
        let group = columns == 2 ? selection / Self.groupSize : 0
        return group * Self.groupSize + digitIndex
    }

    func nextGroup(from selection: Int, direction: Int) -> Int {
        let group = selection / Self.groupSize + direction
        guard (0..<count).contains(group * Self.groupSize) else { return selection }
        return min(group * Self.groupSize + selection % Self.groupSize, count - 1)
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
    private let separator = CandidateColumnSeparator()
    private let reportButton = NSButton(title: "", target: nil, action: nil)
    private let expandButton = NSButton(title: "", target: nil, action: nil)
    private let formsButton = NSButton(title: "", target: nil, action: nil)
    private lazy var actions = NSStackView(views: [expandButton, formsButton])
    private var reportHeight: NSLayoutConstraint?
    private var actionsHeight: NSLayoutConstraint?
    private let header = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: 0, height: 22))
    private var font = CandidateFontScale.standard.font
    private var numberFont = CandidateFontScale.standard.numberFont
    private var widthFont = CandidateFontScale.standard.widthFont
    private var candidates: [String] = []
    private var widths: [CandidateWidth?] = []
    private var includesKatakanaWidths = false
    private var layout = CandidateListLayout(count: 0, expanded: false)
    private var selection = 0
    private var palette = CandidatePalette(settings: [:])
    private var actionTitle: String?
    private var captionTitle: String?
    private var reportTitle: String?
    private var language = InterfaceLanguage.current
    private var preferredWidth: CGFloat = 112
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
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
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
        separator.isHidden = true
        for view in [scroll, separator, actions, reportButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let actionHeight = actions.heightAnchor.constraint(equalToConstant: 0)
        actionsHeight = actionHeight
        let footer = reportButton.heightAnchor.constraint(equalToConstant: 0)
        reportHeight = footer
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: actions.topAnchor),
            separator.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            separator.bottomAnchor.constraint(equalTo: scroll.contentView.bottomAnchor),
            separator.trailingAnchor.constraint(equalTo: scroll.contentView.centerXAnchor),
            separator.widthAnchor.constraint(equalToConstant: 1),
            actions.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4),
            actions.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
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
              includesKatakanaWidths: Bool = false) {
        guard candidates.indices.contains(selection),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor.origin) }) ?? NSScreen.main else {
            hide()
            return
        }
        update(candidates, selection: selection, near: anchor, in: screen.visibleFrame.insetBy(dx: 4, dy: 4),
               expanded: expanded, palette: palette, action: action, caption: caption, report: report,
               reportEnabled: reportEnabled, includesKatakanaWidths: includesKatakanaWidths)
        if !isVisible { orderFrontRegardless() }
    }

    func update(_ candidates: [String], selection: Int, near anchor: NSRect, in area: NSRect,
                expanded: Bool = false, palette: CandidatePalette = CandidatePalette(settings: [:]),
                action: String? = nil, caption: String? = nil, report: String? = nil, reportEnabled: Bool = true,
                includesKatakanaWidths: Bool = false) {
        guard candidates.indices.contains(selection) else { return }
        let newLayout = CandidateListLayout(count: candidates.count, expanded: expanded || selection >= CandidateListLayout.groupSize)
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
        let actionChanged = self.candidates.isEmpty || actionTitle != action || layout.canExpand != newLayout.canExpand || languageChanged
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
        table.backgroundColor = palette.base
        separator.color = palette.base.blended(withFraction: 0.18, of: palette.text) ?? .separatorColor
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
            expandButton.title = language.text("candidates.expand")
            expandButton.isHidden = !newLayout.canExpand
            formsButton.title = action ?? ""
            formsButton.isHidden = action == nil
            actionsHeight?.constant = newLayout.canExpand || action != nil ? 24 : 0
        }
        if rowsChanged {
            if table.numberOfColumns != newLayout.columns {
                if newLayout.columns == 2 { table.addTableColumn(NSTableColumn(identifier: .init("candidate-1"))) }
                else if let last = table.tableColumns.last { table.removeTableColumn(last) }
            }
            separator.isHidden = newLayout.columns != 2
            self.candidates = candidates
            self.includesKatakanaWidths = includesKatakanaWidths
            widths = candidates.map { CandidateWidth($0, includesKatakana: includesKatakanaWidths) }
            layout = newLayout
            table.reloadData()
        }
        if rowsChanged || captionChanged || reportChanged || actionChanged {
            let candidateWidths = zip(candidates.prefix(layout.columns == 1 ? CandidateListLayout.groupSize : candidates.count), widths).map { candidate, width in
                let annotationWidth = width.map { textWidth($0.annotation, font: widthFont) + 10 } ?? 0
                return textWidth(candidate, font: font) + annotationWidth
            }
            let padding = 30 + palette.fontScale.numberWidth
            let columnWidth = min(max(112, ceil(candidateWidths.max() ?? 0) + padding), 420 * palette.fontScale.factor)
            let otherWidths = [caption, report].compactMap { $0 }.map { textWidth($0, font: CandidateFontScale.standard.font) + 44 }
            let actionWidth = actions.fittingSize.width + 12
            preferredWidth = max(columnWidth * CGFloat(layout.columns), otherWidths.max() ?? 0, actionWidth)
        }
        let width = min(preferredWidth, area.width)
        let rowHeight = CGFloat(min(layout.rows, CandidateListLayout.groupSize)) * (table.rowHeight + table.intercellSpacing.height)
        let footerHeight: CGFloat = report == nil ? 0 : 26
        let actionHeight: CGFloat = layout.canExpand || action != nil ? 24 : 0
        let height = min(rowHeight + (table.headerView?.frame.height ?? 0) + footerHeight + actionHeight, area.height)
        let x = min(max(anchor.minX, area.minX), area.maxX - width)
        let below = anchor.minY - height - 2
        let y = min(max(below >= area.minY ? below : anchor.maxY + 2, area.minY), area.maxY - height)
        let nextFrame = NSRect(x: x, y: y, width: width, height: height)
        if frame != nextFrame { setFrame(nextFrame, display: true) }
        let columnWidth = scroll.contentSize.width / CGFloat(layout.columns)
        if columnWidth > 0 {
            for column in table.tableColumns where abs(column.width - columnWidth) > 1 { column.width = columnWidth }
        }
        if !rowsChanged, oldSelection / CandidateListLayout.groupSize != selection / CandidateListLayout.groupSize {
            table.reloadData()
        }
        let position = layout.position(of: selection)
        table.selectRowIndexes(IndexSet(integer: position.row), byExtendingSelection: false)
        table.scrollRowToVisible(position.row)
        if !rowsChanged {
            updateCell(at: oldSelection)
            updateCell(at: selection)
        }
    }

    private func updateCell(at index: Int) {
        guard candidates.indices.contains(index) else { return }
        let position = layout.position(of: index)
        if let cell = table.view(atColumn: position.column, row: position.row, makeIfNecessary: false) as? CandidateCellView {
            cell.apply(palette, selected: index == selection)
        }
    }

    func hide() {
        orderOut(nil)
        if !candidates.isEmpty {
            candidates.removeAll()
            widths.removeAll()
            layout = CandidateListLayout(count: 0, expanded: false)
            actionTitle = nil
            table.reloadData()
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { layout.rows }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let column = table.tableColumns.firstIndex(of: tableColumn),
              let index = layout.index(row: row, column: column) else { return nil }
        let cell = CandidateCellView()
        let numbered = layout.columns == 1 || index / CandidateListLayout.groupSize == selection / CandidateListLayout.groupSize
        let numberLabel = cell.numberLabel
        numberLabel.stringValue = numbered ? String(index % CandidateListLayout.groupSize + 1) : ""
        numberLabel.font = numberFont
        numberLabel.alignment = .center
        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(numberLabel)
        let label = NSTextField(labelWithString: candidates[index])
        label.font = font
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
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
        cell.apply(palette, selected: index == selection)
        return cell
    }

    private func textWidth(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    @objc private func chooseClickedCell() {
        if let index = layout.index(row: table.clickedRow, column: table.clickedColumn) { onChoose(index) }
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
