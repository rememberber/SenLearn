import Foundation

/// A short, optional game over real OCR words. Listening is unlocked only by
/// a successful, natural speech completion, never by a stop or a failed request.
struct WordHuntSession: Equatable {
    enum Phase: Equatable { case listening, found, complete }
    enum Answer: Equatable { case ignored, needsAudio, tryAgain, found }
    struct Discovery: Codable, Equatable {
        let word: String
        let usedHint: Bool
        let wrongAttempts: Int
    }
    let id = UUID()
    let pageID: UUID
    let targets: [RecognizedWord]
    private(set) var index = 0
    private(set) var phase: Phase = .listening
    private(set) var heard = false
    private(set) var usedHint = false
    private(set) var wrongAttempts = 0
    private(set) var discoveries: [Discovery] = []
    var target: RecognizedWord { targets[index] }

    init?(page: BookPage, shuffled: Bool = true) {
        let words = Self.eligibleWords(on: page)
        guard !words.isEmpty else { return nil }
        pageID = page.id
        targets = Array((shuffled ? words.shuffled() : words).prefix(3))
    }

    static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines)).lowercased()
    }

    static func eligibleWords(on page: BookPage) -> [RecognizedWord] {
        guard page.recognitionState == .ready else { return [] }
        // Conservative starter filter, not a vocabulary mastery or OCR confidence model.
        let excluded = Set("the and for with this that these those from into under over has have had was were are its can will would could should does did not but you your they their there here then than little tiny big lives finds too two one won sea see eye our hour read wind live".split(separator: " ").map(String.init))
        var seen = Set<String>()
        return page.lines.flatMap(\.words).compactMap { word in
            let key = normalized(word.text), box = word.bounds
            guard (3...14).contains(key.count), key.utf8.allSatisfy({ (97...122).contains($0) }),
                  !excluded.contains(key), box.x.isFinite, box.y.isFinite,
                  box.width.isFinite, box.height.isFinite, box.x >= 0, box.y >= 0,
                  box.width > 0, box.height > 0, box.x + box.width <= 1.001,
                  box.y + box.height <= 1.001, seen.insert(key).inserted else { return nil }
            var result = word
            result.text = word.text.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            return result
        }
    }

    mutating func beginListening() { if phase == .listening { heard = false } }
    mutating func finishedListening() { if phase == .listening { heard = true } }
    mutating func requestHint() { if phase == .listening { usedHint = true } }
    mutating func answer(_ word: RecognizedWord) -> Answer {
        guard phase == .listening else { return .ignored }
        guard heard else { return .needsAudio }
        guard Self.normalized(word.text) == Self.normalized(target.text) else {
            wrongAttempts += 1
            return .tryAgain
        }
        discoveries.append(Discovery(word: target.text, usedHint: usedHint, wrongAttempts: wrongAttempts))
        phase = .found
        return .found
    }
    mutating func advance() {
        guard phase == .found else { return }
        if index + 1 == targets.count { phase = .complete }
        else { index += 1; phase = .listening; heard = false; usedHint = false; wrongAttempts = 0 }
    }
}

struct ReadingSticker: Identifiable, Codable, Equatable {
    let id: UUID // One keepsake per source page, even after OCR is rebuilt.
    let bookTitle: String
    let collectedAt: Date
    let discoveries: [WordHuntSession.Discovery]
}

struct SavedWord: Codable, Identifiable, Equatable {
    let text: String
    let sentence: String
    let bookTitle: String
    let pageNumber: Int
    var nextReview = Date()
    var streak = 0
    var id: String { Self.key(text) }

    static func key(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

struct ReadingCollection: Codable, Equatable {
    var stickers: [ReadingSticker] = []
    var words: [SavedWord] = []

    @discardableResult
    mutating func collect(session: WordHuntSession, bookTitle: String) -> Bool {
        guard session.phase == .complete, !session.discoveries.isEmpty,
              !stickers.contains(where: { $0.id == session.pageID }) else { return false }
        stickers.append(ReadingSticker(id: session.pageID, bookTitle: bookTitle,
                                       collectedAt: Date(), discoveries: session.discoveries))
        return true
    }

    mutating func toggle(_ word: SavedWord) {
        if let index = words.firstIndex(where: { $0.id == word.id }) { words.remove(at: index) }
        else if !word.id.isEmpty { words.insert(word, at: 0) }
    }

    mutating func review(_ id: String, remembered: Bool, now: Date = Date()) {
        guard let index = words.firstIndex(where: { $0.id == id }) else { return }
        let days = [1, 3, 7, 14, 30]
        let streak = remembered ? min(words[index].streak, days.count - 1) + 1 : 0
        words[index].streak = streak
        words[index].nextReview = streak == 0 ? now : Calendar.current.date(byAdding: .day, value: days[streak - 1], to: now) ?? now
    }

    mutating func merge(_ other: ReadingCollection) {
        var pages = Set(stickers.map(\.id))
        var keys = Set(words.map(\.id))
        stickers += other.stickers.filter { pages.insert($0.id).inserted }
        words += other.words.filter { keys.insert($0.id).inserted }
    }
}
