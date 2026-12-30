import Foundation
import SQLite3
import CoreGraphics
import ImageIO
import XCTest
@testable import SenLearn

@MainActor
final class LibraryStoreTests: XCTestCase {
    func testImportPersistsImagesOriginalAndReadingPositionAcrossReopen() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        XCTAssertTrue(store.isAvailable)
        let original = Data("original PDF bytes".utf8)
        var material = sampleMaterial(pageCount: 2)
        material.title = "  我的英语书\n"
        material.originalData = original
        material.originalExtension = "PDF"
        let id = try store.importMaterial(material)
        try store.setReadingPosition(bookID: id, index: 1)
        let saved = try XCTUnwrap(store.book(id: id))

        XCTAssertEqual(saved.title, "我的英语书")
        XCTAssertEqual(saved.currentPageIndex, 1)
        XCTAssertEqual(saved.pages.count, 2)
        for (index, page) in saved.pages.enumerated() {
            XCTAssertEqual(try Data(contentsOf: store.imageURL(for: page)), material.pages[index].imageData)
            XCTAssertNotNil(UUID(uuidString: (page.imageFilename as NSString).deletingPathExtension))
        }
        let source = try XCTUnwrap(saved.sourceFilenames.first)
        XCTAssertEqual((source as NSString).pathExtension, "pdf")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Sources/\(source)")), original)

