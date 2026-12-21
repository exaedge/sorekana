final class Probe: NSObject, IMKTextInput {
    private let storage: NSMutableString
    var marked = NSRange(location: NSNotFound, length: 0)
    var selection: NSRange
    var learned: [CandidateSelection] = []
    var availableFrom = 0
    var document: String { storage as String }
    var markedText: String? { marked.location == NSNotFound ? nil : storage.substring(with: marked) }

    override init() {
        storage = NSMutableString(string: "")
        selection = NSRange(location: 0, length: 0)
    }

    private func apply(_ value: Any?, replacementRange: NSRange) -> NSRange {
        let text = (value as? NSAttributedString)?.string ?? (value as? String) ?? ""
        let replaced = replacementRange.location != NSNotFound ? replacementRange
            : (marked.location != NSNotFound ? marked : selection)
        storage.replaceCharacters(in: replaced, with: text)
        return NSRange(location: replaced.location, length: text.utf16.count)
    }

    func insertText(_ string: Any?, replacementRange: NSRange) {
        let range = apply(string, replacementRange: replacementRange)
        marked = NSRange(location: NSNotFound, length: 0)
        selection = NSRange(location: NSMaxRange(range), length: 0)
    }

    func setMarkedText(_ string: Any?, selectionRange: NSRange, replacementRange: NSRange) {
        let range = apply(string, replacementRange: replacementRange)
        marked = range.length == 0 ? NSRange(location: NSNotFound, length: 0) : range
        precondition(NSMaxRange(selectionRange) <= range.length)
        selection = NSRange(location: range.location + selectionRange.location, length: selectionRange.length)
    }

    func selectedRange() -> NSRange { selection }
    func markedRange() -> NSRange { marked }
    func attributedSubstring(from range: NSRange) -> NSAttributedString? { nil }
    func length() -> Int { storage.length }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>?) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle: UnsafeMutablePointer<NSRect>?) -> [AnyHashable: Any]? { nil }
    func validAttributesForMarkedText() -> [Any]? { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String?) {}
    func selectMode(_ modeIdentifier: String?) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String? { "com.exaedge.local-ime.test" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String? { "synthetic" }
    func string(from range: NSRange, actualRange: NSRangePointer?) -> String? {
        guard range.location != NSNotFound, NSMaxRange(range) <= length() else { return nil }
        let start = max(range.location, availableFrom)
        guard start <= NSMaxRange(range) else { return nil }
        let actual = NSRange(location: start, length: NSMaxRange(range) - start)
        actualRange?.pointee = actual
        return storage.substring(with: actual)
    }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { NSRect(x: 215, y: 410, width: 1, height: 18) }
}

extension LocalIMEController {
    var isConverting: Bool { composition.request != nil }
    var conversionContext: String? { composition.request?.context }

    func finishSyntheticConversion(_ candidates: [String] = ["何の人"]) {
        if let request = composition.request {
            primaryFinished(request, candidate: candidates.first, ranked: candidates, alternate: nil)
        }
    }
    var hasCandidate: Bool { composition.candidate != nil }
}

private var failures = 0

private func check(_ condition: @autoclosure () -> Bool, _ name: String, _ client: Probe) {
    let passed = condition()
    if !passed { failures += 1 }
    print("\(passed ? "PASS" : "FAIL") \(name): document=\(String(reflecting: client.document)), marked=\(String(reflecting: client.markedText))")
}

private func send(_ controller: LocalIMEController, _ client: Probe, _ code: Int, _ text: String,
                  modifiers: NSEvent.ModifierFlags = []) {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                windowNumber: 0, context: nil, characters: text,
                                charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code))!
    precondition(controller.handle(event, client: client))
}

private func type(_ text: String, in controller: LocalIMEController, _ client: Probe) {
    for character in text { send(controller, client, kVK_ANSI_A, String(character)) }
}

private func field() -> (LocalIMEController, Probe) {
    let client = Probe()
    let controller = LocalIMEController(server: nil, delegate: nil, client: nil)!
    controller.probe = client
    return (controller, client)
}

