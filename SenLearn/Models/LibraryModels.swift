import Foundation
import CoreGraphics

struct NormalizedRect: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    /// Top-left origin, normalized to the upright page image.
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    var isUsable: Bool {
        [x, y, width, height].allSatisfy(\.isFinite) && x >= 0 && y >= 0 &&
            width > 0 && height > 0 && x + width <= 1.000001 && y + height <= 1.000001
    }

    /// Map an actual crop-local observation into the pixel-aligned page region.
    func mapped(in region: NormalizedRect) -> NormalizedRect {
        NormalizedRect(x: region.x + x * region.width, y: region.y + y * region.height,
                       width: width * region.width, height: height * region.height)
    }
}

struct RecognizedWord: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var text: String
    var bounds: NormalizedRect
}

struct RecognizedLine: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var text: String
    var bounds: NormalizedRect
    var words: [RecognizedWord]
    var originalText: String? = nil
    var originalWords: [RecognizedWord]? = nil
    // Vision confidence is unavailable for legacy/PDF text; do not invent it.
    var confidence: Double? = nil
    var originalBounds: NormalizedRect? = nil
    var originalConfidence: Double? = nil

    var needsReview: Bool { confidence.map { $0 < 0.75 } ?? false }

    func applyingCorrection(_ newText: String) -> RecognizedLine {
        guard newText != text else { return self }
        var result = self
        result.text = newText
        let sourceText = originalText ?? text
        let sourceWords = originalWords ?? words
        if newText == sourceText {
            return restoringOriginalRecognition()
        } else {
            result.originalText = sourceText
            result.originalWords = sourceWords
            result.words = []
            // Preserve old geometry only as history, never as new hit targets.
            if originalText == nil {
                result.originalBounds = bounds
                result.originalConfidence = confidence
            }
        }
        return result
    }

    func restoringOriginalRecognition() -> RecognizedLine {
        guard let originalText else { return self }
        var result = self
        result.text = originalText
        result.words = originalWords ?? []
        result.bounds = originalBounds ?? bounds
        result.confidence = originalBounds == nil ? confidence : originalConfidence
        result.originalText = nil; result.originalWords = nil
        result.originalBounds = nil; result.originalConfidence = nil
        return result
    }

    /// Explicit region review can restore word hit boxes only from a real matching
    /// recognition result. A manual correction never silently changes to OCR text.
    func applyingRegionRecognition(_ recognized: RecognizedLine) -> RecognizedLine? {
        guard !recognized.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              recognized.bounds.isUsable, !recognized.words.isEmpty,
              recognized.words.allSatisfy({ $0.bounds.isUsable }),
              originalText == nil || recognized.text == text else { return nil }
        var result = self
        if originalText == nil {
            result.originalText = text
            result.originalWords = words
            result.originalBounds = bounds
            result.originalConfidence = confidence
        }
        result.text = recognized.text
        result.bounds = recognized.bounds
        result.words = recognized.words
        result.confidence = recognized.confidence
        return result
    }
}

enum RecognitionState: String, Codable, Sendable {
    case pending, ready, failed
}

enum RecognitionSource: String, Codable, Sendable {
    case pdfText, vision, mixed
}

struct PDFPageSource: Codable, Equatable, Sendable {
    var filename: String
    var index: Int
}

/// Known rotation from previously recognized horizontal text, not a guessed image direction.
/// Values describe clockwise rotation of stored pixels relative to the recognized upright page.
enum RecognitionRotation: Int, Codable, Sendable {
    case upright = 0, clockwise = 1, upsideDown = 2, counterclockwise = 3

    func adding(_ turns: Int) -> Self {
        Self(rawValue: ((rawValue + turns) % 4 + 4) % 4)!
    }

    func mapToStoredPage(_ r: NormalizedRect) -> NormalizedRect {
        switch self {
        case .upright: return r
        case .clockwise: return .init(x:max(0,1-r.y-r.height),y:r.x,width:r.height,height:r.width)
        case .upsideDown: return .init(x:max(0,1-r.x-r.width),y:max(0,1-r.y-r.height),width:r.width,height:r.height)
        case .counterclockwise: return .init(x:r.y,y:max(0,1-r.x-r.width),width:r.height,height:r.width)
        }
    }
}

struct BookPage: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var imageFilename: String
    var pixelWidth: Int
    var pixelHeight: Int
    var lines: [RecognizedLine] = []
    var recognitionState: RecognitionState = .pending
    var recognitionError: String? = nil
    var recognitionSource: RecognitionSource? = nil
    var pdfSource: PDFPageSource? = nil
    var recognitionRotation: RecognitionRotation? = nil

    func recognitionRotation(after turns: Int?) -> RecognitionRotation? {
        guard let turns else { return nil }
        if let recognitionRotation { return recognitionRotation.adding(turns) }
        guard recognitionState == .ready else { return nil }
        // Require multiple actual, horizontal Latin-text lines with valid word geometry.
        // This excludes unknown, mixed-direction and manually replaced geometry.
        let visible = lines.filter { $0.text.unicodeScalars.contains { CharacterSet.letters.contains($0) } }
        func latinWord(_ word: RecognizedWord) -> Bool {
            word.text.utf8.filter { (65...90).contains($0) || (97...122).contains($0) }.count >= 3
        }
        guard visible.filter({ $0.words.contains(where:latinWord) }).count >= 2,
              visible.allSatisfy({ line in
            line.originalText == nil && line.bounds.isUsable
                && line.bounds.width * Double(pixelWidth) > 2 * line.bounds.height * Double(pixelHeight)
                && line.words.contains { word in
                    word.bounds.isUsable && word.bounds.width * Double(pixelWidth) > word.bounds.height * Double(pixelHeight)
                }
        }) else { return nil }
        return RecognitionRotation.upright.adding(turns)
    }

    var text: String { lines.map(\.text).joined(separator: "\n") }
}

