import AppKit

final class CandidatePanel: NSPanel, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let reportButton = NSButton(title: "", target: nil, action: nil)
    private var reportHeight: NSLayoutConstraint?
    private let header = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: 0, height: 22))
    private let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private let widthFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
    private var candidates: [String] = []
    private var widths: [CandidateWidth?] = []
    private var includesKatakanaWidths = false
    private var actionTitle: String?
    private var captionTitle: String?
    private var reportTitle: String?
    private var language = InterfaceLanguage.current
    private var preferredWidth: CGFloat = 112
    private let onChoose: (Int) -> Void
    var onReport: (() -> Void)?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(onChoose: @escaping (Int) -> Void) {
        self.onChoose = onChoose
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        level = .popUpMenu
        hidesOnDeactivate = false
        worksWhenModal = true
        hasShadow = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        table.addTableColumn(NSTableColumn(identifier: .init("candidate")))
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 22
        table.intercellSpacing = .init(width: 0, height: 1)
        table.setAccessibilityLabel(language.text("candidates.title"))
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(chooseClickedRow)

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        reportButton.refusesFirstResponder = true
        reportButton.bezelStyle = .inline
        reportButton.target = self
        reportButton.action = #selector(reportClicked)
        reportButton.isHidden = true
        let layout = NSView()
        for view in [scroll, reportButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            layout.addSubview(view)
        }
        let footer = reportButton.heightAnchor.constraint(equalToConstant: 0)
        reportHeight = footer
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: layout.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: layout.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: layout.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: reportButton.topAnchor),
            reportButton.leadingAnchor.constraint(equalTo: layout.leadingAnchor, constant: 4),
            reportButton.trailingAnchor.constraint(equalTo: layout.trailingAnchor, constant: -4),
            reportButton.bottomAnchor.constraint(equalTo: layout.bottomAnchor),
            footer,
        ])
        contentView = layout
    }

    func show(_ candidates: [String], selection: Int, near anchor: NSRect,
              action: String? = nil, caption: String? = nil, report: String? = nil, reportEnabled: Bool = true,
              includesKatakanaWidths: Bool = false) {
        guard candidates.indices.contains(selection),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor.origin) }) ?? NSScreen.main else {
            hide()
            return
        }
        update(candidates, selection: selection, near: anchor, in: screen.visibleFrame.insetBy(dx: 4, dy: 4),
               action: action, caption: caption, report: report, reportEnabled: reportEnabled,
               includesKatakanaWidths: includesKatakanaWidths)
        if !isVisible { orderFrontRegardless() }
    }

    func update(_ candidates: [String], selection: Int, near anchor: NSRect, in area: NSRect,
                action: String? = nil, caption: String? = nil, report: String? = nil, reportEnabled: Bool = true,
                includesKatakanaWidths: Bool = false) {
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
        let rowsChanged = languageChanged || self.candidates != candidates || actionTitle != action
            || self.includesKatakanaWidths != includesKatakanaWidths
        let reportChanged = reportTitle != report
        if reportChanged {
            reportTitle = report
            reportButton.title = report ?? ""
            reportButton.isHidden = report == nil
            reportHeight?.constant = report == nil ? 0 : 26
        }
        reportButton.isEnabled = reportEnabled
        if rowsChanged {
            self.candidates = candidates
            self.includesKatakanaWidths = includesKatakanaWidths
            widths = candidates.map { CandidateWidth($0, includesKatakana: includesKatakanaWidths) }
            actionTitle = action
            table.reloadData()
        }
        if rowsChanged || captionChanged || reportChanged {
            let candidateWidths = zip(candidates, widths).map { candidate, width in
                let annotationWidth = width.map { textWidth($0.annotation, font: widthFont) + 10 } ?? 0
                return textWidth(candidate, font: font) + annotationWidth
            }
            let otherWidths = [action, caption, report].compactMap { $0 }.map { textWidth($0, font: font) }
            let widest = (candidateWidths + otherWidths).max() ?? 0
            preferredWidth = min(max(112, ceil(widest) + 44), 420)
        }
        let width = min(preferredWidth, area.width)
        let rowHeight = CGFloat(min(numberOfRows(in: table), 10)) * (table.rowHeight + table.intercellSpacing.height)
        let footerHeight: CGFloat = report == nil ? 0 : 26
        let height = min(rowHeight + (table.headerView?.frame.height ?? 0) + footerHeight, area.height)
        let x = min(max(anchor.minX, area.minX), area.maxX - width)
        let below = anchor.minY - height - 2
        let y = min(max(below >= area.minY ? below : anchor.maxY + 2, area.minY), area.maxY - height)
        let nextFrame = NSRect(x: x, y: y, width: width, height: height)
        if frame != nextFrame { setFrame(nextFrame, display: true) }
        table.selectRowIndexes(IndexSet(integer: selection), byExtendingSelection: false)
        table.scrollRowToVisible(selection)
    }

    func hide() {
        orderOut(nil)
        if !candidates.isEmpty {
            candidates.removeAll()
            widths.removeAll()
            actionTitle = nil
            table.reloadData()
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { candidates.count + (actionTitle == nil ? 0 : 1) }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        CandidateRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = CandidateCellView()
        let text: String
        if row == candidates.count {
            text = actionTitle ?? ""
        } else {
            text = row < 9 ? "\(row + 1)  \(candidates[row])" : candidates[row]
        }
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        var constraints = [
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ]
        if widths.indices.contains(row), let width = widths[row] {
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
        return cell
    }

    private func textWidth(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    @objc private func chooseClickedRow() {
        let row = table.clickedRow
        if (0..<numberOfRows(in: table)).contains(row) { onChoose(row) }
    }

    @objc private func reportClicked() {
        onReport?()
    }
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

private final class CandidateCellView: NSTableCellView {
    var widthAnnotation: NSTextField? {
        didSet { updateAnnotationColor() }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateAnnotationColor() }
    }

    private func updateAnnotationColor() {
        widthAnnotation?.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
    }
}

private final class CandidateRowView: NSTableRowView {
    // The document stays key while the candidate panel is visible.
    override var isEmphasized: Bool {
        get { true }
        set { super.isEmphasized = true }
    }
}
