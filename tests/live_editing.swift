import Foundation

/// Synthetic edit races only. No system input source, client text, or learning store.
@main
struct LiveEditing {
    static func main() {
        guard let assets = ProcessInfo.processInfo.environment["LOCAL_IME_ASSETS"],
              FileManager.default.fileExists(atPath: assets + "/.external-benchmark") else { fatalError() }
        let live = LiveConversion()
        DispatchQueue.main.async {
            // Return was pressed while the kana was visible, then delivered after inference.
            let kana = "いったん"
            let initial = live.update(kana) { _ in fatalError("late result after Return") }
            precondition(initial == kana)
            live.didDisplay(initial, at: 10)
            precondition(live.committing(kana, finalized: kana, enterTime: 11) == kana)
            live.didDisplay("一旦", at: 12)
            precondition(live.committing(kana, finalized: kana, enterTime: 11) == kana)
            precondition(live.committing(kana, finalized: kana, enterTime: 13) == "一旦")
            live.reset()
            let reading = "きょうはいいてんきです"
            // Race a replacement and a client change against an already scheduled decode.
            _ = live.update(reading) { _ in fatalError("cancelled result") }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) {
                precondition(live.update("あ") { _ in fatalError("obsolete result") } == "あ")
                precondition(!live.hasPreview)
                live.reset()
                _ = live.update("あしたはあめです") { _ in fatalError("old session callback") }
                live.reset()
                let visible = live.update(reading) { preview in
                    precondition(live.exact(reading) == preview)
                    // A result rejected by the client guard was never displayed.
                    precondition(live.committing(reading, finalized: reading) == reading)
                    live.didDisplay(preview)
                    precondition(live.committing(reading, finalized: reading) == preview)
                    let partial = live.update(reading + "k") { _ in fatalError("stale suffix") }
                    precondition(partial == preview + "k" && live.exact(reading + "k") == nil)
                    precondition(live.committing(reading + "n", finalized: reading + "ん") == preview + "ん")
                    let short = String(reading.dropLast())
                    precondition(live.update(short) { _ in fatalError("stale backspace") } == short)
                    precondition(!live.hasPreview)
                    live.reset()
                    var composition = Composition()
                    for key in "kyouhaiitennkidesu" { precondition(composition.append(key)) }
                    precondition(composition.markedText == reading)
                    let request = composition.beginConversion()!
                    precondition(composition.finishConversion(request, candidates: ["今日は良い天気です", "今日はいい天気です"]))
                    precondition(composition.selectCandidate(at: 1))
                    precondition(live.committing(composition.markedText, finalized: composition.commit()) == "今日はいい天気です")
                    composition.cancel()
                    precondition(composition.isEmpty)
                    let sentence = "きょうはあさからかいぎでしりょうをくばります。"
                    let repeated = String(repeating: sentence, count: 6)
                    precondition(repeated.count > 128)
                    _ = live.update(repeated) { result in
                        guard live.exact(repeated) != nil else { return }
                        precondition(result.components(separatedBy: "。").count == 7)
                        precondition(live.committing(repeated, finalized: repeated) == result)
                        live.reset()
                        precondition(live.exact(repeated) == nil)
                        precondition(live.committing(reading, finalized: reading) == reading)
                        print("Live preedit edit/reset/commit/manual selection and long repetition passed.")
                        exit(0)
                    }
                }
                live.didDisplay(visible)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { fatalError("Preview timeout") }
        dispatchMain()
    }
}