private func start(_ controller: LocalIMEController, _ client: Probe) {
    type("nan'nohito", in: controller, client)
    precondition(client.markedText == "なんのひと")
    send(controller, client, kVK_Space, " ")
    precondition(controller.isConverting)
}

private func startSplit(_ controller: LocalIMEController, _ client: Probe) {
    type("kanautsuru", in: controller, client)
    send(controller, client, kVK_Space, " ")
    for _ in 0..<3 {
        send(controller, client, kVK_LeftArrow, "\u{F702}", modifiers: .shift)
    }
    controller.finishSyntheticConversion(["仮名", "佳奈"])
    send(controller, client, kVK_RightArrow, "\u{F703}")
}

setbuf(stdout, nil)

for (fixture, expected) in [("前の行\n", "前の行\n"), ("前の行\n本文", "前の行\n本文"),
                            ("前の行\r\n\n本文", "前の行\n\n本文"),
                            ("前の行\u{2028}\u{E001}本文", "前の行\n本文"),
                            (String(repeating: "字", count: 80) + "\n短い", String(repeating: "字", count: 61) + "\n短い")] {
    let (controller, client) = field()
    client.insertText(fixture, replacementRange: NSRange(location: 0, length: 0))
    start(controller, client)
    check(controller.conversionContext == expected, "multiline context is acquired and limited", client)
    controller.finishSyntheticConversion(["何の人", "何のひと"])
    send(controller, client, kVK_DownArrow, "\u{F701}")
    send(controller, client, kVK_Return, "\r")
    check(client.learned.last?.context == expected, "learned context matches the conversion request", client)
}

do {
    let (controller, client) = field()
    client.insertText("前の行\n本文", replacementRange: NSRange(location: 0, length: 0))
    client.availableFrom = "前の行\n".utf16.count
    start(controller, client)
    check(controller.conversionContext == "本文", "client exposes only part of the context", client)
}

do {
    let (controller, client) = field()
    start(controller, client)
    controller.finishSyntheticConversion()
    precondition(client.markedText == "何の人")
    type("ka", in: controller, client)
    check(client.document == "何の人か" && client.markedText == "か" && client.learned.isEmpty,
          "displayed default, next kana, no learning", client)
}

do {
    let (controller, client) = field()
    start(controller, client)
    send(controller, client, kVK_DownArrow, "\u{F701}")
    controller.finishSyntheticConversion(["何の人", "何のひと"])
    precondition(controller.hasCandidate)
    let chosen = client.markedText!
    precondition(chosen != "何の人")
    type("ka", in: controller, client)
    check(client.document == chosen + "か" && client.markedText == "か" && client.learned.map(\.candidate.text) == [chosen],
          "selected alternate, next kana, learning", client)
}

do {
    let (controller, client) = field()
    start(controller, client)
    type("ka", in: controller, client)
    controller.finishSyntheticConversion()
    check(client.document == "何の人か" && client.markedText == "か" && client.learned.isEmpty,
          "pending default, next kana, no learning", client)
}

do {
    let (controller, client) = field()
    start(controller, client)
    send(controller, client, kVK_DownArrow, "\u{F701}")
    type("ka", in: controller, client)
    controller.finishSyntheticConversion(["何の人", "何のひと"])
    check(client.document == "何のひとか" && client.markedText == "か"
          && client.learned.map(\.candidate.text) == ["何のひと"], "pending selection, next kana, learning", client)
}

do {
    let (controller, client) = field()
    startSplit(controller, client)
    precondition(client.learned.isEmpty)
    send(controller, client, kVK_Return, "\r")
    controller.finishSyntheticConversion(["映る", "移る"])
    let first = CandidateSelection(candidate: .init(reading: "かな", text: "仮名"), context: "")
    let second = CandidateSelection(candidate: .init(reading: "うつる", text: "映る"), context: "仮名")
    check(client.document == "仮名映る" && client.markedText == nil && client.learned == [first, second],
          "confirm two default segments while final result is pending", client)
}