struct Book: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var title: String
    var createdAt: Date = Date()
    var lastOpenedAt: Date = Date()
    var currentPageIndex: Int = 0
    var pages: [BookPage]
    var sourceFilenames: [String] = []
    var bookmarkedPageIDs: [UUID]? = nil
}

/// A real page-directory filter over stable page identities, preserving original indices.
enum PageDirectoryFilter: String, CaseIterable, Equatable, Sendable {
    case all, bookmarks

    func indices(in book: Book) -> [Int] {
        let marked=Set(book.bookmarkedPageIDs ?? [])
        return book.pages.indices.filter { self == .all || marked.contains(book.pages[$0].id) }
    }
}

struct ImportedPage: Sendable {
    var imageData: Data
    var pixelWidth: Int
    var pixelHeight: Int
    var pdfPageIndex: Int? = nil
    var pdfLines: [RecognizedLine] = []
    var rotationQuarterTurns: Int? = nil

    func storedPage(filename: String, pdfFilename: String? = nil) -> BookPage {
        let source = pdfFilename.flatMap { name in pdfPageIndex.map { PDFPageSource(filename: name, index: $0) } }
        return BookPage(imageFilename: filename, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                        lines: pdfLines, recognitionState: pdfLines.isEmpty ? .pending : .ready,
                        recognitionSource: pdfLines.isEmpty ? nil : .pdfText, pdfSource: source)
    }
}

struct ImportedMaterial: Sendable {
    var title: String
    var pages: [ImportedPage]
    var originalData: Data? = nil
    var originalExtension: String? = nil
}

/// A private, UUID-named import directory; manifest contains only generated names and geometry.
struct StagedMaterial: Sendable {
    struct Manifest: Codable, Sendable {
        var pages: [BookPage] = []
        var source: String?
    }
    let directory: URL
    var title: String
    private(set) var manifest = Manifest()
    private var pageBytes = 0
    private var recognizedWordCount = 0
    static let maximumPageBytes = 256 * 1_024 * 1_024

    static func create(in root: URL, title: String) throws -> Self {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do { try Data("SenLearn-import-v1".utf8).write(to: directory.appendingPathComponent("owner"), options: .atomic) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
        return Self(directory: directory, title: title.isEmpty ? "新阅读材料" : title)
    }
    mutating func add(_ page: ImportedPage) throws {
        guard !page.imageData.isEmpty, page.pixelWidth > 0, page.pixelHeight > 0,
              page.imageData.count <= Self.maximumPageBytes - pageBytes else { throw MaterialImporter.ImportError.fileTooLarge }
        let filename = UUID().uuidString + ".jpg"
        let url = directory.appendingPathComponent(filename)
        try page.imageData.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
        pageBytes += page.imageData.count
        // Keep import metadata bounded as well as encoded page images. Later pages
        // remain readable with ordinary lazy Vision OCR instead of growing RAM unboundedly.
        var stored = page.storedPage(filename: filename)
        let words = stored.lines.reduce(0) { $0 + $1.words.count }
        if words > 20_000 - recognizedWordCount {
            stored.lines = []; stored.recognitionState = .pending; stored.recognitionSource = nil
        } else { recognizedWordCount += words }
        if let index = page.pdfPageIndex { stored.pdfSource = PDFPageSource(filename: "", index: index) }
        manifest.pages.append(stored)
    }
    mutating func adoptPDF(at url: URL) throws {
        let name = UUID().uuidString + ".pdf"
        try FileManager.default.moveItem(at: url, to: directory.appendingPathComponent(name))
        manifest.source = name
        for index in manifest.pages.indices {
            if let source = manifest.pages[index].pdfSource {
                manifest.pages[index].pdfSource = PDFPageSource(filename: name, index: source.index)
            }
        }
    }
    func writeManifest() throws {
        let url = directory.appendingPathComponent("manifest.json")
        // Crash recovery needs only generated filenames, not reading content.
        // Preserve the original manifest format but omit large OCR/text payloads.
        var journal = manifest
        journal.pages = manifest.pages.map { BookPage(id: $0.id, imageFilename: $0.imageFilename,
                                                       pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight) }
        try JSONEncoder().encode(journal).write(to: url, options: .atomic)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
    }
    func discard() { try? FileManager.default.removeItem(at: directory) }
}
