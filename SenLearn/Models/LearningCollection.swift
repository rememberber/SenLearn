import Foundation

/// Private, user-selected snapshots. A deleted source page does not delete the
/// child's own vocabulary; snapshots preserve the original excerpt without files.
struct VocabularyCard: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var bookID: UUID?
    var pageID: UUID?
    let bookTitle: String
    let pageNumber: Int
    let term: String
    let context: String
    let collectedAt: Date
    var isFavorite = false
    var reviewStage = 0
    var nextReviewAt: Date?
    var wantsHelp = false

    var isDue: Bool { isDue(at: Date()) }
    func isDue(at now: Date) -> Bool { nextReviewAt.map { $0 <= now } ?? true }
    var key: String { Self.normalized(term) }

    static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping.lowercased()
    }

    enum ReviewChoice { case againSoon, comfortable }
    /// A voluntary suggestion, never a streak, rank, deadline or penalty.
    mutating func review(_ choice: ReviewChoice, now: Date = Date(), calendar: Calendar = .current) {
        let intervals=[3,7,14,21]
        switch choice {
        case .againSoon:
            wantsHelp=true
            nextReviewAt=calendar.date(byAdding:.day,value:1,to:now)
        case .comfortable:
            wantsHelp=false
            nextReviewAt=calendar.date(byAdding:.day,value:intervals[min(max(reviewStage,0),intervals.count-1)],to:now)
            reviewStage=min(reviewStage+1,intervals.count-1)
        }
    }

    var isValid: Bool {
        let trimmed=term.trimmingCharacters(in:.whitespacesAndNewlines)
        return !trimmed.isEmpty && term.count<=64 && term==trimmed &&
            !bookTitle.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && bookTitle.count<=200 &&
            (1...10_000).contains(pageNumber) && !context.isEmpty && context.count<=700 &&
            context.range(of:term,options:[.caseInsensitive,.diacriticInsensitive]) != nil &&
            ((bookID == nil) == (pageID == nil)) &&
            (0...3).contains(reviewStage) && collectedAt.timeIntervalSinceReferenceDate.isFinite &&
            (nextReviewAt?.timeIntervalSinceReferenceDate.isFinite ?? true)
    }
}

/// Validated real page/word identity, used by the explicit capture sheet.
struct VocabularyCapture: Identifiable, Equatable, Sendable {
    let id: UUID
    let bookID: UUID
    let pageID: UUID
    let bookTitle: String
    let pageNumber: Int
    let word: String
    let context: String
}

/// A keepsake records discoveries only; failed attempts, hints, score, streak
/// and completion penalties are never persisted in the new collection.
struct ForestKeepsake: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var bookID: UUID?
    var pageID: UUID?
    let bookTitle: String
    let words: [String]
    let collectedAt: Date
    var isValid: Bool {
        !bookTitle.isEmpty && bookTitle.count<=200 && (1...3).contains(words.count) &&
            Set(words.map(VocabularyCard.normalized)).count==words.count &&
            words.allSatisfy { !$0.isEmpty && $0.count<=64 } &&
            collectedAt.timeIntervalSinceReferenceDate.isFinite &&
            ((bookID == nil) == (pageID == nil))
    }
}

struct LearningCollection: Codable, Equatable, Sendable {
    static let maxCards=1_200
    static let maxKeepsakes=500
    var cards: [VocabularyCard] = []
    var keepsakes: [ForestKeepsake] = []

    var isValid: Bool {
        cards.count<=Self.maxCards && keepsakes.count<=Self.maxKeepsakes &&
            Set(cards.map(\.id)).count==cards.count && Set(keepsakes.map(\.id)).count==keepsakes.count &&
            cards.allSatisfy(\.isValid) && keepsakes.allSatisfy(\.isValid)
    }
    var isEmpty: Bool { cards.isEmpty && keepsakes.isEmpty }

