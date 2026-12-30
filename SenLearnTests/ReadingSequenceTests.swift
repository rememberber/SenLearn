import XCTest
@testable import SenLearn

final class ReadingSequenceTests: XCTestCase {
    func testStaleCompletionCannotAdvanceNewPageOrNewPlayback() {
        let page=UUID()
        var run=ReadingSequence(pageID:page,continuous:true)
        let first=run
        XCTAssertTrue(run.matches(first))
        run.lineIndex+=1
        XCTAssertFalse(run.matches(first))
        let second=run
        run.pageID=UUID();run.lineIndex=0;run.waiting=true
        XCTAssertFalse(run.matches(second))
        XCTAssertFalse(run.matches(run))
        run.waiting=false
        XCTAssertTrue(run.matches(run))
        XCTAssertFalse(ReadingSequence(pageID:page,continuous:true).matches(first))
    }
}
