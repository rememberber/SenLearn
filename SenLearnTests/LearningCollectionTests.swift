import XCTest
@testable import SenLearn

final class LearningCollectionTests:XCTestCase {
    private let book=UUID(), page=UUID()
    private let now=Date(timeIntervalSince1970:1_800_000_000)
    private func card(_ term:String="rabbit")->VocabularyCard {
        VocabularyCard(bookID:book,pageID:page,bookTitle:"Forest",pageNumber:2,
                       term:term,context:"The quiet rabbit.",collectedAt:now)
    }
    func testLocalContextDeduplicatesAndFavoriteIsIndependent() throws {
        var collection=LearningCollection()
        let original=card()
        XCTAssertEqual(try collection.insert(original),original.id)
        var duplicate=card("RABBIT")
        duplicate=VocabularyCard(bookID:book,pageID:page,bookTitle:"Renamed",pageNumber:1,
            term:"RABBIT",context:"The quiet rabbit.",collectedAt:now)
        XCTAssertEqual(try collection.insert(duplicate),original.id)
        XCTAssertEqual(collection.cards.count,1)
        XCTAssertFalse(collection.cards[0].isFavorite)
        XCTAssertTrue(collection.cards[0].isDue(at:now))
        XCTAssertThrowsError(try collection.insert(card("outside")))
    }
    func testLightReviewUsesOnlyOptInChoicesAndNoOverduePenalty() {
        var item=card()
        let calendar=Calendar(identifier:.gregorian)
        item.review(.comfortable,now:now,calendar:calendar)
        XCTAssertEqual(item.nextReviewAt,calendar.date(byAdding:.day,value:3,to:now))
        XCTAssertEqual(item.reviewStage,1)
        let later=calendar.date(byAdding:.day,value:30,to:now)!
        XCTAssertTrue(item.isDue(at:later))
        XCTAssertEqual(item.reviewStage,1,"Time passing must not penalize or modify a card.")
        item.review(.againSoon,now:later,calendar:calendar)
        XCTAssertTrue(item.wantsHelp)
        XCTAssertEqual(item.reviewStage,1)
        item.review(.comfortable,now:later,calendar:calendar)
        XCTAssertFalse(item.wantsHelp)
        XCTAssertEqual(item.nextReviewAt,calendar.date(byAdding:.day,value:7,to:later))
    }
    func testMissingGlossaryExplicitAndRestoreDoesNotOverwriteCurrentRecord() throws {
        XCTAssertNotNil(LocalGlossary.definition(for:"Rabbit"))
        XCTAssertNil(LocalGlossary.definition(for:"unlisted invented phrase"))
        let item=card()
        var incoming=LearningCollection();_=try incoming.insert(item)
        var local=incoming
        local.cards[0].isFavorite=true
        local.cards[0].review(.againSoon,now:now)
        let existing=local
        try local.mergeRestored(incoming,bookMap:[book:UUID()],pageMap:[book:[page:UUID()]])
        XCTAssertEqual(local,existing)
        let bookCopy=UUID(),pageCopy=UUID()
        var empty=LearningCollection()
        try empty.mergeRestored(incoming,bookMap:[book:bookCopy],pageMap:[book:[page:pageCopy]])
        XCTAssertEqual(empty.cards[0].bookID,bookCopy)
        XCTAssertEqual(empty.cards[0].pageID,pageCopy)
        XCTAssertEqual(empty.cards[0].context,item.context)
        XCTAssertEqual(empty.cards[0].id,item.id)
        try empty.mergeRestored(incoming,bookMap:[book:UUID()],pageMap:[book:[page:UUID()]])
        XCTAssertEqual(empty.cards.count,1)
    }
}
