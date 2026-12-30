import XCTest
@testable import SenLearn

final class CorrectionTests: XCTestCase {
    func testEditingInvalidatesGeometryAndRepeatedEditsKeepOriginalForUndo() {
        let bounds = NormalizedRect(x: 0.1, y: 0.2, width: 0.3, height: 0.04)
        let original = RecognizedLine(text: "A trec.", bounds: bounds, words: [RecognizedWord(text: "trec", bounds: bounds)])
        let first = original.applyingCorrection("A tree.")
        XCTAssertEqual(first.id, original.id)
        XCTAssertTrue(first.words.isEmpty, "An edited sentence cannot keep unverified word positions.")
        let second = first.applyingCorrection("A big tree.")
        XCTAssertEqual(second.originalText, original.text)
        XCTAssertEqual(second.originalWords, original.words)
        XCTAssertTrue(second.words.isEmpty)
        let restored = second.applyingCorrection(original.text)
        XCTAssertEqual(restored, original)
    }

    func testRegionReviewPreservesManualTextAndRestoresActualGeometry() throws {
        let old = NormalizedRect(x:0.1,y:0.2,width:0.3,height:0.04)
        let fresh = NormalizedRect(x:0.11,y:0.21,width:0.28,height:0.035)
        let original = RecognizedLine(text:"A trec.",bounds:old,words:[RecognizedWord(text:"trec",bounds:old)],confidence:0.48)
        let corrected = original.applyingCorrection("A tree.")
        XCTAssertTrue(original.needsReview)
        XCTAssertTrue(corrected.words.isEmpty)
        let wrong = RecognizedLine(text:"A tree?",bounds:fresh,words:[RecognizedWord(text:"tree",bounds:fresh)],confidence:0.99)
        XCTAssertNil(corrected.applyingRegionRecognition(wrong))
        let matching = RecognizedLine(text:"A tree.",bounds:fresh,words:[RecognizedWord(text:"tree",bounds:fresh)],confidence:0.98)
        let verified = try XCTUnwrap(corrected.applyingRegionRecognition(matching))
        XCTAssertEqual(verified.id, original.id)
        XCTAssertEqual(verified.text,corrected.text)
        XCTAssertEqual(verified.words,matching.words)
        XCTAssertEqual(verified.bounds,fresh)
        XCTAssertFalse(verified.needsReview)
        XCTAssertEqual(verified.restoringOriginalRecognition(),original)
        let editAgain = verified.applyingCorrection("A bigger tree.")
        XCTAssertTrue(editAgain.words.isEmpty)
        XCTAssertEqual(editAgain.restoringOriginalRecognition(),original)
    }

    func testSameTextRegionUpdateKeepsOldGeometryForExplicitUndoAndLegacyDecode() throws {
        let old = NormalizedRect(x:0.1,y:0.2,width:0.3,height:0.04)
        let new = NormalizedRect(x:0.13,y:0.21,width:0.24,height:0.035)
        let original = RecognizedLine(text:"tree",bounds:old,words:[RecognizedWord(text:"tree",bounds:old)])
        let candidate = RecognizedLine(text:"tree",bounds:new,words:[RecognizedWord(text:"tree",bounds:new)],confidence:0.9)
        let verified = try XCTUnwrap(original.applyingRegionRecognition(candidate))
        XCTAssertEqual(verified.restoringOriginalRecognition(),original)
        XCTAssertEqual(try JSONDecoder().decode(RecognizedLine.self,from:JSONEncoder().encode(verified)),verified)
        let legacy=try JSONDecoder().decode(RecognizedLine.self,from:JSONEncoder().encode(original))
        XCTAssertNil(legacy.confidence)
        XCTAssertNil(legacy.originalBounds)
    }
}