do {
    let (controller, client) = field()
    startSplit(controller, client)
    type("ka", in: controller, client)
    controller.finishSyntheticConversion(["映る", "移る"])
    check(client.document == "仮名映るか" && client.markedText == "か" && client.learned.map(\.candidate.text) == ["仮名"],
          "next kana learns the accepted segment, not the untouched default", client)
}

do {
    let (controller, client) = field()
    startSplit(controller, client)
    controller.finishSyntheticConversion(["映る", "移る"])
    send(controller, client, kVK_DownArrow, "\u{F701}")
    send(controller, client, kVK_LeftArrow, "\u{F702}")
    controller.finishSyntheticConversion(["仮名", "佳奈"])
    send(controller, client, kVK_DownArrow, "\u{F701}")
    type("ka", in: controller, client)
    check(client.document == "佳奈移るか" && client.markedText == "か" && client.learned.map(\.candidate.text) == ["佳奈", "移る"]
          && client.learned.last?.context == "佳奈", "learning uses the final left segment after revisiting it", client)
}

do {
    let (controller, client) = field()
    startSplit(controller, client)
    send(controller, client, kVK_Return, "\r")
    controller.finishSyntheticConversion([])
    check(client.document == "仮名うつる" && client.markedText == nil && client.learned.map(\.candidate.text) == ["仮名"],
          "missing result does not learn the fallback kana", client)
}

do {
    let (controller, client) = field()
    startSplit(controller, client)
    send(controller, client, kVK_Escape, "\u{1B}")
    controller.finishSyntheticConversion(["映る"])
    send(controller, client, kVK_Return, "\r")
    check(client.document == "かなうつる" && client.markedText == nil && client.learned.isEmpty,
          "cancel discards pending segment learning", client)
}

do {
    let (controller, client) = field()
    startSplit(controller, client)
    controller.finishSyntheticConversion(["映る"])
    controller.commitComposition(client)
    check(client.document == "仮名映る" && client.markedText == nil && client.learned.isEmpty,
          "system-forced commit does not learn", client)
}

do {
    let (controller, client) = field()
    start(controller, client)
    controller.finishSyntheticConversion()
    precondition(client.markedText == "何の人")
    send(controller, client, kVK_ANSI_1, "!", modifiers: .shift)
    check(client.document == "何の人！" && client.markedText == "！", "displayed candidate, next symbol", client)
}

do {
    let (controller, client) = field()
    start(controller, client)
    send(controller, client, kVK_ANSI_1, "！", modifiers: .shift)
    controller.finishSyntheticConversion()
    check(client.document == "何の人！" && client.markedText == "！", "pending result, next fullwidth symbol", client)
}

do {
    let (controller, client) = field()
    start(controller, client)
    send(controller, client, kVK_Space, " ", modifiers: .shift)
    type("ka", in: controller, client)
    controller.finishSyntheticConversion()
    check(client.document == "何の人 か" && client.markedText == "か", "pending result, Shift-Space, next kana", client)
}

do {
    let (controller, client) = field()
    start(controller, client)
    send(controller, client, kVK_ANSI_1, "!", modifiers: .shift)
    send(controller, client, kVK_Delete, "\u{7F}")
    type("ka", in: controller, client)
    controller.finishSyntheticConversion()
    check(client.document == "何の人か" && client.markedText == "か", "pending result, symbol, delete, next kana", client)
}

do {
    let (controller, client) = field()
    send(controller, client, kVK_ANSI_LeftBracket, "[")
    type("nan'nohito", in: controller, client)
    send(controller, client, kVK_ANSI_RightBracket, "]")
    send(controller, client, kVK_Space, " ")
    controller.finishSyntheticConversion()
    check(client.markedText == "「何の人」", "symbols entered before conversion stay with reading", client)
    send(controller, client, kVK_ANSI_Keypad1, "１")
    check(client.markedText == nil && client.document == "「何の人」", "fullwidth candidate number, explicit commit", client)
}

exit(failures == 0 ? 0 : 1)
