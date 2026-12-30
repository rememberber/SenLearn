import Foundation

/// Each utterance is bound to the exact run, page and line position.
struct ReadingSequence: Equatable {
    let id = UUID()
    var pageID: UUID
    let continuous: Bool
    var lineIndex = 0
    var waiting = false
    func matches(_ submitted: ReadingSequence) -> Bool {
        id == submitted.id && pageID == submitted.pageID &&
        lineIndex == submitted.lineIndex && !waiting
    }
}
