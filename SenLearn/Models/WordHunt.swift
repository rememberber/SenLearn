import Foundation
import Combine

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

@MainActor
final class ReadingStickerStore: ObservableObject {
    @Published private(set) var stickers: [ReadingSticker] = []
    private let defaults: UserDefaults
    private let key = "learning.readingStickers.v1"
    private var unreadable = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key) {
            do { stickers = try JSONDecoder().decode([ReadingSticker].self, from: data) }
            catch { unreadable = true }
        }
    }

    @discardableResult
    func collect(session: WordHuntSession, bookTitle: String) throws -> Bool {
        guard session.phase == .complete, !session.discoveries.isEmpty else { return false }
        guard !unreadable else { throw StoreError.unreadable }
        guard !stickers.contains(where: { $0.id == session.pageID }) else { return false }
        let next = stickers + [ReadingSticker(id: session.pageID, bookTitle: bookTitle,
                                             collectedAt: Date(), discoveries: session.discoveries)]
        let data = try JSONEncoder().encode(next)
        defaults.set(data, forKey: key)
        guard defaults.data(forKey: key) == data else { throw StoreError.unavailable }
        stickers = next
        return true
    }

    private enum StoreError: LocalizedError {
        case unreadable, unavailable
        var errorDescription: String? {
            switch self {
            case .unreadable: "贴纸记录暂时无法读取，原记录已保留。"
            case .unavailable: "这次的贴纸暂时无法保存，仍可继续阅读。"
            }
        }
    }
}
