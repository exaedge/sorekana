final class Probe: NSObject, IMKTextInput {
    private let storage: NSMutableString
    var marked = NSRange(location: NSNotFound, length: 0)
    var selection: NSRange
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
        actualRange?.pointee = range
        return storage.substring(with: range)
    }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { NSRect(x: 215, y: 410, width: 1, height: 18) }
}

extension LocalIMEController {
    var isConverting: Bool { composition.request != nil }

    func finishSyntheticConversion() {
        if let request = composition.request {
            primaryFinished(request, candidate: "何の人", ranked: ["何の人"], alternate: nil)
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

setbuf(stdout, nil)

do {
    let (controller, client) = field()
    start(controller, client)
    controller.finishSyntheticConversion()
    precondition(client.markedText == "何の人")
    type("ka", in: controller, client)
    check(client.document == "何の人か" && client.markedText == "か", "displayed candidate, next kana", client)
}

do {
    let (controller, client) = field()
    start(controller, client)
    send(controller, client, kVK_DownArrow, "\u{F701}")
    controller.finishSyntheticConversion()
    precondition(controller.hasCandidate)
    let chosen = client.markedText!
    precondition(chosen != "何の人")
    type("ka", in: controller, client)
    check(client.document == chosen + "か" && client.markedText == "か", "selected alternate, next kana", client)
}

do {
    let (controller, client) = field()
    start(controller, client)
    type("ka", in: controller, client)
    controller.finishSyntheticConversion()
    check(client.document == "何の人か" && client.markedText == "か", "pending result, next kana", client)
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
