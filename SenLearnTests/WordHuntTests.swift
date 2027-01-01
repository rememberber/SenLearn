import XCTest
@testable import SenLearn

@MainActor
final class WordHuntTests: XCTestCase {
    func testAccessibilityKeepsWordIdentityAcrossFeedbackUpdates() throws {
        let surface = PageSurface(frame:CGRect(x:0,y:0,width:1000,height:1000))
        let target = word("seed")
        surface.words = [target]
        surface.refreshAccessibility()
        let original = try XCTUnwrap(surface.accessibilityElements?.first as? WordAccessibilityElement)
        surface.choosingAnswer = true; surface.selectedID = target.id
        surface.refreshAccessibility()
        let updated = try XCTUnwrap(surface.accessibilityElements?.first as? WordAccessibilityElement)
        XCTAssertTrue(original === updated)
        XCTAssertTrue(updated.accessibilityTraits.contains(.selected))
        XCTAssertEqual(updated.accessibilityHint,"点两下选择这个词")
        surface.words = []; surface.refreshAccessibility()
        XCTAssertTrue(surface.accessibilityElements?.isEmpty == true)
    }

    private func word(_ text: String, x: Double = 0.1) -> RecognizedWord {
        RecognizedWord(text: text, bounds: NormalizedRect(x: x, y: 0.5, width: 0.12, height: 0.05))
    }
    private func page(_ words: [RecognizedWord]) -> BookPage {
        BookPage(imageFilename: "sample.jpg", pixelWidth: 1000, pixelHeight: 1000,
                 lines: [RecognizedLine(text: words.map(\.text).joined(separator: " "),
                                        bounds: NormalizedRect(x: 0, y: 0, width: 1, height: 1), words: words)],
                 recognitionState: .ready)
    }
    private func completed(_ page: BookPage) throws -> WordHuntSession {
        var session = try XCTUnwrap(WordHuntSession(page: page, shuffled: false))
        while session.phase != .complete {
            session.finishedListening()
            XCTAssertEqual(session.answer(session.target), .found)
            session.advance()
        }
        return session
    }

    func testFiltersUnsupportedTextBadGeometryAndDuplicateSpellings() {
        let sample = page([word("The"),word("seed"),word("SEED!"),word("松鼠"),word("123"),
                           word("tree",x: .nan),word("forest",x: 1.1),word("two"),word("squirrel")])
        XCTAssertEqual(WordHuntSession.eligibleWords(on: sample).map(\.text), ["seed", "squirrel"])
        var pending = sample; pending.recognitionState = .pending
        XCTAssertNil(WordHuntSession(page: pending))
        var corrected = sample; corrected.lines = sample.lines.map { $0.applyingCorrection("新的校对文字") }
        XCTAssertNil(WordHuntSession(page: corrected), "Corrected lines without word geometry cannot become questions.")
    }

    func testRequiresNaturalAudioCompletionAndAcceptsAnyEquivalentOccurrence() throws {
        var session = try XCTUnwrap(WordHuntSession(page: page([word("seed"),word("tree")]),shuffled:false))
        XCTAssertEqual(session.answer(word("Seed!",x:0.7)),.needsAudio)
        session.finishedListening()
        session.beginListening() // Replay or background interruption requires a new successful listen.
        XCTAssertEqual(session.answer(word("seed")),.needsAudio)
        session.finishedListening()
        XCTAssertEqual(session.answer(word("Seed!",x:0.7)),.found)
        XCTAssertEqual(session.answer(word("seed")),.ignored)
        XCTAssertEqual(session.discoveries.count,1)
    }

    func testHintAndWrongAttemptsAreRecordedWithoutDroppingAQuestion() throws {
        var session = try XCTUnwrap(WordHuntSession(page:page([word("seed"),word("tree")]),shuffled:false))
        session.finishedListening()
        XCTAssertEqual(session.answer(word("tree")),.tryAgain)
        session.requestHint()
        XCTAssertEqual(session.answer(word("seed")),.found)
        XCTAssertEqual(session.discoveries.first,.init(word:"seed",usedHint:true,wrongAttempts:1))
        session.advance()
        XCTAssertFalse(session.heard); XCTAssertFalse(session.usedHint); XCTAssertEqual(session.wrongAttempts,0)
        session.advance()
        XCTAssertEqual(session.index,1,"Only a found answer can advance the game.")
    }

    func testShortPageCreatesOneTaskAndLongPageCapsAtThree() throws {
        let single = try completed(page([word("seed")]))
        XCTAssertEqual(single.discoveries.count,1)
        let longer = try completed(page([word("seed"),word("tree"),word("forest"),word("squirrel")]))
        XCTAssertEqual(longer.discoveries.count,3)
        var ended = longer; ended.advance()
        XCTAssertEqual(ended,longer)
    }

    func testStickerPersistsOncePerPageAndIncompleteGamesDoNotAward() throws {
        let suite = "SenLearnTests.WordHunt.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let sample = page([word("seed")])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root, legacyDefaults: defaults)
        let incomplete = try XCTUnwrap(WordHuntSession(page:sample))
        XCTAssertFalse(try store.updateCollection { $0.collect(session:incomplete,bookTitle:"Test") })
        let session = try completed(sample)
        XCTAssertTrue(try store.updateCollection { $0.collect(session:session,bookTitle:"Test") })
        XCTAssertFalse(try store.updateCollection { $0.collect(session:session,bookTitle:"Test") })
        let reopened = LibraryStore(rootDirectory: root, legacyDefaults: defaults)
        XCTAssertEqual(reopened.collection.stickers.count,1)
        XCTAssertEqual(reopened.collection.stickers.first?.discoveries,session.discoveries)
        var reRecognized = sample
        reRecognized.lines[0].words = [word("tree")]
        let other = try completed(reRecognized)
        XCTAssertFalse(try reopened.updateCollection { $0.collect(session: other, bookTitle: "Test") })
    }

    func testDamagedStickerDataIsPreserved() throws {
        let suite = "SenLearnTests.WordHunt.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let damaged = Data([0,1,2,3])
        defaults.set(damaged,forKey:"learning.readingStickers.v1")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root, legacyDefaults: defaults)
        let session = try completed(page([word("seed")]))
        XCTAssertThrowsError(try store.updateCollection { $0.collect(session: session,bookTitle:"Test") })
        XCTAssertEqual(defaults.data(forKey:"learning.readingStickers.v1"),damaged)
    }

    func testExistingStickersMigrateOnlyAfterSuccessfulWrite() throws {
        let suite = "SenLearnTests.WordHunt.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        var legacy = ReadingCollection()
        legacy.collect(session: try completed(page([word("seed")])), bookTitle: "Test")
        try defaults.set(JSONEncoder().encode(legacy.stickers), forKey: "learning.readingStickers.v1")
        XCTAssertEqual(LibraryStore(rootDirectory: root, legacyDefaults: defaults).collection, legacy)
        XCTAssertNil(defaults.data(forKey: "learning.readingStickers.v1"))
        XCTAssertEqual(LibraryStore(rootDirectory: root).collection, legacy)
    }

    func testStoppedSpeechDoesNotSignalNaturalCompletion() async {
        let player = SpeechPlayer()
        let previousEngine = player.engine
        defer { player.stop(); player.engine = previousEngine }
        player.engine = .system
        var completed = false
        player.speak("seed",onFinished:{completed=true})
        player.stop()
        await Task.yield(); await Task.yield()
        XCTAssertFalse(completed)
        player.speak("123",onFinished:{completed=true})
        XCTAssertNotNil(player.statusMessage)
        player.stop()
        XCTAssertFalse(completed)
    }
}
