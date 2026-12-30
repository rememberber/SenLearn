import Combine
import Foundation
import SQLite3

/// Keeps page images and original imports on disk, with book metadata in SQLite.
/// Published state changes only after the corresponding database transaction commits.
@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var books: [Book] = []
    @Published private(set) var learning = LearningCollection()
    @Published private(set) var learningAvailable = false
    @Published private(set) var learningError: String?
    @Published var errorMessage: String?
    @Published private(set) var backupBusy = false
    private let backupEngine = LibraryBackup()
    private(set) var isAvailable = false

    private let rootDirectory: URL
    private let imagesDirectory: URL
    private let sourcesDirectory: URL
    let stagingDirectory: URL
    private let backupDirectory: URL
    // SQLite access is confined to the main actor; deinit only closes the handle.
    nonisolated(unsafe) private var database: OpaquePointer?

    init(rootDirectory: URL? = nil, legacyLearningDefaults: UserDefaults? = nil) {
        let defaultRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SenLearn", isDirectory: true)
        let root = rootDirectory ?? defaultRoot
        self.rootDirectory = root
        imagesDirectory = root.appendingPathComponent("Images", isDirectory: true)
        sourcesDirectory = root.appendingPathComponent("Sources", isDirectory: true)
        stagingDirectory = root.appendingPathComponent("Imports", isDirectory: true)
        backupDirectory = root.appendingPathComponent("BackupWork", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try openDatabase()
            let loadedBooks = try loadBooks()
            try FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: sourcesDirectory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            recoverInterruptedImports(loadedBooks)
            try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            recoverInterruptedBackups(loadedBooks)
            books = sorted(loadedBooks)
            isAvailable = true
            // A damaged learning record must not silently replace data or prevent
            // reading an otherwise intact library.
            do {
                if let saved = try loadLearning() {
                    learning = saved
                } else {
                    var migrated = LearningCollection()
                    let defaults = legacyLearningDefaults ?? (rootDirectory == nil ? .standard : nil)
                    if let data=defaults?.data(forKey:"learning.readingStickers.v1") {
                        let legacy=try JSONDecoder().decode([ReadingSticker].self,from:data)
                        guard legacy.count<=LearningCollection.maxKeepsakes else {throw LearningError.limit}
                        for item in legacy {
                            let source=loadedBooks.first(where:{$0.pages.contains(where:{$0.id==item.id})})
                            let sticker=ForestKeepsake(id:item.id,bookID:source?.id,pageID:source == nil ? nil:item.id,
                                bookTitle:item.bookTitle,words:item.discoveries.map(\.word),collectedAt:item.collectedAt)
                            _=try migrated.insertKeepsake(sticker)
                        }
                    }
                    try transaction {try writeLearning(migrated)}
                    learning=migrated
                }
                learningAvailable=true
            } catch {
                learningError="学习收藏读取失败，原记录已保留。\(error.localizedDescription)"
            }
        } catch {
            // Never replace an unreadable database with an empty library.
            if let database { sqlite3_close(database) }
            database = nil
            errorMessage = "书架读取失败，原有资料已保留。\(error.localizedDescription)"
        }
    }

    deinit {
        if let database { sqlite3_close(database) }
    }

    func book(id: UUID) -> Book? {
        books.first { $0.id == id }
    }

    func vocabularyCapture(bookID:UUID,pageID:UUID,wordID:UUID)->VocabularyCapture? {
        guard let book=book(id:bookID),let index=book.pages.firstIndex(where:{$0.id==pageID}) else{return nil}
        let page=book.pages[index]
        guard let line=page.lines.first(where:{$0.words.contains(where:{$0.id==wordID})}),
              let word=line.words.first(where:{$0.id==wordID}) else{return nil}
        let sentence=TextRecognizer.sentence(containing:wordID,in:page.lines)
        var context=sentence.isEmpty ? line.text : sentence
        if context.count>700 || context.range(of:word.text,options:[.caseInsensitive,.diacriticInsensitive])==nil {
            context=line.text
        }
        if context.count>700, let match=context.range(of:word.text,options:[.caseInsensitive,.diacriticInsensitive]) {
            let start=context.index(match.lowerBound,offsetBy:-min(300,context.distance(from:context.startIndex,to:match.lowerBound)))
            let end=context.index(start,offsetBy:min(700,context.distance(from:start,to:context.endIndex)))
            context=String(context[start..<end])
        }
        guard !context.isEmpty,context.count<=700,
              context.range(of:word.text,options:[.caseInsensitive,.diacriticInsensitive]) != nil else{return nil}
        return VocabularyCapture(id:word.id,bookID:book.id,pageID:page.id,bookTitle:book.title,
                                 pageNumber:index+1,word:word.text,context:context)
    }

    @discardableResult
    func saveVocabulary(_ capture:VocabularyCapture,selection:String)throws->UUID {
        try requireLearningAvailable()
        guard let actual=vocabularyCapture(bookID:capture.bookID,pageID:capture.pageID,wordID:capture.id),
              actual==capture else{throw LearningError.notFound}
        let trimmed=selection.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !trimmed.isEmpty,trimmed.count<=64,
              let match=actual.context.range(of:trimmed,options:[.caseInsensitive,.diacriticInsensitive]) else{throw LearningError.invalid}
        let card=VocabularyCard(bookID:actual.bookID,pageID:actual.pageID,bookTitle:actual.bookTitle,
            pageNumber:actual.pageNumber,term:String(actual.context[match]),context:actual.context,collectedAt:Date())
        var next=learning;let id=try next.insert(card)
        if next != learning {try saveLearning(next)}
        return id
    }

    func toggleVocabularyFavorite(_ id:UUID)throws {
        try requireLearningAvailable()
        var next=learning
        guard let index=next.cards.firstIndex(where:{$0.id==id}) else{throw LearningError.notFound}
        next.cards[index].isFavorite.toggle();try saveLearning(next)
    }

    func reviewVocabulary(_ id:UUID,choice:VocabularyCard.ReviewChoice,now:Date=Date())throws {
        try requireLearningAvailable()
        var next=learning
        guard let index=next.cards.firstIndex(where:{$0.id==id}) else{throw LearningError.notFound}
        next.cards[index].review(choice,now:now);try saveLearning(next)
    }

    func removeVocabulary(_ id:UUID)throws {
        try requireLearningAvailable()
        var next=learning
        next.cards.removeAll{$0.id==id}
        if next != learning {try saveLearning(next)}
    }

    @discardableResult
    func collectKeepsake(session:WordHuntSession,bookID:UUID)throws->Bool {
        try requireLearningAvailable()
        guard session.phase == .complete,!session.discoveries.isEmpty,
              let book=book(id:bookID),book.pages.contains(where:{$0.id==session.pageID}) else{return false}
        let sticker=ForestKeepsake(id:session.pageID,bookID:book.id,pageID:session.pageID,bookTitle:book.title,
                                  words:session.discoveries.map(\.word),collectedAt:Date())
        var next=learning;let inserted=try next.insertKeepsake(sticker)
        if inserted {try saveLearning(next)}
        return inserted
    }

    func removeKeepsake(_ id:UUID)throws {
        try requireLearningAvailable()
        var next=learning;next.keepsakes.removeAll{$0.id==id}
        if next != learning {try saveLearning(next)}
    }

    private func requireLearningAvailable()throws {
        try requireAvailable()
        guard learningAvailable else{throw LearningError.unavailable}
    }

    private func saveLearning(_ value:LearningCollection)throws {
        try transaction {try writeLearning(value)}
        learning=value
    }

    func imageURL(for page: BookPage) -> URL {
        // Also constrain arbitrary caller-provided pages to the images directory.
        imagesDirectory.appendingPathComponent((page.imageFilename as NSString).lastPathComponent)
    }

    @discardableResult
    func importMaterial(_ material: ImportedMaterial, appendingTo bookID: UUID? = nil) throws -> UUID {
        try recordingErrors {
            try requireAvailable()
            guard !material.pages.isEmpty else { throw StoreError.noPages }
            guard material.pages.allSatisfy({ !$0.imageData.isEmpty && $0.pixelWidth > 0 && $0.pixelHeight > 0 }) else {
                throw StoreError.invalidImage
            }

            var importedBook: Book
            if let bookID {
                guard let existing = book(id: bookID) else { throw StoreError.bookNotFound }
                importedBook = existing
            } else {
                importedBook = Book(title: try validatedTitle(material.title), pages: [])
            }

            var writtenFiles: [URL] = []
            let sourceFilename = material.originalData.map { _ in "\(UUID().uuidString).\(sourceExtension(material.originalExtension))" }
            do {
                for page in material.pages {
                    let filename = "\(UUID().uuidString).\(imageExtension(for: page.imageData))"
                    let imageURL = imagesDirectory.appendingPathComponent(filename)
                    // Record before writing so partially created files are rolled back too.
                    writtenFiles.append(imageURL)
                    try page.imageData.write(to: imageURL, options: .atomic)
                    importedBook.pages.append(page.storedPage(filename: filename, pdfFilename: sourceFilename))
                }
                if let data = material.originalData, let filename = sourceFilename {
                    let sourceURL = sourcesDirectory.appendingPathComponent(filename)
                    writtenFiles.append(sourceURL)
                    try data.write(to: sourceURL, options: .atomic)
                    importedBook.sourceFilenames.append(filename)
                }
                try saveBook(importedBook)
            } catch {
                for url in writtenFiles { try? FileManager.default.removeItem(at: url) }
                throw error
            }

            publish(importedBook)
            return importedBook.id
        }
    }

    /// Only same-volume renames and a metadata transaction occur on the main actor.
    /// The manifest precedes any move; on restart, only explicitly recorded unreferenced files are cleaned.
    @discardableResult
    func commitStaged(_ material: StagedMaterial, appendingTo bookID: UUID? = nil) throws -> UUID {
        try recordingErrors {
            try requireAvailable()
            try Task.checkCancellation()
            guard material.directory.deletingLastPathComponent().standardizedFileURL.path == stagingDirectory.standardizedFileURL.path,
                  UUID(uuidString: material.directory.lastPathComponent) != nil,
                  let directoryValues = try? material.directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  directoryValues.isDirectory == true, directoryValues.isSymbolicLink == false,
                  isOwnedImport(material.directory),
                  !material.manifest.pages.isEmpty else { throw StoreError.invalidStoredData }
            var updated: Book
            if let bookID {
                guard let existing = book(id: bookID) else { throw StoreError.bookNotFound }
                updated = existing
            } else { updated = Book(title: try validatedTitle(material.title), pages: []) }
            let pages = material.manifest.pages
            for page in pages { try validate(page) }
            updated.pages.append(contentsOf: pages)
            if let source = material.manifest.source { updated.sourceFilenames.append(source) }
            try validate(updated)
            var moved: [URL] = []
            do {
                // Manifest was durably written by the importer before it returned.
                try Task.checkCancellation()
                for (name, destination) in pages.map({ ($0.imageFilename, imagesDirectory) }) + (material.manifest.source.map { [($0, sourcesDirectory)] } ?? []) {
                    let input = material.directory.appendingPathComponent(name)
                    let values = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isRegularFile == true, values.isSymbolicLink == false else { throw StoreError.invalidStoredData }
                    let target = destination.appendingPathComponent(name)
                    try FileManager.default.moveItem(at: input, to: target)
                    moved.append(target)
                }
                try Task.checkCancellation()
                try saveBook(updated)
            } catch {
                for url in moved { try? FileManager.default.removeItem(at: url) }
                throw error
            }
            publish(updated)
            return updated.id
        }
    }

    private func isOwnedImport(_ directory: URL) -> Bool {
        let marker = directory.appendingPathComponent("owner")
        guard let metadata = try? marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              metadata.isRegularFile == true, metadata.isSymbolicLink == false, metadata.fileSize == 18 else { return false }
        return (try? Data(contentsOf: marker)) == Data("SenLearn-import-v1".utf8)
    }

    private func recoverInterruptedImports(_ loaded: [Book]) {
        let fm = FileManager.default
        let imageNames = Set(loaded.flatMap { $0.pages.map(\.imageFilename) })
        let sourceNames = Set(loaded.flatMap(\.sourceFilenames))
        guard let entries = try? fm.contentsOfDirectory(at: stagingDirectory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return }
        for directory in entries {
            guard UUID(uuidString: directory.lastPathComponent) != nil,
                  let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink == false else { continue }
            guard isOwnedImport(directory) else { continue }
            let journal = directory.appendingPathComponent("manifest.json")
            if fm.fileExists(atPath: journal.path) {
                guard let metadata = try? journal.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]), metadata.isRegularFile == true, metadata.isSymbolicLink == false,
                      let size = metadata.fileSize, size <= 1_000_000,
                      let bytes = try? Data(contentsOf: journal), let manifest = try? JSONDecoder().decode(StagedMaterial.Manifest.self, from: bytes),
                      manifest.pages.allSatisfy({ isGeneratedFilename($0.imageFilename) }), manifest.source.map({ isGeneratedFilename($0) }) ?? true else { continue }
                var cleanupComplete = true
                for name in manifest.pages.map(\.imageFilename) where !imageNames.contains(name) && !fm.fileExists(atPath: directory.appendingPathComponent(name).path) {
                    let target = imagesDirectory.appendingPathComponent(name)
                    if fm.fileExists(atPath: target.path), (try? fm.removeItem(at: target)) == nil { cleanupComplete = false }
                }
                if let name = manifest.source, !sourceNames.contains(name), !fm.fileExists(atPath: directory.appendingPathComponent(name).path) {
                    let target = sourcesDirectory.appendingPathComponent(name)
                    if fm.fileExists(atPath: target.path), (try? fm.removeItem(at: target)) == nil { cleanupComplete = false }
                }
                guard cleanupComplete else { continue }
            }
            try? fm.removeItem(at: directory)
        }
    }

    func updatePage(_ page: BookPage, in bookID: UUID, expected: BookPage? = nil) throws {
        try recordingErrors {
            try requireAvailable()
            guard var updatedBook = book(id: bookID) else { throw StoreError.bookNotFound }
            guard let index = updatedBook.pages.firstIndex(where: { $0.id == page.id }) else {
                throw StoreError.pageNotFound
            }
            let existingPage = updatedBook.pages[index]
            if let expected, expected != existingPage { throw StoreError.pageChanged }
            guard page.imageFilename == existingPage.imageFilename,
                  page.pixelWidth == existingPage.pixelWidth,
                  page.pixelHeight == existingPage.pixelHeight,
                  page.pdfSource == existingPage.pdfSource,
                  page.recognitionRotation == existingPage.recognitionRotation else {
                throw StoreError.invalidImage
            }
            try validate(page)
            updatedBook.pages[index] = page
            try saveBook(updatedBook)
            publish(updatedBook)
        }
    }

    /// Writes a new image before committing metadata; the old page survives any failure.
    func replacePageImage(_ replacement: ImportedPage, for expectedPage: BookPage, in bookID: UUID) throws {
        try recordingErrors {
            try requireAvailable()
            guard var updatedBook = book(id: bookID) else { throw StoreError.bookNotFound }
            guard let index = updatedBook.pages.firstIndex(where: { $0.id == expectedPage.id }),
                  updatedBook.pages[index] == expectedPage else { throw StoreError.pageChanged }
            guard !replacement.imageData.isEmpty, replacement.pixelWidth > 0, replacement.pixelHeight > 0 else {
                throw StoreError.invalidImage
            }
            let filename = "\(UUID().uuidString).\(imageExtension(for: replacement.imageData))"
            let url = imagesDirectory.appendingPathComponent(filename)
            updatedBook.pages[index] = BookPage(id: expectedPage.id, imageFilename: filename,
                                               pixelWidth: replacement.pixelWidth, pixelHeight: replacement.pixelHeight,
                                               pdfSource: expectedPage.pdfSource, recognitionRotation: expectedPage.recognitionRotation(after: replacement.rotationQuarterTurns))
            do {
                try replacement.imageData.write(to: url, options: .atomic)
                try saveBook(updatedBook)
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
            publish(updatedBook)
            try? FileManager.default.removeItem(at: imageURL(for: expectedPage))
        }
    }

    func setReadingPosition(bookID: UUID, index: Int) throws {
        try recordingErrors {
            try requireAvailable()
            guard var updatedBook = book(id: bookID) else { throw StoreError.bookNotFound }
            guard updatedBook.pages.indices.contains(index) else { throw StoreError.invalidPageIndex }
            updatedBook.currentPageIndex = index
            updatedBook.lastOpenedAt = Date()
            try saveBook(updatedBook)
            publish(updatedBook)
        }
    }

    func toggleBookmark(bookID: UUID, pageID: UUID) throws {
        try recordingErrors {
            try requireAvailable()
            guard var updated = book(id: bookID), updated.pages.contains(where: { $0.id == pageID }) else { throw StoreError.pageNotFound }
            var marked = updated.bookmarkedPageIDs ?? []
            if let index = marked.firstIndex(of: pageID) { marked.remove(at: index) } else { marked.append(pageID) }
            updated.bookmarkedPageIDs = marked
            try saveBook(updated); publish(updated)
        }
    }

    /// Ordering uses exact stable page identities, never current list indices from a stale view.
    func reorderPages(bookID: UUID, expected: [UUID], ordered: [UUID]) throws {
        try recordingErrors {
            try requireAvailable()
            guard var updated = book(id: bookID), updated.pages.map(\.id) == expected,
                  Set(ordered).count == ordered.count, Set(ordered) == Set(expected) else { throw StoreError.pageChanged }
            let activeID = updated.pages[updated.currentPageIndex].id
            let byID = Dictionary(uniqueKeysWithValues: updated.pages.map { ($0.id,$0) })
            updated.pages = ordered.compactMap { byID[$0] }
            updated.currentPageIndex = updated.pages.firstIndex { $0.id == activeID } ?? 0
            try saveBook(updated); publish(updated)
        }
    }

    /// Confirm in the parent page-management UI first. Keep the original PDF even
    /// when its last imported page is removed, and never delete the sole book page.
    func deletePage(bookID: UUID, expected: BookPage) throws {
        try recordingErrors {
            try requireAvailable()
            guard var updated = book(id: bookID), updated.pages.count > 1,
                  let index = updated.pages.firstIndex(where: { $0.id == expected.id }),
                  updated.pages[index] == expected else { throw StoreError.pageChanged }
            let activeID = updated.pages[updated.currentPageIndex].id
            updated.pages.remove(at:index)
            updated.bookmarkedPageIDs = updated.bookmarkedPageIDs?.filter { $0 != expected.id }
            updated.currentPageIndex = updated.pages.firstIndex { $0.id == activeID } ?? min(index,updated.pages.count-1)
            try saveBook(updated); publish(updated)
            try? FileManager.default.removeItem(at:imageURL(for:expected))
        }
    }

    func renameBook(id: UUID, title: String) throws {
        try recordingErrors {
            try requireAvailable()
            guard var updatedBook = book(id: id) else { throw StoreError.bookNotFound }
            updatedBook.title = try validatedTitle(title)
            try saveBook(updatedBook)
            publish(updatedBook)
        }
    }

    func deleteBook(id: UUID) throws {
        try recordingErrors {
            try requireAvailable()
            guard let removedBook = book(id: id) else { throw StoreError.bookNotFound }
            try transaction {
                let statement = try prepare("DELETE FROM books WHERE id = ?;")
                defer { sqlite3_finalize(statement) }
                try bind(id.uuidString, to: statement, at: 1)
                try step(statement)
            }
            books.removeAll { $0.id == id }
            // Files remain intact if SQL fails. Unreferenced files are harmless if cleanup fails.
            for page in removedBook.pages { try? FileManager.default.removeItem(at: imageURL(for: page)) }
            for filename in removedBook.sourceFilenames {
                try? FileManager.default.removeItem(at: sourcesDirectory.appendingPathComponent(filename))
            }
        }
    }

    struct BackupExport: Sendable { let file: URL; let manifest: LibraryBackup.Manifest }
    struct BackupPreview: Sendable { let recovery: LibraryBackup.Recovery; let workspace: URL }
    private struct RestoreMove: Codable {
        let kind: LibraryBackup.Entry.Kind
        let original: String
        let replacement: String
    }
    private static let backupMarker = Data("SenLearn-backup-work-v1".utf8)

    private func createBackupWorkspace() throws -> URL {
        let directory = backupDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do { try Self.backupMarker.write(to: directory.appendingPathComponent("owner"), options: .atomic) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
        return directory
    }

    private func ownsBackupWorkspace(_ directory: URL) -> Bool {
        guard directory.deletingLastPathComponent().standardizedFileURL == backupDirectory.standardizedFileURL,
              UUID(uuidString: directory.lastPathComponent) != nil,
              let flags = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              flags.isDirectory == true, flags.isSymbolicLink == false else { return false }
        let marker = directory.appendingPathComponent("owner")
        guard let meta = try? marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              meta.isRegularFile == true, meta.isSymbolicLink == false, meta.fileSize == Self.backupMarker.count else { return false }
        return (try? Data(contentsOf: marker)) == Self.backupMarker
    }

    func createBackup() async throws -> BackupExport {
        try requireLearningAvailable()
        backupBusy = true
        defer { backupBusy = false }
        let directory = try createBackupWorkspace()
        let file = directory.appendingPathComponent("森学书架-" + UUID().uuidString + ".senlearnbackup")
        do {
            let manifest = try await backupEngine.create(books: books, root: rootDirectory, destination: file, learning:learning)
            try Task.checkCancellation()
            return BackupExport(file: file, manifest: manifest)
        } catch { discardBackupWorkspace(directory); throw error }
    }

    func previewBackup(_ url: URL) async throws -> BackupPreview {
        try requireAvailable()
        backupBusy = true
        defer { backupBusy = false }
        let directory = try createBackupWorkspace()
        do {
            let recovery = try await backupEngine.recover(from: url, into: directory)
            for book in recovery.manifest.books { try validate(book) }
            try Task.checkCancellation()
            return BackupPreview(recovery: recovery, workspace: directory)
        } catch { discardBackupWorkspace(directory); throw error }
    }

    func discardBackup(_ export: BackupExport) { discardBackupWorkspace(export.file.deletingLastPathComponent()) }
    func discardBackup(_ preview: BackupPreview) { discardBackupWorkspace(preview.workspace) }
    private func discardBackupWorkspace(_ directory: URL) {
        guard ownsBackupWorkspace(directory),
              !FileManager.default.fileExists(atPath: directory.appendingPathComponent("restore.json").path) else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    /// Recovery is additive: every book, page and filename receives a fresh identity. Original OCR geometry and correction text are retained.
    @discardableResult
    func restoreAsCopies(_ preview: BackupPreview) throws -> [UUID] {
        try requireLearningAvailable()
        guard ownsBackupWorkspace(preview.workspace),
              preview.recovery.directory.deletingLastPathComponent().standardizedFileURL == preview.workspace.standardizedFileURL else { throw StoreError.invalidStoredData }
        try Task.checkCancellation()
        var copies: [Book] = [], plan: [RestoreMove] = []
        var bookMappings:[UUID:UUID]=[:],pageMappings:[UUID:[UUID:UUID]]=[:]
        let journal = preview.workspace.appendingPathComponent("restore.json")
        guard !FileManager.default.fileExists(atPath: journal.path) else { throw StoreError.invalidStoredData }
        func renamed(_ old: String, kind: LibraryBackup.Entry.Kind) -> String {
            let new = UUID().uuidString + "." + sourceExtension((old as NSString).pathExtension)
            plan.append(RestoreMove(kind: kind, original: old, replacement: new))
            return new
        }
        for original in preview.recovery.manifest.books {
            try validate(original)
            var copy = original
            copy.id = UUID()
            copy.title = original.title + "（恢复副本）"
            copy.pages = original.pages.map { page in
                var result = page
                result.id = UUID()
                result.imageFilename = renamed(page.imageFilename, kind: .image)
                return result
            }
            let pageMap = Dictionary(uniqueKeysWithValues: zip(original.pages.map(\.id), copy.pages.map(\.id)))
            bookMappings[original.id]=copy.id;pageMappings[original.id]=pageMap
            copy.bookmarkedPageIDs = original.bookmarkedPageIDs?.compactMap { pageMap[$0] }
            copy.sourceFilenames = original.sourceFilenames.map { renamed($0, kind: .source) }
            let sourceMap = Dictionary(uniqueKeysWithValues: zip(original.sourceFilenames, copy.sourceFilenames))
            for index in copy.pages.indices {
                if let source = copy.pages[index].pdfSource, let filename = sourceMap[source.filename] {
                    copy.pages[index].pdfSource = PDFPageSource(filename: filename, index: source.index)
                }
            }
            try validate(copy)
            copies.append(copy)
        }
        var restoredLearning=learning
        if let archived=preview.recovery.manifest.learning {
            try restoredLearning.mergeRestored(archived,bookMap:bookMappings,pageMap:pageMappings)
        }
        guard Set(plan.map(\.replacement)).count == plan.count else { throw StoreError.invalidStoredData }
        let fm = FileManager.default
        for entry in plan {
            let destination = (entry.kind == .image ? imagesDirectory : sourcesDirectory).appendingPathComponent(entry.replacement)
            guard !fm.fileExists(atPath: destination.path) else { throw StoreError.invalidStoredData }
        }
        // No files leave the private stage until an exact journal is durably written.
        try JSONEncoder().encode(plan).write(to: journal, options: [.atomic, .completeFileProtectionUnlessOpen])
        let handle = try FileHandle(forWritingTo: journal)
        do { try handle.synchronize(); try handle.close() } catch { try? handle.close(); throw error }
        do {
            for entry in plan {
                try Task.checkCancellation()
                let input = preview.recovery.directory.appendingPathComponent(entry.kind == .image ? "Images" : "Sources", isDirectory: true).appendingPathComponent(entry.original)
                let flags = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard flags.isRegularFile == true, flags.isSymbolicLink == false else { throw StoreError.invalidStoredData }
                let target = (entry.kind == .image ? imagesDirectory : sourcesDirectory).appendingPathComponent(entry.replacement)
                try fm.moveItem(at: input, to: target)
            }
            try Task.checkCancellation()
            try transaction {
                for copy in copies { try writeBook(copy, insertingOnly: true) }
                if restoredLearning != learning {try writeLearning(restoredLearning)}
            }
        } catch {
            // Keep a journal when a move-back fails; launch recovery will remove only exact unreferenced moved names.
            if reconcileRestore(preview.workspace, plan: plan, recoveryDirectory: preview.recovery.directory, loaded: books) {
                try? fm.removeItem(at: preview.workspace)
            }
            throw error
        }
        books = sorted(books + copies)
        learning = restoredLearning
        try? fm.removeItem(at: preview.workspace)
        return copies.map(\.id)
    }

    private func reconcileRestore(_ workspace: URL, plan: [RestoreMove], recoveryDirectory: URL, loaded: [Book]) -> Bool {
        let imageNames = Set(loaded.flatMap { $0.pages.map(\.imageFilename) })
        let sourceNames = Set(loaded.flatMap(\.sourceFilenames))
        let fm = FileManager.default
        for entry in plan {
            let referenced = entry.kind == .image ? imageNames : sourceNames
            let input = recoveryDirectory.appendingPathComponent(entry.kind == .image ? "Images" : "Sources").appendingPathComponent(entry.original)
            let target = (entry.kind == .image ? imagesDirectory : sourcesDirectory).appendingPathComponent(entry.replacement)
            // An unmoved input means the destination was never created by this transaction.
            if !referenced.contains(entry.replacement), !fm.fileExists(atPath: input.path), fm.fileExists(atPath: target.path) {
                guard (try? fm.removeItem(at: target)) != nil else { return false }
            }
        }
        return true
    }

    private func recoverInterruptedBackups(_ loaded: [Book]) {
        let fm = FileManager.default
        guard let directories = try? fm.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil) else { return }
        for workspace in directories where ownsBackupWorkspace(workspace) {
            let journal = workspace.appendingPathComponent("restore.json")
            if !fm.fileExists(atPath: journal.path) { discardBackupWorkspace(workspace); continue }
            guard let metadata = try? journal.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  metadata.isRegularFile == true, metadata.isSymbolicLink == false, let bytes = metadata.fileSize, bytes <= 4_000_000,
                  let data = try? Data(contentsOf: journal), let plan = try? JSONDecoder().decode([RestoreMove].self, from: data),
                  plan.count <= LibraryBackup.maxFiles, Set(plan.map(\.replacement)).count == plan.count,
                  plan.allSatisfy({ isGeneratedFilename($0.original) && isGeneratedFilename($0.replacement) }) else { continue }
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
            let candidates = (try? fm.contentsOfDirectory(at: workspace, includingPropertiesForKeys: Array(keys))) ?? []
            let stages = candidates.filter { candidate in
                let name = candidate.lastPathComponent
                guard name.hasPrefix("recovered-"),
                      UUID(uuidString: String(name.dropFirst(10))) != nil,
                      let values = try? candidate.resourceValues(forKeys: keys) else { return false }
                return values.isDirectory == true && values.isSymbolicLink == false
            }
            guard stages.count == 1, let stage = stages.first else { continue }
            if reconcileRestore(workspace, plan: plan, recoveryDirectory: stage, loaded: loaded) { try? fm.removeItem(at: workspace) }
        }
    }

    private func openDatabase() throws {
        let url = rootDirectory.appendingPathComponent("library.sqlite")
        let result = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK else { throw databaseError() }
        sqlite3_busy_timeout(database, 3_000)
        try execute("CREATE TABLE IF NOT EXISTS books (id TEXT PRIMARY KEY NOT NULL, json BLOB NOT NULL);")
        try execute("CREATE TABLE IF NOT EXISTS learning_collection (id INTEGER PRIMARY KEY CHECK(id=1), json BLOB NOT NULL);")
    }

    private func loadLearning()throws->LearningCollection? {
        let statement=try prepare("SELECT json FROM learning_collection WHERE id=1;")
        defer {sqlite3_finalize(statement)}
        switch sqlite3_step(statement) {
        case SQLITE_DONE:return nil
        case SQLITE_ROW:
            let length=Int(sqlite3_column_bytes(statement,0))
            guard let blob=sqlite3_column_blob(statement,0),length>0,length<=4*1024*1024 else{throw LearningError.invalid}
            let value=try JSONDecoder().decode(LearningCollection.self,from:Data(bytes:blob,count:length))
            guard value.isValid else{throw LearningError.invalid}
            return value
        default:throw databaseError()
        }
    }

    private func writeLearning(_ value:LearningCollection)throws {
        guard value.isValid else{throw LearningError.invalid}
        let data=try JSONEncoder().encode(value)
        guard data.count<=4*1024*1024 else{throw LearningError.limit}
        let statement=try prepare("INSERT INTO learning_collection (id,json) VALUES (1,?) ON CONFLICT(id) DO UPDATE SET json=excluded.json;")
        defer {sqlite3_finalize(statement)}
        let result=data.withUnsafeBytes {buffer in sqlite3_bind_blob(statement,1,buffer.baseAddress,Int32(buffer.count),
            unsafeBitCast(-1,to:sqlite3_destructor_type.self))}
        guard result==SQLITE_OK else{throw databaseError()}
        try step(statement)
    }

    private func loadBooks() throws -> [Book] {
        let statement = try prepare("SELECT id, json FROM books;")
        defer { sqlite3_finalize(statement) }
        var loaded: [Book] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let idText = sqlite3_column_text(statement, 0),
                      let blob = sqlite3_column_blob(statement, 1) else { throw StoreError.invalidStoredData }
                let id = String(cString: idText)
                let length = Int(sqlite3_column_bytes(statement, 1))
                guard length > 0 else { throw StoreError.invalidStoredData }
                let data = Data(bytes: blob, count: length)
                let book = try JSONDecoder().decode(Book.self, from: data)
                guard book.id.uuidString == id else { throw StoreError.invalidStoredData }
                try validate(book)
                loaded.append(book)
            case SQLITE_DONE:
                return loaded
            default:
                throw databaseError()
            }
        }
    }

    private func saveBook(_ book: Book) throws {
        try transaction { try writeBook(book, insertingOnly: false) }
    }

    private func writeBook(_ book: Book, insertingOnly: Bool) throws {
        try validate(book)
        let data = try JSONEncoder().encode(book)
        guard data.count <= Int(Int32.max) else { throw StoreError.invalidStoredData }
        let sql = insertingOnly ? "INSERT INTO books (id, json) VALUES (?, ?);" :
            "INSERT INTO books (id, json) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET json = excluded.json;"
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(book.id.uuidString, to: statement, at: 1)
        let result = data.withUnsafeBytes { buffer in
            sqlite3_bind_blob(statement, 2, buffer.baseAddress, Int32(buffer.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        guard result == SQLITE_OK else { throw databaseError() }
        try step(statement)
    }

    private func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try body()
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw databaseError()
        }
        return statement
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw databaseError() }
    }

    private func bind(_ value: String, to statement: OpaquePointer, at index: Int32) throws {
        let result = value.withCString {
            sqlite3_bind_text(statement, index, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        guard result == SQLITE_OK else { throw databaseError() }
    }

    private func step(_ statement: OpaquePointer) throws {
        guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
    }

    private func databaseError() -> StoreError {
        let detail = database.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开本地数据库"
        return .database(detail)
    }

    private func requireAvailable() throws {
        guard isAvailable, database != nil else { throw StoreError.unavailable }
        guard !backupBusy else { throw StoreError.backupBusy }
    }

    private func recordingErrors<T>(_ action: () throws -> T) throws -> T {
        do {
            let value = try action()
            errorMessage = nil
            return value
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    private func publish(_ book: Book) {
        var updated = books.filter { $0.id != book.id }
        updated.append(book)
        books = sorted(updated)
    }

    private func sorted(_ books: [Book]) -> [Book] {
        books.sorted {
            if $0.lastOpenedAt != $1.lastOpenedAt { return $0.lastOpenedAt > $1.lastOpenedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    private func validatedTitle(_ title: String) throws -> String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw StoreError.emptyTitle }
        return title
    }

    private func validate(_ book: Book) throws {
        _ = try validatedTitle(book.title)
        guard !book.pages.isEmpty,
              book.pages.indices.contains(book.currentPageIndex),
              Set(book.pages.map(\.id)).count == book.pages.count,
              Set(book.pages.map(\.imageFilename)).count == book.pages.count,
              book.bookmarkedPageIDs.map({ ids in Set(ids).count == ids.count && Set(ids).isSubset(of:Set(book.pages.map(\.id))) }) ?? true,
              Set(book.sourceFilenames).count == book.sourceFilenames.count,
              book.sourceFilenames.allSatisfy(isGeneratedFilename),
              book.pages.allSatisfy({ page in page.pdfSource.map { source in
                  source.index >= 0 && source.index < MaterialImporter.maximumPDFPages &&
                  source.filename.lowercased().hasSuffix(".pdf") && book.sourceFilenames.contains(source.filename)
              } ?? true }) else {
            throw StoreError.invalidStoredData
        }
        for page in book.pages { try validate(page) }
    }

    private func validate(_ page: BookPage) throws {
        guard page.pixelWidth > 0, page.pixelHeight > 0, isGeneratedFilename(page.imageFilename) else {
            throw StoreError.invalidImage
        }
        for line in page.lines {
            guard validBounds(line.bounds),
                  line.words.allSatisfy({ validBounds($0.bounds) }),
                  line.originalWords?.allSatisfy({ validBounds($0.bounds) }) ?? true,
                  line.originalBounds.map(validBounds) ?? true,
                  line.confidence.map({ $0.isFinite && (0...1).contains($0) }) ?? true,
                  line.originalConfidence.map({ $0.isFinite && (0...1).contains($0) }) ?? true else {
                throw StoreError.invalidBounds
            }
        }
    }

    private func validBounds(_ bounds: NormalizedRect) -> Bool {
        [bounds.x, bounds.y, bounds.width, bounds.height].allSatisfy(\.isFinite)
            && bounds.x >= 0 && bounds.y >= 0 && bounds.width > 0 && bounds.height > 0
            && bounds.x + bounds.width <= 1.000_001 && bounds.y + bounds.height <= 1.000_001
    }

    private func isGeneratedFilename(_ filename: String) -> Bool {
        guard filename == (filename as NSString).lastPathComponent else { return false }
        let components = filename.split(separator: ".", omittingEmptySubsequences: false)
        return components.count == 2 && UUID(uuidString: String(components[0])) != nil
            && !components[1].isEmpty && components[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    private func imageExtension(for data: Data) -> String {
        if data.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) { return "png" }
        if data.starts(with: [0xff, 0xd8, 0xff]) { return "jpg" }
        return "img"
    }

    private func sourceExtension(_ value: String?) -> String {
        let ext = (value ?? "bin").trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        guard !ext.isEmpty, ext.count <= 12, ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return "bin"
        }
        return ext
    }

    private enum StoreError: LocalizedError {
        case unavailable, noPages, invalidImage, bookNotFound, pageNotFound, invalidPageIndex
        case emptyTitle, invalidBounds, invalidStoredData, pageChanged, backupBusy
        case database(String)

        var errorDescription: String? {
            switch self {
            case .unavailable: "书架暂时无法使用，请保留资料并重新打开应用。"
            case .backupBusy: "正在处理书架备份，请稍后再编辑资料。"
            case .noPages: "没有可导入的页面。"
            case .invalidImage: "页面图片或尺寸无效。"
            case .bookNotFound: "没有找到这本书。"
            case .pageChanged: "书页已更新，请关闭后重新打开当前工具。"
            case .pageNotFound: "没有找到这个页面。"
            case .invalidPageIndex: "阅读页码超出了书本范围。"
            case .emptyTitle: "书名不能为空。"
            case .invalidBounds: "识别区域超出了页面范围。"
            case .invalidStoredData: "书架数据格式无效。"
            case .database(let detail): "资料保存失败：\(detail)"
            }
        }
    }
}