    mutating func insert(_ card: VocabularyCard) throws -> UUID {
        guard card.isValid else {throw LearningError.invalid}
        if let existing=cards.first(where:{$0.key==card.key && $0.bookID==card.bookID && $0.pageID==card.pageID &&
                VocabularyCard.normalized($0.context)==VocabularyCard.normalized(card.context) &&
                (card.bookID != nil || ($0.bookTitle==card.bookTitle && $0.pageNumber==card.pageNumber))}) {
            return existing.id
        }
        guard cards.count < Self.maxCards else {throw LearningError.limit}
        cards.append(card);return card.id
    }
    mutating func insertKeepsake(_ keepsake: ForestKeepsake) throws -> Bool {
        guard keepsake.isValid else {throw LearningError.invalid}
        guard !keepsakes.contains(where:{$0.id==keepsake.id || (keepsake.pageID != nil && $0.pageID==keepsake.pageID && $0.bookID==keepsake.bookID)}) else{return false}
        guard keepsakes.count<Self.maxKeepsakes else {throw LearningError.limit}
        keepsakes.append(keepsake);return true
    }

    /// Restoring a backup never replaces current favorites/review history. IDs
    /// are stable across backup copies, so repeated restores do not duplicate.
    mutating func mergeRestored(_ source: LearningCollection, bookMap:[UUID:UUID],pageMap:[UUID:[UUID:UUID]]) throws {
        guard source.isValid else {throw LearningError.invalid}
        for var card in source.cards where !cards.contains(where:{$0.id==card.id}) {
            if let book=card.bookID,let page=card.pageID,let mapped=bookMap[book],let p=pageMap[book]?[page] {
                card.bookID=mapped;card.pageID=p
            } else {card.bookID=nil;card.pageID=nil}
            _=try insert(card)
        }
        for var sticker in source.keepsakes where !keepsakes.contains(where:{$0.id==sticker.id}) {
            if let book=sticker.bookID,let page=sticker.pageID,let mapped=bookMap[book],let p=pageMap[book]?[page] {
                sticker.bookID=mapped;sticker.pageID=p
            } else {sticker.bookID=nil;sticker.pageID=nil}
            _=try insertKeepsake(sticker)
        }
    }
}

enum LearningError: LocalizedError {
    case invalid, limit, notFound, unavailable
    var errorDescription: String? {
        switch self {
        case .invalid: "请选择原句中真实存在、长度合适的词语或短语。"
        case .limit: "收藏空间已满，可以先整理不需要的记录。"
        case .notFound: "原来的词语或书页已变化，请重新选择。"
        case .unavailable: "学习收藏暂时不可用，原有记录已保留。"
        }
    }
}

/// Original concise starter explanations, not copied dictionary content.
/// No network service, account or guessed definition when absent.
enum LocalGlossary {
    private static let entries:[String:String] = [
        "squirrel":"松鼠；常在树上活动的小动物。","forest":"森林；许多树木生长的地方。",
        "rabbit":"兔子；长耳朵、善于跳跃的小动物。","garden":"花园；种植花草或蔬菜的地方。",
        "tree":"树；有树干、树枝和叶子的植物。","leaf":"叶子；植物用来吸收阳光的一部分。",
        "seed":"种子；在适合的条件下可以长成新的植物。","bird":"鸟；有羽毛和翅膀的动物。",
        "acorn":"橡子；橡树的果实。","quiet":"安静的；声音很小。",
        "happy":"开心的；感到快乐。","friend":"朋友；愿意和你一起玩耍或互相帮助的人。",
        "home":"家；我们生活、休息的地方。","read":"阅读；看懂文字表达的意思。",
        "listen":"听；认真注意声音。","little":"小的；尺寸或数量较少。",
        "tiny":"很小的；比一般的小还要小。","big":"大的；尺寸或数量较多。",
        "green":"绿色的；像许多植物叶子的颜色。","flower":"花；植物开出的花朵。",
        "water":"水；人和植物都需要的液体。","sun":"太阳；给地球带来光和热。",
        "moon":"月亮；夜晚有时能看到的地球卫星。","rain":"雨；从云里落下的水滴。",
        "cloud":"云；天空中很多小水滴或冰晶聚集在一起。",
        "look":"看；把注意力放在想观察的东西上。","find":"找到；发现原来正在寻找的东西。",
        "help":"帮助；让别人更容易完成一件事。","play":"玩耍；做喜欢的有趣活动。",
        "book":"书；装有文字或图画的阅读材料。",
        "松鼠":"一种常在树间活动、有蓬松尾巴的小动物。",
        "森林":"众多树木和其他植物共同生长的地方。",
        "种子":"植物的一部分，在合适环境中能长出幼苗。",
        "花园":"种植和观赏花草、植物的地方。",
        "朋友":"愿意来往、互相陪伴和帮助的人。"
    ]
    static func definition(for term:String)->String? {entries[VocabularyCard.normalized(term)]}
}