        let reopened = LibraryStore(rootDirectory: root)
        XCTAssertTrue(reopened.isAvailable)
        XCTAssertEqual(reopened.book(id: id), saved)
    }

    func testAppendPreservesPageOrderAndReadingPosition() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        let id = try store.importMaterial(sampleMaterial(pageCount: 2))
        try store.setReadingPosition(bookID: id, index: 1)
        let original = try XCTUnwrap(store.book(id: id))
        let appendedID = try store.importMaterial(sampleMaterial(pageCount: 2, title: "新拍的页面"), appendingTo: id)
        let appended = try XCTUnwrap(store.book(id: id))

        XCTAssertEqual(appendedID, id)
        XCTAssertEqual(store.books.count, 1)
        XCTAssertEqual(appended.title, original.title)
        XCTAssertEqual(appended.currentPageIndex, 1)
        XCTAssertEqual(appended.lastOpenedAt, original.lastOpenedAt)
        XCTAssertEqual(Array(appended.pages.prefix(2)), original.pages)
        XCTAssertEqual(appended.pages.count, 4)
        XCTAssertEqual(Set(appended.pages.map(\.imageFilename)).count, 4)
        XCTAssertEqual(LibraryStore(rootDirectory: root).book(id: id), appended)
    }

    func testStagedCommitAndInterruptedImportRecovery() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        let pdf = try SampleMaterial.makePDF()
        defer { try? FileManager.default.removeItem(at: pdf) }
        let original = try Data(contentsOf: pdf)
        let importer = MaterialImporter()
        let staged = try await importer.stageFile(at: pdf, in: store.stagingDirectory)
        XCTAssertFalse(staged.manifest.pages.isEmpty)
        XCTAssertTrue(store.books.isEmpty)
        let id = try store.commitStaged(staged)
        let book = try XCTUnwrap(store.book(id: id))
        let filename = try XCTUnwrap(book.sourceFilenames.first)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Sources").appendingPathComponent(filename)), original)
        // Simulate a crash after one image rename but before the metadata commit.
        var pending = try StagedMaterial.create(in: store.stagingDirectory, title: "interrupted")
        try pending.add(sampleMaterial().pages[0])
        try pending.writeManifest()
        let orphan = try XCTUnwrap(pending.manifest.pages.first)
        try FileManager.default.moveItem(at: pending.directory.appendingPathComponent(orphan.imageFilename), to: store.imageURL(for: orphan))
        let unrelated = store.stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: false)
        let reopened = LibraryStore(rootDirectory: root)
        XCTAssertEqual(reopened.book(id: id), book)
        XCTAssertTrue(FileManager.default.fileExists(atPath: reopened.imageURL(for: book.pages[0]).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: reopened.imageURL(for: orphan).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.directory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pending.directory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }

    func testStableBookmarksAndPageManagementPreserveCurrentPageAndOriginalOnFailure() throws {
        let root=temporaryRoot()
        defer {try? FileManager.default.removeItem(at:root)}
        let store=LibraryStore(rootDirectory:root)
        var sample=sampleMaterial(pageCount:3)
        sample.originalData=Data("synthetic original".utf8);sample.originalExtension="pdf"
        let id=try store.importMaterial(sample)
        let initial=try XCTUnwrap(store.book(id:id))
        let pages=initial.pages.map(\.id)
        try store.setReadingPosition(bookID:id,index:1)
        try store.toggleBookmark(bookID:id,pageID:pages[1])
        try store.reorderPages(bookID:id,expected:pages,ordered:[pages[2],pages[0],pages[1]])
        let reordered=try XCTUnwrap(store.book(id:id))
        XCTAssertEqual(reordered.currentPageIndex,2)
        XCTAssertEqual(reordered.bookmarkedPageIDs,[pages[1]])
        XCTAssertEqual(PageDirectoryFilter.all.indices(in:reordered),[0,1,2])
        XCTAssertEqual(PageDirectoryFilter.bookmarks.indices(in:reordered),[2],
                       "Bookmark filtering must preserve the true reordered page index, not the row offset.")
        XCTAssertThrowsError(try store.reorderPages(bookID:id,expected:pages,ordered:pages))
        try executeSQL("CREATE TRIGGER refuse_page_delete BEFORE UPDATE ON books BEGIN SELECT RAISE(ABORT, 'fixture'); END;",root:root)
        XCTAssertThrowsError(try store.deletePage(bookID:id,expected:reordered.pages[2]))
        XCTAssertEqual(store.book(id:id),reordered)
        XCTAssertTrue(FileManager.default.fileExists(atPath:store.imageURL(for:reordered.pages[2]).path))
        try executeSQL("DROP TRIGGER refuse_page_delete;",root:root)
        try store.deletePage(bookID:id,expected:reordered.pages[2])
        let remaining=try XCTUnwrap(store.book(id:id))
        XCTAssertEqual(remaining.pages.map(\.id),[pages[2],pages[0]])
        XCTAssertEqual(remaining.currentPageIndex,1)
        XCTAssertEqual(remaining.bookmarkedPageIDs,[])
        XCTAssertTrue(PageDirectoryFilter.bookmarks.indices(in:remaining).isEmpty)
        XCTAssertEqual(PageDirectoryFilter.all.indices(in:remaining),[0,1])
        XCTAssertTrue(FileManager.default.fileExists(atPath:root.appendingPathComponent("Sources").appendingPathComponent(initial.sourceFilenames[0]).path))
        XCTAssertEqual(LibraryStore(rootDirectory:root).book(id:id),remaining)
        try store.deletePage(bookID:id,expected:remaining.pages[0])
        let last=try XCTUnwrap(store.book(id:id)?.pages.first)
        XCTAssertThrowsError(try store.deletePage(bookID:id,expected:last))
    }

    func testRegionReviewRejectsStaleEditorAndInvalidHistoryWithoutChangingPage() throws {
        let root=temporaryRoot()
        defer {try? FileManager.default.removeItem(at:root)}
        let store=LibraryStore(rootDirectory:root)
        let id=try store.importMaterial(sampleMaterial())
        let first=try XCTUnwrap(store.book(id:id)?.pages.first)
        var reviewed=first
        let old=NormalizedRect(x:0.1,y:0.2,width:0.3,height:0.04),fresh=NormalizedRect(x:0.12,y:0.21,width:0.25,height:0.035)
        let original=RecognizedLine(text:"Hcllo",bounds:old,words:[.init(text:"Hcllo",bounds:old)],confidence:0.5)
        reviewed.lines=[try XCTUnwrap(original.applyingCorrection("Hello").applyingRegionRecognition(
            RecognizedLine(text:"Hello",bounds:fresh,words:[.init(text:"Hello",bounds:fresh)],confidence:0.99)))]
        reviewed.recognitionState = .ready;reviewed.recognitionSource = .mixed
        try store.updatePage(reviewed,in:id,expected:first)
        XCTAssertThrowsError(try store.updatePage(first,in:id,expected:first))
        var invalid=reviewed;invalid.lines[0].confidence=1.5
        XCTAssertThrowsError(try store.updatePage(invalid,in:id,expected:reviewed))
        invalid=reviewed;invalid.lines[0].originalBounds=NormalizedRect(x:2,y:0,width:0.1,height:0.1)
        XCTAssertThrowsError(try store.updatePage(invalid,in:id,expected:reviewed))
        XCTAssertEqual(store.book(id:id)?.pages.first,reviewed)
        XCTAssertEqual(LibraryStore(rootDirectory:root).book(id:id)?.pages.first,reviewed)
    }

    func testBackupRoundTripCopiesAndRetainsOriginalOnFailedTransaction() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        var sample = try backupFixture(pageCount: 2)
        sample.originalData = Data("original synthetic document".utf8)
        sample.originalExtension = "pdf"
        sample.pages[0].pdfPageIndex = 0
        sample.pages[1].pdfPageIndex = 1
        let originalID = try store.importMaterial(sample)
        try store.setReadingPosition(bookID: originalID, index: 1)
        var page = try XCTUnwrap(store.book(id: originalID)?.pages.first)
        let bounds = NormalizedRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1)
        let originalLine=RecognizedLine(text:"Hcllo",bounds:bounds,words:[.init(text:"Hcllo",bounds:bounds)],confidence:0.42)
        let fresh=NormalizedRect(x:0.11,y:0.21,width:0.28,height:0.09)
        page.lines=[try XCTUnwrap(originalLine.applyingCorrection("Hello").applyingRegionRecognition(
            RecognizedLine(text:"Hello",bounds:fresh,words:[.init(text:"Hello",bounds:fresh)],confidence:0.99)))]
        page.recognitionSource = .mixed
        page.recognitionState = .ready
        try store.updatePage(page, in: originalID)
        try store.toggleBookmark(bookID:originalID,pageID:page.id)
        let original = try XCTUnwrap(store.book(id: originalID))
        let export = try await store.createBackup()
        defer { store.discardBackup(export) }
        XCTAssertEqual(export.manifest.books, [original])
        // A second preview independent of the first tests the actual atomic commit failure boundary.
        let failed = try await store.previewBackup(export.file)
        try executeSQL("CREATE TRIGGER refuse_copy BEFORE INSERT ON books BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END;", root: root)
        XCTAssertThrowsError(try store.restoreAsCopies(failed))
        XCTAssertEqual(store.books, [original])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Images").path).count, 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Sources").path).count, 1)
        try executeSQL("DROP TRIGGER refuse_copy;", root: root)
        let preview = try await store.previewBackup(export.file)
        XCTAssertEqual(preview.recovery.manifest.books, [original])
        let ids = try store.restoreAsCopies(preview)
        let copy = try XCTUnwrap(store.book(id: XCTUnwrap(ids.first)))
        XCTAssertNotEqual(copy.id, originalID)
        XCTAssertEqual(copy.currentPageIndex, original.currentPageIndex)
        XCTAssertEqual(copy.pages[0].lines, page.lines)
        XCTAssertEqual(copy.pages[0].recognitionSource, .mixed)
        XCTAssertEqual(copy.pages[0].lines.first?.restoringOriginalRecognition(), originalLine)
        XCTAssertEqual(original.pages[0].pdfSource, PDFPageSource(filename: original.sourceFilenames[0], index: 0))
        XCTAssertEqual(copy.pages[0].pdfSource, PDFPageSource(filename: copy.sourceFilenames[0], index: 0))
        XCTAssertEqual(copy.pages[1].pdfSource, PDFPageSource(filename: copy.sourceFilenames[0], index: 1))
        XCTAssertNotEqual(copy.sourceFilenames[0], original.sourceFilenames[0])
        XCTAssertNotEqual(copy.pages[0].id, page.id)
        XCTAssertEqual(copy.bookmarkedPageIDs,[copy.pages[0].id])
        XCTAssertNotEqual(copy.pages[0].imageFilename, page.imageFilename)
        XCTAssertEqual(try Data(contentsOf: store.imageURL(for: copy.pages[0])), sample.pages[0].imageData)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Sources").appendingPathComponent(copy.sourceFilenames[0])), sample.originalData)
        XCTAssertEqual(store.book(id: originalID), original)
        XCTAssertEqual(Set(LibraryStore(rootDirectory: root).books.map(\.id)), Set([originalID, copy.id]))
    }

    func testBackupTamperAndCancelledCopyLeaveShelfUntouched() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        let id = try store.importMaterial(backupFixture())
        let saved = try XCTUnwrap(store.book(id: id))
        let export = try await store.createBackup()
        defer { store.discardBackup(export) }
        var bytes = try Data(contentsOf: export.file)
        bytes[bytes.count - 1] ^= 0x01
        let bad = root.appendingPathComponent("tampered.senlearnbackup")
        try bytes.write(to: bad)
        do {
            _ = try await store.previewBackup(bad)
            XCTFail("Tampered archive was accepted")
        } catch {}
        XCTAssertEqual(store.books, [saved])
        let preview = try await store.previewBackup(export.file)
        let cancelled = Task { @MainActor in
            try store.restoreAsCopies(preview)
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled restore committed")
        } catch is CancellationError {}
        store.discardBackup(preview)
        XCTAssertEqual(store.books, [saved])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Images").path).count, 1)
    }

    func testBackupRejectsImageGeometryMismatchEvenWithValidChecksum() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        var fixture = try backupFixture()
        fixture.pages[0].pixelWidth = 101 // Declared dimensions differ from actual PNG.
        let id = try store.importMaterial(fixture)
        let saved = try XCTUnwrap(store.book(id: id))
        let export = try await store.createBackup()
        defer { store.discardBackup(export) }
        do {
            _ = try await store.previewBackup(export.file)
            XCTFail("Incorrect embedded geometry accepted")
        } catch {}
        XCTAssertEqual(store.books, [saved])
    }

    func testInterruptedBackupRecoveryOnlyRemovesOwnedUnreferencedFiles() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        let id = try store.importMaterial(backupFixture())
        let saved = try XCTUnwrap(store.book(id: id))
        let export = try await store.createBackup()
        let preview = try await store.previewBackup(export.file)
        let originalName = saved.pages[0].imageFilename
        let replacement = UUID().uuidString + ".png"
        let journal: [[String:String]] = [["kind":"image","original":originalName,"replacement":replacement]]
        try JSONSerialization.data(withJSONObject:journal).write(to:preview.workspace.appendingPathComponent("restore.json"))
        let target = root.appendingPathComponent("Images").appendingPathComponent(replacement)
        try FileManager.default.moveItem(at:preview.recovery.directory.appendingPathComponent("Images").appendingPathComponent(originalName),to:target)
        let unrelated = root.appendingPathComponent("BackupWork").appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:unrelated,withIntermediateDirectories:false)
        let restarted = LibraryStore(rootDirectory:root)
        XCTAssertEqual(restarted.book(id:id),saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:preview.workspace.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:unrelated.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:restarted.imageURL(for:saved.pages[0]).path))
    }

    private func backupFixture(pageCount:Int=1) throws -> ImportedMaterial {
        let context=try XCTUnwrap(CGContext(data:nil,width:100,height:200,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red:0.2,green:0.4,blue:0.3,alpha:1))
        context.fill(CGRect(x:0,y:0,width:100,height:200))
        let image=try XCTUnwrap(context.makeImage())
        let bytes=NSMutableData()
        let destination=try XCTUnwrap(CGImageDestinationCreateWithData(bytes,"public.png" as CFString,1,nil))
        CGImageDestinationAddImage(destination,image,nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return ImportedMaterial(title:"合成备份",pages:(0..<pageCount).map{_ in ImportedPage(imageData:bytes as Data,pixelWidth:100,pixelHeight:200)})
    }

    func testCorrectionsAndOriginalRecognitionPersist() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        let id = try store.importMaterial(sampleMaterial())
        var page = try XCTUnwrap(store.book(id: id)?.pages.first)
        let bounds = NormalizedRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1)
        let originalWord = RecognizedWord(text: "Hcllo", bounds: bounds)
        let correctedWord = RecognizedWord(id: originalWord.id, text: "Hello", bounds: bounds)
        page.lines = [RecognizedLine(
            text: "Hello", bounds: bounds, words: [correctedWord],
            originalText: "Hcllo", originalWords: [originalWord]
        )]
        page.recognitionState = .ready
        try store.updatePage(page, in: id)
        try store.renameBook(id: id, title: "  纠错练习  ")

        let reopened = LibraryStore(rootDirectory: root)
        XCTAssertEqual(reopened.book(id: id)?.pages.first, page)
        XCTAssertEqual(reopened.book(id: id)?.title, "纠错练习")
    }

    func testDeleteRemovesOnlyTheSelectedBookAndItsFiles() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        var material = sampleMaterial(pageCount: 2)
        material.originalData = Data("source".utf8)
        material.originalExtension = "pdf"
        let removedID = try store.importMaterial(material)
        let retainedID = try store.importMaterial(sampleMaterial(title: "保留"))
        let removed = try XCTUnwrap(store.book(id: removedID))
        let retained = try XCTUnwrap(store.book(id: retainedID))

        try store.deleteBook(id: removedID)

        XCTAssertNil(store.book(id: removedID))
        XCTAssertEqual(store.book(id: retainedID), retained)
        for page in removed.pages {
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(for: page).path))
        }
        for source in removed.sourceFilenames {
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Sources/\(source)").path))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.imageURL(for: retained.pages[0]).path))
        let reopened = LibraryStore(rootDirectory: root)
        XCTAssertEqual(reopened.books, [retained])
    }

    func testInvalidInputCannotMutateExistingBook() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        let id = try store.importMaterial(sampleMaterial())
        let saved = try XCTUnwrap(store.book(id: id))

        XCTAssertThrowsError(try store.renameBook(id: id, title: " \n "))
        XCTAssertThrowsError(try store.setReadingPosition(bookID: id, index: -1))
        XCTAssertThrowsError(try store.setReadingPosition(bookID: id, index: 1))
        XCTAssertThrowsError(try store.importMaterial(ImportedMaterial(title: "空白", pages: [])))
        XCTAssertThrowsError(try store.importMaterial(sampleMaterial(title: "  ")))
        var invalidMaterial = sampleMaterial()
        invalidMaterial.pages[0].pixelWidth = 0
        XCTAssertThrowsError(try store.importMaterial(invalidMaterial, appendingTo: id))

        var page = saved.pages[0]
        page.lines = [RecognizedLine(
            text: "outside", bounds: NormalizedRect(x: 0.9, y: 0, width: 0.2, height: 0.1), words: []
        )]
        XCTAssertThrowsError(try store.updatePage(page, in: id))
        page = saved.pages[0]
        page.imageFilename = "../library.sqlite"
        XCTAssertThrowsError(try store.updatePage(page, in: id))
        XCTAssertEqual(store.book(id: id), saved)
        XCTAssertEqual(store.books.count, 1)
    }

    func testFailedInsertRollsBackCreatedImagesAndOriginal() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        try executeSQL("CREATE TRIGGER reject_insert BEFORE INSERT ON books BEGIN SELECT RAISE(ABORT, 'test write failure'); END;", root: root)
        var material = sampleMaterial(pageCount: 2)
        material.originalData = Data("original".utf8)
        material.originalExtension = "pdf"

        XCTAssertThrowsError(try store.importMaterial(material))

        XCTAssertTrue(store.books.isEmpty)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Images").path).isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Sources").path).isEmpty)
        XCTAssertTrue(LibraryStore(rootDirectory: root).books.isEmpty)
    }

    func testFailedAppendAndDeletePreservePreviouslySavedBookAndFiles() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        let material = sampleMaterial()
        let id = try store.importMaterial(material)
        let original = try XCTUnwrap(store.book(id: id))
        try executeSQL("CREATE TRIGGER reject_update BEFORE UPDATE ON books BEGIN SELECT RAISE(ABORT, 'test update failure'); END;", root: root)

        XCTAssertThrowsError(try store.importMaterial(sampleMaterial(pageCount: 2), appendingTo: id))
        XCTAssertEqual(store.book(id: id), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Images").path).count, 1)

        try executeSQL("CREATE TRIGGER reject_delete BEFORE DELETE ON books BEGIN SELECT RAISE(ABORT, 'test delete failure'); END;", root: root)
        XCTAssertThrowsError(try store.deleteBook(id: id))
        XCTAssertEqual(store.book(id: id), original)
        XCTAssertEqual(try Data(contentsOf: store.imageURL(for: original.pages[0])), material.pages[0].imageData)
        XCTAssertEqual(LibraryStore(rootDirectory: root).book(id: id), original)
    }

    func testUnreadableMetadataDisablesWritesAndPreservesDatabase() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        let id = try store.importMaterial(sampleMaterial())
        let imageURL = store.imageURL(for: try XCTUnwrap(store.book(id: id)?.pages.first))
        try executeSQL("UPDATE books SET json = x'7B';", root: root)
        let databaseURL = root.appendingPathComponent("library.sqlite")
        let damagedBytes = try Data(contentsOf: databaseURL)

        let reopened = LibraryStore(rootDirectory: root)

        XCTAssertFalse(reopened.isAvailable)
        XCTAssertNotNil(reopened.errorMessage)
        XCTAssertThrowsError(try reopened.importMaterial(sampleMaterial()))
        XCTAssertEqual(try Data(contentsOf: databaseURL), damagedBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: imageURL.path))
    }

    func testUnwritableLibraryLocationIsReportedWithoutClaimingAnEmptyUsableLibrary() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("a file, not a directory".utf8).write(to: root)
        let store = LibraryStore(rootDirectory: root)
        XCTAssertFalse(store.isAvailable)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertThrowsError(try store.importMaterial(sampleMaterial()))
        XCTAssertEqual(try Data(contentsOf: root), Data("a file, not a directory".utf8))
    }

    func testReplacingPageImageResetsOCRAndPreservesBookAndOriginalSource() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        var material = sampleMaterial(pageCount: 2)
        material.originalData = Data("original PDF".utf8)
        material.originalExtension = "pdf"
        let id = try store.importMaterial(material)
        try store.setReadingPosition(bookID: id, index: 1)
        var page = try XCTUnwrap(store.book(id: id)?.pages[1])
        page.lines = [RecognizedLine(text: "Old", bounds: NormalizedRect(x: 0, y: 0, width: 1, height: 1), words: [])]
        page.recognitionState = .ready
        try store.updatePage(page, in: id)
        let before = try XCTUnwrap(store.book(id: id))
        let oldURL = store.imageURL(for: page)
        let replacement = ImportedPage(imageData: Data("new image".utf8), pixelWidth: 200, pixelHeight: 100)
        try store.replacePageImage(replacement, for: page, in: id)
        let after = try XCTUnwrap(store.book(id: id))
        XCTAssertEqual(after.currentPageIndex, 1)
        XCTAssertEqual(after.pages[0], before.pages[0])
        XCTAssertEqual(after.sourceFilenames, before.sourceFilenames)
        XCTAssertEqual(after.pages[1].id, page.id)
        XCTAssertEqual(after.pages[1].pixelWidth, 200)
        XCTAssertEqual(after.pages[1].recognitionState, .pending)
        XCTAssertTrue(after.pages[1].lines.isEmpty)
        XCTAssertNil(after.pages[1].recognitionRotation, "Unrecognized orientation must not be invented.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path))
        XCTAssertEqual(try Data(contentsOf: store.imageURL(for: after.pages[1])), replacement.imageData)
        XCTAssertEqual(LibraryStore(rootDirectory: root).book(id: id), after)
        XCTAssertThrowsError(try store.replacePageImage(replacement, for: page, in: id), "A stale editor must not overwrite the new image.")
        XCTAssertEqual(store.book(id: id), after)
    }

    func testFailedPageReplacementKeepsOriginalImageAndMetadata() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootDirectory: root)
        let material = sampleMaterial()
        let id = try store.importMaterial(material)
        let before = try XCTUnwrap(store.book(id: id))
        let page = before.pages[0]
        try executeSQL("CREATE TRIGGER reject_update BEFORE UPDATE ON books BEGIN SELECT RAISE(ABORT, 'test update failure'); END;", root: root)
        XCTAssertThrowsError(try store.replacePageImage(material.pages[0], for: page, in: id))
        XCTAssertEqual(store.book(id: id), before)
        XCTAssertEqual(try Data(contentsOf: store.imageURL(for: page)), material.pages[0].imageData)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Images").path).count, 1)
        XCTAssertEqual(LibraryStore(rootDirectory: root).book(id: id), before)
    }

    func testActualVocabularyCaptureStickerAndAdditiveBackupRestore() async throws {
        let root=temporaryRoot();defer{try? FileManager.default.removeItem(at:root)}
        let store=LibraryStore(rootDirectory:root)
        let book=try store.importMaterial(try backupFixture(pageCount:1))
        var page=try XCTUnwrap(store.book(id:book)?.pages.first)
        let bounds=NormalizedRect(x:0.1,y:0.2,width:0.4,height:0.05)
        let word=RecognizedWord(text:"rabbit",bounds:bounds)
        page.lines=[RecognizedLine(text:"The quiet rabbit.",bounds:bounds,words:[.init(text:"quiet",bounds:bounds),word])]
        page.recognitionState = .ready
        try store.updatePage(page,in:book)
        let capture=try XCTUnwrap(store.vocabularyCapture(bookID:book,pageID:page.id,wordID:word.id))
        let id=try store.saveVocabulary(capture,selection:"quiet rabbit")
        XCTAssertEqual(try store.saveVocabulary(capture,selection:"quiet rabbit"),id)
        XCTAssertThrowsError(try store.saveVocabulary(capture,selection:"invented"))
        try store.toggleVocabularyFavorite(id)
        try store.reviewVocabulary(id,choice:.againSoon)
        var hunt=try XCTUnwrap(WordHuntSession(page:page,shuffled:false))
        while hunt.phase != .complete {hunt.finishedListening();_=hunt.answer(hunt.target);hunt.advance()}
        XCTAssertTrue(try store.collectKeepsake(session:hunt,bookID:book))
        XCTAssertFalse(try store.collectKeepsake(session:hunt,bookID:book))
        let initial=store.learning
        XCTAssertEqual(LibraryStore(rootDirectory:root).learning,initial)
        let export=try await store.createBackup();defer{store.discardBackup(export)}
        XCTAssertEqual(export.manifest.learning,initial)

        // Failure of the learning-row write must roll back restored books and images.
        try store.removeVocabulary(id)
        try store.removeKeepsake(page.id)
        let before=store.books, empty=store.learning
        let failed=try await store.previewBackup(export.file)
        try executeSQL("CREATE TRIGGER refuse_learning BEFORE UPDATE ON learning_collection BEGIN SELECT RAISE(ABORT,'test learning failure'); END;",root:root)
        XCTAssertThrowsError(try store.restoreAsCopies(failed))
        XCTAssertEqual(store.books,before)
        XCTAssertEqual(store.learning,empty)
        try executeSQL("DROP TRIGGER refuse_learning;",root:root)
        let preview=try await store.previewBackup(export.file)
        let copies=try store.restoreAsCopies(preview)
        let copy=try XCTUnwrap(store.book(id:XCTUnwrap(copies.first)))
        let restored=try XCTUnwrap(store.learning.cards.first)
        XCTAssertEqual(restored.id,id)
        XCTAssertEqual(restored.bookID,copy.id)
        XCTAssertEqual(restored.pageID,copy.pages[0].id)
        XCTAssertEqual(restored.context,initial.cards[0].context)
        XCTAssertTrue(restored.isFavorite)
        XCTAssertTrue(restored.wantsHelp)
        XCTAssertEqual(store.learning.keepsakes.first?.pageID,copy.pages[0].id)
        try store.toggleVocabularyFavorite(id)
        let current=store.learning
        let duplicate=try await store.previewBackup(export.file)
        _=try store.restoreAsCopies(duplicate)
        XCTAssertEqual(store.learning,current,"Repeated recovery must preserve local choices.")
        try store.deleteBook(id:copy.id)
        XCTAssertEqual(store.learning,current,"Book removal must not implicitly erase independently chosen cards.")
    }

    func testLegacyKeepsakeMigrationRetainsOnlyDiscoveriesAndCannotResurrectDeletion() throws {
        let root=temporaryRoot();defer{try? FileManager.default.removeItem(at:root)}
        let suite="senlearn-legacy-learning-\(UUID())"
        let defaults=try XCTUnwrap(UserDefaults(suiteName:suite));defer{defaults.removePersistentDomain(forName:suite)}
        let sticker=ReadingSticker(id:UUID(),bookTitle:"Old book",collectedAt:Date(),discoveries:[
            .init(word:"rabbit",usedHint:true,wrongAttempts:7)])
        let original=try JSONEncoder().encode([sticker])
        defaults.set(original,forKey:"learning.readingStickers.v1")
        let store=LibraryStore(rootDirectory:root,legacyLearningDefaults:defaults)
        XCTAssertTrue(store.learningAvailable)
        XCTAssertEqual(store.learning.keepsakes.first?.words,["rabbit"])
        let encoded=String(decoding:try JSONEncoder().encode(store.learning),as:UTF8.self)
        XCTAssertFalse(encoded.contains("wrongAttempts"))
        XCTAssertFalse(encoded.contains("usedHint"))
        XCTAssertEqual(defaults.data(forKey:"learning.readingStickers.v1"),original)
        try store.removeKeepsake(sticker.id)
        XCTAssertTrue(LibraryStore(rootDirectory:root,legacyLearningDefaults:defaults).learning.keepsakes.isEmpty)
    }

    func testLearningOnlyBackupAndCorruptionDoesNotOverwriteOriginal() async throws {
        let root=temporaryRoot();defer{try? FileManager.default.removeItem(at:root)}
        let target=temporaryRoot();defer{try? FileManager.default.removeItem(at:target)}
        let store=LibraryStore(rootDirectory:root)
        let book=try store.importMaterial(try backupFixture(pageCount:1))
        var page=try XCTUnwrap(store.book(id:book)?.pages.first)
        let b=NormalizedRect(x:0.1,y:0.1,width:0.2,height:0.05)
        let word=RecognizedWord(text:"forest",bounds:b)
        page.lines=[RecognizedLine(text:"forest",bounds:b,words:[word])];page.recognitionState = .ready
        try store.updatePage(page,in:book)
        let capture=try XCTUnwrap(store.vocabularyCapture(bookID:book,pageID:page.id,wordID:word.id))
        let id=try store.saveVocabulary(capture,selection:"forest")
        try store.deleteBook(id:book)
        let archive=try await store.createBackup();defer{store.discardBackup(archive)}
        XCTAssertTrue(archive.manifest.books.isEmpty)
        let destination=LibraryStore(rootDirectory:target)
        let preview=try await destination.previewBackup(archive.file)
        XCTAssertTrue(try destination.restoreAsCopies(preview).isEmpty)
        let restored=try XCTUnwrap(destination.learning.cards.first)
        XCTAssertEqual(restored.id,id)
        XCTAssertNil(restored.bookID);XCTAssertNil(restored.pageID)
        XCTAssertEqual(restored.context,"forest")
        try executeSQL("UPDATE learning_collection SET json=X'00' WHERE id=1;",root:target)
        let reopened=LibraryStore(rootDirectory:target)
        XCTAssertTrue(reopened.isAvailable)
        XCTAssertFalse(reopened.learningAvailable)
        do{_=try await reopened.createBackup();XCTFail("Corrupt learning record may not silently vanish from a complete backup.")}
        catch{}
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("SenLearnTests-\(UUID().uuidString)", isDirectory: false)
    }

    private func sampleMaterial(pageCount: Int = 1, title: String = "练习书") -> ImportedMaterial {
        ImportedMaterial(title: title, pages: (0..<pageCount).map {
            ImportedPage(imageData: Data("encoded image \($0)".utf8), pixelWidth: 100, pixelHeight: 200)
        })
    }

    private func executeSQL(_ sql: String, root: URL) throws {
        var database: OpaquePointer?
        guard sqlite3_open(root.appendingPathComponent("library.sqlite").path, &database) == SQLITE_OK else {
            if let database { sqlite3_close(database) }
            throw TestError.database
        }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw TestError.database }
    }

    private enum TestError: Error { case database }
}
