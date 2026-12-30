import XCTest
@testable import SenLearn

final class KokoroTextNormalizationTests: XCTestCase {
    func testStandaloneEnglishNumbersOnly() {
        XCTAssertEqual(KokoroTextNormalization.englishNumbers("I have 2 apples and 12 books."),"I have two apples and twelve books.")
        XCTAssertEqual(KokoroTextNormalization.englishNumbers("42"),"forty-two")
        XCTAssertEqual(KokoroTextNormalization.englishNumbers("3.05"),"three point zero five")
        XCTAssertEqual(KokoroTextNormalization.englishNumbers("007"),"zero zero seven")
        XCTAssertEqual(KokoroTextNormalization.englishNumbers("A2 2nd B100"),"A2 2nd B100")
    }
}
