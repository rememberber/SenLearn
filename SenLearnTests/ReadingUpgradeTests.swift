import XCTest
import UIKit
import SQLite3
import UniformTypeIdentifiers
@testable import SenLearn

@MainActor
final class ReadingUpgradeTests: XCTestCase {
    private func temp() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func sql(_ root: URL, _ query: String) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(root.appendingPathComponent("library.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, query, nil, nil, nil), SQLITE_OK)
    }

    private func material() throws -> ImportedMaterial {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 240), format: format).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 240))
        }
        let page = ImportedPage(imageData: try XCTUnwrap(image.jpegData(compressionQuality: 0.9)), pixelWidth: 120, pixelHeight: 240)
        return ImportedMaterial(title: "Forest", pages: [page, page], originalData: Data("%PDF-test".utf8), originalExtension: "pdf")
    }

    func testPositionIsIndependentOfBookJSONAndRollsBackOnFailure() throws {
        let root = try temp()
        let store = LibraryStore(rootDirectory: root)
        let id = try store.importMaterial(material())
        try sql(root, "CREATE TRIGGER block_book BEFORE UPDATE ON books BEGIN SELECT RAISE(ABORT,'no rewrite'); END;")
        try store.setReadingPosition(bookID: id, index: 1)
        try sql(root, "CREATE TRIGGER block_position BEFORE UPDATE ON positions BEGIN SELECT RAISE(ABORT,'full'); END;")
        XCTAssertThrowsError(try store.setReadingPosition(bookID: id, index: 0))
        XCTAssertEqual(store.book(id: id)?.currentPageIndex, 1)
        XCTAssertEqual(LibraryStore(rootDirectory: root).books, store.books)
        try store.deleteBook(id: id)
        try sql(root, "CREATE TABLE probe (n INTEGER CHECK(n=0)); INSERT INTO probe SELECT COUNT(*) FROM positions;")
    }

    func testLegacyBookProgressSurvivesSchemaUpgrade() throws {
        let root = try temp()
        let id: UUID
        do {
            let store = LibraryStore(rootDirectory: root)
            id = try store.importMaterial(material())
            try store.setReadingPosition(bookID: id, index: 1)
            try store.renameBook(id: id, title: "旧书架")
        }
        // Recreate the old on-disk schema with the page number in the book JSON.
        try sql(root, "DROP TABLE positions; DROP TABLE learning;")
        let upgraded = LibraryStore(rootDirectory: root)
        XCTAssertEqual(upgraded.book(id: id)?.currentPageIndex, 1)
        try upgraded.setReadingPosition(bookID: id, index: 0)
        let reopened = LibraryStore(rootDirectory: root)
        XCTAssertEqual(reopened.book(id: id)?.currentPageIndex, 0)
        XCTAssertEqual(reopened.book(id: id)?.title, "旧书架")
    }

    func testSelectedPhotosStageBeforeFetchingTheNextAndRollbackOnSaveFailure() async throws {
        let staging = try temp()
        let input = try material().pages[0].imageData
        let result = try await MaterialImporter(stagingDirectory: staging)
            .importSelectedPhotos(count: 2, title: "Two", load: { index in
                let files = try FileManager.default.contentsOfDirectory(atPath: staging.path)
                XCTAssertEqual(files.count, index)
                return input
            }, onProgress: { _, _ in })
        let root = try temp()
        let store = LibraryStore(rootDirectory: root)
        try sql(root, "CREATE TRIGGER block_insert BEFORE INSERT ON books BEGIN SELECT RAISE(ABORT,'full'); END;")
        XCTAssertThrowsError(try store.importMaterial(result))
        XCTAssertTrue(store.books.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Images").path).isEmpty)
    }

    func testStagedPDFAndThumbnail() async throws {
        let staging = try temp()
        let pdf = try SampleMaterial.makePDF()
        defer { try? FileManager.default.removeItem(at: pdf) }
        let value = try await MaterialImporter(stagingDirectory: staging).importFile(at: pdf)
        XCTAssertTrue(value.pages.allSatisfy { $0.imageData.isEmpty && $0.stagedImage != nil })
        XCTAssertNil(value.originalData)
        XCTAssertNotNil(value.stagedOriginal)
        let store = LibraryStore(rootDirectory: try temp())
        let id = try store.importMaterial(value)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
        let page = try XCTUnwrap(store.book(id: id)?.pages.first)
        let image = await ThumbnailCache.shared.image(at: store.imageURL(for: page), pixels: 112)
        XCTAssertEqual(image?.cgImage?.width, 112)
        let cached = await ThumbnailCache.shared.image(at: store.imageURL(for: page), pixels: 112)
        XCTAssertTrue(image === cached)
    }

    func testBackupMergesOnceRestoresCorrectionsAndRejectsDamage() async throws {
        let root = try temp()
        let store = LibraryStore(rootDirectory: root.appendingPathComponent("original"))
        let value = try material()
        let id = try store.importMaterial(value)
        var page = try XCTUnwrap(store.book(id: id)?.pages.first)
        let rect = NormalizedRect(x: 0.1, y: 0.1, width: 0.2, height: 0.1)
        let word = RecognizedWord(text: "Tree", bounds: rect)
        page.lines = [RecognizedLine(text: "Tree", bounds: rect, words: [word]).applyingCorrection("Trees")]
        page.recognitionState = .ready
        try store.updatePage(page, in: id)
        try store.setReadingPosition(bookID: id, index: 1)
        let entry = SavedWord(text: "Tree", sentence: "A tree.", bookTitle: "Forest", pageNumber: 1)
        try store.updateCollection {
            $0.toggle(entry)
            $0.review(entry.id, remembered: true)
            $0.stickers.append(ReadingSticker(id: page.id, bookTitle: "Forest", collectedAt: Date(),
                                             discoveries: [.init(word: "Tree", usedHint: false, wrongAttempts: 0)]))
        }
        XCTAssertEqual(UTType(filenameExtension: "senlearn")?.identifier, "com.senlearn.backup")
        let archive = root.appendingPathComponent("backup.senlearn")
        try await store.exportBackup(to: archive)
        let target = root.appendingPathComponent("target")
        let restored = LibraryStore(rootDirectory: target)
        try sql(target, "CREATE TRIGGER block_learning BEFORE INSERT ON learning BEGIN SELECT RAISE(ABORT,'full'); END;")
        do { _ = try await restored.restoreBackup(from: archive); XCTFail("Expected rollback") } catch {}
        XCTAssertTrue(restored.books.isEmpty)
        XCTAssertTrue(LibraryStore(rootDirectory: target).books.isEmpty)
        for folder in ["Images","Sources"] {
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.appendingPathComponent(folder).path).isEmpty)
        }
        try sql(target, "DROP TRIGGER block_learning;")
        let added = try await restored.restoreBackup(from: archive)
        XCTAssertEqual(added, 1)
        let book = try XCTUnwrap(restored.book(id: id))
        XCTAssertEqual(book.pages.first?.lines, page.lines)
        XCTAssertEqual(book.currentPageIndex, 1)
        XCTAssertEqual(try Data(contentsOf: restored.imageURL(for: book.pages[0])), value.pages[0].imageData)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("Sources/" + book.sourceFilenames[0])), value.originalData)
        XCTAssertEqual(LibraryStore(rootDirectory: target).collection, store.collection)
        try restored.renameBook(id: id, title: "本机书名")
        let again = try await restored.restoreBackup(from: archive)
        XCTAssertEqual(again, 0)
        XCTAssertEqual(restored.books.first?.title, "本机书名")
        XCTAssertEqual(restored.collection, store.collection)
        var bytes = try Data(contentsOf: archive)
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: archive)
        let empty = LibraryStore(rootDirectory: try temp())
        do { _ = try await empty.restoreBackup(from: archive); XCTFail("Corrupt archive accepted") } catch {}
        XCTAssertTrue(empty.books.isEmpty)
        XCTAssertEqual(empty.collection, ReadingCollection())
    }

    func testOfflineSentencePlaybackAdvancesAndClearsHighlights() async throws {
        let player = SpeechPlayer()
        let previous = player.engine
        defer { player.stop(); player.engine = previous }
        player.engine = .kokoro
        let first = ReadingSentence(text: "Tree.", wordIDs: [UUID()])
        let second = ReadingSentence(text: "Seed.", wordIDs: [UUID()])
        var finished = false
        player.speak([first, second]) { finished = true }
        var seen: [ReadingSentence] = []
        for _ in 0..<900 {
            if !player.isSpeaking { break }
            if let current = player.speakingSentence, seen.last != current { seen.append(current) }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(finished, player.statusMessage ?? "Playback timed out")
        XCTAssertEqual(seen, [first, second])
        XCTAssertNil(player.speakingSentence)
        finished = false
        player.speak([first, second]) { finished = true }
        for _ in 0..<100 where player.speakingSentence == nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(player.speakingSentence, first)
        player.stop()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(player.speakingSentence)
        XCTAssertFalse(player.isSpeaking)
        XCTAssertFalse(finished)
    }

    func testReviewAndCaseInsensitiveFavorites() throws {
        var collection = ReadingCollection()
        let entry = SavedWord(text: "Tree", sentence: "A tree.", bookTitle: "Forest", pageNumber: 2)
        collection.toggle(entry)
        let now = Date()
        collection.review("tree", remembered: true, now: now)
        XCTAssertEqual(collection.words.first?.nextReview, Calendar.current.date(byAdding: .day, value: 1, to: now))
        collection.review("tree", remembered: false, now: now)
        XCTAssertEqual(collection.words.first?.nextReview, now)
        collection.toggle(SavedWord(text: "tree", sentence: "", bookTitle: "", pageNumber: 1))
        XCTAssertTrue(collection.words.isEmpty)
    }

    func testRepeatedWordAndCorrectedLineHaveDistinctSentenceHighlights() {
        let r = NormalizedRect(x: 0, y: 0, width: 0.1, height: 0.1)
        let r2 = NormalizedRect(x: 0.5, y: 0, width: 0.1, height: 0.1)
        let a = RecognizedWord(text: "Tree", bounds: r)
        let b = RecognizedWord(text: "Tree", bounds: r2)
        let original = RecognizedLine(text: "Tree. Tree.", bounds: r, words: [a,b])
        let corrected = RecognizedLine(text: "Bird", bounds: r2, words: []).applyingCorrection("A bird.")
        let parts = TextRecognizer.sentences(in: [original, corrected])
        XCTAssertEqual(parts.map(\.boxes), [[r],[r2],[r2]])
        XCTAssertEqual(parts.map(\.wordIDs), [[a.id],[b.id],[]])
    }

    func testResizePreservesZoomAndCenterButNewPageFits() {
        let view = PageScrollView()
        view.pageSize = CGSize(width: 1000, height: 1500)
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 600)
        view.layoutIfNeeded()
        view.zoomScale = 2 * view.minimumZoomScale
        view.contentOffset = CGPoint(x: 140, y: 200)
        let center = view.bounds.midY / view.zoomScale
        view.frame.size.height = 490
        view.layoutIfNeeded()
        XCTAssertEqual(view.zoomScale / view.minimumZoomScale, 2, accuracy: 0.01)
        XCTAssertEqual(view.bounds.midY / view.zoomScale, center, accuracy: 2)
        view.needsFit = true
        view.setNeedsLayout()
        view.layoutIfNeeded()
        XCTAssertEqual(view.zoomScale, view.minimumZoomScale, accuracy: 0.001)
    }
}
