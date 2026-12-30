import Foundation
import CoreGraphics

struct NormalizedRect: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    /// Top-left origin, normalized to the upright page image.
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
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

    func applyingCorrection(_ newText: String) -> RecognizedLine {
        guard newText != text else { return self }
        var result = self
        result.text = newText
        let sourceText = originalText ?? text
        let sourceWords = originalWords ?? words
        if newText == sourceText {
            result.words = sourceWords
            result.originalText = nil
            result.originalWords = nil
        } else {
            result.originalText = sourceText
            result.originalWords = sourceWords
            result.words = []
        }
        return result
    }
}

enum RecognitionState: String, Codable, Sendable {
    case pending, ready, failed
}

struct BookPage: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var imageFilename: String
    var pixelWidth: Int
    var pixelHeight: Int
    var lines: [RecognizedLine] = []
    var recognitionState: RecognitionState = .pending
    var recognitionError: String? = nil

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
}

struct ImportedPage: Sendable {
    var imageData: Data
    var pixelWidth: Int
    var pixelHeight: Int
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
        manifest.pages.append(BookPage(imageFilename: filename, pixelWidth: page.pixelWidth, pixelHeight: page.pixelHeight))
    }
    mutating func adoptPDF(at url: URL) throws {
        let name = UUID().uuidString + ".pdf"
        try FileManager.default.moveItem(at: url, to: directory.appendingPathComponent(name))
        manifest.source = name
    }
    func writeManifest() throws {
        let url = directory.appendingPathComponent("manifest.json")
        try JSONEncoder().encode(manifest).write(to: url, options: .atomic)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
    }
    func discard() { try? FileManager.default.removeItem(at: directory) }
}
