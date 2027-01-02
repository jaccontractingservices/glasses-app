import Foundation

/// Decides what counts as a note. Anything said before "Note" is dropped and never saved.
struct NoteLogic {
    enum Mode: Equatable { case waiting, note, on }
    struct Result: Equatable { var photo = false; var started = false; var finished = false }

    private(set) var mode: Mode = .waiting
    private(set) var draft = ""

    init(draft: String = "") { self.draft = draft }

    private static let photoWords = #"\b(?:please\s+)?(?:take|snap|get)\s+(?:a\s+|another\s+|the\s+)?(?:picture|photo|pic)\b(?:\s+of\s+(?:this|that|it)\b)?[.,!]?"#
    private static let onWords = #"\bnotes?\s+on\b[.,!]?"#
    private static let offWords = #"\bnotes?\s+off\b[.,!]?"#
    private static let wake = #"\bnotes?\b[.,:;!]?"#

    static func find(_ pattern: String, in text: String) -> Range<String.Index>? {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive])
    }
    /// For the early tone, while she is still talking.
    static func hasWake(_ text: String) -> Bool { find(wake, in: text) != nil }

    /// "Okay, I think I have everything I need", and the other ways to say it.
    private static let done = #"\b((i|we)( think| believe| guess)?( that)?( i| we)?('ve| have)?( pretty much| just about)?( got| have)? (everything|all|all the (info|information|details|measurements))( that)? (i|we)('ll| will)? need|(that's|that is|that should be|that'll be|that will be) (everything|all)( that)? (i|we)('ll| will)? need|(i|we) think (that's|that is|that should be|we have|i have|i've got|we've got|i got|we got) (everything|it)\b(?! (in|for the|of) )|i think (i'm|we're|i am|we are) (all )?(set|good|done)( here)?|(that should be|that's|that is) everything)\b"#
    static func saysDone(_ text: String) -> Bool { find(done, in: text.replacingOccurrences(of: "\u{2019}", with: "'")) != nil }

    /// One stretch of speech, in the order it was said.
    mutating func hear(_ text: String) -> Result {
        var out = Result(), rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while !rest.isEmpty {
            switch mode {
            case .waiting:
                guard let w = Self.find(Self.wake, in: rest) else { return out }
                out.started = true
                if let o = Self.find(Self.onWords, in: rest), o.lowerBound == w.lowerBound {
                    mode = .on; rest = String(rest[o.upperBound...])
                } else if let o = Self.find(Self.offWords, in: rest), o.lowerBound == w.lowerBound {
                    out.started = false; rest = String(rest[o.upperBound...])
                } else {
                    mode = .note; rest = String(rest[w.upperBound...])
                }
            case .note, .on:
                if let o = Self.find(Self.offWords, in: rest) {
                    keep(String(rest[..<o.lowerBound]), &out)
                    rest = String(rest[o.upperBound...]); mode = .waiting; out.finished = true
                } else if let o = Self.find(Self.onWords, in: rest) {
                    keep(String(rest[..<o.lowerBound]), &out)
                    rest = String(rest[o.upperBound...]); mode = .on
                } else { keep(rest, &out); rest = "" }
            }
            rest = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return out
    }

    private mutating func keep(_ text: String, _ out: inout Result) {
        var t = text
        while let r = Self.find(Self.photoWords, in: t) { out.photo = true; t.replaceSubrange(r, with: " ") }
        // "Note" said again in the middle of a note is only the wake word
        if let r = Self.find(#"^\s*note\b[.,:;!]?"#, in: t) { t.removeSubrange(r) }
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:!"))
        t = t.replacingOccurrences(of: #"^(?:and|then)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        if !t.isEmpty { draft += (draft.isEmpty ? "" : ". ") + t }
    }

    /// Seconds of quiet before what was said is sent.
    var quiet: TimeInterval { mode == .on ? 12 : 8 }

    /// A long stretch is sent in pieces without closing the note.
    mutating func takePiece() -> String { let d = draft; draft = ""; return d }
    mutating func close() { if mode == .note { mode = .waiting } }
    mutating func take() -> String { let d = draft; draft = ""; if mode == .note { mode = .waiting }; return d }
    mutating func set(on: Bool) { mode = on ? .on : .waiting }
}
